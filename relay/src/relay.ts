// Core of the iwatch-muse relay: request parsing, history clean-up, the
// HTTP handler, the mock replier and the Claude replier.
// Runs directly on Node >= 22.18 (built-in TypeScript type stripping).

import { timingSafeEqual } from "node:crypto";
import type { IncomingMessage, ServerResponse } from "node:http";
import Anthropic from "@anthropic-ai/sdk";

export interface Turn {
  role: "user" | "assistant";
  content: string;
}

/** Produces a short spoken reply for `text`, given earlier turns. */
export type Replier = (text: string, history: Turn[]) => Promise<string>;

export const LIMITS = {
  maxBodyBytes: 32 * 1024,
  maxTextChars: 1000,
  maxHistoryTurns: 16,
  maxTurnChars: 1000,
};

export const SYSTEM_PROMPT = `You are a small, friendly companion character who lives on the user's Apple Watch.
Your words are read aloud by a text-to-speech voice through a tiny speaker, so:
- Answer in one or two short, natural spoken sentences.
- No markdown, lists, emoji, code, URLs or special symbols. Spell out anything a voice would stumble on.
- Be warm and a little playful, but get to the point.
- If you don't know or can't help, say so briefly and kindly.`;

/** The line spoken when the model gives nothing usable back. */
export const FALLBACK_REPLY = "Hmm, I'm not sure what to say to that. Could you ask another way?";

export class HttpError extends Error {
  status: number;
  constructor(status: number, message: string) {
    super(message);
    this.status = status;
  }
}

/**
 * Turns whatever the watch sent as `history` into a list the Messages API accepts:
 * known roles only, trimmed, length-capped, starting with a user turn and
 * strictly alternating (consecutive same-role turns are merged).
 */
export function sanitizeHistory(raw: unknown): Turn[] {
  if (!Array.isArray(raw)) return [];
  const turns: Turn[] = [];
  for (const item of raw.slice(-LIMITS.maxHistoryTurns * 2)) {
    if (!item || typeof item !== "object") continue;
    const { role, content } = item as Record<string, unknown>;
    if ((role !== "user" && role !== "assistant") || typeof content !== "string") continue;
    const text = content.trim().slice(0, LIMITS.maxTurnChars);
    if (!text) continue;
    const last = turns[turns.length - 1];
    if (last && last.role === role) {
      last.content = `${last.content}\n${text}`.slice(0, LIMITS.maxTurnChars);
    } else {
      turns.push({ role, content: text });
    }
  }
  while (turns.length && turns[0].role !== "user") turns.shift();
  // The new question is a user turn, so history must end with the assistant.
  while (turns.length && turns[turns.length - 1].role !== "assistant") turns.pop();
  return turns.slice(-LIMITS.maxHistoryTurns);
}

export function parseAskBody(raw: string): { text: string; history: Turn[] } {
  let body: unknown;
  try {
    body = JSON.parse(raw);
  } catch {
    throw new HttpError(400, "Body must be JSON.");
  }
  if (!body || typeof body !== "object") throw new HttpError(400, "Body must be a JSON object.");
  const { text, history } = body as Record<string, unknown>;
  if (typeof text !== "string" || !text.trim()) throw new HttpError(400, "`text` is required.");
  if (text.length > LIMITS.maxTextChars) throw new HttpError(413, "`text` is too long.");
  return { text: text.trim(), history: sanitizeHistory(history) };
}

/** Constant-time comparison of the shared secret. Empty `expected` disables the check. */
export function secretMatches(expected: string, provided: string | undefined): boolean {
  if (!expected) return true;
  if (typeof provided !== "string") return false;
  const a = Buffer.from(expected);
  const b = Buffer.from(provided);
  if (a.length !== b.length) {
    timingSafeEqual(a, a); // keep timing similar
    return false;
  }
  return timingSafeEqual(a, b);
}

// ---------------------------------------------------------------- repliers

const MOCK_REPLIES = [
  "Hi! I'm running in mock mode, so I'm just pretending to think.",
  "That's a great question. In mock mode, my best answer is a friendly wave.",
  "I heard you loud and clear. Hook me up to a real key and I'll do better.",
  "Beep boop. Mock mode says everything is working nicely.",
];

export function mockReplier(): Replier {
  let i = 0;
  return async (text) => {
    const lower = text.toLowerCase();
    if (/\b(hi|hello|hey)\b/.test(lower)) return "Hello there! Nice to see you on my little screen.";
    if (lower.includes("name")) return "I'm your pocket companion. You can rename me in Settings.";
    const reply = MOCK_REPLIES[i % MOCK_REPLIES.length];
    i += 1;
    return reply;
  };
}

