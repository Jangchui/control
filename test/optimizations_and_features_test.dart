import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:control/core/crypto/identity_store.dart';
import 'package:control/core/discovery/discovery_service.dart';
import 'package:control/core/models/device.dart';
import 'package:control/core/models/gesture_macro.dart';
import 'package:control/core/models/transfer.dart';
import 'package:control/core/protocol/frame_codec.dart';
import 'package:control/core/protocol/protocol_message.dart';
import 'package:control/core/state/control_controller.dart';
import 'package:control/core/transport/local_transport.dart';
import 'package:control/features/files/file_transfer_manager.dart';
import 'package:control/features/input/remote_input_screen.dart';
import 'package:control/platform/native_bridge.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

class _NoopDiscoveryService implements DiscoveryService {
  final StreamController<List<PeerDevice>> _controller =
      StreamController<List<PeerDevice>>.broadcast();

  @override
  bool get isMdnsActive => false;

  @override
  bool get isUdpActive => false;

  @override
  Stream<List<PeerDevice>> get peersStream => _controller.stream;

  @override
  Future<void> start({
    required String localDeviceId,
    required String localDeviceName,
    required DevicePlatform localPlatform,
    required int tcpPort,
    required String certFingerprint,
    required Set<DeviceCapability> capabilities,
    List<String> pairSecrets = const [],
    bool stealthMode = false,
  }) async {}

  @override
  void updatePrivacyConfig({
    required List<String> pairSecrets,
    required bool stealthMode,
  }) {}

  @override
  Future<void> stop() => _controller.close();
}

class _RecordingNativeBridge extends NativeBridge {
  final List<String> moves = [];

  @override
  Future<void> simulatePointerMove(double dx, double dy) async {
    moves.add('${dx.toStringAsFixed(1)},${dy.toStringAsFixed(1)}');
  }
}

void main() {
  group('FrameDecoder compaction optimization', () {
    test('decodes split chunks and compacts internal buffer past 4 KiB', () {
      const codec = FrameCodec();
      final decoder = FrameDecoder();

      final largePayload = Uint8List.fromList(
        List<int>.generate(5000, (i) => i & 0xff),
      );
      final frame1 = codec.encode(FrameType.binary, largePayload);
      final frame2 = codec.encode(
        FrameType.json,
        const ProtocolMessage(
          id: '1',
          type: MessageTypes.ping,
          timestampMs: 123,
          payload: {'sentAtMs': 123},
        ).encodeUtf8(),
      );

      // Feed byte-by-byte header then bulk body across two chunks.
      expect(decoder.addChunk(frame1.sublist(0, 2)), isEmpty);
      expect(decoder.addChunk(frame1.sublist(2, 2048)), isEmpty);

      final combinedTail = Uint8List(frame1.length - 2048 + frame2.length);
      combinedTail.setRange(0, frame1.length - 2048, frame1, 2048);
      combinedTail.setRange(frame1.length - 2048, combinedTail.length, frame2);

      final decoded = decoder.addChunk(combinedTail);
      expect(decoded, hasLength(2));
      expect(decoded[0].type, FrameType.binary);
      expect(decoded[0].payload, largePayload);
      expect(decoded[1].type, FrameType.json);
      final msg = ProtocolMessage.decodeUtf8(decoded[1].payload);
      expect(msg.type, MessageTypes.ping);
    });
  });

  group('Coalescing, Clipboard History & File Queue Cleanup', () {
    test('coalesces rapid pointer moves over TLS and tracks clipboard history',
        () async {
      final root = await Directory.systemTemp.createTemp('control_opt_test_');
      addTearDown(() => root.delete(recursive: true));

      final serverBridge = _RecordingNativeBridge();
      final server = ControlController(
        identityStore: IdentityStore(
          storageDirectory: Directory('${root.path}/srv')..createSync(),
        ),
        discoveryService: _NoopDiscoveryService(),
        transportServer: LocalTransportServer(port: 0),
        nativeBridge: serverBridge,
        localPlatform: DevicePlatform.linux,
        localDeviceName: 'LinuxHost',
      );
      final client = ControlController(
        identityStore: IdentityStore(
          storageDirectory: Directory('${root.path}/cli')..createSync(),
        ),
        discoveryService: _NoopDiscoveryService(),
        transportServer: LocalTransportServer(port: 0),
        nativeBridge: _RecordingNativeBridge(),
        localPlatform: DevicePlatform.android,
        localDeviceName: 'AndroidPhone',
      );
      addTearDown(() async {
        await server.disposeAsync();
        await client.disposeAsync();
      });

      await server.startServices(bindAddress: InternetAddress.loopbackIPv4);
      await client.startServices(bindAddress: InternetAddress.loopbackIPv4);
      await client.pairFromQrPayload(
        server.buildPairingPayload(),
        overrideHost: InternetAddress.loopbackIPv4.address,
      );
      final deadline = DateTime.now().add(const Duration(seconds: 3));
      while (!client.isConnected && DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(client.isConnected, isTrue);

      // Burst 10 rapid moves within <1ms -> leading move + 1 coalesced move.
      for (var i = 0; i < 10; i++) {
        client.sendPointerMove(2.0, 3.0);
      }
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(serverBridge.moves.length, lessThanOrEqualTo(2));
      expect(serverBridge.moves.first, '2.0,3.0');
      expect(serverBridge.moves.last, '18.0,27.0');

      // Clipboard history deduplicates and caps at 15 entries.
      for (var i = 1; i <= 18; i++) {
        client.pushClipboardText('clip_$i');
      }
      client.pushClipboardText('clip_10');
      await Future<void>.delayed(const Duration(milliseconds: 80));

      expect(server.clipboardHistory, hasLength(15));
      expect(server.clipboardHistory.first, 'clip_10');
      server.clearClipboardHistory();
      expect(server.clipboardHistory, isEmpty);
    });

    test('FileTransferManager.clearCompletedTransfers prunes finished items only',
        () async {
      final dir = await Directory.systemTemp.createTemp('control_ft_clear_');
      addTearDown(() => dir.delete(recursive: true));

      final mgr = FileTransferManager(receiveDirectory: dir);
      addTearDown(mgr.dispose);

      final sample = File('${dir.path}/sample.txt')..writeAsStringSync('abc');
      await mgr.enqueueAndOfferFile(
        file: sample,
        session: null,
        peerId: 'p1',
      );
      final id = mgr.items.single.transferId;
      await mgr.rejectIncomingTransfer(id, null);
      expect(mgr.items.single.status, TransferStatus.rejected);

      mgr.clearCompletedTransfers();
      expect(mgr.items, isEmpty);
    });

    testWidgets('RemoteInputScreen applies 1-tap gesture profile',
        (tester) async {
      final controller = ControlController(
        localPlatform: DevicePlatform.android,
        localDeviceName: 'PixelPhone',
      );
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: RemoteInputScreen(controller: controller),
          ),
        ),
      );

      await tester.tap(find.text('Gestures'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Media Profile'));
      await tester.pumpAndSettle();

      expect(
        controller.macroForGesture(ControllerGesture.twoFingerTap)?.mediaAction,
        'playPause',
      );
      expect(
        controller
            .macroForGesture(ControllerGesture.threeFingerSwipeRight)
            ?.mediaAction,
        'next',
      );
    });
  });
}
