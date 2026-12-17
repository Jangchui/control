import 'dart:typed_data';

import '../config/app_config.dart';

/// Wire frame kinds carried inside the length-prefixed TLS/TCP stream.
enum FrameType {
  json(0x01),
  binary(0x02),
  video(0x03);

  const FrameType(this.wireCode);

  final int wireCode;

  static FrameType fromWireCode(int code) {
    for (final value in FrameType.values) {
      if (value.wireCode == code) return value;
    }
    throw FormatException('Unsupported frame type code: 0x${code.toRadixString(16)}');
  }
}

/// A single decoded length-prefixed frame.
class WireFrame {
  const WireFrame({required this.type, required this.payload});

  final FrameType type;
  final Uint8List payload;
}

/// Encodes and incrementally decodes length-prefixed stream frames:
/// `[4B uint32 length (1 + payload.length)][1B FrameType][payload bytes]`.
class FrameCodec {
  const FrameCodec({this.maxFrameBytes = AppConfig.maxFrameBytes});

  final int maxFrameBytes;

  Uint8List encode(FrameType type, Uint8List payload) {
    final frameBodyLength = 1 + payload.length;
    if (frameBodyLength > maxFrameBytes) {
      throw ArgumentError(
        'Frame body ($frameBodyLength bytes) exceeds maxFrameBytes ($maxFrameBytes).',
      );
    }

    final result = Uint8List(4 + frameBodyLength);
    final header = ByteData.sublistView(result, 0, 5);
    header.setUint32(0, frameBodyLength, Endian.big);
    header.setUint8(4, type.wireCode);
    result.setRange(5, result.length, payload);
    return result;
  }
}

/// Stateful incremental decoder for chunked TCP/TLS socket reads using a
/// compacting byte buffer to avoid repeated full-buffer allocations.
class FrameDecoder {
  FrameDecoder({this.maxFrameBytes = AppConfig.maxFrameBytes});

  final int maxFrameBytes;
  Uint8List _buffer = Uint8List(4096);
  int _readOffset = 0;
  int _writeOffset = 0;

  int get _available => _writeOffset - _readOffset;

  void _ensureCapacity(int additional) {
    final needed = _writeOffset + additional;
    if (needed <= _buffer.length) return;

    // First try compacting unread bytes to offset 0 before allocating.
    if (_readOffset > 0) {
      final unread = _available;
      if (unread > 0) {
        _buffer.setRange(0, unread, _buffer, _readOffset);
      }
      _readOffset = 0;
      _writeOffset = unread;
      if (_writeOffset + additional <= _buffer.length) return;
    }

    var newCap = _buffer.length * 2;
    while (newCap < _writeOffset + additional) {
      newCap *= 2;
    }
    final next = Uint8List(newCap);
    final unread = _available;
    if (unread > 0) {
      next.setRange(0, unread, _buffer, _readOffset);
    }
    _buffer = next;
    _readOffset = 0;
    _writeOffset = unread;
  }

  /// Feeds arbitrary incoming bytes and returns all complete frames decoded.
  List<WireFrame> addChunk(Uint8List chunk) {
    if (chunk.isNotEmpty) {
      _ensureCapacity(chunk.length);
      _buffer.setRange(_writeOffset, _writeOffset + chunk.length, chunk);
      _writeOffset += chunk.length;
    }

    final frames = <WireFrame>[];

    while (_available >= 4) {
      final headerView = ByteData.sublistView(
        _buffer,
        _readOffset,
        _readOffset + 4,
      );
      final bodyLength = headerView.getUint32(0, Endian.big);
      if (bodyLength < 1 || bodyLength > maxFrameBytes) {
        reset();
        throw FormatException(
          'Invalid frame length $bodyLength (allowed 1..$maxFrameBytes).',
        );
      }

      final totalFrameBytes = 4 + bodyLength;
      if (_available < totalFrameBytes) {
        break;
      }

      final type = FrameType.fromWireCode(_buffer[_readOffset + 4]);
      final payload = Uint8List(bodyLength - 1);
      payload.setRange(0, payload.length, _buffer, _readOffset + 5);
      frames.add(WireFrame(type: type, payload: payload));
      _readOffset += totalFrameBytes;
    }

    if (_readOffset == _writeOffset) {
      _readOffset = 0;
      _writeOffset = 0;
    } else if (_readOffset > 4096 && _readOffset >= _buffer.length ~/ 2) {
      final unread = _available;
      _buffer.setRange(0, unread, _buffer, _readOffset);
      _readOffset = 0;
      _writeOffset = unread;
    }

    return frames;
  }

  void reset() {
    _readOffset = 0;
    _writeOffset = 0;
  }
}
