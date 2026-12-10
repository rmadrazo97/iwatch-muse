import { test } from "node:test";
import assert from "node:assert/strict";
import { createServer, type Server } from "node:http";
import type { AddressInfo } from "node:net";
import { createHandler, mockReplier, type HandlerOptions, type Replier } from "../src/relay.ts";
import { mockTranscriber } from "../src/stt.ts";
import { DEVICE_VOICE, looksEnglish, mockSynthesizer, pickVoice, TtsError, type Synthesizer } from "../src/tts.ts";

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

const ask = (base: string, body: unknown, path = "/ask", headers: Record<string, string> = {}) =>
  fetch(`${base}${path}`, { method: "POST", headers: { "Content-Type": "application/json", ...headers }, body: JSON.stringify(body) });

/** Records which voice was asked for. */
function spySynth(): Synthesizer & { calls: string[] } {
  const base = mockSynthesizer();
  const calls: string[] = [];
  return { ...base, calls, synthesize: (text, voice, signal) => (calls.push(voice), base.synthesize(text, voice, signal)) };
}

test("/ask returns reply audio as base64 AAC when a synthesizer is set", async () => {
  const synth = spySynth();
  await withServer({ synthesizer: synth }, async (base) => {
    const json = (await (await ask(base, { text: "hello", voice: "mock_bright" })).json()) as Record<string, string>;
    assert.match(json.reply, /hello/i);
    assert.equal(json.audioType, "audio/mp4");
    assert.equal(Buffer.from(json.audio, "base64").toString(), "mock-audio");
  });
  assert.deepEqual(synth.calls, ["mock_bright"]);
});

test("unknown voices fall back to the default; 'device' skips relay audio", async () => {
  const synth = spySynth();
  await withServer({ synthesizer: synth }, async (base) => {
    await (await ask(base, { text: "hi", voice: "nope" })).text();
    const json = (await (await ask(base, { text: "hi", voice: DEVICE_VOICE })).json()) as Record<string, string>;
    assert.equal(json.audio, undefined);
  });
  assert.deepEqual(synth.calls, ["mock_warm"]);
  assert.equal(pickVoice(synth, 42), "mock_warm");
});

test("/ask-audio also returns reply audio, with the voice from the form", async () => {
  const synth = spySynth();
  await withServer({ synthesizer: synth, transcriber: mockTranscriber("hello") }, async (base) => {
    const form = new FormData();
    form.append("audio", new Blob([new Uint8Array([1, 2, 3])], { type: "audio/mp4" }), "q.m4a");
    form.append("voice", "mock_bright");
    const json = (await (await fetch(`${base}/ask-audio`, { method: "POST", body: form })).json()) as Record<string, string>;
    assert.equal(json.transcript, "hello");
    assert.ok(json.audio);
  });
  assert.deepEqual(synth.calls, ["mock_bright"]);
});

test("a TTS failure still returns the text reply", async () => {
  const logs: string[] = [];
  const broken: Synthesizer = { ...mockSynthesizer(), synthesize: async () => Promise.reject(new TtsError("boom")) };
  await withServer({ synthesizer: broken, log: (m) => logs.push(m) }, async (base) => {
    const res = await ask(base, { text: "hello" });
    assert.equal(res.status, 200);
    const json = (await res.json()) as Record<string, string>;
    assert.match(json.reply, /hello/i);
    assert.equal(json.audio, undefined);
  });
  assert.match(logs[0], /^POST \/ask 200 \d+ms history=0 tts=\d+ms tts failed: boom$/);
});

test("non-English replies are left to the watch's own voice", async () => {
  const replier: Replier = async () => "¡Hola! ¿Qué tal?";
  await withServer({ synthesizer: mockSynthesizer(), replier }, async (base) => {
    const json = (await (await ask(base, { text: "hola" })).json()) as Record<string, string>;
    assert.equal(json.audio, undefined);
  });
  assert.equal(looksEnglish("Spiders have eight legs!"), true);
  assert.equal(looksEnglish("La montaña más alta"), false);
  assert.equal(looksEnglish("Привет"), false);
});

test("GET /voices lists the voices; POST /speak previews one", async () => {
  await withServer({ synthesizer: mockSynthesizer(), secret: "s" }, async (base) => {
    assert.equal((await fetch(`${base}/voices`)).status, 401);
    const voices = (await (await fetch(`${base}/voices`, { headers: { "X-Muse-Secret": "s" } })).json()) as Record<string, unknown>;
    assert.equal(voices.engine, "mock");
    assert.equal(voices.defaultVoice, "mock_warm");
    assert.equal((voices.voices as unknown[]).length, 2);
    const spoken = (await (await ask(base, { text: "Hi, I'm Pip." }, "/speak", { "X-Muse-Secret": "s" })).json()) as Record<string, string>;
    assert.ok(spoken.audio);
    assert.equal((await fetch(`${base}/voices`, { method: "POST", headers: { "X-Muse-Secret": "s" } })).status, 405);
  });
  await withServer({}, async (base) => {
    const voices = (await (await fetch(`${base}/voices`)).json()) as Record<string, unknown>;
    assert.deepEqual(voices, { engine: "none", defaultVoice: "", voices: [] });
    const json = (await (await ask(base, { text: "hello" })).json()) as Record<string, string>;
    assert.equal(json.audio, undefined, "no synthesizer, text only");
  });
});
