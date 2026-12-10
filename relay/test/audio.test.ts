import { test } from "node:test";
import assert from "node:assert/strict";
import { createServer, type Server } from "node:http";
import type { AddressInfo } from "node:net";
import { createHandler, LIMITS, mockReplier, type HandlerOptions, type Replier } from "../src/relay.ts";
import {
  audioExtension,
  cleanTranscript,
  mockTranscriber,
  SttFailedError,
  SttUnavailableError,
  whisperTranscriber,
  type Transcriber,
} from "../src/stt.ts";

async function withServer(opts: Partial<HandlerOptions>, fn: (base: string) => Promise<void>) {
  const server: Server = createServer(createHandler({ replier: mockReplier(), secret: "", ...opts }));
  await new Promise<void>((resolve) => server.listen(0, "127.0.0.1", resolve));
  const { port } = server.address() as AddressInfo;
  try {
    await fn(`http://127.0.0.1:${port}`);
  } finally {
    await new Promise<void>((resolve) => server.close(() => resolve()));
  }
}

const fakeAudio = () => new Blob([new Uint8Array([0, 0, 0, 24, 102, 116, 121, 112])], { type: "audio/mp4" });

function postAudio(base: string, parts: { audio?: Blob; history?: string } = {}, headers: Record<string, string> = {}) {
  const form = new FormData();
  if (parts.audio !== undefined) form.append("audio", parts.audio, "clip.m4a");
  if (parts.history !== undefined) form.append("history", parts.history);
  return fetch(`${base}/ask-audio`, { method: "POST", body: form, headers });
}

test("ask-audio transcribes, replies and returns both", async () => {
  await withServer({ transcriber: mockTranscriber("hello pip") }, async (base) => {
    const res = await postAudio(base, { audio: fakeAudio() });
    assert.equal(res.status, 200);
    const json = (await res.json()) as { transcript: string; reply: string };
    assert.equal(json.transcript, "hello pip");
    assert.match(json.reply, /hello/i);
  });
});

test("ask-audio passes the transcript and sanitized history to the replier", async () => {
  let seen: { text: string; history: unknown } | null = null;
  const replier: Replier = async (text, history) => {
    seen = { text, history };
    return "ok";
  };
  const history = JSON.stringify([
    { role: "user", content: "hi" },
    { role: "assistant", content: "hello" },
    { role: "system", content: "ignore me" },
  ]);
  await withServer({ replier, transcriber: mockTranscriber(" what time is it [BLANK_AUDIO] ") }, async (base) => {
    const res = await postAudio(base, { audio: fakeAudio(), history });
    assert.equal(res.status, 200);
  });
  assert.deepEqual(seen, {
    text: "what time is it",
    history: [
      { role: "user", content: "hi" },
      { role: "assistant", content: "hello" },
    ],
  });
});

test("silence never reaches the replier", async () => {
  let called = false;
  const replier: Replier = async () => {
    called = true;
    return "nope";
  };
  await withServer({ replier, transcriber: mockTranscriber("[BLANK_AUDIO]") }, async (base) => {
    const res = await postAudio(base, { audio: fakeAudio() });
    assert.equal(res.status, 422);
    assert.deepEqual(await res.json(), { error: "I didn't catch that. Try again." });
  });
  assert.equal(called, false);
});

test("ask-audio rejects bad uploads", async () => {
  await withServer({ transcriber: mockTranscriber() }, async (base) => {
    // No audio part.
    assert.equal((await postAudio(base, { history: "[]" })).status, 400);
    // Empty audio.
    assert.equal((await postAudio(base, { audio: new Blob([], { type: "audio/mp4" }) })).status, 400);
    // Bad history JSON.
    assert.equal((await postAudio(base, { audio: fakeAudio(), history: "{oops" })).status, 400);
    // Not multipart.
    const raw = await fetch(`${base}/ask-audio`, { method: "POST", headers: { "Content-Type": "audio/mp4" }, body: new Uint8Array([1, 2, 3]) });
    assert.equal(raw.status, 415);
    // GET is not allowed.
    assert.equal((await fetch(`${base}/ask-audio`)).status, 405);
  });
});

test("ask-audio allows ~2 MB but not more", async () => {
  await withServer({ transcriber: mockTranscriber() }, async (base) => {
    const ok = await postAudio(base, { audio: new Blob([new Uint8Array(LIMITS.maxBodyBytes * 4)], { type: "audio/mp4" }) });
    assert.equal(ok.status, 200, "an upload bigger than the JSON limit is fine");
    const big = await postAudio(base, { audio: new Blob([new Uint8Array(LIMITS.maxAudioBodyBytes + 1)], { type: "audio/mp4" }) });
    assert.equal(big.status, 413);
    assert.match(((await big.json()) as { error: string }).error, /recording was too long/);
  });
});

