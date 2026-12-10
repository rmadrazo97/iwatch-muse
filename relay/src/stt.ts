// Speech to text for POST /ask-audio. Anthropic's API takes text, not audio, so
// the relay transcribes the watch's recording locally before asking Claude.
//
// Engines sit behind the `Transcriber` interface and are picked with STT=...:
//   parakeet  parakeet-mlx (Apple Silicon), in the shared long-lived speech worker
//             (speech/speech_worker.py). Default on Apple Silicon when set up.
//   whisper   whisper.cpp's `whisper-cli`, one process per request. Works anywhere.
//   mock      fixed transcript, no audio decoding (tests and MOCK=1).
// Both real engines decode audio with ffmpeg.

import { execFile } from "node:child_process";
import { existsSync } from "node:fs";
import { mkdtemp, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { childEnv, WorkerFailedError, WorkerUnavailableError, type PythonWorker } from "./worker.ts";

export interface Transcriber {
  readonly name: string;
  /** Returns the raw transcript of `audio` (may be empty for silence). */
  transcribe(audio: Uint8Array, contentType: string, signal?: AbortSignal): Promise<string>;
  /**
   * Gets the engine ready for a request that is about to arrive (the watch calls
   * POST /warmup when it starts recording). Never throws.
   */
  warm?(): Promise<void>;
  /** Stops background processes, if any. */
  close?(): void;
}

/** The engine is missing or not set up (no model, no binary). Maps to 503. */
export class SttUnavailableError extends Error {}
/** The engine ran but failed on this audio. Maps to 502. */
export class SttFailedError extends Error {}

/**
 * Drops the non-speech markers engines emit for silence or noise
 * ("[BLANK_AUDIO]", "(music)", "[ Silence ]") and tidies whitespace.
 */
export function cleanTranscript(text: string): string {
  return text
    .replace(/\[[^\]]*\]|\([^)]*\)|\*[^*]*\*/g, " ")
    .replace(/\s+/g, " ")
    .trim();
}

/** File extension for an audio MIME type, so ffmpeg can guess the container. */
export function audioExtension(contentType: string): string {
  const type = contentType.split(";")[0].trim().toLowerCase();
  if (type === "audio/wav" || type === "audio/x-wav" || type === "audio/wave") return ".wav";
  if (type === "audio/mpeg") return ".mp3";
  if (type === "audio/ogg") return ".ogg";
  if (type === "audio/flac") return ".flac";
  return ".m4a"; // audio/mp4, audio/m4a, audio/aac, application/octet-stream
}

/** Writes `audio` to a private temp folder, runs `fn`, and always cleans up. */
export async function withTempAudio<T>(audio: Uint8Array, contentType: string, fn: (path: string, dir: string) => Promise<T>): Promise<T> {
  const dir = await mkdtemp(join(tmpdir(), "muse-stt-"));
  try {
    const path = join(dir, `clip${audioExtension(contentType)}`);
    await writeFile(path, audio, { mode: 0o600 });
    return await fn(path, dir);
  } finally {
    await rm(dir, { recursive: true, force: true });
  }
}

/** Runs a program (argument array, no shell); killed on abort or timeout. */
export function run(file: string, args: string[], signal: AbortSignal | undefined, timeoutMs: number): Promise<string> {
  return new Promise((resolve, reject) => {
    execFile(file, args, { signal, timeout: timeoutMs, maxBuffer: 1024 * 1024, env: childEnv() }, (err, stdout) => {
      if (err) {
        if ((err as NodeJS.ErrnoException).code === "ENOENT") {
          reject(new SttUnavailableError(`${file} is not installed`));
        } else if (err.name === "AbortError") {
          reject(signal?.reason ?? err);
        } else {
          reject(new SttFailedError(`${file} failed: ${err.message.split("\n")[0]}`));
        }
        return;
      }
      resolve(stdout);
    });
  });
}

// ---------------------------------------------------------------- mock

export function mockTranscriber(transcript = "Hello from the microphone."): Transcriber {
  return {
    name: "mock",
    async transcribe(audio) {
      if (audio.byteLength === 0) return "";
      return transcript;
    },
  };
}

// ---------------------------------------------------------------- whisper.cpp

