# Control — Implementation Roadmap

## Milestone 1: Discovery, Pairing & Secure Session (MVP Foundation)
- [x] Local UDP broadcast + mDNS/Bonjour service advertising & browsing
- [x] Device identity certificate generation & SHA-256 fingerprint display
- [x] QR code & 6-digit PIN pairing flow + trusted device persistence
- [x] Length-prefixed TLS 1.3 transport client/server + protocol codec tests
- [x] Network diagnostics (detect AP isolation / local network permission state)

## Milestone 2: Chunked LAN File Transfer
- [x] Multi-file picker & sender UI (`file_picker` + manual path fallback)
- [x] Chunked binary stream sender/receiver with pause, cancel, and resume offset
- [x] SHA-256 integrity verification on completion
- [x] OS save directory resolution (Downloads / App Documents with path-traversal sanitization)
- [ ] Desktop drag-and-drop dropzone & iOS `UIDocumentPicker` export integration

## Milestone 3: Remote Input (Phone as Trackpad/Keyboard)
- [x] Multi-touch trackpad gesture recognizer (move, tap, double-tap, drag lock, 2-finger scroll)
- [x] Virtual keyboard & shortcut bar (`Ctrl`/`Cmd`/`Alt`/`Shift`, `Esc`, `Tab`, `Enter`, arrow keys)
- [x] Native desktop receivers:
  - Windows (`SendInput`)
  - macOS (`CGEvent`)
  - Linux (`XTest` / X11)

## Milestone 4: Clipboard, Media, Volume & Notifications
- [x] Opt-in clipboard sync channel (manual push + deduplicated auto-sync)
- [x] Media playback controls (`play/pause/next/previous/stop/mute`) and volume/brightness sliders
- [x] Android `NotificationListenerService` forwarding to desktop

## Milestone 5: Screen Mirroring & Android ADB Control
- [x] Frame-multiplexed `ScreenVideoFrame` (`0x03`) stream & Desktop mirror viewer
- [x] Desktop `scrcpy`/ADB bridge for wireless connect and low-latency Android control
- [x] Android `MediaProjection` consent launch & iOS AirPlay / ReplayKit mirror-only guidance

## Cross-Platform Verification Matrix
- Same-router LAN (Windows ↔ Android, macOS ↔ Android, Linux ↔ Android, Desktop ↔ iOS)
- Phone Wi-Fi hotspot mode (bypassing router AP isolation)
- Foreground/background lifecycle tests on iOS and Android OEM battery-saver profiles
- Security verification: reject unpaired clients, mismatched PINs, and modified certificates
