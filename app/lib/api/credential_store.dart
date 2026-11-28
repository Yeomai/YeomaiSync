import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

class CredentialStore {
  static const _tokenKey = 'session_token';

  Future<String?> read() async {
    if (kIsWeb) return null;
    try {
      final storage = await SharedPreferences.getInstance();
      return storage.getString(_tokenKey);
    } catch (error) {
      debugPrint('Local token read unavailable: $error');
      return null;
    }
  }

  Future<void> write(String token) async {
    if (kIsWeb) return;
    try {
      final storage = await SharedPreferences.getInstance();
      await storage.setString(_tokenKey, token);
    } catch (error) {
      debugPrint('Local token write unavailable: $error');
    }
  }

  Future<void> clear() async {
    if (kIsWeb) return;
    try {
      final storage = await SharedPreferences.getInstance();
      await storage.remove(_tokenKey);
    } catch (error) {
      debugPrint('Local token delete unavailable: $error');
    }
  }
}

