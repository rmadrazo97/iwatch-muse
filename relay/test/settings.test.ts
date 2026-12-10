// Watch Settings that reach the relay: speech speed and reply length.
// Both are optional; an older watch that sends neither gets exactly the old behaviour.
import { test } from "node:test";
import assert from "node:assert/strict";
import { createServer, type Server } from "node:http";
import type { AddressInfo } from "node:net";
import {
  claudeReplier,
  createHandler,
  mockReplier,
  parseLength,
  parseSpeed,
  SHORT_REPLY_RULE,
  SPEED_RANGE,
  SYSTEM_PROMPT,
  systemPromptFor,
  type HandlerOptions,
  type MessagesClient,
  type Replier,
  type ReplyOptions,
} from "../src/relay.ts";
import { mockTranscriber } from "../src/stt.ts";
import { mockSynthesizer, type SpeechOptions, type Synthesizer } from "../src/tts.ts";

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

const post = (base: string, path: string, body: unknown) =>
  fetch(`${base}${path}`, { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(body) });

/** Records the speech options each synthesize call got. */
function spySynth(): Synthesizer & { options: (SpeechOptions | undefined)[] } {
  const base = mockSynthesizer();
  const options: (SpeechOptions | undefined)[] = [];
  return { ...base, options, synthesize: (text, voice, signal, opts) => (options.push(opts), base.synthesize(text, voice, signal)) };
}

/** Records the reply options each question got. */
function spyReplier(): Replier & { options: (ReplyOptions | undefined)[] } {
  const options: (ReplyOptions | undefined)[] = [];
  const fn = (async (_text, _history, _signal, _persona, opts) => {
    options.push(opts);
    return "Okay.";
  }) as Replier & { options: (ReplyOptions | undefined)[] };
  fn.options = options;
  return fn;
}

test("parseSpeed clamps sane numbers and ignores the rest", () => {
  assert.equal(parseSpeed(1.2), 1.2);
  assert.equal(parseSpeed("0.9"), 0.9);
  assert.equal(parseSpeed(10), SPEED_RANGE.max);
  assert.equal(parseSpeed(0.1), SPEED_RANGE.min);
  for (const bad of [undefined, null, "", "fast", Number.NaN, Infinity, {}, [1]]) assert.equal(parseSpeed(bad), undefined);
});

test("parseLength accepts only short and normal", () => {
  assert.equal(parseLength("short"), "short");
  assert.equal(parseLength("normal"), "normal");
  for (const bad of [undefined, "", "long", "SHORT", 1]) assert.equal(parseLength(bad), undefined);
});

test("short replies add one rule to the system prompt; nothing else changes it", () => {
  assert.equal(systemPromptFor(), SYSTEM_PROMPT);
  assert.equal(systemPromptFor(undefined, { length: "normal" }), SYSTEM_PROMPT);
  assert.equal(systemPromptFor(undefined, { length: "short" }), `${SYSTEM_PROMPT}\n${SHORT_REPLY_RULE}`);
  const persona = { name: "Luna", personality: "dreamy" };
  assert.ok(systemPromptFor(persona, { length: "short" }).endsWith(SHORT_REPLY_RULE));
  assert.ok(systemPromptFor(persona, { length: "short" }).includes("Your name is Luna."));
});

test("/ask passes speed to the voice and length to the replier", async () => {
  const synth = spySynth();
  const replier = spyReplier();
  await withServer({ synthesizer: synth, replier }, async (base) => {
    const res = await post(base, "/ask", { text: "hi", speed: 1.25, length: "short" });
    assert.equal(res.status, 200);
    assert.ok(((await res.json()) as { audio?: string }).audio);
  });
  assert.deepEqual(synth.options, [{ speed: 1.25 }]);
  assert.deepEqual(replier.options, [{ length: "short" }]);
});

test("older watches (no speed, no length) get the old behaviour; bad values are ignored, not rejected", async () => {
  const synth = spySynth();
  const replier = spyReplier();
  await withServer({ synthesizer: synth, replier }, async (base) => {
    assert.equal((await post(base, "/ask", { text: "hi" })).status, 200);
    assert.equal((await post(base, "/ask", { text: "hi", speed: "zoom", length: "epic" })).status, 200);
  });
  assert.deepEqual(synth.options, [undefined, undefined]);
  assert.deepEqual(replier.options, [undefined, undefined]);
});

test("/ask-audio reads speed and length from the form", async () => {
  const synth = spySynth();
  const replier = spyReplier();
  await withServer({ synthesizer: synth, replier, transcriber: mockTranscriber("hello") }, async (base) => {
    const form = new FormData();
    form.append("audio", new Blob([new Uint8Array([1, 2, 3])], { type: "audio/mp4" }), "q.m4a");
    form.append("speed", "0.8");
    form.append("length", "short");
    const res = await fetch(`${base}/ask-audio`, { method: "POST", body: form });
    assert.equal(res.status, 200);
  });
  assert.deepEqual(synth.options, [{ speed: 0.8 }]);
  assert.deepEqual(replier.options, [{ length: "short" }]);
});

test("/speak previews at the chosen speed", async () => {
  const synth = spySynth();
  await withServer({ synthesizer: synth }, async (base) => {
    const res = await post(base, "/speak", { text: "Hi there!", speed: 1.4 });
    assert.equal(res.status, 200);
  });
  assert.deepEqual(synth.options, [{ speed: 1.4 }]);
});

test("claudeReplier sends the short-reply rule only when asked", async () => {
  const systems: unknown[] = [];
  const client: MessagesClient = {
    messages: {
      async create(body) {
        systems.push(body.system);
        return { content: [{ type: "text", text: "Sure." }], stop_reason: "end_turn" } as never;
      },
    },
  };
  const replier = claudeReplier({ model: "m", effort: "low", maxTokens: 100, client });
  await replier("hi", []);
  await replier("hi", [], undefined, undefined, { length: "short" });
  assert.equal(systems[0], SYSTEM_PROMPT);
  assert.equal(systems[1], `${SYSTEM_PROMPT}\n${SHORT_REPLY_RULE}`);
});