export interface ClaudeOptions {
  model: string;
  effort: "low" | "medium" | "high";
  maxTokens: number;
  client?: Anthropic;
}

/** Strip the odd markdown character a model might still emit, for TTS. */
export function toSpeakable(text: string): string {
  return text
    .replace(/[*_`#>]+/g, "")
    .replace(/\s+/g, " ")
    .trim();
}

export function claudeReplier(opts: ClaudeOptions): Replier {
  // Reads ANTHROPIC_API_KEY (or other SDK credentials) from the environment.
  // The watch gives up after 30 s, so fail faster than the SDK default (10 min, 2 retries).
  const client = opts.client ?? new Anthropic({ timeout: 20_000, maxRetries: 1 });
  return async (text, history) => {
    const response = await client.messages.create({
      model: opts.model,
      // Thinking (on by default for Claude Haiku 5.5) counts against max_tokens,
      // so leave headroom even though the spoken reply itself is short.
      max_tokens: opts.maxTokens,
      // Low effort keeps latency down for one- or two-sentence answers.
      output_config: { effort: opts.effort },
      system: SYSTEM_PROMPT,
      messages: [...history, { role: "user", content: text }],
    });
    if (response.stop_reason === "refusal") return "Sorry, that's not something I can help with.";
    const reply = response.content
      .filter((block) => block.type === "text")
      .map((block) => (block.type === "text" ? block.text : ""))
      .join(" ");
    const speakable = toSpeakable(reply);
    return speakable || FALLBACK_REPLY;
  };
}

// ---------------------------------------------------------------- HTTP

function sendJson(res: ServerResponse, status: number, body: unknown): void {
  const payload = JSON.stringify(body);
  res.writeHead(status, {
    "Content-Type": "application/json; charset=utf-8",
    "Content-Length": Buffer.byteLength(payload),
  });
  res.end(payload);
}

function readBody(req: IncomingMessage, limit: number): Promise<string> {
  return new Promise((resolve, reject) => {
    let size = 0;
    const chunks: Buffer[] = [];
    req.on("data", (chunk: Buffer) => {
      size += chunk.length;
      if (size > limit) {
        reject(new HttpError(413, "Body too large."));
        req.destroy();
        return;
      }
      chunks.push(chunk);
    });
    req.on("end", () => resolve(Buffer.concat(chunks).toString("utf8")));
    req.on("error", reject);
  });
}

export interface HandlerOptions {
  replier: Replier;
  secret: string;
  log?: (msg: string) => void;
}

export function createHandler(opts: HandlerOptions) {
  const log = opts.log ?? (() => {});
  return async (req: IncomingMessage, res: ServerResponse): Promise<void> => {
    const url = new URL(req.url ?? "/", "http://relay.local");
    try {
      if (req.method === "GET" && url.pathname === "/health") {
        sendJson(res, 200, { ok: true });
        return;
      }
      if (url.pathname !== "/ask") throw new HttpError(404, "Not found.");
      if (req.method !== "POST") throw new HttpError(405, "Use POST.");

      const header = req.headers["x-muse-secret"];
      if (!secretMatches(opts.secret, Array.isArray(header) ? header[0] : header)) {
        throw new HttpError(401, "Wrong or missing shared secret.");
      }

      const { text, history } = parseAskBody(await readBody(req, LIMITS.maxBodyBytes));
      const started = Date.now();
      const reply = await opts.replier(text, history);
      log(`ask ok in ${Date.now() - started} ms (${history.length} history turns)`);
      sendJson(res, 200, { reply });
    } catch (err) {
      if (err instanceof HttpError) {
        sendJson(res, err.status, { error: err.message });
        return;
      }
      if (err instanceof Anthropic.RateLimitError) {
        log(`upstream rate limited: ${err.message}`);
        sendJson(res, 503, { error: "I'm a bit busy. Try again in a moment." });
        return;
      }
      if (err instanceof Anthropic.AuthenticationError) {
        log(`upstream auth failed: ${err.message}`);
        sendJson(res, 502, { error: "The relay's API key isn't working." });
        return;
      }
      if (err instanceof Anthropic.APIConnectionError) {
        log(`upstream unreachable: ${err.message}`);
        sendJson(res, 502, { error: "The relay can't reach the AI right now." });
        return;
      }
      if (err instanceof Anthropic.APIError) {
        log(`upstream error ${err.status}: ${err.message}`);
        sendJson(res, 502, { error: "The AI had a problem. Try again." });
        return;
      }
      log(`unexpected error: ${err instanceof Error ? err.stack : String(err)}`);
      sendJson(res, 500, { error: "Relay error." });
    }
  };
}
