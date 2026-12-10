import { test } from "node:test";
import assert from "node:assert/strict";
import { createServer, type Server } from "node:http";
import type { AddressInfo } from "node:net";
import Anthropic from "@anthropic-ai/sdk";
import {
  claudeReplier,
  createHandler,
  FALLBACK_REPLY,
  LIMITS,
  lastCompleteSentences,
  mockReplier,
  REFUSAL_REPLY,
  SYSTEM_PROMPT,
  type MessagesClient,
  sanitizeHistory,
  secretMatches,
  toSpeakable,
  type Replier,
} from "../src/relay.ts";

async function withServer(
  replier: Replier,
  secret: string,
  fn: (base: string) => Promise<void>,
  extra: { maxConcurrent?: number; maxPerMinute?: number; log?: (m: string) => void } = {},
) {
  const server: Server = createServer(createHandler({ replier, secret, ...extra }));
  await new Promise<void>((resolve) => server.listen(0, "127.0.0.1", resolve));
  const { port } = server.address() as AddressInfo;
  try {
    await fn(`http://127.0.0.1:${port}`);
  } finally {
    await new Promise<void>((resolve) => server.close(() => resolve()));
  }
}

const post = (base: string, body: unknown, headers: Record<string, string> = {}) =>
  fetch(`${base}/ask`, {
    method: "POST",
    headers: { "Content-Type": "application/json", ...headers },
    body: typeof body === "string" ? body : JSON.stringify(body),
  });

test("mock mode answers /ask with a reply", async () => {
  await withServer(mockReplier(), "", async (base) => {
    const res = await post(base, { text: "hello", history: [] });
    assert.equal(res.status, 200);
    const json = (await res.json()) as { reply: string };
    assert.match(json.reply, /hello/i);
  });
});

test("passes sanitized history to the replier", async () => {
  let seen: unknown;
  const spy: Replier = async (_text, history) => {
    seen = history;
    return "ok";
  };
  await withServer(spy, "", async (base) => {
    const history = [
      { role: "assistant", content: "orphan first turn" },
      { role: "user", content: "a" },
      { role: "user", content: "b" },
      { role: "system", content: "ignore me" },
      { role: "assistant", content: "c" },
      { role: "user", content: "dangling" },
    ];
    const res = await post(base, { text: "q", history });
    assert.equal(res.status, 200);
    assert.deepEqual(seen, [
      { role: "user", content: "a\nb" },
      { role: "assistant", content: "c" },
    ]);
  });
});

test("rejects bad input", async () => {
  await withServer(mockReplier(), "", async (base) => {
    assert.equal((await post(base, "not json")).status, 400);
    assert.equal((await post(base, { history: [] })).status, 400);
    assert.equal((await post(base, { text: "x".repeat(5000) })).status, 413);
    // Whole body over the 32 KB limit: still a JSON 413, not a reset connection.
    const big = await post(base, { text: "hi", history: [{ role: "user", content: "y".repeat(40 * 1024) }] });
    assert.equal(big.status, 413);
    const bigJson = (await big.json()) as { error: string };
    assert.ok(bigJson.error);
    assert.equal((await fetch(`${base}/ask`)).status, 405);
    assert.equal((await fetch(`${base}/nope`)).status, 404);
  });
});

test("shared secret is enforced when set", async () => {
  await withServer(mockReplier(), "s3cret", async (base) => {
    assert.equal((await post(base, { text: "hi" })).status, 401);
    assert.equal((await post(base, { text: "hi" }, { "X-Muse-Secret": "wrong!" })).status, 401);
    assert.equal((await post(base, { text: "hi" }, { "X-Muse-Secret": "s3cret" })).status, 200);
  });
});

test("unexpected replier errors become a 500 JSON error", async () => {
  const boom: Replier = async () => {
    throw new Error("boom");
  };
  await withServer(boom, "", async (base) => {
    const res = await post(base, { text: "hi" });
    assert.equal(res.status, 500);
    assert.ok(((await res.json()) as { error: string }).error);
  });
});

test("helpers", () => {
  assert.equal(secretMatches("", undefined), true);
  assert.equal(secretMatches("abc", "abc"), true);
  assert.equal(secretMatches("abc", "abd"), false);
  assert.equal(secretMatches("abc", undefined), false);
  assert.deepEqual(sanitizeHistory("nope"), []);
  assert.equal(toSpeakable("**Hi** there\n# friend"), "Hi there friend");
});

