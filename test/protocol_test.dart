import 'dart:typed_data';

import 'package:control/core/protocol/frame_codec.dart';
import 'package:control/core/protocol/protocol_message.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('FrameCodec & FrameDecoder', () {
    test('round-trips fragmented and coalesced frames', () {
      const codec = FrameCodec();
      final decoder = FrameDecoder();

      const msg1 = ProtocolMessage(
        id: '11111111-1111-4111-8111-111111111111',
        type: MessageTypes.inputPointerMove,
        timestampMs: 1734248000000,
        payload: {'dx': 4.5, 'dy': -2.0},
      );
      final chunk = BinaryFileChunk(
        transferId: '22222222-2222-4222-8222-222222222222',
        offset: 65536,
        data: Uint8List.fromList([1, 2, 3, 4, 5]),
      );

      final wire1 = codec.encode(FrameType.json, msg1.encodeUtf8());
      final wire2 = codec.encode(FrameType.binary, chunk.encode());
      final combined = Uint8List.fromList([...wire1, ...wire2]);

      // Feed byte-by-byte across the boundary to verify incremental buffering.
      final decoded = <WireFrame>[];
      for (var i = 0; i < combined.length; i += 7) {
        final end = (i + 7 <= combined.length) ? i + 7 : combined.length;
        decoded.addAll(decoder.addChunk(combined.sublist(i, end)));
      }

      expect(decoded, hasLength(2));
      expect(decoded[0].type, FrameType.json);
      final parsedMsg = ProtocolMessage.decodeUtf8(decoded[0].payload);
      expect(parsedMsg.type, MessageTypes.inputPointerMove);
      expect(parsedMsg.payload['dx'], 4.5);

      expect(decoded[1].type, FrameType.binary);
      final parsedChunk = BinaryFileChunk.decode(decoded[1].payload);
      expect(parsedChunk.transferId, '22222222-2222-4222-8222-222222222222');
      expect(parsedChunk.offset, 65536);
      expect(parsedChunk.data, Uint8List.fromList([1, 2, 3, 4, 5]));
    });

    test('rejects frames exceeding maxFrameBytes', () {
      const codec = FrameCodec(maxFrameBytes: 32);
      expect(
        () => codec.encode(FrameType.binary, Uint8List(32)),
        throwsArgumentError,
      );

      final decoder = FrameDecoder(maxFrameBytes: 32);
      final header = Uint8List(5);
      ByteData.sublistView(header).setUint32(0, 64, Endian.big);
      header[4] = FrameType.json.wireCode;
      expect(() => decoder.addChunk(header), throwsFormatException);
    });
  });
}
