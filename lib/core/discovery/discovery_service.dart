import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:multicast_dns/multicast_dns.dart';

import '../config/app_config.dart';
import '../crypto/beacon_cipher.dart';
import '../models/device.dart';

/// Abstraction for local-network peer discovery (UDP broadcast / mDNS).
abstract class DiscoveryService {
  Stream<List<PeerDevice>> get peersStream;
  bool get isUdpActive;
  bool get isMdnsActive;

  Future<void> start({
    required String localDeviceId,
    required String localDeviceName,
    required DevicePlatform localPlatform,
    required int tcpPort,
    required String certFingerprint,
    required Set<DeviceCapability> capabilities,
    List<String> pairSecrets = const [],
    bool stealthMode = false,
  });

  /// Updates the active paired secrets used to encrypt/decrypt LAN beacons
  /// and toggles whether unencrypted discovery beacons are broadcast.
  void updatePrivacyConfig({
    required List<String> pairSecrets,
    required bool stealthMode,
  });

  Future<void> stop();
}

/// UDP broadcast + mDNS LAN discovery implementation with AES-256-GCM encrypted
/// beacons for paired devices.
class UdpDiscoveryService implements DiscoveryService {
  UdpDiscoveryService({
    this.discoveryPort = AppConfig.discoveryPort,
    this.peerDiscoveryPort = 0,
    this.beaconInterval = AppConfig.beaconInterval,
    this.peerStaleTimeout = AppConfig.peerStaleTimeout,
    this.enableMdns = true,
    BeaconCipher? beaconCipher,
  }) : _beaconCipher = beaconCipher ?? BeaconCipher();

  final int discoveryPort;
  final int peerDiscoveryPort;
  final Duration beaconInterval;
  final Duration peerStaleTimeout;
  final bool enableMdns;
  final BeaconCipher _beaconCipher;

  final StreamController<List<PeerDevice>> _peersController =
      StreamController<List<PeerDevice>>.broadcast();
  final Map<String, PeerDevice> _peersById = {};

  RawDatagramSocket? _socket;
  MDnsClient? _mdnsClient;
  Timer? _beaconTimer;
  Timer? _mdnsTimer;
  Timer? _pruneTimer;
  String? _localDeviceId;
  Map<String, dynamic>? _beaconMap;
  List<int>? _plaintextBeaconBytes;
  List<String> _pairSecrets = const [];
  bool _stealthMode = false;
  bool _udpActive = false;
  bool _mdnsActive = false;
  bool _stopped = false;

  @override
  Stream<List<PeerDevice>> get peersStream => _peersController.stream;

  @override
  bool get isUdpActive => _udpActive;

  @override
  bool get isMdnsActive => _mdnsActive;

