// Speech to text for POST /ask-audio. Anthropic's API takes text, not audio, so
// the relay transcribes the watch's recording locally before asking Claude.
//
// Engines sit behind the `Transcriber` interface and are picked with STT=...:
//   parakeet  parakeet-mlx (Apple Silicon), a long-lived Python worker that keeps
//             the model loaded between requests. Default on Apple Silicon when set up.
//   whisper   whisper.cpp's `whisper-cli`, one process per request. Works anywhere.
//   mock      fixed transcript, no audio decoding (tests and MOCK=1).
// Both real engines decode audio with ffmpeg.

import { execFile, spawn, type ChildProcessWithoutNullStreams } from "node:child_process";
import { existsSync } from "node:fs";
import { mkdtemp, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { createInterface } from "node:readline";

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
async function withTempAudio<T>(audio: Uint8Array, contentType: string, fn: (path: string, dir: string) => Promise<T>): Promise<T> {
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
function run(file: string, args: string[], signal: AbortSignal | undefined, timeoutMs: number): Promise<string> {
  return new Promise((resolve, reject) => {
    execFile(file, args, { signal, timeout: timeoutMs, maxBuffer: 1024 * 1024 }, (err, stdout) => {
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
  /** Python with parakeet-mlx installed, e.g. .venv-parakeet/bin/python. */
  python: string;
  /** Path to stt/parakeet_worker.py. */
  script: string;
  /** Hugging Face model id, default mlx-community/parakeet-tdt-0.6b-v3. */
  model?: string;
  /** Where model weights are cached (kept inside the git-ignored relay/models). */
  hfHome?: string;
  timeoutMs?: number;
  log?: (msg: string) => void;
}

/** `seconds` of 16 kHz mono silence, used to warm the model up. */
function silentWav(seconds = 1): Buffer {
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

interface Pending {
  resolve: (text: string) => void;
  reject: (err: Error) => void;
}

/**
 * Keeps one Python worker alive with the model loaded. Requests are written as
 * JSON lines and answered in order; replies are matched by id. If the worker
 * dies, pending requests fail and it is restarted with a back-off.
 */
export function parakeetTranscriber(opts: ParakeetOptions): Transcriber {
  const log = opts.log ?? (() => {});
  const timeoutMs = opts.timeoutMs ?? 15_000;
  let child: ChildProcessWithoutNullStreams | null = null;
  let ready: Promise<void> | null = null;
  let closed = false;
  let failures = 0;
  let nextId = 1;
  let lastUsed = 0;
  let warming: Promise<void> | null = null;
  const pending = new Map<number, Pending>();

  const failAll = (err: Error) => {
    for (const p of pending.values()) p.reject(err);
    pending.clear();
  };

  const start = (): Promise<void> => {
    if (!existsSync(opts.python)) {
      return Promise.reject(new SttUnavailableError(`parakeet Python not found at ${opts.python}`));
    }
    const started = Date.now();
    const proc = spawn(opts.python, [opts.script], {
      env: {
        ...process.env,
        ...(opts.hfHome ? { HF_HOME: opts.hfHome } : {}),
        ...(opts.model ? { PARAKEET_MODEL: opts.model } : {}),
        HF_HUB_DISABLE_PROGRESS_BARS: "1",
        PYTHONUNBUFFERED: "1",
      },
      stdio: ["pipe", "pipe", "pipe"],
    });
    child = proc;
    // A write racing the worker's exit must not crash the relay; the exit handler reports it.
    proc.stdin.on("error", () => {});
    let lastStderr = "";
    createInterface({ input: proc.stderr }).on("line", (line) => {
      if (line.trim()) lastStderr = line.trim().slice(0, 300);
    });

    return new Promise<void>((resolve, reject) => {
      createInterface({ input: proc.stdout }).on("line", (line) => {
        let msg: { ready?: boolean; id?: number; text?: string; error?: string };
        try {
          msg = JSON.parse(line);
        } catch {
          return; // not ours (library chatter)
        }
        if (msg.ready) {
          failures = 0;
          log(`stt parakeet: model loaded in ${Date.now() - started}ms`);
          resolve();
          return;
        }
        if (typeof msg.id !== "number") return;
        const p = pending.get(msg.id);
        if (!p) return; // caller gave up already
        pending.delete(msg.id);
        if (typeof msg.error === "string") p.reject(new SttFailedError(`parakeet: ${msg.error}`));
        else p.resolve(typeof msg.text === "string" ? msg.text : "");
      });
      proc.on("error", (err) => reject(new SttUnavailableError(`parakeet worker failed to start: ${err.message}`)));
      proc.on("exit", (code, sig) => {
        const why = `parakeet worker exited (${sig ?? code})${lastStderr ? `: ${lastStderr}` : ""}`;
        if (child === proc) child = null;
        reject(new SttUnavailableError(why)); // no-op once resolved
        failAll(new SttFailedError(why));
        if (closed) return;
        log(`stt ${why}`);
        ready = null;
        failures += 1;
        if (failures <= 5) {
          const delay = Math.min(30_000, 1000 * 2 ** failures);
          setTimeout(() => {
            if (!closed && !ready) ensureReady().catch(() => {});
          }, delay).unref();
        }
      });
    });
  };

  const send = (path: string, signal?: AbortSignal): Promise<string> =>
    new Promise((resolve, reject) => {
      const proc = child;
      if (!proc) {
        reject(new SttFailedError("parakeet worker is not running"));
        return;
      }
      const id = nextId++;
      const cleanup = () => {
        clearTimeout(timer);
        signal?.removeEventListener("abort", onAbort);
      };
      const onAbort = () => {
        pending.delete(id);
        cleanup();
        reject(signal?.reason ?? new Error("aborted"));
      };
      const timer = setTimeout(() => {
        pending.delete(id);
        cleanup();
        reject(new SttFailedError("parakeet timed out"));
        proc.kill(); // a stuck worker is restarted by the exit handler
      }, timeoutMs);
      pending.set(id, {
        resolve: (text) => {
          cleanup();
          resolve(text);
        },
        reject: (err) => {
          cleanup();
          reject(err);
        },
      });
      if (signal?.aborted) return onAbort();
      signal?.addEventListener("abort", onAbort, { once: true });
      proc.stdin.write(`${JSON.stringify({ id, path })}\n`);
    });

  const ensureReady = (): Promise<void> => {
    if (!ready) {
      ready = start().then(async () => {
        // The first transcription compiles kernels (several seconds); do it now.
        const t = Date.now();
        await withTempAudio(silentWav(), "audio/wav", (path) => send(path));
        log(`stt parakeet: warmed up in ${Date.now() - t}ms`);
      });
      ready.catch(() => {
        ready = null;
      });
    }
    return ready;
  };

  const transcriber: Transcriber = {
    name: "parakeet",
    async transcribe(audio, contentType, signal) {
      if (closed) throw new SttUnavailableError("parakeet is shut down");
      await ensureReady();
      lastUsed = Date.now();
      return withTempAudio(audio, contentType, (path) => send(path, signal));
    },
    // After a minute or so idle, the first transcription takes ~1.5 s longer
    // (measured on an M2 Max); a tiny silent clip while the user is still
    // talking brings the real one back to ~0.3 s.
    warm() {
      if (closed || warming || !ready || Date.now() - lastUsed < 10_000) return warming ?? Promise.resolve();
      lastUsed = Date.now();
      warming = withTempAudio(silentWav(0.5), "audio/wav", (path) => send(path))
        .then(() => {})
        .catch(() => {})
        .finally(() => {
          warming = null;
        });
      return warming;
    },
    close() {
      closed = true;
      failAll(new SttUnavailableError("parakeet is shut down"));
      child?.kill();
    },
  };
  // Load the model as soon as the relay starts, not on the first question.
  ensureReady().catch((err) => log(`stt parakeet not ready: ${err instanceof Error ? err.message : err}`));
  return transcriber;
}
