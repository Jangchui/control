import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart' as crypto;

/// Local device identity, pairing PIN generator, and fingerprint helpers.
class IdentityService {
  IdentityService({Random? random}) : _random = random ?? Random.secure();

  final Random _random;

  /// Generates a UUIDv4-formatted device or message identifier.
  String generateUuidV4() {
    final bytes = List<int>.generate(16, (_) => _random.nextInt(256));
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;

    String hex(int start, int end) => bytes
        .sublist(start, end)
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join();

    return '${hex(0, 4)}-${hex(4, 6)}-${hex(6, 8)}-${hex(8, 10)}-${hex(10, 16)}';
  }

  /// Generates a zero-padded 6-digit pairing PIN.
  String generatePairingPin() {
    final code = _random.nextInt(1000000);
    return code.toString().padLeft(6, '0');
  }

  /// Generates a placeholder SHA-256 style certificate fingerprint until
  /// native/X.509 key generation is wired in.
  String generatePlaceholderFingerprint() {
    final bytes = List<int>.generate(32, (_) => _random.nextInt(256));
    final hex = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    return 'sha256:$hex';
  }

  /// Formats a fingerprint into readable 4-char groups for visual verification.
  static String formatShortFingerprint(String fingerprint) {
    final clean = fingerprint.replaceFirst('sha256:', '').toUpperCase();
    final prefix = clean.length >= 16 ? clean.substring(0, 16) : clean;
    final groups = <String>[];
    for (var i = 0; i < prefix.length; i += 4) {
      final end = (i + 4 <= prefix.length) ? i + 4 : prefix.length;
      groups.add(prefix.substring(i, end));
    }
    return groups.join(' ');
  }

  /// Extracts `sha256:<hex>` fingerprint from a TLS `X509Certificate`.
  static String fingerprintFromCertificate(X509Certificate cert) {
    final digest = crypto.sha256.convert(cert.der);
    return 'sha256:$digest';
  }

  /// Computes a channel-bound HMAC-SHA256 pairing proof so the PIN itself is
  /// never transmitted in plaintext over the wire.
  static String computePinProof({
    required String pin,
    required String clientFingerprint,
    required String serverFingerprint,
  }) {
    final hmac = crypto.Hmac(crypto.sha256, utf8.encode(pin));
    final digest = hmac.convert(
      utf8.encode('$clientFingerprint|$serverFingerprint'),
    );
    return digest.toString();
  }

  /// Generates a 256-bit random hex secret for a paired device relationship.
  String generatePairSecret() {
    final bytes = List<int>.generate(32, (_) => _random.nextInt(256));
    return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }

  /// Computes a reconnect authentication proof bound to the server TLS cert.
  static String computeReconnectProof({
    required String pairSecret,
    required String clientDeviceId,
    required String serverFingerprint,
  }) {
    final hmac = crypto.Hmac(crypto.sha256, utf8.encode(pairSecret));
    final digest = hmac.convert(
      utf8.encode('$clientDeviceId|$serverFingerprint'),
    );
    return digest.toString();
  }

  /// Derives a pair-specific device identification code (`XXXX-XXXX-XXXX`)
  /// known only to the two paired devices sharing [pairSecret].
  static String derivePairIdentificationCode(String pairSecret) {
    if (pairSecret.isEmpty) return 'UNPAIRED';
    final hmac = crypto.Hmac(crypto.sha256, utf8.encode(pairSecret));
    final digest = hmac.convert(utf8.encode('control-pair-id-v1'));
    final hex = digest.toString().toUpperCase().substring(0, 12);
    return '${hex.substring(0, 4)}-${hex.substring(4, 8)}-${hex.substring(8, 12)}';
  }

  /// Verifies a channel-bound PIN proof in constant time.
  static bool verifyPinProof({
    required String expectedPin,
    required String clientFingerprint,
    required String serverFingerprint,
    required String providedProof,
  }) {
    final expectedProof = computePinProof(
      pin: expectedPin,
      clientFingerprint: clientFingerprint,
      serverFingerprint: serverFingerprint,
    );
    return constantTimeEquals(expectedProof, providedProof);
  }

  /// Constant-time string comparison for pairing PIN validation.
  static bool constantTimeEquals(String a, String b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
    }
    return diff == 0;
  }
}
