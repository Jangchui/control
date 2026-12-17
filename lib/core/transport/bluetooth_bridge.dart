import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../crypto/beacon_cipher.dart';
import '../crypto/identity_service.dart';
import '../protocol/protocol_message.dart';

/// Bonded or nearby Bluetooth device metadata reported by native OS APIs.
class BluetoothDeviceInfo {
  const BluetoothDeviceInfo({
    required this.name,
    required this.address,
    this.bonded = false,
  });

  final String name;
  final String address;
  final bool bonded;

  factory BluetoothDeviceInfo.fromMap(Map<Object?, Object?> map) {
    return BluetoothDeviceInfo(
      name: (map['name'] as String?) ?? 'Bluetooth Device',
      address: (map['address'] as String?) ?? '',
      bonded: (map['bonded'] as bool?) ?? false,
    );
  }
}

/// Snapshot of the local device's Bluetooth adapter and bonded peers.
class BluetoothStatus {
  const BluetoothStatus({
    required this.supported,
    required this.enabled,
    required this.connected,
    this.localAddress,
    this.localName,
    this.connectedAddress,
    this.bondedDevices = const [],
  });

  final bool supported;
  final bool enabled;
  final bool connected;
  final String? localAddress;
  final String? localName;
  final String? connectedAddress;
  final List<BluetoothDeviceInfo> bondedDevices;

  static const BluetoothStatus unsupported = BluetoothStatus(
    supported: false,
    enabled: false,
    connected: false,
  );
}

/// Envelope decoded from an authenticated encrypted Bluetooth frame.
class BluetoothDecodedEnvelope {
  const BluetoothDecodedEnvelope({
    required this.senderDeviceId,
    required this.pairIdCode,
    required this.message,
    this.wifiSsid,
    this.lanAddress,
    this.tcpPort,
  });

  final String senderDeviceId;
  final String pairIdCode;
  final ProtocolMessage message;
  final String? wifiSsid;
  final String? lanAddress;
  final int? tcpPort;
}

/// Bridge for Bluetooth RFCOMM connectivity and AES-256-GCM encrypted
/// pair-only device identification over Bluetooth.
class BluetoothBridge {
  BluetoothBridge({
    MethodChannel? channel,
    EventChannel? frameChannel,
    BeaconCipher? cipher,
  })  : _channel = channel ?? const MethodChannel('control.bridge/native'),
        _frameChannel =
            frameChannel ?? const EventChannel('control.bridge/bluetooth_frames'),
        _cipher = cipher ?? BeaconCipher();

  /// Shared Control SPP/RFCOMM service UUID used by Android & Desktop peers.
  static const String serviceUuid = '8d7b2e10-4c9a-4b11-9e20-458210000001';

  final MethodChannel _channel;
  final EventChannel _frameChannel;
  final BeaconCipher _cipher;

  bool get _hasServicesBinding {
    try {
      ServicesBinding.instance;
      return true;
    } on FlutterError {
      return false;
    }
  }

