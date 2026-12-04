import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:basic_utils/basic_utils.dart' hide Signature;
import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class DirectIdentity {
  DirectIdentity._({
    required this.seed,
    required this.publicKey,
    required this.keyGeneration,
    required this.certificatePem,
    required this.privateKeyPem,
    required this.tlsFingerprint,
    required this.certificatePath,
    required this.privateKeyPath,
  });

  final Uint8List seed;
  final String publicKey;
  final int keyGeneration;
  final String certificatePem;
  final String privateKeyPem;
  final String tlsFingerprint;
  final String certificatePath;
  final String privateKeyPath;

  static const _seedKey = 'direct_identity_seed_v1';
  static const _generationKey = 'direct_identity_generation_v1';
  static const _certificateKey = 'direct_tls_certificate_v1';
  static const _privateKeyKey = 'direct_tls_private_key_v1';

  static Future<DirectIdentity> load() async {
    final preferences = await SharedPreferences.getInstance();
    var seedValue = preferences.getString(_seedKey);
    if (seedValue == null) {
      final keyPair = await Ed25519().newKeyPair();
      final privateBytes = await keyPair.extractPrivateKeyBytes();
      seedValue = base64Url.encode(privateBytes);
      await preferences.setString(_seedKey, seedValue);
      await preferences.setInt(_generationKey, 1);
    }
    final seedBytes = base64Url.decode(seedValue);
    var generation = preferences.getInt(_generationKey) ?? 1;
    final keyPair = await Ed25519().newKeyPairFromSeed(seedBytes);
    final publicKeyBytes = await keyPair.extractPublicKey();

    var certificatePem = preferences.getString(_certificateKey);
    var privateKeyPem = preferences.getString(_privateKeyKey);
    if (certificatePem == null || privateKeyPem == null) {
      final rsa = CryptoUtils.generateRSAKeyPair();
      final privateKey = rsa.privateKey as RSAPrivateKey;
      final publicKey = rsa.publicKey as RSAPublicKey;
      final csr = X509Utils.generateRsaCsrPem(
        {'CN': 'YeomaiSync LAN'},
        privateKey,
        publicKey,
        san: const ['127.0.0.1', 'localhost'],
      );
      certificatePem = X509Utils.generateSelfSignedCertificate(
        privateKey,
        csr,
        3650,
        serialNumber: '${Random.secure().nextInt(1 << 31) + 1}',
      );
      privateKeyPem = CryptoUtils.encodeRSAPrivateKeyToPem(privateKey);
      await preferences.setString(_certificateKey, certificatePem);
      await preferences.setString(_privateKeyKey, privateKeyPem);
      generation += 1;
      await preferences.setInt(_generationKey, generation);
    }

    final support = await getApplicationSupportDirectory();
    final identityDirectory = Directory(
      p.join(support.path, 'direct_identity'),
    );
    await identityDirectory.create(recursive: true);
    final certificatePath = p.join(identityDirectory.path, 'certificate.pem');
    final privateKeyPath = p.join(identityDirectory.path, 'private.pem');
    await File(certificatePath).writeAsString(certificatePem, flush: true);
    await File(privateKeyPath).writeAsString(privateKeyPem, flush: true);
    final der = CryptoUtils.getBytesFromPEMString(certificatePem);
    return DirectIdentity._(
      seed: Uint8List.fromList(seedBytes),
      publicKey: _base64Url(publicKeyBytes.bytes),
      keyGeneration: generation,
      certificatePem: certificatePem,
      privateKeyPem: privateKeyPem,
      tlsFingerprint: _base64Url(sha256.convert(der).bytes),
      certificatePath: certificatePath,
      privateKeyPath: privateKeyPath,
    );
  }

  Future<String> sign(String value) async {
    final keyPair = await Ed25519().newKeyPairFromSeed(seed);
    final signature = await Ed25519().sign(
      utf8.encode(value),
      keyPair: keyPair,
    );
    return _base64Url(signature.bytes);
  }

  static Future<bool> verify({
    required String publicKey,
    required String value,
    required String signature,
  }) async {
    try {
      final publicBytes = base64Url.decode(base64Url.normalize(publicKey));
      final signatureBytes = base64Url.decode(base64Url.normalize(signature));
      return await Ed25519().verify(
        utf8.encode(value),
        signature: Signature(
          signatureBytes,
          publicKey: SimplePublicKey(publicBytes, type: KeyPairType.ed25519),
        ),
      );
    } catch (_) {
      return false;
    }
  }
}

String _base64Url(List<int> bytes) =>
    base64Url.encode(bytes).replaceAll('=', '');
