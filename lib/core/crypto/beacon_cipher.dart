import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:pointycastle/export.dart';

/// AES-256-GCM authenticated encryption for LAN discovery beacons so
/// unpaired devices on the same Wi-Fi cannot read device names, ports, or
/// capabilities.
class BeaconCipher {
  BeaconCipher({Random? random}) : _random = random ?? Random.secure();

  static const String beaconDomain = 'control-beacon-v1';
  static const String identityDomain = 'control-identity-v1';
  static const String bluetoothDomain = 'control-bluetooth-v1';

  final Random _random;

  static Uint8List _deriveKey(
    String pairSecret, {
    String domain = beaconDomain,
  }) {
    final digest = crypto.sha256.convert(
      utf8.encode('$domain|$pairSecret'),
    );
    return Uint8List.fromList(digest.bytes);
  }

  /// Encrypts [payload] into a JSON-serializable AES-256-GCM envelope.
  Map<String, dynamic> encrypt(
    Map<String, dynamic> payload, {
    required String pairSecret,
    String domain = beaconDomain,
  }) {
    final key = _deriveKey(pairSecret, domain: domain);
    final nonce = Uint8List.fromList(
      List<int>.generate(12, (_) => _random.nextInt(256)),
    );
    final plaintext = Uint8List.fromList(utf8.encode(jsonEncode(payload)));

    final cipher = GCMBlockCipher(AESEngine())
      ..init(
        true,
        AEADParameters(
          KeyParameter(key),
          128,
          nonce,
          Uint8List(0),
        ),
      );

    final ciphertext = cipher.process(plaintext);
    return {
      'v': 1,
      'enc': 'aes-256-gcm',
      'nonce': base64Encode(nonce),
      'ct': base64Encode(ciphertext),
    };
  }

  /// Attempts to decrypt & authenticate [envelope] using [pairSecret].
  /// Returns `null` when the envelope is malformed or encrypted for a different peer.
  static Map<String, dynamic>? decrypt(
    Map<String, dynamic> envelope, {
    required String pairSecret,
    String domain = beaconDomain,
  }) {
    if (envelope['enc'] != 'aes-256-gcm') return null;
    final nonceB64 = envelope['nonce'];
    final ctB64 = envelope['ct'];
    if (nonceB64 is! String || ctB64 is! String) return null;

    try {
      final nonce = base64Decode(nonceB64);
      final ciphertext = base64Decode(ctB64);
      if (nonce.length != 12 || ciphertext.length < 16) return null;

      final key = _deriveKey(pairSecret, domain: domain);
      final cipher = GCMBlockCipher(AESEngine())
        ..init(
          false,
          AEADParameters(
            KeyParameter(key),
            128,
            nonce,
            Uint8List(0),
          ),
        );

      final plaintext = cipher.process(ciphertext);
      final decoded = jsonDecode(utf8.decode(plaintext));
      return decoded is Map<String, dynamic> ? decoded : null;
    } on InvalidCipherTextException {
      return null;
    } on FormatException {
      return null;
    }
  }
}
