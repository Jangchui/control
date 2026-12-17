# Control — Architecture & Platform Design

**Control** is an offline-first, local-network ("no cloud, no Internet after install") cross-device bridge connecting desktop PCs (Windows, macOS, Linux) and mobile devices (Android, iOS).

## 1. Design Principles

- **100% Local Network**: All discovery, pairing, control, file transfer, clipboard sync, and streaming stay on the LAN (Wi-Fi, hotspot, or Wi-Fi Direct). No cloud accounts or external servers.
- **Zero-Trust LAN**: The local Wi-Fi is treated as untrusted. All device-to-device sessions use mutual authentication (QR/PIN fingerprint verification) and TLS encryption.
- **Honest Platform Boundaries**: Each OS exposes only what its platform security model permits without jailbreaking/rooting. Unsupported capabilities degrade cleanly with clear UI indicators.
- **Single Shared Core + Native Bridges**: UI and protocol logic live in Flutter (Dart), while OS-specific capabilities (input injection, mDNS/Wi-Fi Direct, Android foreground/accessibility services, iOS local network/document APIs) sit behind clean platform channel contracts.

## 2. Platform Capability Matrix

| Feature | Windows / macOS / Linux (Desktop) | Android | iOS |
|---|---|---|---|
| **Discovery & Pairing** | UDP broadcast + mDNS/Bonjour + QR/PIN | NSD/mDNS + UDP + Wi-Fi Direct (`WifiP2pManager`) + QR/PIN | Bonjour (`NSBonjourServices`) + `MultipeerConnectivity` (foreground only) + QR/PIN |
| **Chunked LAN File Transfer** | Full send & receive over TLS sockets | Full send & receive via foreground service | Send & receive while foregrounded (`UIDocumentPicker` / Files integration) |
| **Phone → PC Trackpad & Keyboard** | Receiver: `SendInput` (Win), `CGEventPost` (macOS), `uinput`/portal (Linux) | Sender: touch/keyboard events | Sender: touch/keyboard events |
| **PC → Phone Control** | Controller UI / ADB bridge | Supported via ADB (`scrcpy`-style) or `AccessibilityService` (`dispatchGesture`) | **Unsupported** (blocked by stock iOS sandbox) |
| **Clipboard & Media Sync** | Read/write clipboard + media keys + system volume/brightness | Clipboard (foreground/service) + `MediaSession` + `NotificationListenerService` | Foreground clipboard share + `MPRemoteCommandCenter` / in-app controls only |
| **Screen Mirroring** | Viewer / sender | `MediaProjection` + H.264 stream or `scrcpy`/ADB | Mirroring only via AirPlay / ReplayKit (no remote input) |

## 3. Directory Layout

```text
/home/jpan/control/
├── analysis_options.yaml      # Strict Dart lints
├── pubspec.yaml               # Flutter app & dependencies
├── docs/
│   ├── ARCHITECTURE.md        # System design & platform bridges
│   ├── PROTOCOL.md            # LAN discovery, pairing & wire protocol
│   └── ROADMAP.md             # Milestone plan & test checklist
├── lib/
│   ├── main.dart              # App entry point & dependency wiring
│   ├── app.dart               # Material 3 shell & responsive navigation
│   ├── core/
│   │   ├── config/            # App constants & device identity info
│   │   ├── crypto/            # Pairing codes, key/fingerprint helpers
│   │   ├── discovery/         # Discovery service interface + UDP/mDNS stub
│   │   ├── models/            # Device, capability, pairing & transfer models
│   │   ├── protocol/          # Versioned JSON/binary message codec
│   │   └── transport/         # TLS/TCP session & framing layer
│   ├── features/
│   │   ├── devices/           # Discovery, device list & QR/PIN pairing UI
│   │   ├── files/             # Chunked LAN file transfer queue & controller
│   │   ├── input/             # Trackpad/keyboard sender & desktop receiver
│   │   ├── sync/              # Clipboard, media, volume & brightness sync
│   │   ├── mirroring/         # Screen mirror & Android ADB/scrcpy bridge
│   │   └── settings/          # Trusted devices, security & diagnostics
│   └── platform/
│       └── native_bridge.dart # Platform channel contract for OS APIs
├── research/
│   └── chatgpt.md             # Initial platform & ecosystem research
└── test/                      # Unit & widget tests
```

## 4. Security Architecture

1. **Identity**: Each installation generates a persistent Ed25519 / X.509 device identity keypair and short human-verifiable fingerprint.
2. **Pairing**:
   - Responder displays a QR payload (`deviceId`, `name`, `ip`, `port`, `fingerprint`, one-time `pairingToken`) and a 6-digit PIN fallback.
   - Initiator scans the QR code (or enters the PIN over a provisional TLS connection) and confirms matching fingerprints.
   - Both sides persist the peer's certificate fingerprint in a local trusted-devices store.
3. **Transport**: All post-discovery traffic uses TLS 1.3 over TCP with mutual certificate/fingerprint pinning. Unpaired peers cannot send control, clipboard, or file commands.
4. **Least Privilege**: Desktop input injection and Android accessibility/notification/debugging permissions remain explicit opt-in toggles.
