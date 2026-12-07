import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import '../model/favorites.dart';
import '../model/device_presence.dart';
import '../model/direct_transfer.dart';
import '../model/message.dart';
import '../model/login_session.dart';
import '../model/pending_message.dart';
import '../platform/device_identity.dart';
import 'attachment_payload.dart';
import 'credential_store.dart';

class ApiException implements Exception {
  const ApiException(this.message, {this.code, this.statusCode});

  final String message;
  final String? code;
  final int? statusCode;

  bool get isUnauthorized => statusCode == 401;

  @override
  String toString() => message;
}

class ApiClient {
  ApiClient({required String baseUrl, required this.credentials})
    : _dio = Dio(
        BaseOptions(
          baseUrl: normalizeServerUrl(baseUrl),
          connectTimeout: const Duration(seconds: 15),
          receiveTimeout: const Duration(seconds: 60),
          sendTimeout: const Duration(minutes: 10),
        ),
      );

  final Dio _dio;
  final CredentialStore credentials;
  String? token;
  String? username;

  static String defaultServerUrl() {
    if (kIsWeb) return serverUrlFromPage(Uri.base);
    return 'http://127.0.0.1:2501';
  }

  static String defaultDisplayServerUrl() =>
      kIsWeb ? displayServerUrlFromPage(Uri.base) : defaultServerUrl();

  static String serverUrlFromPage(Uri page) {
    final path = page.path.replaceFirst(RegExp(r'/+$'), '');
    return path.isEmpty || path == '/' ? page.origin : '${page.origin}$path';
  }

  static String displayServerUrlFromPage(Uri page) {
    if (isFnosGatewayPage(page)) {
      return 'http://127.0.0.1:2501';
    }
    return serverUrlFromPage(page);
  }

  static bool isFnosGatewayPage(Uri page) {
    final path = page.path.replaceFirst(RegExp(r'/+$'), '');
    return path == '/app/yeomai-sync' || path.startsWith('/app/yeomai-sync/');
  }

  static String normalizeServerUrl(String value) {
    final trimmed = value.trim();
    final uri = Uri.tryParse(trimmed);
    if (uri == null ||
        !uri.hasScheme ||
        !uri.hasAuthority ||
        (uri.scheme != 'http' && uri.scheme != 'https')) {
      throw const ApiException('服务器地址必须是完整的 http(s) 地址');
    }
    if (kReleaseMode &&
        uri.scheme != 'https' &&
        uri.host != 'localhost' &&
        uri.host != '127.0.0.1') {
      throw const ApiException('正式版本只允许连接 HTTPS 服务器');
    }
    return uri.toString().replaceFirst(RegExp(r'/+$'), '');
  }

  String get baseUrl => _dio.options.baseUrl;

  Map<String, String> _authHeaders() {
    if (token == null) return const {};
    return {'Authorization': 'Bearer $token'};
  }

  Never _setException(DioException error) {
    final response = error.response;
    final data = response?.data;
    if (data is Map<String, dynamic>) {
      throw ApiException(
        data['message'] as String? ?? '请求失败',
        code: data['code'] as String?,
        statusCode: response?.statusCode,
      );
    }
    throw ApiException(
      error.type == DioExceptionType.connectionError ||
              error.type == DioExceptionType.connectionTimeout
          ? '无法连接服务器'
          : '请求失败，请稍后重试',
      statusCode: response?.statusCode,
    );
  }

  Future<void> login(String serverUrl, String user, String password) async {
    _dio.options.baseUrl = normalizeServerUrl(serverUrl);
    final device = await DeviceIdentity.load();
    final credentialsData = {
      'username': user,
      'password': password,
      'deviceId': device.id,
      'deviceName': device.name,
      'platform': device.platform,
    };
    try {
      if (kIsWeb) {
        final response = await _dio.post<Map<String, dynamic>>(
          '/api/v1/auth/login',
          data: credentialsData,
        );
        username = response.data?['username'] as String? ?? user;
        token = null;
      } else {
        final response = await _dio.post<Map<String, dynamic>>(
          '/api/v1/auth/device-login',
          data: credentialsData,
        );
        token = response.data?['token'] as String;
        username = response.data?['username'] as String? ?? user;
        if (token == null) throw const ApiException('服务器没有返回登录令牌');
        await credentials.write(token!);
      }
    } on DioException catch (error) {
      _setException(error);
    }
  }

  Future<bool> restoreSession() async {
    if (!kIsWeb) {
      token = await credentials.read();
      if (token == null) return false;
    }
    try {
      final device = await DeviceIdentity.load();
      final response = await _dio.get<Map<String, dynamic>>(
        '/api/v1/auth/session',
        queryParameters: {
          'deviceId': device.id,
          'deviceName': device.name,
          'platform': device.platform,
        },
        options: Options(headers: _authHeaders()),
      );
      username = response.data?['username'] as String?;
      return username != null;
    } on DioException catch (error) {
      if (error.response?.statusCode == 401) {
        await credentials.clear();
        token = null;
        return false;
      }
      rethrow;
    }
  }

