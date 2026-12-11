# iwatch-muse relay

A tiny HTTP server between the watch and Claude. It also turns the watch's voice recordings into text, and Claude's replies into a natural voice, with local open-source models. One npm runtime dependency (`@anthropic-ai/sdk`). Written in TypeScript and run directly by Node 22.18+ (built-in type stripping), so there's no build step.

## Run it

```sh
npm install
MOCK=1 npm start                    # canned replies, no key, no network
# real replies, this Mac only (enough for the simulator):
cp .env.example .env                # then put your key in .env (never commit it)
node --env-file=.env src/server.ts
# for a real watch on your Wi-Fi: listen on the network, with a shared secret
#   in .env:  HOST=0.0.0.0  and  PIP_SECRET=<output of: openssl rand -hex 16>
#   and enter the same secret in the watch's Settings
```

By default the relay listens on `127.0.0.1` only. With `HOST=0.0.0.0` it logs the URL to enter on the watch, e.g. `http://192.168.1.20:8787`. At startup it also logs which speech engines it uses. Voice input and the natural voice need the [local speech](#local-speech-apple-silicon) setup below; text (`/ask`) works without it.

## Local speech (Apple Silicon)

On an Apple Silicon Mac one Python worker (`speech/speech_worker.py`) holds both local models and keeps them loaded: Parakeet for speech to text and Kokoro for the reply voice. With one process they share the GPU; as two separate processes each step was 2–3× slower on an M2 Max. Models download into `relay/models/hf` on the first start (~2.7 GB). The venv and models are git-ignored.

```sh
brew install ffmpeg
uv venv --python 3.12 .venv-speech           # or: python3 -m venv .venv-speech
uv pip install --python .venv-speech/bin/python -r speech/requirements.txt
npm start                                    # STT=auto and TTS=auto pick the worker up
```

The first start loads and warms both models (about 15 s); later starts take about 2 s to load.

## Speech to text

Anthropic's API has no speech-to-text, so the relay transcribes the watch's recording itself, on your machine, with no extra API key and no audio leaving the Mac. The engine sits behind the `Transcriber` interface in `src/stt.ts` and is chosen with `STT`:

| `STT` | Engine | Where | Notes |
|---|---|---|---|
| `auto` (default) | `parakeet` on Apple Silicon when `.venv-speech` exists, otherwise `whisper` | | `MOCK=1` defaults to `mock` |
| `parakeet` | [parakeet-mlx](https://github.com/senstella/parakeet-mlx) (Apache-2.0) with `mlx-community/parakeet-tdt-0.6b-v3` | Apple Silicon only | Multilingual (25 European languages incl. English and Spanish). Runs in the shared speech worker and is warmed up at start. Model weights: NVIDIA Parakeet TDT 0.6B v3, **CC-BY-4.0** (attribution required). |
| `whisper` | [whisper.cpp](https://github.com/ggml-org/whisper.cpp) `whisper-cli` (MIT) with `ggml-base.en.bin` | anywhere | One process per request. Whisper weights are MIT. Use `ggml-base.bin` and `WHISPER_LANG=auto` for other languages. |
| `mock` | fixed transcript | | tests and `MOCK=1` |

Both real engines decode audio with **ffmpeg** (`brew install ffmpeg`). For Parakeet, see [Local speech](#local-speech-apple-silicon).

**whisper.cpp (any host):**

```sh
brew install whisper-cpp ffmpeg               # Linux: build whisper.cpp from source
mkdir -p models
curl -L -o models/ggml-base.en.bin https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-base.en.bin
# SHA-1 137c40403d78fd54d454da0f9bd998f78703390c (148 MB)
STT=whisper npm start
```

Measured on an Apple M2 Max (`say -o` clips re-encoded the way the watch records them: AAC, 16 kHz, mono; times include decoding):

| Clip | Parakeet (warm) | whisper.cpp `base.en` / `base` |
|---|---|---|
| "What is the tallest mountain in the world?" | 0.34 s ✓ | 0.76 s ✓ |
| "Remind me how many cups of water I should drink every day." | 0.52 s ✓ | 0.49 s ✓ |
| "Tell me a short joke about a sleepy cat." | 0.27 s ✓ | 0.47 s ✓ |
| "¿Cuál es la montaña más alta del mundo?" | 0.31 s ✓ | 0.56 s ✓ (`base`) |
| "Cuéntame un chiste corto sobre un gato dormilón." | 0.29 s, one word wrong ("por Milón") | 0.68 s, garbled (`base`) |

Through the relay, warm Parakeet transcription is usually 0.2–0.4 s. After about a minute idle, the first transcription takes 1.6–1.9 s. To hide that, the watch calls `POST /warmup` when it starts recording (same secret check, `204`, not counted against the rate limits). The engine then transcribes half a second of silence while you talk, and the real clip took 0.4–0.8 s in the simulator tests. The clips are synthetic voices, so real-world accuracy will vary.

## Text to speech

The watch's built-in voice (`AVSpeechSynthesizer`) sounds robotic, so the relay can speak the reply itself. It sends a small AAC clip (`.m4a`, mono, 24 kHz, 32 kbit/s, about 4 KB per second of speech) in the same JSON response. The watch plays the clip with `AVAudioPlayer` and its mouth follows the clip's loudness. If there's no clip, or it won't play, the watch uses its own voice.

| `TTS` | Engine | Notes |
|---|---|---|
| `auto` (default) | `kokoro` on Apple Silicon when `.venv-speech` exists, otherwise `none` | `MOCK=1` defaults to `mock` |
| `kokoro` | [Kokoro-82M](https://huggingface.co/hexgrad/Kokoro-82M) (Apache-2.0) via [mlx-audio](https://github.com/Blaizzy/mlx-audio) (MIT), MLX weights `prince-canuma/Kokoro-82M` | Runs in the shared speech worker. English voices only: replies in other languages (accents, `¿`, Cyrillic…) are left to the watch's own voice. |
| `none` | | no relay audio; the watch speaks on-device |
| `mock` | tiny fake clip | tests |

Voices (`GET /voices`; the watch's Settings lists them): `af_heart` Heart (warm, default), `af_bella` Bella, `af_nicole` Nicole, `af_sky` Sky, `am_puck` Puck, `am_michael` Michael, `bf_emma` Emma, `bm_george` George. `KOKORO_VOICE` sets the default and `KOKORO_SPEED` the pace.

Measured on an Apple M2 Max for two-sentence replies of 4–9 s of speech:

| Engine | Time to make the clip | Notes |
|---|---|---|
| **Kokoro via mlx-audio (GPU)** | **0.26–0.64 s** warm on its own; **0.73–0.9 s** in the relay, including AAC encoding and the round trip to the worker | chosen: the most natural voice, and fast enough |
| Kokoro via kokoro-onnx (CPU, fp32 / int8) | 2.1–4.7 s / 1.0–3.0 s | too slow |
| Piper (`piper-tts` 1.9, `en_US-lessac-medium`, CPU) | 0.52–1.1 s | noticeably flatter. The maintained Piper ([OHF-Voice/piper1-gpl](https://github.com/OHF-voice/piper1-gpl)) is **GPL-3.0**, so it isn't used. |

Encoding uses macOS's built-in `afconvert` (about 0.05 s), or ffmpeg elsewhere. The first clip after the relay has been idle can take 1–2 s; `POST /warmup` (sent when you start talking) wakes Kokoro as well as Parakeet.

## Pets

The watch's pets live in [`pets/pets.json`](pets/pets.json). It is bundled into the watch app as the offline catalog and served by `GET /pets`. Each entry:

```jsonc
{
  "id": "coco",                    // lowercase letters, digits, -
  "defaultName": "Coco",           // suggested when the user names it
  "tagline": "Playful and cheeky", // shown in the picker
  "personality": "playful and a bit cheeky; ...", // goes into Claude's system prompt (never sent to the watch)
  "voice": "am_puck",              // relay voice used unless the user picks another
  "colors": { "top": "#FFC2C7", "bottom": "#F26B7A", "cheek": "#E63E6D", "ink": "#3A0F18", "glow": "#FFB3BD" },
  "packVersion": 2,                // bump when the art changes; the watch re-downloads
  "states": {                      // idle, listening, thinking, speaking, error
    "idle": { "frameCount": 1, "fps": 1, "frames": ["front.jpg"] }
  },
  "thumb": "thumb.jpg",            // optional: picker still (GET /pets/<id>/thumb)
  "turntable": {                   // optional: views the Digital Crown scrubs, front first, turning right
    "frameCount": 6,
    "frames": ["front.jpg", "turn-1.jpg", "turn-2.jpg", "turn-3.jpg", "turn-4.jpg", "turn-5.jpg"]
  }
}
```

- **Art:** files live in `pets/<id>/` (PNG or JPEG), in subfolders if you like; paths can't leave the pet's folder. Two kinds of art ship today:
  - **3D pets** (all eight today) are rendered by [`scripts/render_pet_frames.py`](../scripts/render_pet_frames.py) from a Tripo AI model: `front.jpg`, `thumb.jpg`, a 36-view turntable (`front.jpg` then `turn/01..35.jpg`) and a short loop per state (`idle/NN.jpg` and so on, 4–12 frames at 6–12 fps). The watch plays the loops as they are; the speaking loop is one squash, played once per spoken word.
  - **Concept pets** (the fallback for a pet without a model; the six-view stills `make_pet_art.py` makes) are cut by [`scripts/make_pet_art.py`](../scripts/make_pet_art.py) from the concepts in [`docs/concepts`](../docs/concepts/README.md): every state shows `front.jpg` (the watch adds a light bob) and `turn-1..5.jpg` complete a 6-view turntable.
- **No art:** a state with `frameCount: 0` makes the watch draw its SwiftUI blob in the pet's `colors`.
- **Packs:** `GET /pets/<id>/pack` returns `{ formatVersion, pet, frames: { "front.jpg": "<base64>", ... } }`, with each file once even if several states use it, capped at 1.5 MB. Keep art small for the Series 3: the packs are 256 px JPEGs, about 60–75 KB for a concept pet and about 700–880 KB for a 3D pet's 77 frames. The watch keeps the JPEG bytes and decodes only the frames on screen (at most 16 at a time, about 4 MB).
- **Thumbnails:** `GET /pets/<id>/thumb` returns the `thumb` image itself (`image/jpeg` or `image/png`), or 404 if the pet has none.
- **Caching:** the watch caches only the chosen pet's pack and re-downloads it when `packVersion` changes.
- **Validation:** the relay checks the file at start and refuses to run with a clear message if it's malformed (`PETS_DIR` points elsewhere).
- **Personas:** `/ask` and `/ask-audio` take optional `pet` (id) and `name` fields. The relay adds the pet's personality and the user's name for it to the system prompt. The name is cleaned to letters, digits and spaces (20 characters).

## API

`POST /ask`

```json
{ "text": "what's a good name for a cat?",
  "history": [ { "role": "user", "content": "hi" },
               { "role": "assistant", "content": "Hello there!" } ] }
```

→ `200 { "reply": "How about Biscuit? It's cozy and a little bit silly.", "audio": "<base64 AAC>", "audioType": "audio/mp4" }`

`pet` and `name` (optional) make the reply come from the user's pet (see [Pets](#pets)). `voice` (optional) picks a relay voice; empty means the pet's own voice. Send `"device"` to get no `audio` and have the watch speak on-device. `audio` is left out when there's no TTS engine, the reply isn't English, or TTS failed; the reply text still comes back.

Errors come back as `{ "error": "..." }` with 400 (bad body), 401 (wrong secret), 413 (too long), 429 (too many requests), 502/503 (upstream trouble) or 500. The error text is plain and short, and the watch shows it as is.

The relay cleans `history` before it calls Claude. It keeps only `user`/`assistant` turns, merges repeats, starts on a user turn and ends on an assistant turn, and caps lengths. `GET /health` returns `{ "ok": true }`.

`POST /ask-audio` (`multipart/form-data`)

- `audio`: the recording (the watch sends AAC in an `.m4a`, mono, 16 kHz; anything ffmpeg reads works)
- `history`: optional, the same JSON list as `/ask`
- `voice`: optional, as for `/ask`

→ `200 { "transcript": "what's a good name for a cat", "reply": "How about Biscuit?", "audio": "…", "audioType": "audio/mp4" }`

`POST /warmup` → `204`: optional hint, sent when the watch starts recording, so the speech engines are awake when the clip arrives.

`GET /voices` → `{ "engine": "kokoro", "defaultVoice": "af_heart", "voices": [ { "id": "af_heart", "name": "Heart (warm)" }, … ] }`

`GET /pets` → `{ "formatVersion": 1, "pets": [ { "id", "defaultName", "tagline", "voice", "colors", "packVersion", "hasArt", "hasThumb" } ] }`, `GET /pets/<id>/pack` → that pet's art pack, and `GET /pets/<id>/thumb` → its picker still. All need the shared secret but don't count against the rate limits.

`POST /speak` with `{ "text": "...", "voice": "..." }` → `{ "audio": "…", "audioType": "audio/mp4" }`: a voice preview for Settings (text capped at 200 characters; counts against the rate limits).

`/ask-audio` has the same secret check, rate limits and time budget as `/ask` (they share the counters). Uploads up to 2 MB are accepted (20 s of the watch's audio is about 60 KB). Silence or noise gives `422 { "error": "I didn't catch that. Try again." }` without calling Claude. `415` means the body wasn't multipart. If speech-to-text isn't set up you get `503`, and if it fails on the clip you get `502`.

## Settings (environment)

| Variable | Default | Notes |
|---|---|---|
| `ANTHROPIC_API_KEY` | | required unless `MOCK=1` |
| `MODEL` | `claude-haiku-5-5` | |
| `EFFORT` | `low` | `low`, `medium` or `high`. `output_config.effort` is sent with every request; if you point `MODEL` at an older model that doesn't support effort, remove it in `src/relay.ts`. |
| `MAX_TOKENS` | `1024` | Claude Haiku 5.5 thinks by default and thinking counts against this cap, so keep headroom even though replies are short. |
| `MOCK` | | `1` = canned replies |
| `PIP_SECRET` | | requests must carry the same value in `X-Pip-Secret` (compared in constant time). The old names `MUSE_SECRET` and `X-Muse-Secret` are still accepted for one release, and the relay logs a reminder to rename. Required for a real relay on the network (see below). |
| `ALLOW_OPEN` | | `1` lets a real relay run on the network without `PIP_SECRET` (not recommended) |
| `MAX_CONCURRENT` / `MAX_PER_MINUTE` | `4` / `30` | extra requests get `429` |
| `PORT` / `HOST` | `8787` / `127.0.0.1` | `HOST=0.0.0.0` to reach it from a watch on your Wi-Fi (needs `PIP_SECRET`) |
| `STT` | `auto` | `auto`, `parakeet`, `whisper` or `mock` (see [Speech to text](#speech-to-text)) |
| `TTS` | `auto` | `auto`, `kokoro`, `none` or `mock` (see [Text to speech](#text-to-speech)) |
| `SPEECH_PYTHON` | `.venv-speech/bin/python` | Python for the local speech worker; models are cached in `models/hf` (`HF_HOME`) |
| `PARAKEET_MODEL` / `KOKORO_MODEL` | `mlx-community/parakeet-tdt-0.6b-v3` / `prince-canuma/Kokoro-82M` | |
| `KOKORO_VOICE` / `KOKORO_SPEED` | `af_heart` / `1.0` | |
| `PETS_DIR` | `pets` | pet catalog (`pets.json`) and art |
| `WHISPER_MODEL` / `WHISPER_LANG` / `WHISPER_BIN` | `models/ggml-base.en.bin` / `en` / `whisper-cli` | |

The system prompt (in `src/relay.ts`) asks for one or two short spoken sentences with no markdown. The relay also strips stray markdown characters before replying. It returns a canned line if Claude refuses or returns no text. A reply cut off by the token cap is trimmed to its last complete sentence.

## Reaching it from the watch

Set `HOST=0.0.0.0` and `PIP_SECRET`, use the same Wi-Fi and the Mac's LAN IP. See the root [README](../README.md#building-for-a-real-series-3) for the ATS details. Plain HTTP is readable by anyone on the network, so for anything beyond your home Wi-Fi put the relay behind HTTPS.

## Guard rails

- **Local by default.** The relay listens on `127.0.0.1` unless you set `HOST`.
- **No open relay by accident.** Without `MOCK=1`, the relay refuses to start when it listens on the network (`HOST` other than loopback) and `PIP_SECRET` is unset, unless `ALLOW_OPEN=1`. Otherwise anyone on the Wi-Fi could spend your API credit.
- **Limits:** at most `MAX_CONCURRENT` requests at once, `MAX_PER_MINUTE` per minute and 10 wrong-secret attempts per minute (`429` beyond that). Use a long random secret, e.g. `openssl rand -hex 16`. JSON bodies over 32 KB and audio uploads over 2 MB get `413`. History is capped at 16 turns and 4,000 characters, oldest dropped first.
- **Time budget:** the watch waits 30 s. On `/ask-audio`, transcription runs inside the same 25 s deadline, and the engine process is killed if the deadline passes or the watch disconnects. Each Claude attempt times out after 12 s, with one retry, and a 25 s deadline covers the whole request, including any `Retry-After` wait. Past it the watch gets the friendly "busy" line (503). If the watch disconnects, the upstream call is aborted.
- **Logging:** one line per request (method, path, status, latency, number of history turns, and `stt=…ms` / `tts=…ms` for voice). The relay never logs what was said, the transcript or the reply. Recordings and reply clips are written to a private temp folder only while they are transcribed and deleted right after.
- **Secrets stay in the environment.** The API key is read only from `ANTHROPIC_API_KEY` (by the Anthropic SDK). Neither it nor `PIP_SECRET` is logged or returned in an error, and both are removed from the environment of the speech worker, ffmpeg and whisper.cpp.
- History comes from the client and is untrusted. The model has no tools, and the system prompt tells it to stay in character even if earlier turns say otherwise.

## Develop

```sh
npm run typecheck
npm test          # node:test: mock and stub clients and the mock transcriber; no network, no key, no STT engine
```
