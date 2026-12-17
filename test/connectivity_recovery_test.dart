import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:control/core/crypto/identity_store.dart';
import 'package:control/core/discovery/discovery_service.dart';
import 'package:control/core/discovery/network_diagnostics.dart';
import 'package:control/core/models/device.dart';
import 'package:control/core/protocol/protocol_message.dart';
import 'package:control/core/state/control_controller.dart';
import 'package:control/core/transport/bluetooth_bridge.dart';
import 'package:control/core/transport/local_transport.dart';
import 'package:control/platform/native_bridge.dart';
import 'package:flutter_test/flutter_test.dart';

class _NoopDiscovery implements DiscoveryService {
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

class _FakeNativeBridge extends NativeBridge {
  final StreamController<WifiStateSnapshot> _networkController =
      StreamController<WifiStateSnapshot>.broadcast();
  final List<(bool active, String title, String status)> bgCalls = [];
  final List<String> nativeActions = [];
  WifiStateSnapshot currentWifi =
      const WifiStateSnapshot(connected: true, ssid: 'HomeWiFi');

  @override
  Stream<WifiStateSnapshot> get networkEventsStream => _networkController.stream;

  @override
  Future<WifiStateSnapshot?> getWifiState() async => currentWifi;

  @override
  Future<void> setBackgroundServiceState({
    required bool active,
    required String title,
    required String statusText,
  }) async {
    bgCalls.add((active, title, statusText));
  }

  @override
  Future<void> sendMediaCommand(String action) async {
    nativeActions.add('media:$action');
  }

  void emitWifi(WifiStateSnapshot snapshot) {
    currentWifi = snapshot;
    _networkController.add(snapshot);
  }

  Future<void> dispose() => _networkController.close();
}

class _FakeDiagnostics extends NetworkDiagnostics {
  String currentIp = '192.168.1.50';
  bool wifiConnected = true;
  String? wifiName = 'HomeWiFi';

  @override
  Future<NetworkDiagnosticsSnapshot> inspect({
    required bool udpDiscoveryActive,
    required bool mdnsActive,
    required int? tlsPort,
    bool? wifiConnectedOverride,
    String? wifiNameOverride,
  }) async {
    final effectiveConnected = wifiConnectedOverride ?? wifiConnected;
    final effectiveName = wifiNameOverride ?? wifiName;
    final ips = effectiveConnected ? [currentIp] : const <String>[];
    final prefix = NetworkDiagnostics.extractSubnetPrefix(currentIp);
    return NetworkDiagnosticsSnapshot(
      localAddresses: ips,
      udpDiscoveryActive: udpDiscoveryActive,
      mdnsActive: mdnsActive,
      tlsPort: tlsPort,
      wifiConnected: effectiveConnected,
      wifiName: effectiveName,
      subnetPrefixes:
          (effectiveConnected && prefix != null) ? [prefix] : const [],
    );
  }
}

class _FakeBluetoothBridge extends BluetoothBridge {
  _FakeBluetoothBridge({this.localAddress});

  final String? localAddress;
  final StreamController<Uint8List> _incoming =
      StreamController<Uint8List>.broadcast();
  _FakeBluetoothBridge? peer;
  bool connected = false;
  bool serverStarted = false;

  @override
  Stream<Uint8List> get rawFramesStream => _incoming.stream;

  @override
  Future<BluetoothStatus> getStatus() async => BluetoothStatus(
        supported: true,
        enabled: true,
        connected: connected,
        localAddress: localAddress,
        localName: 'BTDevice',
      );

  @override
  Future<bool> startServer() async {
    serverStarted = true;
    return true;
  }

  @override
  Future<bool> connect(String address) async {
    connected = peer != null;
    if (peer != null) {
      peer!.connected = true;
    }
    return connected;
  }

  @override
  Future<bool> sendRawFrame(Uint8List bytes) async {
    if (!connected || peer == null) return false;
    peer!._incoming.add(bytes);
    return true;
  }