  Future<T?> _invokeSafely<T>(
    String method, [
    Map<String, dynamic>? arguments,
  ]) async {
    if (!_hasServicesBinding) return null;
    try {
      return await _channel.invokeMethod<T>(method, arguments);
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  /// Incoming raw framed payloads from an active native Bluetooth RFCOMM socket.
  Stream<Uint8List> get rawFramesStream {
    if (!_hasServicesBinding) return const Stream.empty();
    return _frameChannel
        .receiveBroadcastStream()
        .where((event) => event is Uint8List)
        .cast<Uint8List>()
        .handleError((Object _) {}, test: (e) => e is MissingPluginException);
  }

  Future<BluetoothStatus> getStatus() async {
    final map = await _invokeSafely<Map<Object?, Object?>>('bluetooth.getStatus');
    if (map == null) return BluetoothStatus.unsupported;
    final bondedRaw = map['bondedDevices'];
    final bonded = <BluetoothDeviceInfo>[];
    if (bondedRaw is List) {
      for (final entry in bondedRaw.whereType<Map<Object?, Object?>>()) {
        final info = BluetoothDeviceInfo.fromMap(entry);
        if (info.address.isNotEmpty) bonded.add(info);
      }
    }
    return BluetoothStatus(
      supported: (map['supported'] as bool?) ?? false,
      enabled: (map['enabled'] as bool?) ?? false,
      connected: (map['connected'] as bool?) ?? false,
      localAddress: map['localAddress'] as String?,
      localName: map['localName'] as String?,
      connectedAddress: map['connectedAddress'] as String?,
      bondedDevices: bonded,
    );
  }

  Future<bool> startServer() async {
    final ok = await _invokeSafely<bool>(
      'bluetooth.startServer',
      {'uuid': serviceUuid},
    );
    return ok ?? false;
  }

  Future<bool> connect(String address) async {
    if (address.trim().isEmpty) return false;
    final ok = await _invokeSafely<bool>('bluetooth.connect', {
      'address': address.trim(),
      'uuid': serviceUuid,
    });
    return ok ?? false;
  }

  Future<bool> sendRawFrame(Uint8List bytes) async {
    final ok = await _invokeSafely<bool>('bluetooth.sendFrame', {
      'bytes': bytes,
    });
    return ok ?? false;
  }

  Future<void> disconnect() => _invokeSafely<void>('bluetooth.disconnect');

  /// Encrypts a [ProtocolMessage] and pair-only identification metadata using
  /// [pairSecret] so third-party Bluetooth listeners cannot read or spoof it.
  Uint8List encodeEncryptedFrame({
    required String pairSecret,
    required String senderDeviceId,
    required ProtocolMessage message,
    String? wifiSsid,
    String? lanAddress,
    int? tcpPort,
  }) {
    final envelope = _cipher.encrypt(
      {
        'senderDeviceId': senderDeviceId,
        'pairIdCode': IdentityService.derivePairIdentificationCode(pairSecret),
        'message': message.toJson(),
        if (wifiSsid != null && wifiSsid.isNotEmpty) 'wifiSsid': wifiSsid,
        if (lanAddress != null && lanAddress.isNotEmpty)
          'lanAddress': lanAddress,
        if (tcpPort != null) 'tcpPort': tcpPort,
      },
      pairSecret: pairSecret,
      domain: BeaconCipher.bluetoothDomain,
    );
    return Uint8List.fromList(utf8.encode(jsonEncode(envelope)));
  }

  /// Attempts to decrypt and verify an incoming Bluetooth frame against
  /// [pairSecret]. Returns `null` if tampered or from an unpaired device.
  BluetoothDecodedEnvelope? decodeEncryptedFrame(
    Uint8List bytes, {
    required String pairSecret,
    String? expectedSenderDeviceId,
  }) {
    if (pairSecret.isEmpty) return null;
    try {
      final raw = jsonDecode(utf8.decode(bytes));
      if (raw is! Map<String, dynamic>) return null;
      final decrypted = BeaconCipher.decrypt(
        raw,
        pairSecret: pairSecret,
        domain: BeaconCipher.bluetoothDomain,
      );
      if (decrypted == null) return null;

      final senderId = decrypted['senderDeviceId'] as String?;
      final pairIdCode = decrypted['pairIdCode'] as String?;
      final msgMap = decrypted['message'];
      if (senderId == null ||
          pairIdCode == null ||
          msgMap is! Map<String, dynamic>) {
        return null;
      }
      if (expectedSenderDeviceId != null &&
          senderId != expectedSenderDeviceId) {
        return null;
      }
      final expectedCode =
          IdentityService.derivePairIdentificationCode(pairSecret);
      if (!IdentityService.constantTimeEquals(pairIdCode, expectedCode)) {
        return null;
      }

      final message = ProtocolMessage.fromJson(msgMap);
      return BluetoothDecodedEnvelope(
        senderDeviceId: senderId,
        pairIdCode: pairIdCode,
        message: message,
        wifiSsid: decrypted['wifiSsid'] as String?,
        lanAddress: decrypted['lanAddress'] as String?,
        tcpPort: decrypted['tcpPort'] as int?,
      );
    } on FormatException {
      return null;
    }
  }
}