export interface WhisperOptions {
  /** whisper.cpp CLI, default `whisper-cli` (Homebrew: `brew install whisper-cpp`). */
  bin?: string;
  /** Path to a ggml model, e.g. models/ggml-base.en.bin. */
  model: string;
  /** Spoken language, or "auto" (needs a multilingual model). Default "en". */
  language?: string;
  ffmpeg?: string;
  timeoutMs?: number;
}

export function whisperTranscriber(opts: WhisperOptions): Transcriber {
  const bin = opts.bin ?? "whisper-cli";
  const ffmpeg = opts.ffmpeg ?? "ffmpeg";
  const language = opts.language ?? "en";
  const timeoutMs = opts.timeoutMs ?? 20_000;
  return {
    name: "whisper",
    async transcribe(audio, contentType, signal) {
      if (!existsSync(opts.model)) throw new SttUnavailableError(`whisper model not found at ${opts.model}`);
      return withTempAudio(audio, contentType, async (input, dir) => {
        // whisper-cli wants 16 kHz mono PCM WAV.
        const wav = join(dir, "clip16k.wav");
        await run(ffmpeg, ["-nostdin", "-loglevel", "error", "-y", "-i", input, "-ar", "16000", "-ac", "1", "-c:a", "pcm_s16le", wav], signal, timeoutMs);
        return run(bin, ["-m", opts.model, "-f", wav, "-l", language, "-nt", "-np"], signal, timeoutMs);
      });
    },
  };
}

// ---------------------------------------------------------------- Parakeet (MLX)

export interface ParakeetOptions {
  /** The shared speech worker (speech/speech_worker.py) with Parakeet loaded. */
  worker: PythonWorker;
}

/** `seconds` of 16 kHz mono silence, used to warm the model up. */
export function silentWav(seconds = 1): Buffer {
  const samples = Math.round(16_000 * seconds);
  const header = Buffer.alloc(44);
  header.write("RIFF", 0);
  header.writeUInt32LE(36 + samples * 2, 4);
  header.write("WAVEfmt ", 8);
  header.writeUInt32LE(16, 16);
  header.writeUInt16LE(1, 20); // PCM
  header.writeUInt16LE(1, 22); // mono
  header.writeUInt32LE(16_000, 24);
  header.writeUInt32LE(32_000, 28);
  header.writeUInt16LE(2, 32);
  header.writeUInt16LE(16, 34);
  header.write("data", 36);
  header.writeUInt32LE(samples * 2, 40);
  return Buffer.concat([header, Buffer.alloc(samples * 2)]);
}

/** Transcribes a silent clip; the first transcription compiles kernels (several seconds). */
export function parakeetWarmUp(worker: PythonWorker, seconds = 1): Promise<void> {
  return withTempAudio(silentWav(seconds), "audio/wav", (path) => worker.request({ op: "stt", path })).then(() => {});
}

/** Maps worker errors to the speech-to-text error types the handler understands. */
function sttError(err: unknown): unknown {
  if (err instanceof WorkerUnavailableError) return new SttUnavailableError(err.message);
  if (err instanceof WorkerFailedError) return new SttFailedError(err.message);
  return err;
}

/** Parakeet through the shared, long-lived speech worker (model stays loaded). */
export function parakeetTranscriber(opts: ParakeetOptions): Transcriber {
  const { worker } = opts;
  let lastUsed = 0;
  let warming: Promise<void> | null = null;
  return {
    name: "parakeet",
    async transcribe(audio, contentType, signal) {
      try {
        await worker.ensureReady();
        lastUsed = Date.now();
        const reply = await withTempAudio(audio, contentType, (path) => worker.request({ op: "stt", path }, signal));
        return typeof reply.text === "string" ? reply.text : "";
      } catch (err) {
        throw sttError(err);
      }
    },
    // After a minute or so idle, the first transcription takes ~1.5 s longer
    // (measured on an M2 Max); a tiny silent clip while the user is still
    // talking brings the real one back to ~0.3 s.
    warm() {
      if (warming || !worker.started || Date.now() - lastUsed < 10_000) return warming ?? Promise.resolve();
      lastUsed = Date.now();
      warming = worker
        .ensureReady()
        .then(() => parakeetWarmUp(worker, 0.5))
        .catch(() => {})
        .finally(() => {
          warming = null;
        });
      return warming;
    },
    close() {
      worker.close();
    },
  };
}
