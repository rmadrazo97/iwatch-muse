// Entry point: `node src/server.ts` (Node >= 22.18) or `npm start`.
//
// Environment:
//   ANTHROPIC_API_KEY  Claude API key (not needed with MOCK=1)
//   MODEL              default claude-haiku-5-5
//   EFFORT             low | medium | high (default low)
//   MAX_TOKENS         default 1024 (includes the model's thinking)
//   MOCK=1             canned replies, no key, no network
//   PIP_SECRET         optional shared secret; the watch sends it as X-Pip-Secret
//                      (the old MUSE_SECRET / X-Muse-Secret still work for one release)
//   PORT / HOST        default 8787 / 127.0.0.1 (this Mac only). For a real watch on Wi-Fi
//                      use HOST=0.0.0.0 together with PIP_SECRET.
//   ALLOW_OPEN=1       allow a real (non-mock) relay on the network without PIP_SECRET
//   MAX_CONCURRENT     default 4; MAX_PER_MINUTE default 30 (extra requests get 429)
//   STT                speech to text for /ask-audio: auto (default) | parakeet | whisper | mock
//                      auto = parakeet on Apple Silicon when .venv-speech exists, else whisper;
//                      MOCK=1 defaults to mock. See README "Speech to text".
//   WHISPER_MODEL      default models/ggml-base.en.bin; WHISPER_LANG default en; WHISPER_BIN
//   SPEECH_PYTHON      Python for the local speech worker (Parakeet + Kokoro, Apple Silicon),
//                      default .venv-speech/bin/python; models are cached in models/hf
//   PARAKEET_MODEL     default mlx-community/parakeet-tdt-0.6b-v3
//   TTS                reply audio: auto (default) | kokoro | none | mock
//                      auto = kokoro on Apple Silicon when .venv-speech exists, else none (the
//                      watch speaks on-device); MOCK=1 defaults to mock. See README "Text to speech".
//   KOKORO_VOICE       default af_heart; KOKORO_SPEED default 1.0
//   PETS_DIR           pet catalog and art, default pets/ (pets.json)

import { createServer } from "node:http";
import { existsSync } from "node:fs";
import { networkInterfaces } from "node:os";
import { fileURLToPath } from "node:url";
import { claudeReplier, createHandler, mockReplier, secretFromEnv } from "./relay.ts";
import { mockTranscriber, parakeetTranscriber, parakeetWarmUp, whisperTranscriber, type Transcriber } from "./stt.ts";
import { kokoroSynthesizer, kokoroWarmUp, mockSynthesizer, type Synthesizer } from "./tts.ts";
import { PythonWorker } from "./worker.ts";
import { loadPets } from "./pets.ts";

/** Reads a positive integer from the environment, or exits with a clear message. */
function positiveInt(name: string, fallback: number): number {
  const raw = process.env[name];
  if (raw === undefined) return fallback;
  const value = Number(raw);
  if (!Number.isInteger(value) || value <= 0) {
    console.error(`${name} must be a positive whole number (got "${raw}").`);
    process.exit(1);
  }
  return value;
}

const mock = process.env.MOCK === "1" || process.env.MOCK === "true";
const port = positiveInt("PORT", 8787);
const host = process.env.HOST ?? "127.0.0.1";
const { secret, legacy: legacySecretName } = secretFromEnv(process.env);
const model = process.env.MODEL ?? "claude-haiku-5-5";
const effortEnv = process.env.EFFORT ?? "low";
const effort = effortEnv === "medium" || effortEnv === "high" ? effortEnv : "low";
const maxTokens = positiveInt("MAX_TOKENS", 1024);
const maxConcurrent = positiveInt("MAX_CONCURRENT", 4);
const maxPerMinute = positiveInt("MAX_PER_MINUTE", 30);

if (!mock && !process.env.ANTHROPIC_API_KEY) {
  console.error("ANTHROPIC_API_KEY is not set. Set it, or run with MOCK=1 for canned replies.");
  process.exit(1);
}

// A real relay that anyone on the network can call spends the owner's API credit.
const loopbackOnly = host === "127.0.0.1" || host === "::1" || host === "localhost";
const allowOpen = process.env.ALLOW_OPEN === "1";
if (!mock && !secret && !loopbackOnly && !allowOpen) {
  console.error(
    "Refusing to start an open relay: set PIP_SECRET (and the same value in the watch's Settings),\n" +
      "or HOST=127.0.0.1 for local-only use, or ALLOW_OPEN=1 if you really want no secret.",
  );
  process.exit(1);
}

const log = (msg: string) => console.log(`${new Date().toISOString()} ${msg}`);
const replier = mock ? mockReplier() : claudeReplier({ model, effort, maxTokens });

