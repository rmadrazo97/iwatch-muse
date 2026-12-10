# iwatch-muse

An open-source AI voice assistant for old Apple Watches, starting with the **Series 3** (watchOS 8).

Press, speak, and get an answer read aloud on your wrist, plus a few big control buttons. The watch stays a thin client: it captures your voice, sends it over HTTPS to a small relay server you run, and plays back the reply. All the intelligence lives on the relay, so the watch never needs updating.

> Status: early setup. Nothing to install yet.

## Why

Apple Watch Series 3 is stuck on watchOS 8 and no current AI app supports it. This project gives old watches a second life as a personal AI pendant or control panel, installed directly from Xcode (no App Store).

## Plan

- **Watch app**: watch-only SwiftUI app, minimum watchOS 8.0, 32-bit `armv7k` build for Series 3.
  - Voice in: system dictation, or audio recorded and transcribed on the relay.
  - Voice out: `AVSpeechSynthesizer`, plus the reply as text and a haptic tap.
  - Networking: plain HTTPS (`URLSession`); streamed replies via `URLSession.bytes`.
- **Relay**: a small server that holds your API key, calls the AI model, and returns short replies the watch can speak.
- **Shortcut fallback**: a no-code Apple Shortcut (Dictate → relay → Speak) for quick testing.

## Requirements (expected)

- Apple Watch Series 3 on watchOS 8.8.2
- An iPhone that can pair with it (likely iOS 16 or earlier)
- A Mac on macOS 26 with **Xcode 26.x** (Xcode 27 can't target watchOS 8 or `armv7k`)
- A free Apple Account (reinstall every 7 days) or the paid Apple Developer Program

## License

TBD.