  Future<void> updateCurrentDeviceMetadata() async {
    final device = await DeviceIdentity.load();
    try {
      await _dio.get<void>(
        '/api/v1/auth/session',
        queryParameters: {
          'deviceId': device.id,
          'deviceName': device.name,
          'platform': device.platform,
        },
        options: Options(headers: _authHeaders()),
      );
    } on DioException catch (error) {
      _setException(error);
    }
  }

  Future<void> updateAccount({
    required String currentPassword,
    required String username,
    String newPassword = "",
  }) async {
    try {
      final response = await _dio.put<Map<String, dynamic>>(
        '/api/v1/auth/account',
        data: {
          'username': username,
          'currentPassword': currentPassword,
          'newPassword': newPassword,
        },
        options: Options(headers: _authHeaders()),
      );
      this.username = response.data?['username'] as String? ?? username;
      if (!kIsWeb) {
        token = response.data?['token'] as String?;
        if (token == null) throw const ApiException('服务器没有返回新的登录令牌');
        await credentials.write(token!);
      }
    } on DioException catch (error) {
      _setException(error);
    }
  }

  Future<void> logout() async {
    try {
      await _dio.post<void>(
        '/api/v1/auth/logout',
        options: Options(headers: _authHeaders()),
      );
    } on DioException {
      // Local logout must still work when the server is unavailable.
    } finally {
      token = null;
      username = null;
      await credentials.clear();
    }
  }

  Future<List<LoginSession>> loginSessions() async {
    try {
      final response = await _dio.get<Map<String, dynamic>>(
        '/api/v1/auth/sessions',
        options: Options(headers: _authHeaders()),
      );
      return (response.data?['items'] as List<dynamic>)
          .map((item) => LoginSession.fromJson(item as Map<String, dynamic>))
          .toList(growable: false);
    } on DioException catch (error) {
      _setException(error);
    }
  }

  Future<void> revokeLoginSession(String id) async {
    try {
      await _dio.delete<void>(
        '/api/v1/auth/sessions/$id',
        options: Options(headers: _authHeaders()),
      );
    } on DioException catch (error) {
      _setException(error);
    }
  }

  Future<void> registerDevice({
    required String publicKey,
    required int keyGeneration,
  }) async {
    final device = await DeviceIdentity.load();
    try {
      await _dio.put<void>(
        '/api/v1/devices/self',
        data: {
          'deviceId': device.id,
          'name': device.name,
          'platform': device.platform,
          'publicKey': publicKey,
          'keyGeneration': keyGeneration,
        },
        options: Options(headers: _authHeaders()),
      );
    } on DioException catch (error) {
      _setException(error);
    }
  }

  Future<List<DevicePresence>> devices() async {
    try {
      final response = await _dio.get<Map<String, dynamic>>(
        '/api/v1/devices',
        options: Options(headers: _authHeaders()),
      );
      return (response.data?['items'] as List<dynamic>)
          .map((item) => DevicePresence.fromJson(item as Map<String, dynamic>))
          .toList(growable: false);
    } on DioException catch (error) {
      _setException(error);
    }
  }

  Future<Message> createDirectTransfer({
    required String transferId,
    required String recipientDeviceId,
    required String text,
    required List<DirectTransferFile> files,
  }) async {
    try {
      final response = await _dio.post<Map<String, dynamic>>(
        '/api/v1/direct-transfers',
        data: {
          'transferId': transferId,
          'recipientDeviceId': recipientDeviceId,
          'status': 'waiting',
          'text': text,
          'files': files
              .map(
                (file) => {
                  'id': file.id,
                  'name': file.name,
                  'mime': file.mime,
                  'size': file.size,
                  'sha256': file.sha256,
                },
              )
              .toList(growable: false),
        },
        options: Options(headers: _authHeaders()),
      );
      return Message.fromJson(response.data!);
    } on DioException catch (error) {
      _setException(error);
    }
  }

  Future<Message> updateDirectTransfer(
    String transferId,
    DirectTransferStatus status, {
    String? errorCode,
    String? errorMessage,
  }) async {
    try {
      final response = await _dio.patch<Map<String, dynamic>>(
        '/api/v1/direct-transfers/$transferId',
        data: {
          'status': status.name,
          'errorCode': ?errorCode,
          'errorMessage': ?errorMessage,
        },
        options: Options(headers: _authHeaders()),
      );
      return Message.fromJson(response.data!);
    } on DioException catch (error) {
      _setException(error);
    }
  }

  Future<void> forgetSession() async {
    token = null;
    username = null;
    await credentials.clear();
  }

  Future<List<Message>> latestMessages({int limit = 30}) async {
    return _getMessages({'limit': limit});
  }

  Future<MessagePage> olderMessages(int before, {int limit = 30}) async {
    try {
      final response = await _dio.get<Map<String, dynamic>>(
        '/api/v1/messages',
        queryParameters: {'limit': limit, 'before': before},
        options: Options(headers: _authHeaders()),
      );
      return MessagePage.fromJson(response.data!);
    } on DioException catch (error) {
      _setException(error);
    }
  }

