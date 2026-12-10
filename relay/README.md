# iwatch-muse relay

A tiny HTTP server between the watch and Claude. One runtime dependency (`@anthropic-ai/sdk`). Written in TypeScript and run directly by Node 22.18+ (built-in type stripping), so there's no build step.

## Run it

```sh
npm install
MOCK=1 npm start                    # canned replies, no key, no network
# real replies; the relay won't start on the network without a shared secret
export MUSE_SECRET=$(openssl rand -hex 16); echo "$MUSE_SECRET"   # enter this in the watch's Settings
ANTHROPIC_API_KEY=sk-... npm start                                  # real replies from Claude
# or local-only, no secret:  HOST=127.0.0.1 ANTHROPIC_API_KEY=sk-... npm start
# or keep settings in a file (never commit it):
cp .env.example .env && node --env-file=.env src/server.ts
```

At startup it logs the URL to enter on the watch, e.g. `http://192.168.1.20:8787`.

## API

`POST /ask`

```json
{ "text": "what's a good name for a cat?",
  "history": [ { "role": "user", "content": "hi" },
               { "role": "assistant", "content": "Hello there!" } ] }
```

→ `200 { "reply": "How about Biscuit? It's cozy and a little bit silly." }`

Errors come back as `{ "error": "..." }` with 400 (bad body), 401 (wrong secret), 413 (too long), 429 (too many requests), 502/503 (upstream trouble) or 500. The error text is plain and short, and the watch shows it as is.

The relay cleans `history` before it calls Claude. It keeps only `user`/`assistant` turns, merges repeats, starts on a user turn and ends on an assistant turn, and caps lengths. `GET /health` returns `{ "ok": true }`.

## Settings (environment)

| Variable | Default | Notes |
|---|---|---|
| `ANTHROPIC_API_KEY` | | required unless `MOCK=1` |
| `MODEL` | `claude-haiku-5-5` | |
| `EFFORT` | `low` | `low`, `medium` or `high`. `output_config.effort` is sent with every request; if you point `MODEL` at an older model that doesn't support effort, remove it in `src/relay.ts`. |
| `MAX_TOKENS` | `1024` | Claude Haiku 5.5 thinks by default and thinking counts against this cap, so keep headroom even though replies are short. |
| `MOCK` | | `1` = canned replies |
| `MUSE_SECRET` | | requests must carry the same value in `X-Muse-Secret` (compared in constant time). Required for a real relay on the network (see below). |
| `ALLOW_OPEN` | | `1` lets a real relay run on the network without `MUSE_SECRET` (not recommended) |
| `MAX_CONCURRENT` / `MAX_PER_MINUTE` | `4` / `30` | extra requests get `429` |
| `PORT` / `HOST` | `8787` / `0.0.0.0` | |

The system prompt (in `src/relay.ts`) asks for one or two short spoken sentences with no markdown. The relay also strips stray markdown characters before replying. It returns a canned line if Claude refuses or returns no text. A reply cut off by the token cap is trimmed to its last complete sentence.

## Reaching it from the watch

Use the same Wi-Fi and the Mac's LAN IP. See the root [README](../README.md#reaching-the-relay-from-the-watch) for the ATS details. Plain HTTP is readable by anyone on the network, so for anything beyond your home Wi-Fi put the relay behind HTTPS.

## Guard rails

- **No open relay by accident.** Without `MOCK=1`, the relay refuses to start when it listens on the network (`HOST` other than loopback) and `MUSE_SECRET` is unset, unless `ALLOW_OPEN=1`. Otherwise anyone on the Wi-Fi could spend your API credit.
- **Limits:** at most `MAX_CONCURRENT` requests at once, `MAX_PER_MINUTE` per minute and 10 wrong-secret attempts per minute (`429` beyond that). Use a long random secret, e.g. `openssl rand -hex 16`. Bodies over 32 KB get `413`. History is capped at 16 turns and 4,000 characters, oldest dropped first.
- **Time budget:** the watch waits 30 s. Each Claude attempt times out after 12 s, with one retry, and a 25 s deadline covers the whole request, including any `Retry-After` wait. Past it the watch gets the friendly "busy" line (503). If the watch disconnects, the upstream call is aborted.
- **Logging:** one line per request (method, path, status, latency, number of history turns). The relay never logs what was said.
- History comes from the client and is untrusted. The model has no tools, and the system prompt tells it to stay in character even if earlier turns say otherwise.

## Develop

```sh
npm run typecheck
npm test          # node:test: mock and stub clients, no network, no key
```
