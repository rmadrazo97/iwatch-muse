# iwatch-muse

An open-source AI voice assistant for old Apple Watches, starting with the **Series 3** (watchOS 8).

The character *is* the interface. A small animated blob lives on your watch face. You tap it and talk, and it listens, thinks and answers out loud. The watch stays a thin client: it records your voice, sends it to a small relay server you run (which turns it into text locally and asks Claude), and speaks the reply. All the intelligence lives on the relay, so the watch never needs updating.

> Status: **proof of concept.** It builds and runs in the watchOS simulator. A real Series 3 build needs Xcode 26.x (see [Building](#building-the-watch-app)).

| idle | listening | thinking | speaking | error |
|---|---|---|---|---|
| ![idle](docs/screenshots/state-idle.png) | ![listening](docs/screenshots/state-listening.png) | ![thinking](docs/screenshots/state-thinking.png) | ![speaking](docs/screenshots/state-speaking.png) | ![error](docs/screenshots/state-error.png) |

| tap and talk → spoken question answered | long press → system input sheet | a live reply from the relay | no dictation sheet → text field |
|---|---|---|---|
| ![voice reply](docs/screenshots/voice-reply.png) | ![input sheet](docs/screenshots/input-sheet.png) | ![reply](docs/screenshots/reply.png) | ![fallback](docs/screenshots/text-field-fallback.png) |

Screenshots are from the watchOS 27.2 simulator (Apple Watch SE, 40mm).

iwatch-muse is a standalone project. It doesn't use or connect to any other company's assistant, gadget SDK or account. The only backend is the relay in this repo, which calls the Claude API.

## Why

Apple Watch Series 3 is stuck on watchOS 8 and no current AI app supports it. This project gives old watches a second life as a personal AI pendant, installed directly from Xcode (no App Store).

## What's in the POC

```
WatchApp/   watch-only SwiftUI app (XcodeGen project.yml + generated Muse.xcodeproj)
relay/      tiny Node/TypeScript server: POST /ask -> Claude -> { reply }
docs/       screenshots
```

### Pets

On first launch you pick one of **8 original pets** (swipe, or turn the Digital Crown) and give it a name. The field opens dictation, scribble or the keyboard, and the pet's own name is suggested. You can rename it or change pets in Settings.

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

| pick a pet | name it | home | it talks like itself |
|---|---|---|---|
| ![picker](docs/screenshots/pet-picker.png) | ![naming](docs/screenshots/pet-naming.png) | ![home](docs/screenshots/pet-main.png) | ![reply](docs/screenshots/pet-reply.png) |

**Spin your pet** with the Digital Crown (or drag sideways), from "Spin <name>" under the character:

![Luna's turntable: front, three-quarter, side, back, other side, other three-quarter](docs/screenshots/pet-spin.png)

- **Personality:** each pet has one, and the relay puts it into Claude's system prompt together with the name you chose, so each pet talks like itself.
- **Voice:** each pet has its own relay voice, unless you pick another in Settings.
- **Art:** each pet has a front still and a six-view turntable, cut from AI-generated (Gemini) original concepts in [`docs/concepts`](docs/concepts/README.md) by [`scripts/make_pet_art.py`](scripts/make_pet_art.py). For now every state shows the front still with a light scale and bob (breathing when idle, perking up when listening, a sway when thinking, a squash on each spoken word, a droop on errors). Real breathing, blinking and talking frames come later from AI video or 3D.
- **Sizes:** stills are 256 px JPEGs on pure black, about 10 KB each; a pet's pack is about 60–75 KB (about 1.5 MB once decoded), and the picker loads 160 px thumbnails of about 5 KB, only while it is open.
- **Manifest:** the pets are described in [`relay/pets/pets.json`](relay/pets/pets.json) (format in the [relay README](relay/README.md#pets)).
- **Keeping the watch light:** the watch stores only the chosen pet's art pack, downloaded from the relay and cached. With no pack, or offline, it draws the SwiftUI blob below in the pet's colours.

### The character

An original design: a soft jelly blob with a round face, drawn only with SwiftUI shapes (no image assets). It's the offline fallback for every pet, in that pet's colours (Pip is the mint one): it shows until the pet's pack has been downloaded, and in the picker when the relay can't be reached.

| State | What it does |
|---|---|
| idle | breathes gently, sways and blinks every few seconds |
| listening | eyes go wide, mouth makes a little "o", sound rings ripple out |
| thinking | eyes look up to the side, three dots circle over its head |
| speaking | bounces, and the mouth opens on each word the voice speaks |
| error | turns grey, frowns, shivers and gets a drop of sweat |

On the charger it shows a lightning bolt and gives a little haptic tap.

### The loop

1. Tap the character and talk. Pip listens (the listening look, a haptic) and stops on its own after about 1.5 s of quiet, after 6 s if you say nothing, or at 20 s. Tap again to send early.
2. The watch records a small AAC file (mono, 16 kHz, about 3 KB per second) and sends it to `POST {relayURL}/ask-audio` together with the conversation history.
3. The relay turns the recording into text with a local open-source engine (Parakeet on Apple Silicon, whisper.cpp elsewhere). It asks Claude (`claude-haiku-5-5` by default) for a reply of one or two short sentences, and speaks the reply with a natural local voice (Kokoro). It returns `{ "transcript", "reply", "audio" }`. The watch shows "You: …" with what it heard.
4. The watch plays the reply clip with `AVAudioPlayer`, and Pip's mouth follows the loudness. It shows the reply under the character and taps your wrist. If there's no clip (other languages, no TTS on the relay, or **Watch voice** picked in Settings), it speaks with `AVSpeechSynthesizer` instead. Long replies use a smaller font and scroll with the Digital Crown.

Typing is the fallback: **long-press** the character for the system dictation/scribble sheet, or tap the **Ask Pip…** field. Those send text to `POST {relayURL}/ask` and get the same reply and audio. If microphone access is denied, a tap opens the same sheet.

Settings → **Voice** lists the relay's voices (Heart, warm, is the default). **Test voice** plays a preview, and **Watch voice** chooses the on-device voice used as the fallback.

### watchOS 8 choices

The app targets **watchOS 8.0** and only uses APIs that exist there. Each deliberate choice is marked in the code with a `// watchOS8:` comment:

- `NavigationView`, not `NavigationStack` (watchOS 9).
- `ObservableObject` + `@Published`, not the `@Observable` macro (watchOS 10).
- Voice through `AVAudioRecorder` with metering and `AVAudioSession.requestRecordPermission` (watchOS 4+), not `AVAudioApplication` (watchOS 10). `SFSpeechRecognizer` doesn't exist on watchOS, so speech-to-text runs on the relay.
- System dictation through `WKExtension…presentTextInputController` (long press) with a `TextField` fallback.
- Reply audio through `AVAudioPlayer` with metering (watchOS 3+), with `AVSpeechSynthesizer` as the fallback.
- Plain HTTPS request/response via `URLSession`. No WebSockets: TN3135 only allows low-level networking on watchOS for audio-streaming apps.
- `TimelineView(.animation(minimumInterval:paused:))` (watchOS 8) for the animation, capped at 20 fps for the Series 3.
- `WKExtension`, not `WKApplication`. No WidgetKit complications (watchOS 9).
- `Locale.languageCode` (its replacement is watchOS 9+).

The sources are type-checked with `swiftc -typecheck` against `arm64-apple-watchos8.0-simulator`, `arm64_32-apple-watchos8.0` and `armv7k-apple-watchos8.0`, which flags any API newer than watchOS 8. For example, a `NavigationStack` canary fails with "only available in watchOS 9.0 or newer". This checks types and availability only; it doesn't generate `armv7k` code.

## Requirements

- Apple Watch Series 3 on watchOS 8.8.x, paired to an iPhone (iOS 16 or earlier)
- A Mac with **Xcode 26.x** for the device build (Xcode 27 can't target watchOS 8 or `armv7k`)
- [XcodeGen](https://github.com/yonaskolb/XcodeGen) if you change `project.yml` (`brew install xcodegen`)
- Node.js 22.18 or newer for the relay
- A free Apple Account (reinstall every 7 days) or the paid Apple Developer Program

## Building the watch app

The generated `WatchApp/Muse.xcodeproj` is committed. If you edit `WatchApp/project.yml`, regenerate it:

```sh
cd WatchApp
xcodegen generate
```

### On a Series 3 (Xcode 26.x)

1. Open `WatchApp/Muse.xcodeproj` in Xcode 26.x.
2. In the **Muse** target, under *Signing & Capabilities*, pick your team. Change the bundle identifier if Xcode says it's taken.
3. Plug in the iPhone the watch is paired with, unlock both, and enable Developer Mode on the watch if it asks (Settings → Privacy & Security).
4. Choose the watch as the run destination and press Run. The first install can take several minutes over the phone.
5. On the watch, open **Muse** → scroll down → **Settings**, and set the relay URL (see below).

The project leaves `ARCHS` at Xcode's standard value. With the 8.0 target, Xcode 27 tries to build `armv7k` and refuses ("The armv7k architecture is deprecated"), which suggests the standard value includes `armv7k` for watchOS 8 targets. This is unverified on Xcode 26. If the Xcode 26 build has no `armv7k` slice (`lipo -archs` on the app binary), add it under *Build Settings → Architectures*.

### In the simulator (any recent Xcode)

Xcode 27 only accepts watchOS 9.0+, so override the deployment target on the command line. Don't change it in `project.yml`:

```sh
cd WatchApp
xcodebuild -project Muse.xcodeproj -scheme Muse -sdk watchsimulator \
  -derivedDataPath build WATCHOS_DEPLOYMENT_TARGET=9.0 build
```

Or set *Minimum Deployments* to 9.0 locally in Xcode and don't commit that change.

Useful launch arguments (Xcode → Scheme → Run → Arguments, or `xcrun simctl launch … -pinState thinking`):

| Argument | Effect |
|---|---|
| `-pinState idle\|listening\|thinking\|speaking\|error` | freeze the character in one state (for screenshots and design work) |
| `-demoReply "…"`, `-demoHeard "…"` | sample texts shown with `-pinState` |
| `-relayURL http://…` | override the relay URL without opening Settings |
| `-autoAsk "hello"` | Debug builds only: send one question at launch |
| `-autoListen YES` | Debug builds only: act as if the character was tapped at launch (starts recording) |
| `-autoDictate YES` | Debug builds only: act as if the character was long-pressed at launch (system input sheet) |
| `-demoPetPage 4`, `-demoChoosePet coco`, `-demoPetName "Sparky"` | Debug builds only: drive the first-run pet picker without taps |
| `-demoSpin 2` | Debug builds only: open the spin screen on that turntable view (simctl can't turn the crown) |
| `-forceTextFieldFallback YES` | Debug builds only: behave as if the dictation sheet can't be presented, to test the text-field fallback |

## Running the relay

```sh
cd relay
npm install
MOCK=1 npm start                       # canned replies, no API key needed
export MUSE_SECRET=$(openssl rand -hex 16); echo "$MUSE_SECRET"   # enter this in the watch's Settings
ANTHROPIC_API_KEY=sk-... npm start                                  # real replies from Claude
```

The relay prints the URL to put in the watch's Settings, e.g. `http://192.168.1.20:8787`. Voice questions need a local speech-to-text engine: Parakeet (Apple Silicon) or whisper.cpp, plus ffmpeg. Setup, measurements, options and the shared secret are in [relay/README.md](relay/README.md#speech-to-text).

### Reaching the relay from the watch

- Put the Mac (or whatever runs the relay) and the watch/iPhone on the **same Wi-Fi**.
- Use the Mac's **LAN IP**, not `localhost`. The relay listens on `0.0.0.0:8787` and logs the LAN address at startup.
- **HTTPS and ATS.** App Transport Security blocks plain HTTP to *hostnames* by default. The **Debug** configuration merges `WatchApp/Config/Info-Debug.plist`, which sets `NSAllowsLocalNetworking`, so Debug builds can also use local names such as `http://my-mac.local:8787`. Release builds have no exception and need `https://` for any hostname, e.g. behind a reverse proxy or a tunnel such as Cloudflare Tunnel or Tailscale Funnel.
- **Bare IP addresses are not covered by ATS.** In the watchOS 27.2 simulator, a **Release** build also reached `http://<LAN IP>:8787`. This hasn't been checked on watchOS 8. Plain HTTP means anyone on the same Wi-Fi can read the questions, the replies and the shared secret, so use it only on a network you trust.
- **Shared secret.** A real (non-mock) relay refuses to start on the network without `MUSE_SECRET`, unless you set `HOST=127.0.0.1` or `ALLOW_OPEN=1`. Enter the same value in the watch's Settings.
- **Keep your wrist up** while Pip is thinking. watchOS suspends the app when the wrist goes down; the request is then dropped and Pip says "Lost connection. Try again."

## Not verified yet

- Install and run on a real Series 3 (watchOS 8.8.x, `armv7k`): no Xcode 26 on the build Mac.
- Recording on a real watch. In the watchOS 27.2 simulator the microphone recorded from the Mac's mic, and a spoken question ("What is the capital of Japan?") came back transcribed and answered. Microphone quality, the silence thresholds and the permission prompt on a Series 3 with watchOS 8 are untested.
- The dictation sheet opened from a long press on watchOS 8. On the watchOS 27.2 simulator the tap opens the system input sheet; dictation itself isn't available there. If `visibleInterfaceController` is nil on watchOS 8, the status line points at the **Ask Pip…** field instead. That field path hasn't been driven by hand yet.
- That the single-target watch-only app shape (`WKApplication` + `WKWatchOnly`) installs and launches on watchOS 8.
- Speaker playback of app audio (the relay's voice clip through `AVAudioPlayer`) on a real Series 3 with watchOS 8. In the simulator the clip plays through the Mac. Also unverified: speech volume and quality through the Series 3 speaker, and which on-device voices watchOS 8 offers.
- Real Claude replies have only been exercised from the Mac simulator and with `curl`, not from a watch on Wi-Fi.

## License

TBD.
