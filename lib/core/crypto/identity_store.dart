import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../models/device.dart';
import '../models/gesture_macro.dart';
import 'identity_service.dart';
import 'x509_generator.dart';

/// Persisted record of a paired/trusted peer device and its pinned TLS cert.
class TrustedPeerRecord {
  const TrustedPeerRecord({
    required this.deviceId,
    required this.deviceName,
    required this.platform,
    required this.certFingerprint,
    required this.lastKnownAddress,
    required this.lastKnownPort,
    required this.pairedAtMs,
    this.pairSecret = '',
    this.pairedWifiName,
    this.pairedSubnetPrefix,
    this.pairedBluetoothAddress,
  });

  final String deviceId;
  final String deviceName;
  final DevicePlatform platform;
  final String certFingerprint;
  final String lastKnownAddress;
  final int lastKnownPort;
  final int pairedAtMs;

  /// Per-pair 256-bit shared secret exchanged over TLS upon pairing for
  /// mutual client authentication on reconnect.
  final String pairSecret;

  /// Optional Wi-Fi SSID/name recorded when paired so out-of-bounds recovery
  /// waits for the same Wi-Fi network before reconnecting.
  final String? pairedWifiName;

  /// Optional IPv4 `/24` subnet prefix (e.g. `192.168.1`) recorded when paired
  /// as an OS-independent fallback when Wi-Fi SSID is unavailable.
  final String? pairedSubnetPrefix;

  /// Optional Bluetooth MAC/identifier of the paired peer for Bluetooth
  /// fallback connectivity and proximity identification.
  final String? pairedBluetoothAddress;

  TrustedPeerRecord copyWith({
    String? lastKnownAddress,
    int? lastKnownPort,
    String? pairSecret,
    String? pairedWifiName,
    String? pairedSubnetPrefix,
    String? pairedBluetoothAddress,
  }) {
    return TrustedPeerRecord(
      deviceId: deviceId,
      deviceName: deviceName,
      platform: platform,
      certFingerprint: certFingerprint,
      lastKnownAddress: lastKnownAddress ?? this.lastKnownAddress,
      lastKnownPort: lastKnownPort ?? this.lastKnownPort,
      pairedAtMs: pairedAtMs,
      pairSecret: pairSecret ?? this.pairSecret,
      pairedWifiName: pairedWifiName ?? this.pairedWifiName,
      pairedSubnetPrefix: pairedSubnetPrefix ?? this.pairedSubnetPrefix,
      pairedBluetoothAddress:
          pairedBluetoothAddress ?? this.pairedBluetoothAddress,
    );
  }

  Map<String, dynamic> toJson() => {
        'deviceId': deviceId,
        'deviceName': deviceName,
        'platform': platform.name,
        'certFingerprint': certFingerprint,
        'lastKnownAddress': lastKnownAddress,
        'lastKnownPort': lastKnownPort,
        'pairedAtMs': pairedAtMs,
        'pairSecret': pairSecret,
        if (pairedWifiName != null) 'pairedWifiName': pairedWifiName,
        if (pairedSubnetPrefix != null) 'pairedSubnetPrefix': pairedSubnetPrefix,
        if (pairedBluetoothAddress != null)
          'pairedBluetoothAddress': pairedBluetoothAddress,
      };

  static TrustedPeerRecord fromJson(Map<String, dynamic> json) {
    return TrustedPeerRecord(
      deviceId: json['deviceId'] as String,
      deviceName: json['deviceName'] as String,
      platform: DevicePlatform.fromWire(json['platform'] as String?),
      certFingerprint: json['certFingerprint'] as String,
      lastKnownAddress: (json['lastKnownAddress'] as String?) ?? '',
      lastKnownPort: (json['lastKnownPort'] as int?) ?? 45821,
      pairedAtMs: (json['pairedAtMs'] as int?) ?? 0,
      pairSecret: (json['pairSecret'] as String?) ?? '',
      pairedWifiName: json['pairedWifiName'] as String?,
      pairedSubnetPrefix: json['pairedSubnetPrefix'] as String?,
      pairedBluetoothAddress: json['pairedBluetoothAddress'] as String?,
    );
  }
}

/// Persisted local identity (UUID + X.509 TLS cert/key) and trusted peers list.
class LocalIdentityState {
  const LocalIdentityState({
    required this.deviceId,
    required this.certificatePem,
    required this.privateKeyPem,
    required this.sha256Fingerprint,
    required this.trustedPeers,
    this.stealthMode = false,
    this.gestureMacros = const {},
  });

  final String deviceId;
  final String certificatePem;
  final String privateKeyPem;
  final String sha256Fingerprint;
  final Map<String, TrustedPeerRecord> trustedPeers;
  final bool stealthMode;
  final Map<String, GestureMacro> gestureMacros;

  SecurityContext buildSecurityContext() {
    final context = SecurityContext(withTrustedRoots: false);
    context.useCertificateChainBytes(utf8.encode(certificatePem));
    context.usePrivateKeyBytes(utf8.encode(privateKeyPem));
    return context;
  }

