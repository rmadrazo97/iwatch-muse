import { test } from "node:test";
import assert from "node:assert/strict";
import { createServer, type Server } from "node:http";
import type { AddressInfo } from "node:net";
import {
  createHandler,
  mockReplier,
  sanitizeHistory,
  secretMatches,
  toSpeakable,
  type Replier,
} from "../src/relay.ts";

async function withServer(replier: Replier, secret: string, fn: (base: string) => Promise<void>) {
  const server: Server = createServer(createHandler({ replier, secret }));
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
