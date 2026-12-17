import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:control/core/crypto/identity_store.dart';
import 'package:control/core/discovery/discovery_service.dart';
import 'package:control/core/models/device.dart';
import 'package:control/core/protocol/frame_codec.dart';
import 'package:control/core/protocol/protocol_message.dart';
import 'package:control/core/state/control_controller.dart';
import 'package:control/core/transport/local_transport.dart';
import 'package:control/features/mirroring/adb_bridge.dart';
import 'package:control/platform/native_bridge.dart';
import 'package:flutter_test/flutter_test.dart';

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
  Future<void> stop() async {}
}

class _RecordingNativeBridge extends NativeBridge {
  final List<String> calls = [];

  @override
  Future<NativePermissionStatus> checkPermissions() async =>
      const NativePermissionStatus(
        localNetworkGranted: true,
        accessibilityGranted: true,
        notificationsGranted: true,
        screenCaptureReady: true,
      );

  @override
  Future<void> simulatePointerMove(double dx, double dy) async {
    calls.add('move:$dx,$dy');
  }

  @override
  Future<void> simulatePointerClick(String button, String action) async {
    calls.add('click:$button,$action');
  }

  @override
  Future<void> simulateScroll(double dx, double dy) async {
    calls.add('scroll:$dx,$dy');
  }

  @override
  Future<void> simulateKeyEvent({
    required String key,
    String action = 'press',
    List<String> modifiers = const [],
  }) async {
    calls.add('key:$key,$action,${modifiers.join('+')}');
  }

  @override
  Future<void> simulateTextInput(String text) async {
    calls.add('text:$text');
  }

  @override
  Future<void> sendMediaCommand(String action) async {
    calls.add('media:$action');
  }

  @override
  Future<void> setVolume(double level) async {
    calls.add('volume:${level.toStringAsFixed(2)}');
  }

  @override
  Future<void> setBrightness(double level) async {
    calls.add('brightness:${level.toStringAsFixed(2)}');
  }
}

void main() {
  group('ScreenVideoFrame & AdbBridge unit tests', () {
    test('round-trips FrameType.video ScreenVideoFrame', () {
      const codec = FrameCodec();
      final decoder = FrameDecoder();

      final frame = ScreenVideoFrame(
        timestampMs: 1734248000123,
        width: 1080,
        height: 2400,
        codec: VideoCodecKind.h264,
        bytes: Uint8List.fromList([0, 0, 0, 1, 0x67, 0x42]),
      );

      final wire = codec.encode(FrameType.video, frame.encode());
      final decodedFrames = decoder.addChunk(wire);
      expect(decodedFrames, hasLength(1));
      expect(decodedFrames.first.type, FrameType.video);

      final parsed = ScreenVideoFrame.decode(decodedFrames.first.payload);
      expect(parsed.timestampMs, 1734248000123);
      expect(parsed.width, 1080);
      expect(parsed.height, 2400);
      expect(parsed.codec, VideoCodecKind.h264);
      expect(parsed.bytes, Uint8List.fromList([0, 0, 0, 1, 0x67, 0x42]));
    });

    test('parses adb devices -l output and handles wireless connect', () async {
      final devices = AdbBridge.parseDevicesOutput('''
List of devices attached
192.168.1.50:5555      device product:husky model:Pixel_8_Pro transport_id:2
emulator-5554          offline transport_id:1
''');
      expect(devices, hasLength(2));
      expect(devices[0].serial, '192.168.1.50:5555');
      expect(devices[0].state, 'device');
      expect(devices[0].model, 'Pixel_8_Pro');
      expect(devices[1].state, 'offline');

      final adb = AdbBridge(
        processRunner: (exe, args) async =>
            ProcessResult(1, 0, 'connected to 192.168.1.50:5555', ''),
      );
      final (ok, msg) = await adb.connectWireless('192.168.1.50');
      expect(ok, isTrue);
      expect(msg, contains('connected'));
    });
  });

  group('End-to-End TLS Remote Input, Sync, and Mirror Stream', () {
    test('forwards input, media, volume, notifications, and mirror frames over TLS',
        () async {
      final root = await Directory.systemTemp.createTemp('control_m345_');
      addTearDown(() => root.delete(recursive: true));

      final serverIdDir = Directory('${root.path}/srv')..createSync();
      final clientIdDir = Directory('${root.path}/cli')..createSync();
      final serverBridge = _RecordingNativeBridge();

      final server = ControlController(
        identityStore: IdentityStore(storageDirectory: serverIdDir),
        discoveryService: _NoopDiscoveryService(),
        transportServer: LocalTransportServer(port: 0),
        nativeBridge: serverBridge,
        localPlatform: DevicePlatform.linux,
        localDeviceName: 'LinuxHost',
      );
      final client = ControlController(
        identityStore: IdentityStore(storageDirectory: clientIdDir),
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

      // Milestone 3: Remote input & keyboard shortcuts.
      client.sendPointerMove(12.5, -4.0);
      client.sendPointerClick('right');
      client.sendScroll(0.0, -3.0);
      client.sendKeyEvent('Return', modifiers: ['ctrl', 'shift']);
      client.sendTextInput('hello');

      // Milestone 4: Media, volume, brightness, notifications.
      client.sendMediaCommand('playPause');
      client.setRemoteVolume(0.8);
      client.setRemoteBrightness(0.6);
      client.pushNotification(
        appName: 'Messages',
        title: 'Alice',
        body: 'Ready?',
      );

      // Milestone 5: Mirror video frame.
      client.sendMirrorFrame(
        ScreenVideoFrame(
          timestampMs: 999,
          width: 720,
          height: 1280,
          codec: VideoCodecKind.h264,
          bytes: Uint8List.fromList([1, 2, 3, 4]),
        ),
      );

      await Future<void>.delayed(const Duration(milliseconds: 200));

      expect(serverBridge.calls, containsAll([
        'move:12.5,-4.0',
        'click:right,tap',
        'scroll:0.0,-3.0',
        'key:Return,press,ctrl+shift',
        'text:hello',
        'media:playPause',
        'volume:0.80',
        'brightness:0.60',
      ]));

      expect(server.remoteVolume, closeTo(0.8, 0.001));
      expect(server.remoteBrightness, closeTo(0.6, 0.001));
      expect(server.recentNotifications, ['Messages: Alice - Ready?']);
      expect(server.receivedMirrorFrames, 1);
      expect(server.latestMirrorFrame?.width, 720);
      expect(server.latestMirrorFrame?.height, 1280);

      // Verify Receiver recorded every session event & command in sessionLogs + log file.
      final formattedLog = server.formatSessionLogs();
      expect(formattedLog, contains('Receiver started'));
      expect(formattedLog, contains('Device paired'));
      expect(formattedLog, contains('Pointer move'));
      expect(formattedLog, contains('Pointer click'));
      expect(formattedLog, contains('Key event'));
      expect(formattedLog, contains('Text input'));
      expect(formattedLog, contains('Media command'));
      expect(formattedLog, contains('Volume set'));
      expect(formattedLog, contains('Brightness set'));
      expect(formattedLog, contains('Notification forwarded'));
      expect(formattedLog, contains('Video frame received'));

      await server.flushSessionLogFile();
      final logPath = server.sessionLogFilePath;
      expect(logPath, isNotNull);
      final logContent = await File(logPath!).readAsString();
      expect(logContent, contains('[SECURITY] Device paired'));
      expect(logContent, contains('[INPUT] Key event'));
      expect(logContent, contains('[SYNC] Media command'));
    });
  });
}
