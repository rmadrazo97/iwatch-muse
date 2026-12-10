# iwatch-muse

**Pip: a little AI pet for the Apple Watch in your drawer.**

Pip (this repo is iwatch-muse) turns an old, unused Apple Watch into a tiny talking companion. You pick a pet, give it a name, tap it and talk. It listens, thinks and answers out loud in its own voice. It starts with the **Apple Watch Series 3 on watchOS 8**, a watch that no current AI app supports.

It's an original take on the "AI pet charm" idea (in the spirit of the Muse Charm). **Pip and iwatch-muse are an independent hobby project. They are not affiliated with, endorsed by or connected to Meta, Muse or any of their products in any way**, and they don't use any of their SDKs, services or accounts. The pets are original characters. The watch app is called **Pip**; the repository keeps its original name, and so does the bundle identifier (`io.github.rmadrazo97.iwatchmuse.watchkitapp`), so an installed copy keeps its data.

> **Status: proof of concept.** The app runs in the watchOS simulator. A real Series 3 build compiles with Xcode 26.6 (`armv7k`, `arm64_32`), but signing and installing on a watch haven't been done yet.

| pick a pet | name it | home | it talks like itself |
|---|---|---|---|
| ![Pet picker](docs/screenshots/pet-picker.png) | ![Naming a pet](docs/screenshots/pet-naming.png) | ![Luna on the home screen](docs/screenshots/pet-main.png) | ![Luna answering a question](docs/screenshots/pet-reply.png) |

**Spin your pet** with the Digital Crown:

