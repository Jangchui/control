import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:pointycastle/asn1.dart';
import 'package:pointycastle/export.dart';

/// Self-signed X.509 identity certificate and PKCS#8 private key in PEM format.
class DeviceCertificatePair {
  const DeviceCertificatePair({
    required this.certificatePem,
    required this.privateKeyPem,
    required this.certificateDer,
    required this.sha256Fingerprint,
  });

  final String certificatePem;
  final String privateKeyPem;
  final Uint8List certificateDer;

  /// Lowercase `sha256:<64 hex chars>` matching `X509Certificate.sha256` in `dart:io`.
  final String sha256Fingerprint;
}

/// Generates self-signed ECDSA P-256 X.509 v3 certificates for local TLS 1.3.
class X509Generator {
  X509Generator({Random? random}) : _random = random ?? Random.secure();

  final Random _random;

  DeviceCertificatePair generate({required String commonName}) {
    final secureRandom = _buildFortunaRandom();
    final domainParams = ECCurve_secp256r1();
    final keyGen = ECKeyGenerator()
      ..init(
        ParametersWithRandom(
          ECKeyGeneratorParameters(domainParams),
          secureRandom,
        ),
      );
    final pair = keyGen.generateKeyPair();
    final privateKey = pair.privateKey;
    final publicKey = pair.publicKey;

    final pkcs8Der = _encodePkcs8PrivateKey(privateKey, publicKey);
    final certDer = _encodeSelfSignedCertificate(
      commonName: commonName,
      privateKey: privateKey,
      publicKey: publicKey,
      secureRandom: secureRandom,
    );

    final digest = crypto.sha256.convert(certDer);
    final fingerprint = 'sha256:$digest';

    return DeviceCertificatePair(
      certificatePem: _toPem('CERTIFICATE', certDer),
      privateKeyPem: _toPem('PRIVATE KEY', pkcs8Der),
      certificateDer: certDer,
      sha256Fingerprint: fingerprint,
    );
  }

  FortunaRandom _buildFortunaRandom() {
    final seed = Uint8List.fromList(
      List<int>.generate(32, (_) => _random.nextInt(256)),
    );
    return FortunaRandom()..seed(KeyParameter(seed));
  }

  Uint8List _encodePkcs8PrivateKey(
    ECPrivateKey privateKey,
    ECPublicKey publicKey,
  ) {
    final dBytes = _bigIntToFixedBytes(privateKey.d!, 32);
    final pubBytes = publicKey.Q!.getEncoded(false);

    // RFC 5915 ECPrivateKey
    final ecPrivateKey = ASN1Sequence(
      elements: [
        ASN1Integer(BigInt.one),
        ASN1OctetString(octets: dBytes),
        ASN1Sequence(
          tag: 0xA1,
          elements: [ASN1BitString(stringValues: pubBytes)],
        ),
      ],
    );

    // RFC 5958 PrivateKeyInfo
    final pkcs8 = ASN1Sequence(
      elements: [
        ASN1Integer(BigInt.zero),
        ASN1Sequence(
          elements: [
            ASN1ObjectIdentifier([1, 2, 840, 10045, 2, 1]), // id-ecPublicKey
            ASN1ObjectIdentifier([1, 2, 840, 10045, 3, 1, 7]), // prime256v1
          ],
        ),
        ASN1OctetString(octets: ecPrivateKey.encode()),
      ],
    );
    return pkcs8.encode();
  }

  Uint8List _encodeSelfSignedCertificate({
    required String commonName,
    required ECPrivateKey privateKey,
    required ECPublicKey publicKey,
    required FortunaRandom secureRandom,
  }) {
    final now = DateTime.now().toUtc();
    final notBefore = now.subtract(const Duration(days: 1));
    final notAfter = DateTime.utc(now.year + 10, now.month, now.day);

    final serialBytes = Uint8List.fromList(
      List<int>.generate(16, (_) => _random.nextInt(256)),
    );
    // Ensure positive ASN.1 INTEGER with non-zero MSB.
    serialBytes[0] = (serialBytes[0] & 0x7f) | 0x01;
    final serial = _bytesToPositiveBigInt(serialBytes);

    final sigAlgId = ASN1Sequence(
      elements: [
        ASN1ObjectIdentifier([1, 2, 840, 10045, 4, 3, 2]), // ecdsa-with-SHA256
      ],
    );

    final name = ASN1Sequence(
      elements: [
        ASN1Set(
          elements: [
            ASN1Sequence(
              elements: [
                ASN1ObjectIdentifier([2, 5, 4, 3]), // commonName
                ASN1UTF8String(utf8StringValue: commonName),
              ],
            ),
          ],
        ),
      ],
    );

    final spki = ASN1Sequence(
      elements: [
        ASN1Sequence(
          elements: [
            ASN1ObjectIdentifier([1, 2, 840, 10045, 2, 1]), // id-ecPublicKey
            ASN1ObjectIdentifier([1, 2, 840, 10045, 3, 1, 7]), // prime256v1
          ],
        ),
        ASN1BitString(stringValues: publicKey.Q!.getEncoded(false)),
      ],
    );

    final tbsCertificate = ASN1Sequence(
      elements: [
        ASN1Sequence(tag: 0xA0, elements: [ASN1Integer(BigInt.from(2))]), // v3
        ASN1Integer(serial),
        sigAlgId,
        name,
        ASN1Sequence(
          elements: [
            ASN1UtcTime(notBefore),
            ASN1UtcTime(notAfter),
          ],
        ),
        name,
        spki,
      ],
    );

    final tbsDer = tbsCertificate.encode();
    final signer = ECDSASigner(SHA256Digest())
      ..init(
        true,
        ParametersWithRandom(
          PrivateKeyParameter<ECPrivateKey>(privateKey),
          secureRandom,
        ),
      );
    final sig = signer.generateSignature(tbsDer) as ECSignature;
    final sigDer = ASN1Sequence(
      elements: [ASN1Integer(sig.r), ASN1Integer(sig.s)],
    ).encode();

    final certificate = ASN1Sequence(
      elements: [
        tbsCertificate,
        sigAlgId,
        ASN1BitString(stringValues: sigDer),
      ],
    );
    return certificate.encode();
  }

  static Uint8List _bigIntToFixedBytes(BigInt value, int length) {
    final result = Uint8List(length);
    var v = value;
    for (var i = length - 1; i >= 0; i--) {
      result[i] = (v & BigInt.from(0xff)).toInt();
      v >>= 8;
    }
    return result;
  }

  static BigInt _bytesToPositiveBigInt(Uint8List bytes) {
    var result = BigInt.zero;
    for (final byte in bytes) {
      result = (result << 8) | BigInt.from(byte);
    }
    return result;
  }

  static String _toPem(String label, Uint8List der) {
    final b64 = base64Encode(der);
    final buffer = StringBuffer()..writeln('-----BEGIN $label-----');
    for (var i = 0; i < b64.length; i += 64) {
      final end = (i + 64 <= b64.length) ? i + 64 : b64.length;
      buffer.writeln(b64.substring(i, end));
    }
    buffer.write('-----END $label-----');
    return buffer.toString();
  }
}
