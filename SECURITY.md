# Security

iwatch-muse is a hobby proof of concept. It has no hosted service: everyone runs their own relay with their own Anthropic API key.

## Reporting a problem

Please don't put details of a vulnerability in a public issue. Open an issue titled "Security contact" with no details, and the maintainer will reply with a private way to send them. If GitHub's private vulnerability reporting is enabled on this repository (Security tab, "Report a vulnerability"), use that instead.

Useful things to include: what an attacker can do, the steps to reproduce it, and the commit you tested.

## Keeping your own setup safe

- **Never commit `relay/.env`.** It holds your `ANTHROPIC_API_KEY` and `PIP_SECRET`. It is in `.gitignore`; keep it there. Put real values only in `.env` or your shell environment, never in code, docs, screenshots, issues or a LaunchAgent plist.
- **Keep the relay local unless you need the watch to reach it.** It listens on `127.0.0.1` by default. If you set `HOST=0.0.0.0` for a real watch, also set a long random `PIP_SECRET` (`openssl rand -hex 16`); the relay refuses to start on the network without one unless you set `ALLOW_OPEN=1`.
- **Plain HTTP is readable on your Wi-Fi.** Questions, replies and the shared secret travel unencrypted between the watch and the relay. Use it only on a network you trust, or put the relay behind HTTPS.
- **Signing files stay local.** Provisioning profiles, certificates and keys (`*.mobileprovision`, `*.p12`, `*.p8`, `*.pem`, `*.key`) are git-ignored. Set your Apple team in Xcode locally and don't commit it.

## If a key leaks

1. **Revoke it right away** in the Anthropic Console (Settings → API keys), create a new one, and put the new key in `relay/.env`. Then restart the relay.
2. If `PIP_SECRET` (or the old `MUSE_SECRET`) leaked, pick a new one and enter it on the watch too.
3. Check your Anthropic usage for calls you didn't make.
4. If the key was committed, removing it in a new commit is not enough: it stays in the git history and in any fork or clone. Rotating the key is what protects you. Rewriting history (for example with `git filter-repo`) is optional cleanup after that, and needs a force-push.
