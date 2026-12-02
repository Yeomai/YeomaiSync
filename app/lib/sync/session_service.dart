import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../api/api_client.dart';
import '../model/login_session.dart';

typedef RestoredSession = ({bool authenticated, String? username});

class SessionService {
  SessionService(this.api);

  static const _serverKey = 'server_url';
  static const _usernameKey = 'last_username';

  final ApiClient api;

  Future<String?> savedServer() async {
    if (kIsWeb) return null;
    final preferences = await SharedPreferences.getInstance();
    return preferences.getString(_serverKey);
  }

  Future<RestoredSession> restore() async {
    final preferences = await SharedPreferences.getInstance();
    try {
      final authenticated = await api.restoreSession();
      return (
        authenticated: authenticated,
        username: authenticated
            ? api.username ?? preferences.getString(_usernameKey) ?? '已登录'
            : null,
      );
    } on ApiException {
      final authenticated =
          (!kIsWeb && api.token != null) ||
          (kIsWeb && preferences.getString(_usernameKey) != null);
      return (
        authenticated: authenticated,
        username: authenticated
            ? api.username ?? preferences.getString(_usernameKey) ?? '已登录'
            : null,
      );
    }
  }

  Future<String> login(
    String serverUrl,
    String username,
    String password,
  ) async {
    await api.login(serverUrl, username, password);
    final resolved = api.username ?? username;
    final preferences = await SharedPreferences.getInstance();
    await preferences.setString(_serverKey, serverUrl);
    await preferences.setString(_usernameKey, resolved);
    return resolved;
  }

  Future<void> logout() => api.logout();

  Future<String> updateAccount({
    required String currentPassword,
    required String username,
    required String newPassword,
  }) async {
    await api.updateAccount(
      currentPassword: currentPassword,
      username: username,
      newPassword: newPassword,
    );
    return api.username ?? username;
  }

  Future<List<LoginSession>> loginSessions() => api.loginSessions();

  Future<void> revokeLoginSession(String id) => api.revokeLoginSession(id);

  Future<void> forget() => api.forgetSession();
}
