# Control — Local Wire Protocol Specification (v1)

## 1. Discovery Layer (LAN)

- **mDNS / Bonjour Service Type**: `_control-bridge._tcp.local.`
- **UDP Multicast/Broadcast Fallback**: Port `45820`
- **Discovery Beacon Payload (UTF-8 JSON)**:

```json
{
  "protocolVersion": 1,
  "deviceId": "uuid-v4",
  "deviceName": "Workstation",
  "platform": "windows",
  "tcpPort": 45821,
  "certFingerprint": "sha256:...",
  "capabilities": [
    "fileTransfer",
    "inputReceiver",
    "clipboardSync",
    "mediaControl"
  ]
}
```

## 2. Pairing QR Payload

```json
{
  "v": 1,
  "id": "uuid-v4",
  "name": "Workstation",
  "addrs": ["192.168.1.42"],
  "port": 45821,
  "fp": "sha256:...",
  "pin": "492817"
}
```

## 3. Session Framing (TCP + TLS 1.3)

Every message on the TLS stream uses a length-prefixed frame:

```text
+-------------------+-------------------+------------------------------+
| Length (4B uint32)| Type (1B uint8)   | Payload (UTF-8 JSON or raw)  |
| big-endian        | 0x01=JSON,0x02=BIN| (Length - 1) bytes           |
|                   | 0x03=VIDEO        |                              |
+-------------------+-------------------+------------------------------+
```

- `0x01` (Control/JSON): UTF-8 JSON envelope (`id`, `type`, `timestampMs`, `payload`).
- `0x02` (Binary Chunk): High-throughput binary frames for file chunks (`[16B transferId][8B offset][chunk bytes]`).
- `0x03` (Video Frame): Screen mirror frames (`[8B timestampMs][2B width][2B height][1B codec: 1=jpeg, 2=h264][payload]`).

## 4. JSON Message Envelope

```json
{
  "id": "msg-uuid",
  "type": "input.pointerMove",
  "ts": 1734248000000,
  "payload": {
    "dx": 12.5,
    "dy": -4.0
  }
}
```

## 5. Message Types

### Handshake & Pairing
- `pair.request`: `{ "deviceId", "deviceName", "platform", "certFingerprint", "pinProof", "capabilities" }`
- `pair.response`: `{ "accepted": true, "deviceId", "certFingerprint", "capabilities" }`
- `pair.unpair`: `{ "deviceId" }`

### File Transfer
- `file.offer`: `{ "transferId", "fileName", "sizeBytes", "sha256", "mimeType", "chunkSize" }`
- `file.accept`: `{ "transferId", "resumeOffset": 0 }`
- `file.reject`: `{ "transferId", "reason" }`
- `file.complete`: `{ "transferId", "sha256" }`
- Binary `0x02` frames carry `[16B transferId][8B uint64 offset][chunk bytes]`.

### Remote Input (Phone ↔ PC)
- `input.pointerMove`: `{ "dx": number, "dy": number }`
- `input.pointerClick`: `{ "button": "left|right|middle", "action": "down|up|tap" }`
- `input.scroll`: `{ "dx": number, "dy": number }`
- `input.keyEvent`: `{ "key": string, "action": "down|up|press", "modifiers": ["ctrl","alt","shift","meta"] }`
- `input.text`: `{ "text": string }`

### Clipboard, Media & Device Controls
- `clipboard.update`: `{ "text": string, "originDeviceId": string }`
- `media.command`: `{ "action": "playPause|next|previous|stop|volumeUp|volumeDown|mute" }`
- `device.brightness`: `{ "level": 0.0..1.0 }`
- `device.volume`: `{ "level": 0.0..1.0 }`
- `notification.push`: `{ "appName", "title", "body", "timestampMs" }` (Android → PC)

### Screen Mirroring & Android ADB Control
- `mirror.offer`: `{ "codec": "h264", "width": 1080, "height": 2400, "fps": 60, "adbAvailable": bool }`
- `mirror.start` / `mirror.stop`: `{ "streamId": string }`
- Binary `0x02` frames with stream header carry encoded H.264 frames.