  Future<MessagePage> searchMessages(
    String query, {
    int? before,
    int limit = 30,
  }) async {
    try {
      final response = await _dio.get<Map<String, dynamic>>(
        '/api/v1/messages',
        queryParameters: {'q': query, 'limit': limit, 'before': ?before},
        options: Options(headers: _authHeaders()),
      );
      return MessagePage.fromJson(response.data!);
    } on DioException catch (error) {
      _setException(error);
    }
  }

  Future<FavoritesSnapshot> favorites() async {
    try {
      final response = await _dio.get<Map<String, dynamic>>(
        '/api/v1/favorites',
        options: Options(headers: _authHeaders()),
      );
      return FavoritesSnapshot.fromJson(response.data!);
    } on DioException catch (error) {
      _setException(error);
    }
  }

  Future<void> favoriteMessage(
    String messageId, {
    List<String>? attachmentIds,
  }) async {
    try {
      await _dio.put<void>(
        '/api/v1/messages/$messageId/favorite',
        data: {'attachmentIds': ?attachmentIds},
        options: Options(headers: _authHeaders()),
      );
    } on DioException catch (error) {
      _setException(error);
    }
  }

  Future<void> removeMessageFavorite(String messageId) async {
    try {
      await _dio.delete<void>(
        '/api/v1/messages/$messageId/favorite',
        options: Options(headers: _authHeaders()),
      );
    } on DioException catch (error) {
      _setException(error);
    }
  }

  Future<List<Message>> _getMessages(Map<String, int> query) async {
    try {
      final response = await _dio.get<Map<String, dynamic>>(
        '/api/v1/messages',
        queryParameters: query,
        options: Options(headers: _authHeaders()),
      );
      return MessagePage.fromJson(response.data!).items;
    } on DioException catch (error) {
      _setException(error);
    }
  }

  Future<void> uploadAttachment(
    PendingAttachment attachment, {
    void Function(int sent, int total)? onProgress,
  }) async {
    try {
      final body = await attachmentRequestBody(attachment);
      await _dio.put<void>(
        '/api/v1/uploads/${attachment.id}',
        data: body,
        options: Options(
          headers: {
            ..._authHeaders(),
            'Content-Type': 'application/octet-stream',
            'Content-Length': attachment.size,
            'X-File-Name': Uri.encodeComponent(attachment.name),
          },
        ),
        onSendProgress: onProgress,
      );
    } on DioException catch (error) {
      _setException(error);
    }
  }

  Future<Message> createMessage(
    PendingMessage pending,
    List<PendingAttachment> attachments,
  ) async {
    try {
      final response = await _dio.post<Map<String, dynamic>>(
        '/api/v1/messages',
        data: {
          'id': pending.id,
          'text': pending.text,
          'attachmentIds': attachments
              .map((attachment) => attachment.id)
              .toList(growable: false),
        },
        options: Options(headers: _authHeaders()),
      );
      return Message.fromJson(response.data!);
    } on DioException catch (error) {
      _setException(error);
    }
  }

  Future<void> deleteMessage(String id) async {
    try {
      await _dio.delete<void>(
        '/api/v1/messages/$id',
        options: Options(headers: _authHeaders()),
      );
    } on DioException catch (error) {
      _setException(error);
    }
  }

  Future<void> clearAllMessages() async {
    try {
      await _dio.delete<void>(
        '/api/v1/messages',
        options: Options(headers: _authHeaders()),
      );
    } on DioException catch (error) {
      _setException(error);
    }
  }

  Future<Uint8List> downloadAttachment(
    String id, {
    void Function(int received, int total)? onProgress,
  }) async {
    try {
      final response = await _dio.get<List<int>>(
        '/api/v1/files/$id',
        queryParameters: {'download': 1},
        options: Options(
          headers: _authHeaders(),
          responseType: ResponseType.bytes,
        ),
        onReceiveProgress: onProgress,
      );
      return Uint8List.fromList(response.data ?? const []);
    } on DioException catch (error) {
      _setException(error);
    }
  }

  Future<void> downloadAttachmentToPath(
    String id,
    String path, {
    void Function(int received, int total)? onProgress,
  }) async {
    try {
      await _dio.download(
        '/api/v1/files/$id',
        path,
        queryParameters: {'download': 1},
        options: Options(headers: _authHeaders()),
        onReceiveProgress: onProgress,
      );
    } on DioException catch (error) {
      _setException(error);
    }
  }

  String fileUrl(Attachment attachment, {bool download = false}) {
    final suffix = download ? '?download=1' : '';
    return '$baseUrl/api/v1/files/${attachment.id}$suffix';
  }

  String websocketUrl() {
    final uri = Uri.parse(baseUrl);
    final path = uri.path.replaceFirst(RegExp(r'/+$'), '');
    return uri
        .replace(scheme: uri.scheme == 'https' ? 'wss' : 'ws', path: '$path/ws')
        .toString();
  }

  Map<String, String> get mediaHeaders => _authHeaders();
}