![Luna's turntable: front, three-quarter, side, back, other side, other three-quarter](docs/screenshots/pet-spin.png)

Screenshots are from the watchOS 27.2 simulator (Apple Watch SE, 40 mm).

## Contents

- [Features](#features)
- [How it works](#how-it-works)
- [Requirements](#requirements)
- [Quick start (simulator)](#quick-start-simulator)
- [Building for a real Series 3](#building-for-a-real-series-3)
- [Running the relay](#running-the-relay)
- [Configuration](#configuration)
- [Costs and privacy](#costs-and-privacy)
- [Credits and third-party licenses](#credits-and-third-party-licenses)
- [Roadmap](#roadmap)
- [Security](#security)
- [License](#license)

## Features

- **8 original pets.** On first launch you swipe (or turn the Crown) through the picker, choose one and name it with dictation, scribble or the keyboard. You can rename it or switch pets later in Settings.
- **Push-to-talk voice.** Double-tap the pet (or press the green mic button) and talk; tap again to send. The watch records a small audio clip and sends it to the relay on your Mac, which transcribes it locally with **NVIDIA Parakeet** (or whisper.cpp).
- **Claude replies.** The relay asks Claude for a short, spoken-style answer, in the voice and personality of your pet and using the name you gave it.
- **A natural voice.** The relay speaks the reply with **Kokoro**, a small local text-to-speech model, and the watch plays it while the pet's mouth follows along. Each pet has its own voice. If there's no clip (other languages, or no voice set up), the watch uses its built-in voice.
- **Crown spin.** Turn the Digital Crown to spin your pet around on a six-view turntable.
- **Typing fallback.** Long-press the pet for the system dictation/scribble sheet, or use the text field.
- **Built for watchOS 8.** Only APIs that exist on watchOS 8 are used, and the animation is capped at 20 fps for the Series 3.
- **Works offline-ish.** Without the relay, each pet falls back to a SwiftUI-drawn jelly blob in its colours, and the watch tells you it can't reach the relay.
- **A menu and real Settings.** Hold the pet (or press ⋯) for Talk, History, My pet and Settings. Typing, the dictation/scribble sheet and one-tap quick prompts now live in Menu → Talk. Settings has a screen per topic: pet, voice (speed, text-only replies, a test phrase), replies (length, text size), feel (haptics, wrist raise, shake), quick prompts, connection (relay URL, a hidden secret, *Test connection*, app version) and reset.
- **History.** The last 20 questions and answers stay on the watch (text only). Tap one to read it, play it again or ask again.
- **A pet with moods.** It says hello when you open the app, bounces when you tap it, dozes off when you leave it alone, wakes up when you raise your wrist and gets dizzy when you shake it (shake is off by default).

| Pet | Colour | Personality | Voice |
|---|---|---|---|
| Pip | mint | cheerful and curious | Heart |
| Mochi | peach | sweet and cozy | Nicole |
| Luna | lilac | dreamy stargazer | Sky |
| Skye | sky blue | breezy adventurer | Emma |
| Sunny | sunshine yellow | upbeat cheerleader | Bella |
| Coco | coral pink | playful and cheeky | Puck |
| Tide | deep teal | calm and wise | Michael |
| Biscuit | cream | sleepy snuggler | George |

The offline blob and its states:

| idle | listening | thinking | speaking | error |
|---|---|---|---|---|
| ![idle](docs/screenshots/state-idle.png) | ![listening](docs/screenshots/state-listening.png) | ![thinking](docs/screenshots/state-thinking.png) | ![speaking](docs/screenshots/state-speaking.png) | ![error](docs/screenshots/state-error.png) |

## Using Pip

| home | talking | listening | can't reach the relay | dozing |
|---|---|---|---|---|
| ![Home: the pet, a mic button and a menu button](docs/screenshots/gui-home.png) | ![Talking: Stop and Repeat buttons above the reply](docs/screenshots/gui-speaking.png) | ![Listening: Send and Cancel](docs/screenshots/gui-listening.png) | ![Error: Retry and a shortcut to Settings › Connection](docs/screenshots/gui-error.png) | ![The pet dozing after a while](docs/screenshots/gui-sleepy.png) |

| Gesture or button | What it does |
|---|---|
| Tap the pet | a little bounce and a line; wakes it up. While listening, a tap sends. |
| Double-tap the pet, or 🎤 | start talking (tap again to send) |
| Hold the pet, or ⋯ | the menu |
| ⏹ / ↻ while it talks | stop / say it again |
| ✈︎ / ✕ while it listens | send now / cancel |
| ↻ / ⚙︎ when the relay can't be reached | retry the same question / open Settings › Connection |
| Digital Crown | scrolls a long reply; on the spin screen it turns the pet |

| menu | talk | history | my pet |
|---|---|---|---|
| ![Menu](docs/screenshots/gui-menu.png) | ![Talk: speak, dictate, type, quick prompts](docs/screenshots/gui-talk.png) | ![History](docs/screenshots/gui-history.png) | ![My pet: rename or change pet](docs/screenshots/gui-pet.png) |

Settings, one screen per topic:

| settings | voice | replies | feel |
|---|---|---|---|
| ![Settings](docs/screenshots/gui-settings.png) | ![Voice](docs/screenshots/gui-settings-voice.png) | ![Replies](docs/screenshots/gui-settings-replies.png) | ![Feel](docs/screenshots/gui-settings-feel.png) |

| quick prompts | connection | reset |
|---|---|---|
| ![Quick prompts](docs/screenshots/gui-settings-prompts.png) | ![Connection with Test connection](docs/screenshots/gui-settings-connection.png) | ![Reset](docs/screenshots/gui-settings-reset.png) |

Everything is saved on the watch. Voice speed and reply length travel with each question as optional `speed` and `length` fields, which older relays ignore. The shared secret is never shown: Settings only says whether one is set, and you can replace or remove it. *Test connection* calls `GET /health` for the round-trip time, then `GET /voices` to check the secret.

## How it works

```
 Apple Watch (watchOS 8)                Your Mac (Apple Silicon)                  Anthropic
┌──────────────────────┐   Wi-Fi    ┌──────────────────────────────┐   HTTPS   ┌───────────┐
│ SwiftUI app          │  HTTP/JSON │ relay (Node 24, TypeScript)  │   text    │ Claude    │
│  - records your voice├───────────►│  - Parakeet: audio → text    ├──────────►│ API       │
│  - plays the reply   │◄───────────┤  - Kokoro: reply → voice     │◄──────────┤           │
│  - pet art cache     │ reply+audio│  - serves the pet art packs  │   reply   └───────────┘
└──────────────────────┘            └──────────────────────────────┘
```

The watch is a thin client. It records an AAC clip (16 kHz mono, about 3 KB per second) and posts it to the relay, together with the recent conversation. The relay transcribes the clip on your Mac, asks Claude for a one- or two-sentence reply in your pet's personality, turns the reply into speech with Kokoro, and sends back `{ transcript, reply, audio }`. All the intelligence lives in the relay, so the watch app rarely needs updating.

```
WatchApp/   watch-only SwiftUI app (XcodeGen project.yml + generated Pip.xcodeproj)
relay/      the relay: Node/TypeScript server + Python speech worker (Parakeet, Kokoro)
relay/pets/ the pet catalog (pets.json) and art packs the watch downloads
docs/       screenshots, AI-generated concept art, the POC product doc
scripts/    make_pet_art.py: cuts the concept art into watch-sized stills
```

The relay's API, limits and engines are documented in [relay/README.md](relay/README.md).

## Requirements

- **A Mac with Apple Silicon** (M1 or later). The local speech models (Parakeet, Kokoro) run on MLX. On other machines the relay still works with whisper.cpp for speech-to-text and the watch's own voice.
- **Xcode.** Any recent Xcode for the simulator. For a real Series 3 you need **Xcode 26.x**, because Xcode 27 dropped watchOS 8 and the `armv7k` architecture.
- **Node.js 24** (22.18 or newer works) for the relay.
- **Python 3.12** in a virtual environment for the speech models (`uv` or `python3 -m venv`), plus `ffmpeg`.
- **An Anthropic API key** from the [Anthropic Console](https://console.anthropic.com/). It stays in `relay/.env` on your Mac.
- For a real watch: an **Apple Watch Series 3 on watchOS 8.8.x** paired to an iPhone, and a free Apple Account (apps expire after 7 days) or a paid Apple Developer Program membership.
- [XcodeGen](https://github.com/yonaskolb/XcodeGen) only if you change `WatchApp/project.yml` (`brew install xcodegen`).

## Quick start (simulator)

**1. Start the relay.** With `MOCK=1` it answers with canned replies and needs no API key:

```sh
cd relay
npm install
MOCK=1 npm start
```

For real replies and voice, set up the speech worker and your key (see [Running the relay](#running-the-relay)).

**2. Build and run the watch app** in the simulator. Xcode 27 only builds for watchOS 9.0+, so override the deployment target on the command line (don't change it in `project.yml`):

```sh
cd WatchApp
xcodebuild -project Pip.xcodeproj -scheme Pip -sdk watchsimulator \
  -derivedDataPath build WATCHOS_DEPLOYMENT_TARGET=9.0 build
```

Or open `WatchApp/Pip.xcodeproj` in Xcode, set *Minimum Deployments* to 9.0 locally (don't commit that), pick a watch simulator and press Run.

**3. Point the app at the relay.** In the app, hold the pet (or press ⋯), open **Settings → Connection** and set the relay URL to `http://127.0.0.1:8787` (the simulator shares your Mac's network). Or pass `-relayURL http://127.0.0.1:8787` as a launch argument.

Then pick a pet, name it, double-tap it and talk. In the simulator the microphone is your Mac's.

<details>
<summary>Launch arguments for testing and screenshots</summary>

Set them in Xcode (Scheme → Run → Arguments) or with `xcrun simctl launch <device> io.github.rmadrazo97.iwatchmuse.watchkitapp -pinState thinking`.

| Argument | Effect |
|---|---|
| `-pinState idle\|listening\|thinking\|speaking\|error` | freeze the character in one state |
| `-demoReply "…"`, `-demoHeard "…"` | sample texts shown with `-pinState` |
| `-relayURL http://…` | override the relay URL without opening Settings |
| `-autoAsk "hello"` | Debug builds only: send one question at launch |
| `-petId luna`, `-characterName Luna` | skip the picker with that pet and name (any saved setting can be overridden the same way) |
| `-demoScreen menu\|talk\|history\|pet\|settings\|settings.voice\|…` | Debug builds only: open that screen at launch (`settings.` + `pet`, `voice`, `replies`, `feel`, `prompts`, `connection` or `reset`) |
| `-demoHistory YES` | Debug builds only: fill an empty history with three sample chats |
| `-demoBubble "Hi!"`, `-demoSleepy YES` | a pet line under the pet (Debug builds only); the dozing look (with `-pinState idle`) |
| `-demoTestConnection YES` | Debug builds only: run *Test connection* when Settings → Connection opens |
| `-autoListen YES` | Debug builds only: start recording at launch, as if the pet was tapped |
| `-autoDictate YES` | Debug builds only: open the system input sheet at launch |
| `-demoPetPage 4`, `-demoChoosePet coco`, `-demoPetName "Sparky"` | Debug builds only: drive the first-run pet picker without taps |
| `-demoSpin 2` | Debug builds only: open the spin screen on that turntable view (`simctl` can't turn the crown) |
| `-forceTextFieldFallback YES` | Debug builds only: act as if the dictation sheet can't be shown |

</details>

## Building for a real Series 3

The Series 3 runs watchOS 8 on a 32-bit `armv7k` chip. Only **Xcode 26.x** can still build for it, and it can live next to a newer Xcode. Select it per command with `DEVELOPER_DIR` (adjust the path to wherever you installed Xcode 26):

```sh
cd WatchApp
DEVELOPER_DIR=/Applications/Xcode-26.6.app/Contents/Developer \
  xcodebuild -project Pip.xcodeproj -scheme Pip -sdk watchos -configuration Release \
  -derivedDataPath build-xc26 CODE_SIGNING_ALLOWED=NO build
lipo -archs build-xc26/Build/Products/Release-watchos/Pip.app/Pip   # armv7k arm64_32 arm64
```

**Current status:** this unsigned device build has been verified with Xcode 26.6 and contains the `armv7k` slice. **Signing and installing on a real watch haven't been done yet.** The expected steps are:

1. Open `WatchApp/Pip.xcodeproj` in Xcode 26.x.
2. In the **Pip** target → *Signing & Capabilities*, choose your own team. Change the bundle identifier if Xcode says it's taken. Don't commit your team ID.
3. Connect the iPhone the watch is paired with, unlock both, and turn on Developer Mode on the watch if asked.
4. Choose the watch as the run destination and press Run. The first install over the phone can take several minutes.
5. On the watch, open **Pip**, hold the pet (or press ⋯) and go to **Settings → Connection**. Enter the relay URL and shared secret (see below), then press *Test connection*.

A real watch reaches the relay over Wi-Fi, so the relay has to listen on your network (`HOST=0.0.0.0`) with a shared secret, and the watch uses your Mac's LAN address, such as `http://192.168.1.20:8787`. Debug builds allow plain HTTP to local hostnames (`NSAllowsLocalNetworking`); Release builds need `https://` for hostnames. Keep your wrist up while the pet is thinking: watchOS suspends the app when you lower it.

## Running the relay

### One-time setup

```sh
cd relay
npm install
cp .env.example .env        # then put your Anthropic API key in .env

# Local speech models (Apple Silicon): Parakeet + Kokoro in one Python venv
brew install ffmpeg
uv venv --python 3.12 .venv-speech            # or: python3 -m venv .venv-speech
uv pip install --python .venv-speech/bin/python -r speech/requirements.txt
```

The first start downloads about 2.7 GB of models into `relay/models/hf` (git-ignored).

### Start it

```sh
cd relay
node --env-file=.env src/server.ts
```

By default the relay listens on **`127.0.0.1:8787`**, which is enough for the simulator. For a real watch, set `HOST=0.0.0.0` and a `PIP_SECRET` in `.env` (`openssl rand -hex 16`) and enter the same secret in the watch's Settings. The relay refuses to listen on the network without a secret. It logs the URL to use on the watch at startup.

### Keep it running with a LaunchAgent (optional, macOS)

A LaunchAgent starts the relay when you log in and restarts it if it stops. Your key stays in `relay/.env` (read with `--env-file`); never put it in the plist.

Create `~/Library/LaunchAgents/com.example.iwatchmuse.relay.plist`, replacing `/path/to/iwatch-muse` and the Node path (`which node`):

```xml
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>com.example.iwatchmuse.relay</string>
  <key>ProgramArguments</key><array>
    <string>/opt/homebrew/bin/node</string><string>--env-file=.env</string><string>src/server.ts</string>
  </array>
  <key>WorkingDirectory</key><string>/path/to/iwatch-muse/relay</string>
  <key>EnvironmentVariables</key><dict>
    <key>PATH</key><string>/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin</string>
  </dict>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>ThrottleInterval</key><integer>10</integer>
  <key>StandardOutPath</key><string>/tmp/iwatchmuse-relay.log</string>
  <key>StandardErrorPath</key><string>/tmp/iwatchmuse-relay.log</string>
</dict></plist>
```

`PATH` must include `ffmpeg` (Homebrew's `bin`). Then:

```sh
# install and start
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.example.iwatchmuse.relay.plist
# restart after changing .env or updating the code
launchctl kickstart -k gui/$(id -u)/com.example.iwatchmuse.relay
# status and logs
launchctl print gui/$(id -u)/com.example.iwatchmuse.relay | grep -E 'state|pid'
tail -f /tmp/iwatchmuse-relay.log
# stop and remove
launchctl bootout gui/$(id -u)/com.example.iwatchmuse.relay
rm ~/Library/LaunchAgents/com.example.iwatchmuse.relay.plist
```

## Configuration

The relay reads its settings from the environment, usually `relay/.env` (copied from [`relay/.env.example`](relay/.env.example); `.env` is git-ignored and must never be committed). The main keys:

| Key | Default | What it does |
|---|---|---|
| `ANTHROPIC_API_KEY` | (none) | Your Anthropic API key. Required unless `MOCK=1`. |
| `PIP_SECRET` | (none) | Shared secret the watch sends as `X-Pip-Secret`. Required when `HOST` isn't loopback. The old names `MUSE_SECRET` and `X-Muse-Secret` still work for one release. |
| `HOST` | `127.0.0.1` | `0.0.0.0` to reach the relay from a watch on your Wi-Fi. |
| `PORT` | `8787` | |
| `MODEL` | `claude-haiku-5-5` | Claude model for replies. |
| `EFFORT` | `low` | `low`, `medium` or `high`. |
| `MAX_TOKENS` | `1024` | Includes the model's thinking. |
| `MAX_CONCURRENT` / `MAX_PER_MINUTE` | `4` / `30` | Abuse limits; extra requests get `429`. |
| `STT` | `auto` | Speech to text: `auto`, `parakeet`, `whisper` or `mock`. |
| `TTS` | `auto` | Reply voice: `auto`, `kokoro`, `none` or `mock`. |
| `KOKORO_VOICE` / `KOKORO_SPEED` | `af_heart` / `1.0` | Default voice and pace. |
| `MOCK` | off | `1` for canned replies with no key and no network. |
| `ALLOW_OPEN` | off | `1` to allow a network relay without a secret (not recommended). |

The full list is in [relay/README.md](relay/README.md#settings-environment). On the watch, **Settings** holds the relay URL and shared secret (under Connection), the reply voice and speed, reply length and text size, haptics and reactions, quick prompts and your pet.

## Costs and privacy

- **Your voice stays on your Mac.** The watch sends the recording only to your relay, which transcribes it locally and deletes it right after. No audio goes to Anthropic or anyone else.
- **Text goes to Anthropic.** The transcript, the recent conversation (up to 16 turns) and the pet's personality are sent to the Claude API to get a reply. Anthropic's [privacy policy](https://www.anthropic.com/legal/privacy) and terms apply.
- **You pay for the API calls.** Each question is one Claude request with a short reply on your own key. With the default `claude-haiku-5-5` and `EFFORT=low` it's a small amount per question, but check the [current pricing](https://www.anthropic.com/pricing) and set a spend limit in the Anthropic Console. Speech and voice are local and free.
- **The relay keeps no history.** It logs one line per request (path, status, timing) and never what you said or the reply. The conversation lives on the watch.
- **Plain HTTP on your Wi-Fi.** Between the watch and the relay, questions, replies and the shared secret are not encrypted. Use it on a network you trust, or put the relay behind HTTPS.

## Credits and third-party licenses

iwatch-muse uses these models and libraries. They are downloaded at setup time, not bundled in this repo.

| Component | Used for | License |
|---|---|---|
| [NVIDIA Parakeet TDT 0.6B v3](https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3) (MLX weights [`mlx-community/parakeet-tdt-0.6b-v3`](https://huggingface.co/mlx-community/parakeet-tdt-0.6b-v3)) | speech to text | **CC-BY-4.0** |
| [parakeet-mlx](https://github.com/senstella/parakeet-mlx) | running Parakeet on MLX | Apache-2.0 |
| [Kokoro-82M](https://huggingface.co/hexgrad/Kokoro-82M) by hexgrad (MLX weights `prince-canuma/Kokoro-82M`) | the pets' voices | Apache-2.0 |
| [mlx-audio](https://github.com/Blaizzy/mlx-audio) | running Kokoro on MLX | MIT |
| [whisper.cpp](https://github.com/ggml-org/whisper.cpp) and the Whisper `ggml` models | optional speech to text on any machine | MIT |
| [Anthropic TypeScript SDK](https://github.com/anthropics/anthropic-sdk-typescript) | calling Claude | MIT |
| [ffmpeg](https://ffmpeg.org/) | decoding and encoding audio (installed separately) | LGPL/GPL |

**Parakeet attribution (CC-BY-4.0):** speech recognition uses *Parakeet TDT 0.6B v3* by NVIDIA, licensed under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/). The model is used unmodified, converted to MLX by the mlx-community.

**Pet art:** the eight pets are original characters. Their concept art was generated with **Google Gemini** and approved by the project owner; see [docs/concepts](docs/concepts/README.md). [`scripts/make_pet_art.py`](scripts/make_pet_art.py) cuts it into the watch's stills. Claude is a product of Anthropic.

## Roadmap

- **Install and test on a real Series 3:** signing, installing, the microphone, speaker playback and the dictation sheet on watchOS 8.
- **3D pets:** real breathing, blinking and talking animation instead of a scaled still.
- HTTPS for the relay outside your home Wi-Fi.

<details>
<summary>What hasn't been verified on real hardware yet</summary>

- Installing and launching on a Series 3 (watchOS 8.8.x, `armv7k`), including the watch-only app shape (`WKApplication` + `WKWatchOnly`).
- Recording quality, the silence thresholds and the microphone permission prompt on a Series 3.
- The dictation sheet (Menu → Talk) on watchOS 8.
- The new controls by hand: double tap versus tap on the pet, the long press, haptics on and off, the wrist-raise greeting and the shake detector (accelerometer), and the Crown on long replies.
- Playing the relay's voice clip through the Series 3 speaker, and which on-device voices watchOS 8 offers.
- Real Claude replies from a watch on Wi-Fi (so far only from the simulator and `curl`).

</details>

<details>
<summary>watchOS 8 choices</summary>

The app targets watchOS 8.0. Each deliberate choice is marked in the code with a `// watchOS8:` comment:

- `NavigationView`, not `NavigationStack` (watchOS 9).
- `ObservableObject` + `@Published`, not the `@Observable` macro (watchOS 10).
- `AVAudioRecorder` with metering and `AVAudioSession.requestRecordPermission`, not `AVAudioApplication` (watchOS 10). `SFSpeechRecognizer` doesn't exist on watchOS, so speech-to-text runs on the relay.
- System dictation through `WKExtension…presentTextInputController` with a `TextField` fallback.
- Reply audio through `AVAudioPlayer`, with `AVSpeechSynthesizer` as the fallback.
- Plain HTTPS request/response with `URLSession`; no WebSockets (TN3135 limits low-level networking on watchOS).
- `TimelineView(.animation(minimumInterval:paused:))` for the animation, capped at 20 fps.
- `WKExtension`, not `WKApplication`. No WidgetKit complications (watchOS 9), and no ClockKit complication yet.
- Menus and Settings use `List`, `Form`, `Toggle`, `Picker`, `NavigationLink(isActive:)` and `NavigationLink(tag:selection:)`, `Button(role:)` and `alert(_:isPresented:actions:message:)` (watchOS 8). No `Stepper` (watchOS 9).
- Shake detection uses `CMMotionManager` accelerometer updates at 10 Hz, only while the home screen is up and the setting is on.

The sources are type-checked with `swiftc -typecheck` against `arm64-apple-watchos8.0-simulator`, `arm64_32-apple-watchos8.0` and `armv7k-apple-watchos8.0`, which flags any API newer than watchOS 8.

</details>

## Security

See [SECURITY.md](SECURITY.md) for how to report a problem and what to do if your API key leaks. In short: keep your key in `relay/.env`, never commit it, and keep the relay on `127.0.0.1` unless a real watch needs to reach it.

## License

[MIT](LICENSE), Copyright (c) 2026 rmadrazo97. The third-party models and libraries listed in [Credits](#credits-and-third-party-licenses) keep their own licenses; in particular, the Parakeet weights are CC-BY-4.0 and need the attribution above.
