import 'dart:async';
import 'dart:io';

import 'package:control/core/crypto/identity_store.dart';
import 'package:control/core/discovery/discovery_service.dart';
import 'package:control/core/models/device.dart';
import 'package:control/core/models/gesture_macro.dart';
import 'package:control/core/state/control_controller.dart';
import 'package:control/core/transport/local_transport.dart';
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

class _FakeHardwareNativeBridge extends NativeBridge {
  final List<String> calls = [];
  final List<bool> hardwareSyncStates = [];
  final StreamController<HardwareControlEvent> hardwareController =
      StreamController<HardwareControlEvent>.broadcast();

  @override
  Stream<HardwareControlEvent> get hardwareEventsStream =>
      hardwareController.stream;

  @override
  Future<void> setHardwareSyncActive(bool active) async {
    hardwareSyncStates.add(active);
  }

  @override
  Future<void> simulatePointerClick(String button, String action) async {
    calls.add('click:$button,$action');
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

  Future<void> dispose() => hardwareController.close();
}

void main() {
  group('Gesture Macros & Persistence', () {
    test('persists gesture macro assignments in IdentityStore', () async {
      final dir = await Directory.systemTemp.createTemp('control_macro_store_');
      addTearDown(() => dir.delete(recursive: true));

      final store = IdentityStore(storageDirectory: dir);
      final initial = await store.loadOrCreate();

      final customSeq = GestureMacro(
        id: 'seq_1',
        name: 'Copy & Greet',
        kind: MacroActionKind.macroSequence,
        steps: [
          GestureMacro.builtInPresets.firstWhere((p) => p.id == 'preset_copy'),
          const GestureMacro(
            id: 'step_text',
            name: 'Type hello',
            kind: MacroActionKind.textSnippet,
            text: 'hello',
          ),
        ],
      );

      await store.save(
        LocalIdentityState(
          deviceId: initial.deviceId,
          certificatePem: initial.certificatePem,
          privateKeyPem: initial.privateKeyPem,
          sha256Fingerprint: initial.sha256Fingerprint,
          trustedPeers: initial.trustedPeers,
          gestureMacros: {
            ControllerGesture.threeFingerSwipeLeft.name: customSeq,
          },
        ),
      );

      final reloaded = await store.loadOrCreate();
      final restored =
          reloaded.gestureMacros[ControllerGesture.threeFingerSwipeLeft.name];
      expect(restored, isNotNull);
      expect(restored!.kind, MacroActionKind.macroSequence);
      expect(restored.steps, hasLength(2));
      expect(restored.steps[0].key, 'c');
      expect(restored.steps[1].text, 'hello');
    });

    test('executes assigned gesture macros and forwards phone volume/media keys over TLS',
        () async {
      final root = await Directory.systemTemp.createTemp('control_hw_sync_');
      addTearDown(() => root.delete(recursive: true));

      final serverBridge = _FakeHardwareNativeBridge();
      final clientBridge = _FakeHardwareNativeBridge();
      addTearDown(() async {
        await serverBridge.dispose();
        await clientBridge.dispose();
      });

      final server = ControlController(
        identityStore: IdentityStore(
          storageDirectory: Directory('${root.path}/srv')..createSync(),
        ),
        discoveryService: _NoopDiscoveryService(),
        transportServer: LocalTransportServer(port: 0),
        nativeBridge: serverBridge,
        localPlatform: DevicePlatform.linux,
        localDeviceName: 'LinuxReceiver',
      );
      final client = ControlController(
        identityStore: IdentityStore(
          storageDirectory: Directory('${root.path}/cli')..createSync(),
        ),
        discoveryService: _NoopDiscoveryService(),
        transportServer: LocalTransportServer(port: 0),
        nativeBridge: clientBridge,
        localPlatform: DevicePlatform.android,
        localDeviceName: 'AndroidController',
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
      expect(clientBridge.hardwareSyncStates, contains(true));

      // Assign multi-step macro to 3-finger tap and trigger it.
      await client.setGestureMacro(
        ControllerGesture.threeFingerTap,
        const GestureMacro(
          id: 'macro_combo',
          name: 'Macro Test',
          kind: MacroActionKind.macroSequence,
          steps: [
            GestureMacro(
              id: 's1',
              name: 'Alt+Tab',
              kind: MacroActionKind.keyCombo,
              key: 'Tab',
              modifiers: ['alt'],
            ),
            GestureMacro(
              id: 's2',
              name: 'Right Click',
              kind: MacroActionKind.mouseClick,
              mouseButton: 'right',
            ),
            GestureMacro(
              id: 's3',
              name: 'Pause',
              kind: MacroActionKind.mediaCommand,
              mediaAction: 'playPause',
            ),
          ],
        ),
      );
      await client.triggerControllerGesture(ControllerGesture.threeFingerTap);
      expect(
        client.lastTriggeredGestureLabel,
        '3-Finger Tap → Macro Test',
      );

      // Hardware volume rocker + media keys on phone -> forwarded to receiver.
      clientBridge.hardwareController.add(
        const HardwareControlEvent(
          type: 'volume',
          action: 'volumeUp',
          level: 0.75,
        ),
      );
      clientBridge.hardwareController.add(
        const HardwareControlEvent(
          type: 'volume',
          action: 'volumeDown',
          level: 0.65,
        ),
      );
      clientBridge.hardwareController.add(
        const HardwareControlEvent(type: 'media', action: 'next'),
      );

      await Future<void>.delayed(const Duration(milliseconds: 150));

      expect(
        serverBridge.calls,
        containsAll([
          'key:Tab,press,alt',
          'click:right,tap',
          'media:playPause',
          'media:volumeUp',
          'media:volumeDown',
          'media:next',
        ]),
      );

      // Disabling hardware sync stops forwarding hardware volume/media events.
      client.setSyncHardwareVolumeAndMedia(false);
      clientBridge.hardwareController.add(
        const HardwareControlEvent(type: 'media', action: 'previous'),
      );
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(serverBridge.calls, isNot(contains('media:previous')));
    });

    testWidgets('RemoteInputScreen opens Gestures sheet and assigns a macro',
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
      expect(find.text('Trackpad Gestures & Macros'), findsOneWidget);
      expect(find.text('2-Finger Tap'), findsOneWidget);

      await tester.tap(find.text('Assign').first);
      await tester.pumpAndSettle();
      await tester.tap(find.textContaining('Play / Pause'));
      await tester.pumpAndSettle();

      expect(
        controller.macroForGesture(ControllerGesture.twoFingerTap)?.mediaAction,
        'playPause',
      );
    });
  });
}
