import 'dart:convert';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yeomai_sync/platform/direct_identity_io.dart';

void main() {
  test('verifies the Bonjour advertisement signature', () async {
    final keyPair = await Ed25519().newKeyPair();
    final publicKeyObject = await keyPair.extractPublicKey();
    final publicKey = base64Url
        .encode(publicKeyObject.bytes)
        .replaceAll('=', '');
    final value = [
      'yeomaisync-lan-v1',
      '1',
      '0198d94c-2000-7000-8000-000000000099',
      '2',
      publicKey,
      'p2YmPtwHAml7ngRonMQeA2Zk_TW1vMYEzK787idf3G8',
      '1796406979957',
    ].join('\n');
    final signature = await Ed25519().sign(
      utf8.encode(value),
      keyPair: keyPair,
    );
    final signatureText = base64Url.encode(signature.bytes).replaceAll('=', '');

    expect(publicKeyObject.bytes, hasLength(32));
    expect(signature.bytes, hasLength(64));
    expect(
      await Ed25519().verify(
        utf8.encode(value),
        signature: Signature(signature.bytes, publicKey: publicKeyObject),
      ),
      isTrue,
    );

    expect(
      await DirectIdentity.verify(
        publicKey: publicKey,
        value: value,
        signature: signatureText,
      ),
      isTrue,
    );
  });
}
