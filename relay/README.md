# iwatch-muse relay

A tiny HTTP server between the watch and Claude. One runtime dependency (`@anthropic-ai/sdk`). Written in TypeScript and run directly by Node 22.18+ (built-in type stripping), so there's no build step.

## Run it

```sh
npm install
MOCK=1 npm start                    # canned replies, no key, no network
ANTHROPIC_API_KEY=sk-... npm start   # real replies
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

Errors come back as `{ "error": "..." }` with 400 (bad body), 401 (wrong secret), 413 (too long), 502/503 (upstream trouble) or 500. The watch shows the error text.

The relay cleans `history` before it calls Claude. It keeps only `user`/`assistant` turns, merges repeats, starts on a user turn and ends on an assistant turn, and caps lengths. `GET /health` returns `{ "ok": true }`.

## Settings (environment)

| Variable | Default | Notes |
|---|---|---|
| `ANTHROPIC_API_KEY` | | required unless `MOCK=1` |
| `MODEL` | `claude-haiku-5-5` | |
| `EFFORT` | `low` | `low`, `medium` or `high`. `output_config.effort` is sent with every request; if you point `MODEL` at an older model that doesn't support effort, remove it in `src/relay.ts`. |
| `MAX_TOKENS` | `1024` | Claude Haiku 5.5 thinks by default and thinking counts against this cap, so keep headroom even though replies are short. |
| `MOCK` | | `1` = canned replies |
| `MUSE_SECRET` | | if set, requests must carry the same value in `X-Muse-Secret` (compared in constant time) |
| `PORT` / `HOST` | `8787` / `0.0.0.0` | |

The system prompt (in `src/relay.ts`) asks for one or two short spoken sentences with no markdown. The relay also strips stray markdown characters before replying. It returns a canned line if Claude refuses or returns no text.

## Reaching it from the watch

Same Wi-Fi, LAN IP, Debug build. See the root [README](../README.md#reaching-the-relay-from-the-watch) for the ATS details. Plain HTTP works only in Debug builds. For anything beyond your home network, put the relay behind HTTPS and set `MUSE_SECRET`.

## Develop

```sh
npm run typecheck
npm test          # node:test, uses the mock replier, no network
```
