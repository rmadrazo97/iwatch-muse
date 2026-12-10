// Entry point: `node src/server.ts` (Node >= 22.18) or `npm start`.
//
// Environment:
//   ANTHROPIC_API_KEY  Claude API key (not needed with MOCK=1)
//   MODEL              default claude-haiku-5-5
//   EFFORT             low | medium | high (default low)
//   MAX_TOKENS         default 1024 (includes the model's thinking)
//   MOCK=1             canned replies, no key, no network
//   MUSE_SECRET        optional shared secret; the watch sends it as X-Muse-Secret
//   PORT / HOST        default 8787 / 0.0.0.0 (reachable from your LAN)
//   ALLOW_OPEN=1       allow a real (non-mock) relay on the network without MUSE_SECRET
//   MAX_CONCURRENT     default 4; MAX_PER_MINUTE default 30 (extra requests get 429)
//   STT                speech to text for /ask-audio: auto (default) | parakeet | whisper | mock
//                      auto = parakeet on Apple Silicon when its venv exists, else whisper;
//                      MOCK=1 defaults to mock. See README "Speech to text".
//   WHISPER_MODEL      default models/ggml-base.en.bin; WHISPER_LANG default en; WHISPER_BIN
//   PARAKEET_PYTHON    default .venv-parakeet/bin/python; PARAKEET_MODEL default
//                      mlx-community/parakeet-tdt-0.6b-v3 (weights cached in models/hf)

import { createServer } from "node:http";
import { existsSync } from "node:fs";
import { networkInterfaces } from "node:os";
import { fileURLToPath } from "node:url";
import { claudeReplier, createHandler, mockReplier } from "./relay.ts";
import { mockTranscriber, parakeetTranscriber, whisperTranscriber, type Transcriber } from "./stt.ts";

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
const host = process.env.HOST ?? "0.0.0.0";
const secret = process.env.MUSE_SECRET ?? "";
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
    "Refusing to start an open relay: set MUSE_SECRET (and the same value in the watch's Settings),\n" +
      "or HOST=127.0.0.1 for local-only use, or ALLOW_OPEN=1 if you really want no secret.",
  );
  process.exit(1);
}

const log = (msg: string) => console.log(`${new Date().toISOString()} ${msg}`);
const replier = mock ? mockReplier() : claudeReplier({ model, effort, maxTokens });

// Paths default to the relay folder, whatever the current directory is.
const relayDir = fileURLToPath(new URL("..", import.meta.url));
const parakeetPython = process.env.PARAKEET_PYTHON ?? `${relayDir}.venv-parakeet/bin/python`;
const appleSilicon = process.platform === "darwin" && process.arch === "arm64";
const sttEnv = (process.env.STT ?? (mock ? "mock" : "auto")).toLowerCase();
const sttEngine = sttEnv === "auto" ? (appleSilicon && existsSync(parakeetPython) ? "parakeet" : "whisper") : sttEnv;

function makeTranscriber(): Transcriber {
  switch (sttEngine) {
    case "mock":
      return mockTranscriber();
    case "parakeet":
      return parakeetTranscriber({
        python: parakeetPython,
        script: `${relayDir}stt/parakeet_worker.py`,
        model: process.env.PARAKEET_MODEL,
        hfHome: process.env.HF_HOME ?? `${relayDir}models/hf`,
        log,
      });
    case "whisper": {
      const model = process.env.WHISPER_MODEL ?? `${relayDir}models/ggml-base.en.bin`;
      if (!existsSync(model)) log(`Voice input is off until the whisper model exists at ${model} (see README).`);
      return whisperTranscriber({ model, bin: process.env.WHISPER_BIN, language: process.env.WHISPER_LANG });
    }
    default:
      console.error(`STT must be auto, parakeet, whisper or mock (got "${sttEnv}").`);
      process.exit(1);
  }
}
const transcriber = makeTranscriber();
const server = createServer(
  createHandler({
    replier,
    transcriber,
    secret,
    log,
    maxConcurrent,
    maxPerMinute,
  }),
);

server.listen(port, host, () => {
  log(`iwatch-muse relay listening on http://${host}:${port} (${mock ? "MOCK mode" : `model ${model}, effort ${effort}`})`);
  log(`Speech to text for /ask-audio: ${transcriber.name}`);
  log(secret ? "Shared secret required (X-Muse-Secret)." : "No shared secret set (MUSE_SECRET): anyone who can reach this port can use the relay.");
  const lan = Object.values(networkInterfaces())
    .flat()
    .filter((a) => a && a.family === "IPv4" && !a.internal)
    .map((a) => `http://${a!.address}:${port}`);
  if (lan.length && !loopbackOnly) log(`Relay URL for the watch (same Wi-Fi): ${lan.join("  or  ")}`);
});

const shutdown = () => {
  transcriber.close?.();
  server.close();
  process.exit(0);
};
process.on("SIGINT", shutdown);
process.on("SIGTERM", shutdown);
