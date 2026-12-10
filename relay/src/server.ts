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

import { createServer } from "node:http";
import { networkInterfaces } from "node:os";
import { claudeReplier, createHandler, mockReplier } from "./relay.ts";

const mock = process.env.MOCK === "1" || process.env.MOCK === "true";
const port = Number(process.env.PORT ?? 8787);
const host = process.env.HOST ?? "0.0.0.0";
const secret = process.env.MUSE_SECRET ?? "";
const model = process.env.MODEL ?? "claude-haiku-5-5";
const effortEnv = process.env.EFFORT ?? "low";
const effort = effortEnv === "medium" || effortEnv === "high" ? effortEnv : "low";
const maxTokens = Number(process.env.MAX_TOKENS ?? 1024);

if (!mock && !process.env.ANTHROPIC_API_KEY) {
  console.error("ANTHROPIC_API_KEY is not set. Set it, or run with MOCK=1 for canned replies.");
  process.exit(1);
}

const log = (msg: string) => console.log(`${new Date().toISOString()} ${msg}`);
const replier = mock ? mockReplier() : claudeReplier({ model, effort, maxTokens });
const server = createServer(createHandler({ replier, secret, log }));

server.listen(port, host, () => {
  log(`iwatch-muse relay listening on http://${host}:${port} (${mock ? "MOCK mode" : `model ${model}, effort ${effort}`})`);
  log(secret ? "Shared secret required (X-Muse-Secret)." : "No shared secret set (MUSE_SECRET). Fine on a home LAN; set one before exposing the relay.");
  const lan = Object.values(networkInterfaces())
    .flat()
    .filter((a) => a && a.family === "IPv4" && !a.internal)
    .map((a) => `http://${a!.address}:${port}`);
  if (lan.length) log(`Relay URL for the watch (same Wi-Fi): ${lan.join("  or  ")}`);
});
