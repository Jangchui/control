import 'dart:convert';
import 'dart:io';

/// Supported operating systems in the Control bridge ecosystem.
enum DevicePlatform {
  windows,
  macos,
  linux,
  android,
  ios,
  unknown;

  static DevicePlatform detectCurrent() {
    final override = Platform.environment['CONTROL_PLATFORM']?.trim().toLowerCase();
    if (override != null && override.isNotEmpty) {
      final parsed = fromWire(override);
      if (parsed != DevicePlatform.unknown) return parsed;
    }
    if (Platform.isWindows) return DevicePlatform.windows;
    if (Platform.isMacOS) return DevicePlatform.macos;
    if (Platform.isLinux) return DevicePlatform.linux;
    if (Platform.isAndroid) return DevicePlatform.android;
    if (Platform.isIOS) return DevicePlatform.ios;
    return DevicePlatform.unknown;
  }

  static DevicePlatform fromWire(String? value) {
    return DevicePlatform.values.firstWhere(
      (e) => e.name == value,
      orElse: () => DevicePlatform.unknown,
    );
  }

  bool get isDesktop =>
      this == DevicePlatform.windows ||
      this == DevicePlatform.macos ||
      this == DevicePlatform.linux;

  bool get supportsRemoteControlTarget =>
      isDesktop || this == DevicePlatform.android;

  String get displayLabel {
    switch (this) {
      case DevicePlatform.windows:
        return 'Windows';
      case DevicePlatform.macos:
        return 'macOS';
      case DevicePlatform.linux:
        return 'Linux';
      case DevicePlatform.android:
        return 'Android';
      case DevicePlatform.ios:
        return 'iOS';
      case DevicePlatform.unknown:
        return 'Unknown';
    }
  }
}

/// Feature flags advertised during discovery and pairing.
enum DeviceCapability {
  fileTransfer,
  inputSender,
  inputReceiver,
  clipboardSync,
  mediaControl,
  screenMirrorSender,
  screenMirrorViewer,
  adbControl;

  static DeviceCapability? fromWire(String value) {
    for (final cap in DeviceCapability.values) {
      if (cap.name == value) return cap;
    }
    return null;
  }

  static Set<DeviceCapability> defaultsFor(DevicePlatform platform) {
    if (platform.isDesktop) {
      return {
        DeviceCapability.fileTransfer,
        DeviceCapability.inputReceiver,
        DeviceCapability.clipboardSync,
        DeviceCapability.mediaControl,
        DeviceCapability.screenMirrorViewer,
        DeviceCapability.adbControl,
      };
    }
    if (platform == DevicePlatform.android) {
      return {
        DeviceCapability.fileTransfer,
        DeviceCapability.inputSender,
        DeviceCapability.inputReceiver,
        DeviceCapability.clipboardSync,
        DeviceCapability.mediaControl,
        DeviceCapability.screenMirrorSender,
      };
    }
    // Stock iOS restricts background sockets and remote UI control.
    return {
      DeviceCapability.fileTransfer,
      DeviceCapability.inputSender,
      DeviceCapability.clipboardSync,
      DeviceCapability.mediaControl,
    };
  }
}

/// Discovered or connected peer device on the local network.
class PeerDevice {
  const PeerDevice({
    required this.deviceId,
    required this.deviceName,
    required this.platform,
    required this.address,
    required this.tcpPort,
    required this.certFingerprint,
    required this.capabilities,
    required this.lastSeen,
    this.isPaired = false,
    this.isConnected = false,
  });

  final String deviceId;
  final String deviceName;
  final DevicePlatform platform;
  final String address;
  final int tcpPort;
  final String certFingerprint;
  final Set<DeviceCapability> capabilities;
  final DateTime lastSeen;
  final bool isPaired;
  final bool isConnected;

  PeerDevice copyWith({
    String? deviceName,
    DevicePlatform? platform,
    String? address,
    int? tcpPort,
    String? certFingerprint,
    Set<DeviceCapability>? capabilities,
    DateTime? lastSeen,
    bool? isPaired,
    bool? isConnected,
  }) {
    return PeerDevice(
      deviceId: deviceId,
      deviceName: deviceName ?? this.deviceName,
      platform: platform ?? this.platform,
      address: address ?? this.address,
      tcpPort: tcpPort ?? this.tcpPort,
      certFingerprint: certFingerprint ?? this.certFingerprint,
      capabilities: capabilities ?? this.capabilities,
      lastSeen: lastSeen ?? this.lastSeen,
      isPaired: isPaired ?? this.isPaired,
      isConnected: isConnected ?? this.isConnected,
    );
  }
}

/// JSON payload encoded into a pairing QR code.
class PairingPayload {
  const PairingPayload({
    required this.version,
    required this.deviceId,
    required this.deviceName,
    required this.addresses,
    required this.port,
    required this.fingerprint,
    required this.pin,
  });

  final int version;
  final String deviceId;
  final String deviceName;
  final List<String> addresses;
  final int port;
  final String fingerprint;
  final String pin;

  Map<String, dynamic> toJson() => {
        'v': version,
        'id': deviceId,
        'name': deviceName,
        'addrs': addresses,
        'port': port,
        'fp': fingerprint,
        'pin': pin,
      };

  String encode() => jsonEncode(toJson());

  static PairingPayload decode(String raw) {
    final decoded = jsonDecode(raw);
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('Pairing payload must be a JSON object.');
    }
    final addrsRaw = decoded['addrs'];
    final addresses = addrsRaw is List
        ? addrsRaw.whereType<String>().toList(growable: false)
        : const <String>[];
    final deviceId = decoded['id'];
    final deviceName = decoded['name'];
    final port = decoded['port'];
    final fp = decoded['fp'];
    final pin = decoded['pin'];

    if (deviceId is! String ||
        deviceName is! String ||
        port is! int ||
        fp is! String ||
        pin is! String) {
      throw const FormatException('Missing required fields in pairing payload.');
    }

    return PairingPayload(
      version: (decoded['v'] as int?) ?? 1,
      deviceId: deviceId,
      deviceName: deviceName,
      addresses: addresses,
      port: port,
      fingerprint: fp,
      pin: pin,
    );
  }
}
