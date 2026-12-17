import 'dart:convert';
import 'dart:typed_data';

/// Canonical JSON protocol message type identifiers.
abstract final class MessageTypes {
  // Pairing & Session Auth
  static const String pairRequest = 'pair.request';
  static const String pairResponse = 'pair.response';
  static const String pairHello = 'pair.hello';
  static const String pairUnpair = 'pair.unpair';

  // File Transfer
  static const String fileOffer = 'file.offer';
  static const String fileAccept = 'file.accept';
  static const String fileReject = 'file.reject';
  static const String fileCancel = 'file.cancel';
  static const String fileComplete = 'file.complete';

  // Remote Input
  static const String inputPointerMove = 'input.pointerMove';
  static const String inputPointerClick = 'input.pointerClick';
  static const String inputScroll = 'input.scroll';
  static const String inputKeyEvent = 'input.keyEvent';
  static const String inputText = 'input.text';

  // Sync & Device Controls
  static const String clipboardUpdate = 'clipboard.update';
  static const String mediaCommand = 'media.command';
  static const String deviceBrightness = 'device.brightness';
  static const String deviceVolume = 'device.volume';
  static const String notificationPush = 'notification.push';

  // Screen Mirroring & Android ADB
  static const String mirrorOffer = 'mirror.offer';
  static const String mirrorStart = 'mirror.start';
  static const String mirrorStop = 'mirror.stop';

  // Connection Health
  static const String ping = 'system.ping';
  static const String pong = 'system.pong';
}

/// JSON envelope carried inside `FrameType.json` frames.
class ProtocolMessage {
  const ProtocolMessage({
    required this.id,
    required this.type,
    required this.timestampMs,
    required this.payload,
  });

  final String id;
  final String type;
  final int timestampMs;
  final Map<String, dynamic> payload;

  Map<String, dynamic> toJson() => {
        'id': id,
        'type': type,
        'ts': timestampMs,
        'payload': payload,
      };

  Uint8List encodeUtf8() => utf8.encode(jsonEncode(toJson()));

  static ProtocolMessage decodeUtf8(Uint8List bytes) {
    final decoded = jsonDecode(utf8.decode(bytes));
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('Protocol message must be a JSON object.');
    }
    return fromJson(decoded);
  }

  static ProtocolMessage fromJson(Map<String, dynamic> decoded) {
    final id = decoded['id'];
    final type = decoded['type'];
    final ts = decoded['ts'];
    final payload = decoded['payload'];

    if (id is! String || type is! String || ts is! int) {
      throw const FormatException('Protocol message missing id, type, or ts.');
    }

    return ProtocolMessage(
      id: id,
      type: type,
      timestampMs: ts,
      payload: payload is Map<String, dynamic> ? payload : const {},
    );
  }
}

/// High-throughput binary chunk format carried inside `FrameType.binary` frames:
/// `[16B transferId][8B uint64 big-endian offset][chunk bytes]`.
class BinaryFileChunk {
  const BinaryFileChunk({
    required this.transferId,
    required this.offset,
    required this.data,
  });

  static const int headerSize = 24;

  final String transferId;
  final int offset;
  final Uint8List data;

  Uint8List encode() {
    final idBytes = _uuidToBytes(transferId);
    final result = Uint8List(headerSize + data.length);
    result.setRange(0, 16, idBytes);
    ByteData.sublistView(result, 16, 24).setUint64(0, offset, Endian.big);
    result.setRange(headerSize, result.length, data);
    return result;
  }

  static BinaryFileChunk decode(Uint8List framePayload) {
    if (framePayload.length < headerSize) {
      throw FormatException(
        'BinaryFileChunk requires at least $headerSize bytes, got ${framePayload.length}.',
      );
    }
    final id = _bytesToUuid(framePayload.sublist(0, 16));
    final offset = ByteData.sublistView(framePayload, 16, 24).getUint64(0, Endian.big);
    final data = Uint8List.fromList(framePayload.sublist(headerSize));
    return BinaryFileChunk(transferId: id, offset: offset, data: data);
  }

  static Uint8List _uuidToBytes(String uuid) {
    final hex = uuid.replaceAll('-', '');
    if (hex.length != 32) {
      throw FormatException('Expected 32-hex-char UUID for transferId, got "$uuid".');
    }
    final bytes = Uint8List(16);
    for (var i = 0; i < 16; i++) {
      bytes[i] = int.parse(hex.substring(i * 2, i * 2 + 2), radix: 16);
    }
    return bytes;
  }

  static String _bytesToUuid(List<int> bytes) {
    final hex = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-'
        '${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20, 32)}';
  }
}

/// Video codec identifier inside `FrameType.video` frames.
enum VideoCodecKind {
  jpeg(1),
  h264(2);

  const VideoCodecKind(this.wireCode);

  final int wireCode;

  static VideoCodecKind fromWireCode(int code) {
    for (final value in VideoCodecKind.values) {
      if (value.wireCode == code) return value;
    }
    throw FormatException('Unsupported video codec code: $code');
  }
}

/// Encoded screen mirror frame carried inside `FrameType.video` (`0x03`) frames:
/// `[8B uint64 timestampMs][2B uint16 width][2B uint16 height][1B codec][payload]`.
class ScreenVideoFrame {
  const ScreenVideoFrame({
    required this.timestampMs,
    required this.width,
    required this.height,
    required this.codec,
    required this.bytes,
  });

  static const int headerSize = 13;

  final int timestampMs;
  final int width;
  final int height;
  final VideoCodecKind codec;
  final Uint8List bytes;

  Uint8List encode() {
    final result = Uint8List(headerSize + bytes.length);
    final header = ByteData.sublistView(result, 0, headerSize);
    header.setUint64(0, timestampMs, Endian.big);
    header.setUint16(8, width, Endian.big);
    header.setUint16(10, height, Endian.big);
    header.setUint8(12, codec.wireCode);
    result.setRange(headerSize, result.length, bytes);
    return result;
  }

  static ScreenVideoFrame decode(Uint8List framePayload) {
    if (framePayload.length < headerSize) {
      throw FormatException(
        'ScreenVideoFrame requires at least $headerSize bytes, got ${framePayload.length}.',
      );
    }
    final header = ByteData.sublistView(framePayload, 0, headerSize);
    final timestampMs = header.getUint64(0, Endian.big);
    final width = header.getUint16(8, Endian.big);
    final height = header.getUint16(10, Endian.big);
    final codec = VideoCodecKind.fromWireCode(header.getUint8(12));
    final bytes = Uint8List.fromList(framePayload.sublist(headerSize));
    return ScreenVideoFrame(
      timestampMs: timestampMs,
      width: width,
      height: height,
      codec: codec,
      bytes: bytes,
    );
  }
}
