import 'dart:convert';
import 'dart:io';

import 'package:control/core/crypto/identity_service.dart';
import 'package:control/core/crypto/identity_store.dart';
import 'package:control/core/discovery/discovery_service.dart';
import 'package:control/core/models/device.dart';
import 'package:control/core/state/control_controller.dart';
import 'package:control/core/transport/local_transport.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('IdentityService & PairingPayload', () {
    test('generates valid UUIDv4, 6-digit PIN, and fingerprint formatting', () {
      final identity = IdentityService();
      final uuid = identity.generateUuidV4();
      final pin = identity.generatePairingPin();
      final fp = identity.generatePlaceholderFingerprint();

      expect(
        RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$')
            .hasMatch(uuid),
        isTrue,
      );
      expect(RegExp(r'^\d{6}$').hasMatch(pin), isTrue);
      expect(fp.startsWith('sha256:'), isTrue);
      expect(IdentityService.formatShortFingerprint(fp).length, 19);
      expect(IdentityService.constantTimeEquals('492817', '492817'), isTrue);
      expect(IdentityService.constantTimeEquals('492817', '492818'), isFalse);
    });

    test('round-trips PairingPayload JSON', () {
      const payload = PairingPayload(
        version: 1,
        deviceId: 'device-1',
        deviceName: 'Workstation',
        addresses: ['192.168.1.42'],
        port: 45821,
        fingerprint: 'sha256:abcdef0123456789',
        pin: '492817',
      );

      final decoded = PairingPayload.decode(payload.encode());
      expect(decoded.deviceId, 'device-1');
      expect(decoded.deviceName, 'Workstation');
      expect(decoded.addresses, ['192.168.1.42']);
      expect(decoded.port, 45821);
      expect(decoded.pin, '492817');
    });
  });

  group('UdpDiscoveryService & Platform Capabilities', () {
    test('ingests peer beacons and respects OS capability limits', () {
      final discovery = UdpDiscoveryService();
      final beacon = utf8.encode(
        jsonEncode({
          'protocolVersion': 1,
          'deviceId': 'peer-android',
          'deviceName': 'Pixel',
          'platform': 'android',
          'tcpPort': 45821,
          'certFingerprint': 'sha256:1234',
          'capabilities': ['fileTransfer', 'inputSender', 'screenMirrorSender'],
        }),
      );

      discovery.ingestBeaconPayload(beacon, sourceAddress: '192.168.1.88');
      expect(discovery.currentPeers, hasLength(1));
      expect(discovery.currentPeers.first.platform, DevicePlatform.android);
      expect(discovery.currentPeers.first.address, '192.168.1.88');

      expect(DevicePlatform.ios.supportsRemoteControlTarget, isFalse);
      expect(DevicePlatform.android.supportsRemoteControlTarget, isTrue);
      expect(
        DeviceCapability.defaultsFor(DevicePlatform.ios),
        isNot(contains(DeviceCapability.inputReceiver)),
      );
    });

    test('discovers peer over loopback when peerDiscoveryPort is configured', () async {
      final probeA = await RawDatagramSocket.bind(InternetAddress.loopbackIPv4, 0);
      final probeB = await RawDatagramSocket.bind(InternetAddress.loopbackIPv4, 0);
      final portA = probeA.port;
      final portB = probeB.port;
      probeA.close();
      probeB.close();

      final receiverDiscovery = UdpDiscoveryService(
        discoveryPort: portA,
        peerDiscoveryPort: portB,
        beaconInterval: const Duration(milliseconds: 200),
        enableMdns: false,
      );
      final controllerDiscovery = UdpDiscoveryService(
        discoveryPort: portB,
        peerDiscoveryPort: portA,
        beaconInterval: const Duration(milliseconds: 200),
        enableMdns: false,
      );

      try {
        final discoveredFuture = controllerDiscovery.peersStream.firstWhere(
          (peers) => peers.any((p) => p.deviceId == 'receiver-1'),
        );

        await controllerDiscovery.start(
          localDeviceId: 'controller-1',
          localDeviceName: 'Controller',
          localPlatform: DevicePlatform.android,
          tcpPort: 45822,
          certFingerprint: 'sha256:ctrl',
          capabilities: DeviceCapability.defaultsFor(DevicePlatform.android),
        );
        await receiverDiscovery.start(
          localDeviceId: 'receiver-1',
          localDeviceName: 'Receiver',
          localPlatform: DevicePlatform.linux,
          tcpPort: 45821,
          certFingerprint: 'sha256:recv',
          capabilities: DeviceCapability.defaultsFor(DevicePlatform.linux),
        );

        final peers = await discoveredFuture.timeout(const Duration(seconds: 4));
        final receiverPeer = peers.firstWhere((p) => p.deviceId == 'receiver-1');
        expect(receiverPeer.address, '127.0.0.1');
        expect(receiverPeer.tcpPort, 45821);
        expect(receiverPeer.platform, DevicePlatform.linux);
      } finally {
        await receiverDiscovery.dispose();
        await controllerDiscovery.dispose();
      }
    });

    test('ControlController.startServices succeeds with mDNS enabled on all OSes',
        () async {
      final dir = await Directory.systemTemp.createTemp('control_win_start_');
      addTearDown(() => dir.delete(recursive: true));

      final controller = ControlController(
        identityStore: IdentityStore(storageDirectory: dir),
        discoveryService: UdpDiscoveryService(
          discoveryPort: 0,
          enableMdns: true,
        ),
        transportServer: LocalTransportServer(port: 0),
        localPlatform: DevicePlatform.windows,
        localDeviceName: 'WindowsTestHost',
      );
      addTearDown(controller.disposeAsync);

      await controller.startServices(bindAddress: InternetAddress.loopbackIPv4);
      expect(controller.servicesRunning, isTrue);
      expect(controller.boundTransportPort, isNotNull);
      expect(controller.startupError, isNull);
    });
  });
}
