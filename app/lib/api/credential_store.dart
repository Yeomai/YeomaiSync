import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

class CredentialStore {
  static const _storage = FlutterSecureStorage(
    mOptions: MacOsOptions(usesDataProtectionKeychain: false),
  );
  static const _tokenKey = 'session_token';

  Future<String?> read() async {
    if (kIsWeb) return null;
    try {
      return await _storage.read(
        key: _tokenKey,
      ).timeout(const Duration(seconds: 3));
    } catch (error) {
      debugPrint('Secure token read unavailable: $error');
      return null;
    }
  }

  Future<void> write(String token) async {
    if (kIsWeb) return;
    try {
      await _storage.write(
        key: _tokenKey,
        value: token,
      ).timeout(const Duration(seconds: 3));
    } catch (error) {
      debugPrint('Secure token write unavailable: $error');
    }
  }

  Future<void> clear() async {
    if (kIsWeb) return;
    try {
      await _storage.delete(key: _tokenKey).timeout(const Duration(seconds: 3));
    } catch (error) {
      debugPrint('Secure token delete unavailable: $error');
    }
  }
}