  Map<String, dynamic> toJson() => {
        'deviceId': deviceId,
        'certificatePem': certificatePem,
        'privateKeyPem': privateKeyPem,
        'sha256Fingerprint': sha256Fingerprint,
        'stealthMode': stealthMode,
        'trustedPeers': [
          for (final peer in trustedPeers.values) peer.toJson(),
        ],
        if (gestureMacros.isNotEmpty)
          'gestureMacros': {
            for (final entry in gestureMacros.entries)
              entry.key: entry.value.toJson(),
          },
      };

  static LocalIdentityState fromJson(Map<String, dynamic> json) {
    final peersMap = <String, TrustedPeerRecord>{};
    final peersRaw = json['trustedPeers'];
    if (peersRaw is List) {
      for (final item in peersRaw.whereType<Map<String, dynamic>>()) {
        final record = TrustedPeerRecord.fromJson(item);
        peersMap[record.deviceId] = record;
      }
    }
    final macrosMap = <String, GestureMacro>{};
    final macrosRaw = json['gestureMacros'];
    if (macrosRaw is Map) {
      for (final entry in macrosRaw.entries) {
        final key = entry.key;
        final val = entry.value;
        if (key is String && val is Map) {
          macrosMap[key] =
              GestureMacro.fromJson(Map<String, dynamic>.from(val));
        }
      }
    }
    return LocalIdentityState(
      deviceId: json['deviceId'] as String,
      certificatePem: json['certificatePem'] as String,
      privateKeyPem: json['privateKeyPem'] as String,
      sha256Fingerprint: json['sha256Fingerprint'] as String,
      stealthMode: (json['stealthMode'] as bool?) ?? false,
      trustedPeers: peersMap,
      gestureMacros: macrosMap,
    );
  }
}

/// Loads and persists the local device identity and trusted peer store on disk.
class IdentityStore {
  IdentityStore({
    IdentityService? identityService,
    X509Generator? x509Generator,
    Directory? storageDirectory,
  })  : _identityService = identityService ?? IdentityService(),
        _x509Generator = x509Generator ?? X509Generator(),
        _storageDirectory = storageDirectory;

  final IdentityService _identityService;
  final X509Generator _x509Generator;
  final Directory? _storageDirectory;

  static const String _fileName = 'control_identity_v1.json';

  Future<LocalIdentityState> loadOrCreate() async {
    final file = await _resolveStoreFile();
    if (file != null && await file.exists()) {
      try {
        final decoded = jsonDecode(await file.readAsString());
        if (decoded is Map<String, dynamic>) {
          return LocalIdentityState.fromJson(decoded);
        }
      } on FormatException {
        // Regenerate clean state if the identity file was corrupted.
      }
    }

    final deviceId = _identityService.generateUuidV4();
    final certPair = _x509Generator.generate(commonName: deviceId);
    final fresh = LocalIdentityState(
      deviceId: deviceId,
      certificatePem: certPair.certificatePem,
      privateKeyPem: certPair.privateKeyPem,
      sha256Fingerprint: certPair.sha256Fingerprint,
      trustedPeers: {},
    );
    await save(fresh);
    return fresh;
  }

  Future<void> save(LocalIdentityState state) async {
    final file = await _resolveStoreFile();
    if (file == null) return;
    try {
      await file.parent.create(recursive: true);
      await file.writeAsString(jsonEncode(state.toJson()), flush: true);
    } on FileSystemException {
      // Fallback to user app-support directory if portable folder is read-only.
      if (_storageDirectory == null) {
        try {
          final fallbackDir = await getApplicationSupportDirectory();
          final fallbackFile = File('${fallbackDir.path}/$_fileName');
          await fallbackFile.parent.create(recursive: true);
          await fallbackFile.writeAsString(
            jsonEncode(state.toJson()),
            flush: true,
          );
        } on Object {
          // Ignore if fallback storage is also unavailable.
        }
      }
    }
  }

  static const String portableMarkerFile = '.portable';

  /// Returns the portable directory when running from a folder marked with
  /// `.portable` (or `CONTROL_PORTABLE_DIR`), otherwise `null`.
  Directory? resolvePortableDirectory() {
    if (_storageDirectory != null) return null;
    final envDir = Platform.environment['CONTROL_PORTABLE_DIR']?.trim();
    if (envDir != null && envDir.isNotEmpty) {
      return Directory(envDir);
    }
    if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) {
      try {
        final exeDir = File(Platform.resolvedExecutable).parent;
        if (File('${exeDir.path}/$portableMarkerFile').existsSync()) {
          return exeDir;
        }
      } on UnsupportedError {
        return null;
      }
    }
    return null;
  }

  bool get isPortableMode => resolvePortableDirectory() != null;

  Future<File?> resolveSessionLogFile() async {
    final portableDir = resolvePortableDirectory();
    if (portableDir != null) {
      return File('${portableDir.path}/debug_log.txt');
    }
    final identityFile = await _resolveStoreFile();
    if (identityFile == null) return null;
    return File('${identityFile.parent.path}/receiver_session.log');
  }

  Future<File?> _resolveStoreFile() async {
    if (_storageDirectory != null) {
      return File('${_storageDirectory.path}/$_fileName');
    }
    final portableDir = resolvePortableDirectory();
    if (portableDir != null) {
      return File('${portableDir.path}/$_fileName');
    }
    try {
      final dir = await getApplicationSupportDirectory();
      return File('${dir.path}/$_fileName');
    } on MissingPluginException {
      return null;
    } on UnsupportedError {
      return null;
    }
  }
}