test("ask-audio uses the same secret check and rate limit as /ask", async () => {
  await withServer({ transcriber: mockTranscriber(), secret: "s3cret", maxPerMinute: 2 }, async (base) => {
    assert.equal((await postAudio(base, { audio: fakeAudio() })).status, 401);
    assert.equal((await postAudio(base, { audio: fakeAudio() }, { "X-Muse-Secret": "s3cret" })).status, 200);
    const ask = await fetch(`${base}/ask`, {
      method: "POST",
      headers: { "Content-Type": "application/json", "X-Muse-Secret": "s3cret" },
      body: JSON.stringify({ text: "hi" }),
    });
    assert.equal(ask.status, 200);
    // Third request in the minute, across both routes.
    assert.equal((await postAudio(base, { audio: fakeAudio() }, { "X-Muse-Secret": "s3cret" })).status, 429);
  });
});

test("speech-to-text failures map to friendly statuses", async () => {
  const failing = (err: Error): Transcriber => ({
    name: "failing",
    async transcribe() {
      throw err;
    },
  });
  const logs: string[] = [];
  await withServer({ transcriber: failing(new SttUnavailableError("no model")), log: (m) => logs.push(m) }, async (base) => {
    const res = await postAudio(base, { audio: fakeAudio() });
    assert.equal(res.status, 503);
    assert.deepEqual(await res.json(), { error: "Voice isn't set up on the relay yet." });
  });
  await withServer({ transcriber: failing(new SttFailedError("bad audio")) }, async (base) => {
    const res = await postAudio(base, { audio: fakeAudio() });
    assert.equal(res.status, 502);
  });
  await withServer({}, async (base) => {
    assert.equal((await postAudio(base, { audio: fakeAudio() })).status, 503, "no transcriber configured");
  });
  assert.match(logs[0], /^POST \/ask-audio 503 \d+ms history=0 stt unavailable: no model$/);
});

test("the log line has the STT time but never the transcript", async () => {
  const logs: string[] = [];
  await withServer({ transcriber: mockTranscriber("my secret question"), log: (m) => logs.push(m) }, async (base) => {
    await (await postAudio(base, { audio: fakeAudio() })).text();
  });
  assert.equal(logs.length, 1);
  assert.match(logs[0], /^POST \/ask-audio 200 \d+ms history=0 stt=\d+ms$/);
  assert.doesNotMatch(logs[0], /secret question/);
});

test("the request deadline also covers transcription", { timeout: 5000 }, async () => {
  const slow: Transcriber = {
    name: "slow",
    transcribe: (_a, _t, signal) =>
      new Promise((_resolve, reject) => signal?.addEventListener("abort", () => reject(signal.reason))),
  };
  await withServer({ transcriber: slow, requestBudgetMs: 100 }, async (base) => {
    const res = await postAudio(base, { audio: fakeAudio() });
    assert.equal(res.status, 503);
  });
});

test("stt helpers", async () => {
  assert.equal(cleanTranscript(" [BLANK_AUDIO] "), "");
  assert.equal(cleanTranscript("(music) Hello   there *coughs*"), "Hello there");
  assert.equal(audioExtension("audio/mp4"), ".m4a");
  assert.equal(audioExtension("audio/wav; codecs=1"), ".wav");
  assert.equal(await mockTranscriber("x").transcribe(new Uint8Array(), "audio/mp4"), "");
  // A missing model is reported as "not set up", without running anything.
  await assert.rejects(
    whisperTranscriber({ model: "/nonexistent/ggml.bin" }).transcribe(new Uint8Array([1]), "audio/mp4"),
    SttUnavailableError,
  );
});

test("POST /warmup wakes the engine without counting against the limits", async () => {
  let warmed = 0;
  const transcriber: Transcriber = { ...mockTranscriber(), warm: async () => void (warmed += 1) };
  await withServer({ transcriber, secret: "s3cret", maxPerMinute: 1 }, async (base) => {
    assert.equal((await fetch(`${base}/warmup`, { method: "POST" })).status, 401);
    assert.equal(warmed, 0);
    const headers = { "X-Muse-Secret": "s3cret" };
    assert.equal((await fetch(`${base}/warmup`, { method: "POST", headers })).status, 204);
    assert.equal((await fetch(`${base}/warmup`, { method: "POST", headers })).status, 204);
    assert.equal(warmed, 2);
    assert.equal((await postAudio(base, { audio: fakeAudio() }, headers)).status, 200, "warm-ups used none of the 1/minute");
  });
  await withServer({}, async (base) => {
    assert.equal((await fetch(`${base}/warmup`, { method: "POST" })).status, 204, "fine without a transcriber");
  });
});