// Paths default to the relay folder, whatever the current directory is.
const relayDir = fileURLToPath(new URL("..", import.meta.url));
const speechPython = process.env.SPEECH_PYTHON ?? `${relayDir}.venv-speech/bin/python`;
const appleSilicon = process.platform === "darwin" && process.arch === "arm64";
const speechReady = appleSilicon && existsSync(speechPython);
const sttEnv = (process.env.STT ?? (mock ? "mock" : "auto")).toLowerCase();
const sttEngine = sttEnv === "auto" ? (speechReady ? "parakeet" : "whisper") : sttEnv;
const ttsEnv = (process.env.TTS ?? (mock ? "mock" : "auto")).toLowerCase();
const ttsEngine = ttsEnv === "auto" ? (speechReady ? "kokoro" : "none") : ttsEnv;
if (!["parakeet", "whisper", "mock"].includes(sttEngine)) {
  console.error(`STT must be auto, parakeet, whisper or mock (got "${sttEnv}").`);
  process.exit(1);
}
if (!["kokoro", "none", "mock"].includes(ttsEngine)) {
  console.error(`TTS must be auto, kokoro, none or mock (got "${ttsEnv}").`);
  process.exit(1);
}

// Parakeet and Kokoro share one Python process so they share the GPU (two
// processes made each step 2-3x slower on the M2 Max).
const useParakeet = sttEngine === "parakeet";
const useKokoro = ttsEngine === "kokoro";
const speechWorker =
  useParakeet || useKokoro
    ? new PythonWorker({
        name: "speech",
        python: speechPython,
        script: `${relayDir}speech/speech_worker.py`,
        env: {
          HF_HOME: process.env.HF_HOME ?? `${relayDir}models/hf`,
          PIP_STT_MODEL: useParakeet ? (process.env.PARAKEET_MODEL ?? "mlx-community/parakeet-tdt-0.6b-v3") : "",
          PIP_TTS_MODEL: useKokoro ? (process.env.KOKORO_MODEL ?? "prince-canuma/Kokoro-82M") : "",
        },
        log,
        warmUp: async (w) => {
          if (useParakeet) await parakeetWarmUp(w);
          if (useKokoro) await kokoroWarmUp(w);
        },
      })
    : undefined;

function makeTranscriber(): Transcriber {
  if (sttEngine === "mock") return mockTranscriber();
  if (sttEngine === "parakeet") return parakeetTranscriber({ worker: speechWorker! });
  const model = process.env.WHISPER_MODEL ?? `${relayDir}models/ggml-base.en.bin`;
  if (!existsSync(model)) log(`Voice input is off until the whisper model exists at ${model} (see README).`);
  return whisperTranscriber({ model, bin: process.env.WHISPER_BIN, language: process.env.WHISPER_LANG });
}
const transcriber = makeTranscriber();

function makeSynthesizer(): Synthesizer | undefined {
  if (ttsEngine === "none") return undefined;
  if (ttsEngine === "mock") return mockSynthesizer();
  const speed = Number(process.env.KOKORO_SPEED ?? "1");
  return kokoroSynthesizer({
    worker: speechWorker!,
    defaultVoice: process.env.KOKORO_VOICE,
    speed: Number.isFinite(speed) && speed > 0.5 && speed < 2 ? speed : 1,
  });
}
const synthesizer = makeSynthesizer();
// The pet catalog (pets/pets.json). A broken file stops the relay with a clear message.
const petsDir = process.env.PETS_DIR ?? `${relayDir}pets`;
const pets = await loadPets(petsDir).catch((err: Error) => {
  console.error(`Couldn't load the pets: ${err.message}`);
  process.exit(1);
});

// Load the models as soon as the relay starts, not on the first question.
speechWorker?.ensureReady().catch((err) => log(`speech worker not ready: ${err instanceof Error ? err.message : err}`));
const server = createServer(
  createHandler({
    replier,
    transcriber,
    synthesizer,
    pets,
    secret,
    log,
    maxConcurrent,
    maxPerMinute,
  }),
);

server.listen(port, host, () => {
  log(`iwatch-muse relay listening on http://${host}:${port} (${mock ? "MOCK mode" : `model ${model}, effort ${effort}`})`);
  log(`Speech to text for /ask-audio: ${transcriber.name}`);
  log(`Pets: ${pets.pets.map((p) => p.defaultName).join(", ")}`);
  log(`Reply voice: ${synthesizer ? `${synthesizer.name} (default ${synthesizer.defaultVoice})` : "none (the watch speaks on-device)"}`);
  log(
    secret
      ? "Shared secret required (X-Pip-Secret)."
      : loopbackOnly
        ? "No shared secret set (PIP_SECRET); only this Mac can reach the relay."
        : "No shared secret set (PIP_SECRET): anyone who can reach this port can use the relay.",
  );
  const lan = Object.values(networkInterfaces())
    .flat()
    .filter((a) => a && a.family === "IPv4" && !a.internal)
    .map((a) => `http://${a!.address}:${port}`);
  if (lan.length && !loopbackOnly) log(`Relay URL for the watch (same Wi-Fi): ${lan.join("  or  ")}`);
  if (loopbackOnly) log("Listening on this Mac only (simulator). For a real watch set HOST=0.0.0.0 and PIP_SECRET.");
  if (legacySecretName) log("MUSE_SECRET is the old name and will stop working after the next release: rename it to PIP_SECRET.");
});

const shutdown = () => {
  transcriber.close?.();
  synthesizer?.close?.();
  server.close();
  process.exit(0);
};
process.on("SIGINT", shutdown);
process.on("SIGTERM", shutdown);