  @override
  Future<void> disconnect() async {
    connected = false;
  }

  Future<void> dispose() => _incoming.close();
}

void main() {
  test(
      'waits for same Wi-Fi when out of bounds and keeps background service active',
      () async {
    final serverDir = await Directory.systemTemp.createTemp('ctrl_rec_srv_');
    final clientDir = await Directory.systemTemp.createTemp('ctrl_rec_cli_');
    final clientNative = _FakeNativeBridge();
    final clientDiag = _FakeDiagnostics();
    final serverDiag = _FakeDiagnostics()..currentIp = '192.168.1.10';

    addTearDown(() async {
      await clientNative.dispose();
      await serverDir.delete(recursive: true);
      await clientDir.delete(recursive: true);
    });

    final server = ControlController(
      identityStore: IdentityStore(storageDirectory: serverDir),
      discoveryService: _NoopDiscovery(),
      networkDiagnostics: serverDiag,
      transportServer: LocalTransportServer(port: 0),
      localPlatform: DevicePlatform.linux,
      localDeviceName: 'HomePC',
    );
    final client = ControlController(
      identityStore: IdentityStore(storageDirectory: clientDir),
      discoveryService: _NoopDiscovery(),
      networkDiagnostics: clientDiag,
      nativeBridge: clientNative,
      transportServer: LocalTransportServer(port: 0),
      localPlatform: DevicePlatform.android,
      localDeviceName: 'PhoneCtrl',
    );
    addTearDown(() async {
      await server.disposeAsync();
      await client.disposeAsync();
    });

    await server.startServices(bindAddress: InternetAddress.loopbackIPv4);
    await client.startServices(bindAddress: InternetAddress.loopbackIPv4);

    final qrPayload = server.buildPairingPayload();
    await client.pairFromQrPayload(
      qrPayload,
      overrideHost: InternetAddress.loopbackIPv4.address,
    );
    Future<void> waitUntil(bool Function() cond) async {
      final deadline = DateTime.now().add(const Duration(seconds: 3));
      while (!cond() && DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 25));
      }
    }

    await waitUntil(() => client.isWifiConnected);

    expect(client.isWifiConnected, isTrue);
    expect(client.recoveryState, ConnectionRecoveryState.connectedWifi);
    expect(client.trustedPeers.single.pairedWifiName, 'HomeWiFi');
    expect(clientNative.bgCalls.last.$1, isTrue);

    // Move out of bounds onto a different Wi-Fi network -> waits for HomeWiFi.
    clientDiag
      ..currentIp = '10.99.0.15'
      ..wifiName = 'CoffeeShopWiFi'
      ..wifiConnected = true;
    clientNative.emitWifi(
      const WifiStateSnapshot(connected: true, ssid: 'CoffeeShopWiFi'),
    );
    await Future<void>.delayed(const Duration(milliseconds: 100));
    await client.onAppResumed();
    // Disconnect current socket to simulate walking out of HomeWiFi range.
    await server.disconnect();
    await waitUntil(
      () =>
          !client.isWifiConnected &&
          client.recoveryState == ConnectionRecoveryState.waitingForSameWifi,
    );

    expect(client.isWifiConnected, isFalse);
    expect(client.recoveryState, ConnectionRecoveryState.waitingForSameWifi);
    expect(client.waitingWifiName, 'HomeWiFi');
    expect(clientNative.bgCalls.last.$1, isTrue);

    // Return to the same paired Wi-Fi -> automatically reconnects without PIN.
    clientDiag
      ..currentIp = '192.168.1.50'
      ..wifiName = 'HomeWiFi'
      ..wifiConnected = true;
    clientNative.emitWifi(
      const WifiStateSnapshot(connected: true, ssid: 'HomeWiFi'),
    );
    await waitUntil(() => client.isWifiConnected);

    expect(client.isWifiConnected, isTrue);
    expect(client.recoveryState, ConnectionRecoveryState.connectedWifi);
  });

  test(
      'Bluetooth fallback authenticates with encrypted pair ID and forwards commands',
      () async {
    final serverDir = await Directory.systemTemp.createTemp('ctrl_bt_srv_');
    final clientDir = await Directory.systemTemp.createTemp('ctrl_bt_cli_');
    final serverBt = _FakeBluetoothBridge(localAddress: 'AA:BB:CC:DD:EE:01');
    final clientBt = _FakeBluetoothBridge(localAddress: 'AA:BB:CC:DD:EE:02');
    serverBt.peer = clientBt;
    clientBt.peer = serverBt;

    final serverNative = _FakeNativeBridge();
    final clientNative = _FakeNativeBridge();
    final clientDiag = _FakeDiagnostics();
    final serverDiag = _FakeDiagnostics()..currentIp = '192.168.1.10';

    addTearDown(() async {
      await serverBt.dispose();
      await clientBt.dispose();
      await serverNative.dispose();
      await clientNative.dispose();
      await serverDir.delete(recursive: true);
      await clientDir.delete(recursive: true);
    });

    final server = ControlController(
      identityStore: IdentityStore(storageDirectory: serverDir),
      discoveryService: _NoopDiscovery(),
      networkDiagnostics: serverDiag,
      nativeBridge: serverNative,
      bluetoothBridge: serverBt,
      transportServer: LocalTransportServer(port: 0),
      localPlatform: DevicePlatform.linux,
      localDeviceName: 'DeskBT',
    );
    final client = ControlController(
      identityStore: IdentityStore(storageDirectory: clientDir),
      discoveryService: _NoopDiscovery(),
      networkDiagnostics: clientDiag,
      nativeBridge: clientNative,
      bluetoothBridge: clientBt,
      transportServer: LocalTransportServer(port: 0),
      localPlatform: DevicePlatform.android,
      localDeviceName: 'PhoneBT',
    );
    addTearDown(() async {
      await server.disposeAsync();
      await client.disposeAsync();
    });

    await server.startServices(bindAddress: InternetAddress.loopbackIPv4);
    await client.startServices(bindAddress: InternetAddress.loopbackIPv4);
    expect(serverBt.serverStarted, isTrue);

    await client.pairFromQrPayload(
      server.buildPairingPayload(),
      overrideHost: InternetAddress.loopbackIPv4.address,
    );
    await Future<void>.delayed(const Duration(milliseconds: 150));

    expect(
      client.trustedPeers.single.pairedBluetoothAddress,
      'AA:BB:CC:DD:EE:01',
    );

    // Reject forged/third-party Bluetooth frames on the bridge directly.
    final thirdPartyFrame = clientBt.encodeEncryptedFrame(
      pairSecret: 'wrong-secret',
      senderDeviceId: client.localDeviceId,
      message: const ProtocolMessage(
        id: 'bad',
        type: MessageTypes.mediaCommand,
        timestampMs: 1,
        payload: {'action': 'mute'},
      ),
    );
    expect(
      serverBt.decodeEncryptedFrame(
        thirdPartyFrame,
        pairSecret: server.trustedPeers.single.pairSecret,
      ),
      isNull,
    );

    // Drop Wi-Fi out of bounds -> Bluetooth fallback activates and relays commands.
    clientDiag
      ..wifiConnected = false
      ..wifiName = null;
    clientNative.emitWifi(const WifiStateSnapshot(connected: false));
    await server.disconnect();
    await Future<void>.delayed(const Duration(milliseconds: 200));

    expect(client.isWifiConnected, isFalse);
    expect(client.bluetoothConnected, isTrue);
    expect(client.recoveryState, ConnectionRecoveryState.connectedBluetooth);

    client.sendMediaCommand('playPause');
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(serverNative.nativeActions, contains('media:playPause'));
  });
}
