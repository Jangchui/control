import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:control/core/crypto/beacon_cipher.dart';
import 'package:control/core/crypto/identity_service.dart';
import 'package:control/core/crypto/identity_store.dart';
import 'package:control/core/crypto/x509_generator.dart';
import 'package:control/core/discovery/discovery_service.dart';
import 'package:control/core/models/device.dart';
import 'package:control/core/protocol/protocol_message.dart';
import 'package:control/core/state/control_controller.dart';
import 'package:control/core/transport/local_transport.dart';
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

void main() {
  group('X509Generator & IdentityStore', () {
    test('persists identity and matches live TLS X509Certificate sha256', () async {
      final tempDir = await Directory.systemTemp.createTemp('control_id_test_');
      addTearDown(() => tempDir.delete(recursive: true));

      final store = IdentityStore(storageDirectory: tempDir);
      final first = await store.loadOrCreate();
      final second = await store.loadOrCreate();

      expect(second.deviceId, first.deviceId);
      expect(second.sha256Fingerprint, first.sha256Fingerprint);
      expect(second.certificatePem, first.certificatePem);

      // Verify SecurityContext works in a real TLS handshake and fingerprint matches.
      final server = await SecureServerSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
        first.buildSecurityContext(),
      );
      addTearDown(server.close);

      String? observedClientFp;
      final serverAcceptFuture = server.first.then((socket) {
        socket.destroy();
      });

      final clientSocket = await SecureSocket.connect(
        InternetAddress.loopbackIPv4,
        server.port,
        context: SecurityContext(withTrustedRoots: false),
        onBadCertificate: (cert) {
          observedClientFp = IdentityService.fingerprintFromCertificate(cert);
          return true;
        },
      );
      clientSocket.destroy();
      await serverAcceptFuture;

      expect(observedClientFp, first.sha256Fingerprint);
    });
  });

  group('TLS Pairing & Pinning End-to-End', () {
    test('rejects wrong PIN, accepts QR pairing, and reconnects with pinned TLS', () async {
      final serverDir = await Directory.systemTemp.createTemp('control_srv_');
      final clientDir = await Directory.systemTemp.createTemp('control_cli_');
      addTearDown(() async {
        await serverDir.delete(recursive: true);
        await clientDir.delete(recursive: true);
      });

      final serverController = ControlController(
        identityStore: IdentityStore(storageDirectory: serverDir),
        discoveryService: _NoopDiscoveryService(),
        transportServer: LocalTransportServer(port: 0),
        localPlatform: DevicePlatform.linux,
        localDeviceName: 'DesktopServer',
      );
      final clientController = ControlController(
        identityStore: IdentityStore(storageDirectory: clientDir),
        discoveryService: _NoopDiscoveryService(),
        transportServer: LocalTransportServer(port: 0),
        localPlatform: DevicePlatform.android,
        localDeviceName: 'AndroidClient',
      );
      addTearDown(() async {
        await serverController.disposeAsync();
        await clientController.disposeAsync();
      });

      await serverController.startServices(
        bindAddress: InternetAddress.loopbackIPv4,
      );
      await clientController.startServices(
        bindAddress: InternetAddress.loopbackIPv4,
      );

      final serverPort = serverController.boundTransportPort!;

      // 1. Certificate pinning rejects a mismatched fingerprint immediately.
      final badPeer = PeerDevice(
        deviceId: serverController.localDeviceId,
        deviceName: 'DesktopServer',
        platform: DevicePlatform.linux,
        address: InternetAddress.loopbackIPv4.address,
        tcpPort: serverPort,
        certFingerprint: 'sha256:${'0' * 64}',
        capabilities: const {},
        lastSeen: DateTime.now(),
      );
      await clientController.pairWithPeer(
        peer: badPeer,
        pin: serverController.pairingPin,
      );
      expect(clientController.isConnected, isFalse);
      expect(clientController.pairingError, contains('CertificatePinningException'));

      // 2. Wrong PIN fails mutual pairing.
      final goodPeer = badPeer.copyWith(
        certFingerprint: serverController.localFingerprint,
      );
      await clientController.pairWithPeer(peer: goodPeer, pin: '000000');
      await Future<void>.delayed(const Duration(milliseconds: 150));
      expect(clientController.isConnected, isFalse);
      expect(serverController.isPeerTrusted(clientController.localDeviceId), isFalse);

      // 3. Valid QR pairing succeeds and persists trust on both sides.
      final qrPayload = serverController.buildPairingPayload();
      await clientController.pairFromQrPayload(
        qrPayload,
        overrideHost: InternetAddress.loopbackIPv4.address,
      );
      await Future<void>.delayed(const Duration(milliseconds: 150));

      expect(clientController.isConnected, isTrue);
      expect(serverController.isConnected, isTrue);
      expect(serverController.isPeerTrusted(clientController.localDeviceId), isTrue);
      expect(clientController.isPeerTrusted(serverController.localDeviceId), isTrue);
      expect(serverController.stealthMode, isTrue);
      expect(clientController.stealthMode, isTrue);

      final serverPairCode = IdentityService.derivePairIdentificationCode(
        serverController.trustedPeers.first.pairSecret,
      );
      final clientPairCode = IdentityService.derivePairIdentificationCode(
        clientController.trustedPeers.first.pairSecret,
      );
      expect(serverPairCode, matches(RegExp(r'^[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}$')));
      expect(clientPairCode, serverPairCode);
      expect(
        IdentityService.derivePairIdentificationCode('other-secret'),
        isNot(serverPairCode),
      );

      // 4. Simulate controller restart on the same Wi-Fi -> auto-reconnects
      // automatically with no QR scan or PIN needed.
      clientController.dispose();
      final restartedClient = ControlController(
        identityStore: IdentityStore(storageDirectory: clientDir),
        discoveryService: _NoopDiscoveryService(),
        transportServer: LocalTransportServer(port: 0),
        localPlatform: DevicePlatform.android,
        localDeviceName: 'AndroidClient',
      );
      addTearDown(restartedClient.disposeAsync);

      await restartedClient.startServices(
        bindAddress: InternetAddress.loopbackIPv4,
      );
      await Future<void>.delayed(const Duration(milliseconds: 250));
      expect(restartedClient.isConnected, isTrue);
      expect(serverController.isConnected, isTrue);

      // 5. Rejects unpaired third-party pairHello (plaintext or wrong secret).
      await restartedClient.disconnect();
      final rogueTransport = LocalTransportServer(port: 0);
      addTearDown(rogueTransport.dispose);
      final rogueSession = await rogueTransport.connect(
        InternetAddress.loopbackIPv4.address,
        serverPort,
        expectedFingerprint: serverController.localFingerprint,
      );
      final rogueRespFuture = rogueSession.messages.first;
      rogueSession.sendMessage(
        ProtocolMessage(
          id: 'rogue-1',
          type: MessageTypes.pairHello,
          timestampMs: DateTime.now().millisecondsSinceEpoch,
          payload: {
            'deviceId': restartedClient.localDeviceId,
            'authProof': 'forged',
          },
        ),
      );
      final rogueResp = await rogueRespFuture;
      expect(rogueResp.payload['accepted'], isFalse);
      await rogueSession.close();
    });

    test('Encrypted pairHello hides device identity from third parties', () {
      final cipher = BeaconCipher();
      const pairSecret = 'pair-secret-123';
      final envelope = cipher.encrypt(
        {
          'deviceId': 'secret-uuid-999',
          'deviceName': 'MyPrivatePhone',
          'certFingerprint': 'sha256:cafebabe',
          'pairIdCode': IdentityService.derivePairIdentificationCode(pairSecret),
        },
        pairSecret: pairSecret,
        domain: BeaconCipher.identityDomain,
      );
      final wireJson = jsonEncode({'v': 1, 'encryptedIdentity': envelope});
      expect(wireJson, isNot(contains('secret-uuid-999')));
      expect(wireJson, isNot(contains('MyPrivatePhone')));
      expect(wireJson, isNot(contains('cafebabe')));
      expect(
        BeaconCipher.decrypt(
          envelope,
          pairSecret: pairSecret,
          domain: BeaconCipher.beaconDomain,
        ),
        isNull,
      );
      expect(
        BeaconCipher.decrypt(
          envelope,
          pairSecret: pairSecret,
          domain: BeaconCipher.identityDomain,
        )?['deviceName'],
        'MyPrivatePhone',
      );
    });

    test('BeaconCipher encrypts beacons so unpaired LAN devices cannot read them',
        () {
      final cipher = BeaconCipher();
      const secretA = 'secret-pair-a';
      const secretB = 'secret-pair-b';
      final beacon = {
        'deviceId': 'rx-1',
        'deviceName': 'SecretPC',
        'platform': 'linux',
        'tcpPort': 45821,
        'certFingerprint': 'sha256:abcd',
      };

      final encrypted = cipher.encrypt(beacon, pairSecret: secretA);
      expect(encrypted['enc'], 'aes-256-gcm');
      expect(jsonEncode(encrypted), isNot(contains('SecretPC')));

      expect(BeaconCipher.decrypt(encrypted, pairSecret: secretB), isNull);
      final decrypted = BeaconCipher.decrypt(encrypted, pairSecret: secretA);
      expect(decrypted?['deviceName'], 'SecretPC');

      // Stealth mode drops plaintext beacons and accepts matching encrypted ones.
      final discovery = UdpDiscoveryService(enableMdns: false)
        ..updatePrivacyConfig(pairSecrets: [secretA], stealthMode: true);
      discovery.ingestBeaconPayload(
        utf8.encode(jsonEncode(beacon)),
        sourceAddress: '192.168.1.10',
      );
      expect(discovery.currentPeers, isEmpty);

      discovery.ingestBeaconPayload(
        utf8.encode(jsonEncode(encrypted)),
        sourceAddress: '192.168.1.10',
      );
      expect(discovery.currentPeers, hasLength(1));
      expect(discovery.currentPeers.first.deviceName, 'SecretPC');
    });

    test('X509Generator produces distinct identities', () {
      final gen = X509Generator();
      final a = gen.generate(commonName: 'a');
      final b = gen.generate(commonName: 'b');
      expect(a.sha256Fingerprint, isNot(b.sha256Fingerprint));
      expect(a.certificatePem, contains('BEGIN CERTIFICATE'));
      expect(a.privateKeyPem, contains('BEGIN PRIVATE KEY'));
    });
  });
}