  List<PeerDevice> get currentPeers =>
      _peersById.values.toList(growable: false);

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
  }) async {
    await stop();
    _stopped = false;
    _localDeviceId = localDeviceId;
    _pairSecrets = List<String>.from(pairSecrets);
    _stealthMode = stealthMode;

    _beaconMap = {
      'protocolVersion': AppConfig.protocolVersion,
      'deviceId': localDeviceId,
      'deviceName': localDeviceName,
      'platform': localPlatform.name,
      'tcpPort': tcpPort,
      'certFingerprint': certFingerprint,
      'capabilities': capabilities.map((c) => c.name).toList(growable: false),
    };
    _plaintextBeaconBytes = utf8.encode(jsonEncode(_beaconMap));

    final socket = await RawDatagramSocket.bind(
      peerDiscoveryPort > 0
          ? InternetAddress.loopbackIPv4
          : InternetAddress.anyIPv4,
      discoveryPort,
      reuseAddress: true,
      reusePort: !Platform.isWindows,
    );
    socket.broadcastEnabled = true;
    _socket = socket;
    _udpActive = true;

    socket.listen(
      (event) {
        if (event != RawSocketEvent.read) return;
        while (true) {
          final datagram = socket.receive();
          if (datagram == null) break;
          _handleDatagram(datagram);
        }
      },
      onError: (Object _) {
        // Ignore transient Windows WSAECONNRESET / ICMP unreachable errors
        // on UDP sockets so the discovery listener stays active.
      },
      cancelOnError: false,
    );

    _sendBeacon();
    _beaconTimer = Timer.periodic(beaconInterval, (_) => _sendBeacon());
    _pruneTimer = Timer.periodic(
      const Duration(seconds: 3),
      (_) => _pruneStalePeers(),
    );

    if (enableMdns && !_stealthMode) {
      await _startMdnsBrowser();
    }
  }

  @override
  void updatePrivacyConfig({
    required List<String> pairSecrets,
    required bool stealthMode,
  }) {
    _pairSecrets = List<String>.from(pairSecrets);
    _stealthMode = stealthMode;
    if (_udpActive) {
      _sendBeacon();
    }
  }

  Future<void> _startMdnsBrowser() async {
    try {
      final client = MDnsClient(
        rawDatagramSocketFactory: (
          dynamic host,
          int port, {
          bool reuseAddress = true,
          bool reusePort = true,
          int ttl = 1,
        }) {
          return RawDatagramSocket.bind(
            host,
            port,
            reuseAddress: reuseAddress,
            reusePort: Platform.isWindows ? false : reusePort,
            ttl: ttl,
          );
        },
      );
      await client.start(onError: (Object _) {});
      _mdnsClient = client;
      _mdnsActive = true;
      unawaited(_pollMdns());
      _mdnsTimer = Timer.periodic(
        const Duration(seconds: 6),
        (_) => unawaited(_pollMdns()),
      );
    } on Object {
      _mdnsActive = false;
    }
  }

  Future<void> _pollMdns() async {
    final client = _mdnsClient;
    if (client == null || _stealthMode || _stopped) return;
    try {
      await for (final ptr in client.lookup<PtrResourceRecord>(
        ResourceRecordQuery.serverPointer(AppConfig.mdnsServiceType),
      )) {
        if (_stopped || _stealthMode) return;
        await for (final srv in client.lookup<SrvResourceRecord>(
          ResourceRecordQuery.service(ptr.domainName),
        )) {
          if (_stopped || _stealthMode) return;
          String? resolvedIp;
          await for (final ip in client.lookup<IPAddressResourceRecord>(
            ResourceRecordQuery.addressIPv4(srv.target),
          )) {
            resolvedIp = ip.address.address;
            break;
          }
          if (resolvedIp == null || _stopped) continue;

          final txtMeta = <String, String>{};
          await for (final txt in client.lookup<TxtResourceRecord>(
            ResourceRecordQuery.text(ptr.domainName),
          )) {
            if (_stopped) return;
            for (final line in txt.text.split('\n')) {
              final idx = line.indexOf('=');
              if (idx > 0) {
                txtMeta[line.substring(0, idx)] = line.substring(idx + 1);
              }
            }
          }

          final deviceId = txtMeta['id'];
          final fp = txtMeta['fp'];
          if (deviceId == null || fp == null || deviceId == _localDeviceId) {
            continue;
          }

          upsertDiscoveredPeer(
            deviceId: deviceId,
            deviceName: txtMeta['name'] ?? ptr.domainName,
            platform: DevicePlatform.fromWire(txtMeta['platform']),
            address: resolvedIp,
            tcpPort: srv.port,
            certFingerprint: fp,
            capabilities: _parseCapabilities(txtMeta['caps']?.split(',')),
          );
        }
      }
    } on Object {
      // Ignore transient mDNS lookup failures while interfaces switch.
    }
  }

  void _sendBeacon() {
    final socket = _socket;
    final beaconMap = _beaconMap;
    if (socket == null || beaconMap == null) return;

    // Broadcast AES-256-GCM encrypted beacons for each paired device so only
    // paired peers can read our LAN IP/port/identity.
    for (final secret in _pairSecrets) {
      if (secret.isEmpty) continue;
      final encrypted = _beaconCipher.encrypt(beaconMap, pairSecret: secret);
      _sendUdpBytes(socket, utf8.encode(jsonEncode(encrypted)));
    }

    // Only emit plaintext discovery beacons when stealth mode is off.
    if (!_stealthMode && _plaintextBeaconBytes != null) {
      _sendUdpBytes(socket, _plaintextBeaconBytes!);
    }
  }

  void _sendUdpBytes(RawDatagramSocket socket, List<int> bytes) {
    if (peerDiscoveryPort > 0) {
      try {
        socket.send(bytes, InternetAddress.loopbackIPv4, peerDiscoveryPort);
      } on SocketException {
        // Ignore transient loopback errors.
      }
      return;
    }
    try {
      socket.send(bytes, InternetAddress('255.255.255.255'), discoveryPort);
    } on SocketException {
      // Ignore transient network interface errors when Wi-Fi is toggling.
    }
  }

  /// Parses an incoming discovery beacon (plaintext or AES-256-GCM encrypted).
  void ingestBeaconPayload(
    List<int> rawBytes, {
    required String sourceAddress,
    DateTime? now,
  }) {
    try {
      final decoded = jsonDecode(utf8.decode(rawBytes));
      if (decoded is! Map<String, dynamic>) return;

      Map<String, dynamic>? payload;
      if (decoded['enc'] == 'aes-256-gcm') {
        for (final secret in _pairSecrets) {
          if (secret.isEmpty) continue;
          final decrypted = BeaconCipher.decrypt(decoded, pairSecret: secret);
          if (decrypted != null) {
            payload = decrypted;
            break;
          }
        }
        if (payload == null) return;
      } else {
        if (_stealthMode) return;
        payload = decoded;
      }

      final deviceId = payload['deviceId'];
      final deviceName = payload['deviceName'];
      final tcpPort = payload['tcpPort'];
      final certFingerprint = payload['certFingerprint'];
      if (deviceId is! String ||
          deviceName is! String ||
          tcpPort is! int ||
          certFingerprint is! String) {
        return;
      }
      if (deviceId == _localDeviceId) return;

      final capsRaw = payload['capabilities'];
      final capabilities = capsRaw is List
          ? _parseCapabilities(capsRaw.whereType<String>())
          : const <DeviceCapability>{};

      upsertDiscoveredPeer(
        deviceId: deviceId,
        deviceName: deviceName,
        platform: DevicePlatform.fromWire(payload['platform'] as String?),
        address: sourceAddress,
        tcpPort: tcpPort,
        certFingerprint: certFingerprint,
        capabilities: capabilities,
        now: now,
      );
    } on FormatException {
      // Ignore malformed LAN packets from unrelated services.
    }
  }

  void upsertDiscoveredPeer({
    required String deviceId,
    required String deviceName,
    required DevicePlatform platform,
    required String address,
    required int tcpPort,
    required String certFingerprint,
    required Set<DeviceCapability> capabilities,
    DateTime? now,
  }) {
    _peersById[deviceId] = PeerDevice(
      deviceId: deviceId,
      deviceName: deviceName,
      platform: platform,
      address: address,
      tcpPort: tcpPort,
      certFingerprint: certFingerprint,
      capabilities: capabilities,
      lastSeen: now ?? DateTime.now(),
    );
    _emitPeers();
  }

  static Set<DeviceCapability> _parseCapabilities(Iterable<String>? raw) {
    if (raw == null) return const {};
    final result = <DeviceCapability>{};
    for (final entry in raw) {
      final parsed = DeviceCapability.fromWire(entry.trim());
      if (parsed != null) result.add(parsed);
    }
    return result;
  }

  void _handleDatagram(Datagram datagram) {
    ingestBeaconPayload(
      datagram.data,
      sourceAddress: datagram.address.address,
    );
  }

  void _pruneStalePeers() {
    final cutoff = DateTime.now().subtract(peerStaleTimeout);
    final before = _peersById.length;
    _peersById.removeWhere((_, peer) => peer.lastSeen.isBefore(cutoff));
    if (_peersById.length != before) {
      _emitPeers();
    }
  }

  void _emitPeers() {
    if (!_peersController.isClosed) {
      _peersController.add(currentPeers);
    }
  }

  @override
  Future<void> stop() async {
    _stopped = true;
    _beaconTimer?.cancel();
    _beaconTimer = null;
    _mdnsTimer?.cancel();
    _mdnsTimer = null;
    _pruneTimer?.cancel();
    _pruneTimer = null;
    _socket?.close();
    _socket = null;
    _mdnsClient?.stop();
    _mdnsClient = null;
    _udpActive = false;
    _mdnsActive = false;
    _peersById.clear();
  }

  Future<void> dispose() async {
    await stop();
    await _peersController.close();
  }
}
