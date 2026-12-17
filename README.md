# Control

An offline-first, local-network ("no cloud, no Internet after install") cross-device bridge connecting **Windows, macOS, Linux, Android, and iOS**.

## Features (Planned & Scaffolded)
1. **LAN Discovery & QR/PIN Pairing** — UDP broadcast + mDNS service discovery with mutual fingerprint verification and TLS transport.
2. **Chunked File Transfer** — High-throughput length-prefixed binary transfer over the local network with resume offsets.
3. **Remote Input (Phone → PC)** — Trackpad gestures, clicks, scrolling, and keyboard forwarding to Desktop receivers (`SendInput`, `CGEventPost`, `uinput`).
4. **Clipboard, Media & Device Sync** — Local clipboard sharing, media transport controls, volume/brightness sync, and Android notification forwarding.
5. **Screen Mirroring & Android ADB Control** — Android `MediaProjection` / `scrcpy` bridge (iOS stays mirror-only due to stock OS constraints).

## Documentation
- [Architecture & Platform Matrix](docs/ARCHITECTURE.md)
- [Local Wire Protocol v1](docs/PROTOCOL.md)
- [Implementation Roadmap](docs/ROADMAP.md)
- [Initial Platform Research](research/chatgpt.md)

## Quick Start

> **Note:** On WSL2/Linux, install `unzip` (and Linux desktop build deps if targeting Linux desktop) before running Flutter for the first time:
> ```bash
> sudo apt-get update && sudo apt-get install -y unzip clang cmake ninja-build pkg-config libgtk-3-dev
> export PATH="/home/jpan/flutter/bin:$PATH"
> ```

1. Generate native platform runners (`android/`, `ios/`, `windows/`, `macos/`, `linux/`):
   ```bash
   flutter create . --project-name control --platforms=android,ios,windows,macos,linux
   ```
   *(Say no / keep existing `lib/`, `test/`, and `pubspec.yaml` if prompted, or commit first with `git` so you can review diffs.)*
2. Fetch dependencies and run tests:
   ```bash
   flutter pub get
   flutter analyze
   flutter test
   ```