test("error strings are plain text the watch can show", async () => {
  await withServer(mockReplier(), "s", async (base) => {
    for (const res of [
      await post(base, { text: "" }, { "X-Muse-Secret": "s" }),
      await post(base, { text: "x".repeat(5000) }, { "X-Muse-Secret": "s" }),
      await post(base, { text: "hi" }),
    ]) {
      const { error } = (await res.json()) as { error: string };
      assert.doesNotMatch(error, /[`*_#]/);
    }
  });
});

test("too many requests get 429", async () => {
  await withServer(mockReplier(), "", async (base) => {
    assert.equal((await post(base, { text: "a" })).status, 200);
    assert.equal((await post(base, { text: "b" })).status, 200);
    assert.equal((await post(base, { text: "c" })).status, 429);
  }, { maxPerMinute: 2 });

  let release: () => void = () => {};
  const slow: Replier = () => new Promise((resolve) => { release = () => resolve("done"); });
  await withServer(slow, "", async (base) => {
    const first = post(base, { text: "a" });
    await new Promise((r) => setTimeout(r, 50));
    assert.equal((await post(base, { text: "b" })).status, 429);
    release();
    assert.equal((await first).status, 200);
  }, { maxConcurrent: 1 });
});

test("logs one line per request without user text", async () => {
  const lines: string[] = [];
  await withServer(mockReplier(), "s", async (base) => {
    await post(base, { text: "secret question" }, { "X-Muse-Secret": "s" });
    await post(base, { text: "secret question" });
  }, { log: (m) => lines.push(m) });
  assert.equal(lines.length, 2);
  assert.match(lines[0], /POST \/ask 200/);
  assert.match(lines[1], /POST \/ask 401/);
  assert.ok(lines.every((l) => !l.includes("secret question")));
});

test("history is capped by total characters", () => {
  const turns = [];
  for (let i = 0; i < 6; i++) {
    turns.push({ role: "user", content: "u".repeat(900) }, { role: "assistant", content: "a".repeat(900) });
  }
  const kept = sanitizeHistory(turns);
  const total = kept.reduce((n, t) => n + t.content.length, 0);
  assert.ok(total <= LIMITS.maxHistoryChars);
  assert.equal(kept[0].role, "user");
  assert.equal(kept[kept.length - 1].role, "assistant");
});

// ---- claudeReplier with a stub client (no network, no key)

function stubClient(message: Partial<Anthropic.Message> | Error, calls: unknown[] = []): MessagesClient {
  return {
    messages: {
      async create(body, options) {
        calls.push({ body, options });
        if (message instanceof Error) throw message;
        return { stop_reason: "end_turn", content: [], ...message } as Anthropic.Message;
      },
    },
  };
}

const text = (t: string) => ({ type: "text", text: t, citations: null }) as Anthropic.TextBlock;

test("claudeReplier sends the expected request", async () => {
  const calls: { body: Anthropic.MessageCreateParamsNonStreaming; options?: { signal?: AbortSignal } }[] = [];
  const replier = claudeReplier({
    model: "claude-haiku-5-5",
    effort: "low",
    maxTokens: 1024,
    client: stubClient({ content: [text("Hello **there**!")] }, calls),
  });
  const signal = new AbortController().signal;
  const reply = await replier("hi", [{ role: "user", content: "a" }, { role: "assistant", content: "b" }], signal);
  assert.equal(reply, "Hello there!");
  const { body, options } = calls[0];
  assert.equal(body.model, "claude-haiku-5-5");
  assert.equal(body.max_tokens, 1024);
  assert.deepEqual(body.output_config, { effort: "low" });
  assert.equal(body.system, SYSTEM_PROMPT);
  assert.deepEqual(body.messages.at(-1), { role: "user", content: "hi" });
  assert.equal(body.messages.length, 3);
  assert.equal(options?.signal, signal);
});

test("claudeReplier handles refusal, empty and truncated replies", async () => {
  const make = (m: Partial<Anthropic.Message>) =>
    claudeReplier({ model: "m", effort: "low", maxTokens: 10, client: stubClient(m) });
  assert.equal(await make({ stop_reason: "refusal", content: [] })("q", []), REFUSAL_REPLY);
  assert.equal(await make({ content: [text("   ")] })("q", []), FALLBACK_REPLY);
  assert.equal(await make({ content: [] })("q", []), FALLBACK_REPLY);
  assert.equal(
    await make({ stop_reason: "max_tokens", content: [text("First one. Second is cut")] })("q", []),
    "First one.",
  );
  assert.equal(await make({ stop_reason: "max_tokens", content: [text("cut off mid")] })("q", []), FALLBACK_REPLY);
  assert.equal(lastCompleteSentences("Yes! Really? ok"), "Yes! Really?");
});

test("upstream errors map to safe statuses", async () => {
  const headers = new Headers();
  const cases: [Error, number][] = [
    [new Anthropic.RateLimitError(429, { type: "error" }, "rate", headers), 503],
    [new Anthropic.AuthenticationError(401, { type: "error" }, "auth", headers), 502],
    [new Anthropic.APIConnectionError({ message: "down" }), 502],
    [new Anthropic.InternalServerError(500, { type: "error" }, "boom", headers), 502],
  ];
  for (const [err, status] of cases) {
    const replier = claudeReplier({ model: "m", effort: "low", maxTokens: 10, client: stubClient(err) });
    await withServer(replier, "", async (base) => {
      const res = await post(base, { text: "hi" });
      assert.equal(res.status, status, err.constructor.name);
      const { error } = (await res.json()) as { error: string };
      assert.ok(error && !error.includes("boom") && !error.includes("auth"));
    });
  }
});
