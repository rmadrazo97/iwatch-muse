// Text to speech for replies. The relay turns Claude's reply into a small AAC
// clip that the watch plays with AVAudioPlayer; if there is no clip, the watch
// falls back to its own AVSpeechSynthesizer voice.
//
// Engines sit behind the `Synthesizer` interface and are picked with TTS=...:
//   kokoro  Kokoro-82M (Apache-2.0) on Apple Silicon via mlx-audio, in the shared
//           long-lived speech worker. Default when set up.
//   none    no relay audio; the watch speaks on-device.
//   mock    tiny fixed clip (tests and MOCK=1).

import { execFile } from "node:child_process";
import { existsSync } from "node:fs";
import { mkdtemp, readFile, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { childEnv, type PythonWorker } from "./worker.ts";

export interface VoiceInfo {
  id: string;
  name: string;
}

export interface Speech {
  audio: Buffer;
  contentType: string;
  seconds: number;
}

export interface Synthesizer {
  readonly name: string;
  readonly voices: VoiceInfo[];
  readonly defaultVoice: string;
  /**
   * Returns a clip, or null when this text should be spoken on the watch instead.
   * `options.speed` (from the watch's Settings) overrides the engine's default pace.
   */
  synthesize(text: string, voice: string, signal?: AbortSignal, options?: SpeechOptions): Promise<Speech | null>;
  /** See Transcriber.warm. Never throws. */
  warm?(): Promise<void>;
  close?(): void;
}

export interface SpeechOptions {
  /** Speaking rate, 1.0 = normal. Already clamped by the handler. */
  speed?: number;
}

export class TtsError extends Error {}

/** The client asked for no relay audio (use the watch's own voice). */
export const DEVICE_VOICE = "device";

/**
 * A short list of Kokoro v1.0 voices that suit a small, friendly character,
 * best-rated first. The ids are Kokoro's; the names are what the watch shows.
 */
export const KOKORO_VOICES: VoiceInfo[] = [
  { id: "af_heart", name: "Heart (warm)" },
  { id: "af_bella", name: "Bella (bright)" },
  { id: "af_nicole", name: "Nicole (soft)" },
  { id: "af_sky", name: "Sky (light)" },
  { id: "am_puck", name: "Puck (playful)" },
  { id: "am_michael", name: "Michael (calm)" },
  { id: "bf_emma", name: "Emma (British)" },
  { id: "bm_george", name: "George (British)" },
];

/** The requested voice if the engine has it, otherwise the default. */
export function pickVoice(synth: Synthesizer, requested: unknown): string {
  if (typeof requested === "string" && synth.voices.some((v) => v.id === requested)) return requested;
  return synth.defaultVoice;
}

/**
 * The Kokoro voices offered here are English. Replies in another language
 * (the user asked in Spanish, say) are left to the watch's own voice, which
 * follows the watch's language.
 */
export function looksEnglish(text: string): boolean {
  if (/[¿¡ñÑáéíóúÁÉÍÓÚàèìòùâêîôûäëïöüçãõœß]/.test(text)) return false;
  // Mostly Latin letters (no Cyrillic, CJK, ...).
  const letters = text.match(/\p{L}/gu) ?? [];
  const latin = text.match(/[A-Za-z]/g) ?? [];
  return letters.length === 0 || latin.length / letters.length > 0.9;
}

/**
 * WAV → AAC in an .m4a (mono, 32 kbit/s), which AVAudioPlayer plays on watchOS 8.
 * Uses macOS's built-in `afconvert` when present (~0.05 s), else ffmpeg (~0.15 s).
 */
export function encodeAac(wavPath: string, outPath: string, ffmpeg: string, signal?: AbortSignal): Promise<void> {
  const useAfconvert = process.platform === "darwin" && existsSync("/usr/bin/afconvert");
  const [file, args] = useAfconvert
    ? ["/usr/bin/afconvert", ["-f", "m4af", "-d", "aac", "-b", "32000", "-c", "1", wavPath, outPath]]
    : [ffmpeg, ["-nostdin", "-loglevel", "error", "-y", "-i", wavPath, "-ac", "1", "-c:a", "aac", "-b:a", "32k", "-movflags", "+faststart", outPath]];
  return new Promise((resolve, reject) => {
    execFile(file, args, { signal, timeout: 10_000, env: childEnv() }, (err) => {
      if (!err) return resolve();
      if (err.name === "AbortError") return reject(signal?.reason ?? err);
      reject(new TtsError(`${file} failed: ${err.message.split("\n")[0]}`));
    });
  });
}

// ---------------------------------------------------------------- mock

/** A tiny fake clip; tests only check that it is passed through. */
export function mockSynthesizer(): Synthesizer {
  return {
    name: "mock",
    voices: [
      { id: "mock_warm", name: "Mock (warm)" },
      { id: "mock_bright", name: "Mock (bright)" },
    ],
    defaultVoice: "mock_warm",
    async synthesize(text) {
      if (!looksEnglish(text)) return null;
      return { audio: Buffer.from("mock-audio"), contentType: "audio/mp4", seconds: 1 };
    },
  };
}

// ---------------------------------------------------------------- Kokoro (MLX)

export interface KokoroOptions {
  /** The shared speech worker (speech/speech_worker.py) with Kokoro loaded. */
  worker: PythonWorker;
  defaultVoice?: string;
  /** Speaking rate, 1.0 = Kokoro's normal pace. */
  speed?: number;
  ffmpeg?: string;
}

async function renderKokoro(worker: PythonWorker, text: string, voice: string, speed: number, ffmpeg: string, signal?: AbortSignal): Promise<Speech> {
  const dir = await mkdtemp(join(tmpdir(), "pip-tts-"));
  try {
    const wav = join(dir, "reply.wav");
    const m4a = join(dir, "reply.m4a");
    const reply = await worker.request({ op: "tts", text, voice, speed, out: wav }, signal);
    await encodeAac(wav, m4a, ffmpeg, signal);
    return { audio: await readFile(m4a), contentType: "audio/mp4", seconds: Number(reply.seconds) || 0 };
  } finally {
    await rm(dir, { recursive: true, force: true });
  }
}

/** The first sentence builds the text pipeline and compiles kernels (~10 s); do it at start. */
export function kokoroWarmUp(worker: PythonWorker, text = "Hi there! I'm ready."): Promise<void> {
  return renderKokoro(worker, text, "af_heart", 1, "ffmpeg").then(() => {});
}

/** Kokoro through the shared, long-lived speech worker (model stays loaded). */
export function kokoroSynthesizer(opts: KokoroOptions): Synthesizer {
  const { worker } = opts;
  const ffmpeg = opts.ffmpeg ?? "ffmpeg";
  const speed = opts.speed ?? 1;
  const defaultVoice = KOKORO_VOICES.some((v) => v.id === opts.defaultVoice) ? opts.defaultVoice! : "af_heart";
  let lastUsed = 0;
  let warming: Promise<void> | null = null;
  return {
    name: "kokoro",
    voices: KOKORO_VOICES,
    defaultVoice,
    async synthesize(text, voice, signal, options) {
      if (!looksEnglish(text)) return null;
      await worker.ensureReady();
      lastUsed = Date.now();
      return renderKokoro(worker, text, voice, options?.speed ?? speed, ffmpeg, signal);
    },
    warm() {
      if (warming || !worker.started || Date.now() - lastUsed < 10_000) return warming ?? Promise.resolve();
      lastUsed = Date.now();
      warming = worker
        .ensureReady()
        .then(() => kokoroWarmUp(worker, "Okay."))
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
