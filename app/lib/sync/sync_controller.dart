import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mime/mime.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../api/api_client.dart';
import '../api/credential_store.dart';
import '../model/login_session.dart';
import '../model/message.dart';
import '../model/picked_file.dart';
import '../model/pending_message.dart';
import '../platform/desktop_shell.dart';
import '../platform/file_actions.dart' as files;
import '../platform/socket_connector.dart';
import '../storage/queue_store.dart';

enum ConnectionStatus { connecting, online, offline }

class SyncState {
  const SyncState({
    this.bootstrapped = false,
    this.loggedIn = false,
    this.username,
    this.serverUrl = '',
    this.messages = const [],
    this.pending = const [],
    this.pendingStatus = const {},
    this.pendingErrors = const {},
    this.downloadProgress = const {},
    this.downloadedAttachments = const {},
    this.connection = ConnectionStatus.offline,
    this.loading = false,
    this.loadingMore = false,
    this.hasMore = false,
    this.error,
  });

  final bool bootstrapped;
  final bool loggedIn;
  final String? username;
  final String serverUrl;
  final List<Message> messages;
  final List<PendingMessage> pending;
  final Map<String, PendingStatus> pendingStatus;
  final Map<String, String> pendingErrors;
  final Map<String, double> downloadProgress;
  final Set<String> downloadedAttachments;
  final ConnectionStatus connection;
  final bool loading;
  final bool loadingMore;
  final bool hasMore;
  final String? error;

  bool get online => connection == ConnectionStatus.online;

  SyncState copyWith({
    bool? bootstrapped,
    bool? loggedIn,
    String? username,
    String? serverUrl,
    List<Message>? messages,
    List<PendingMessage>? pending,
    Map<String, PendingStatus>? pendingStatus,
    Map<String, String>? pendingErrors,
    Map<String, double>? downloadProgress,
    Set<String>? downloadedAttachments,
    ConnectionStatus? connection,
    bool? loading,
    bool? loadingMore,
    bool? hasMore,
    String? error,
    bool clearError = false,
  }) {
    return SyncState(
      bootstrapped: bootstrapped ?? this.bootstrapped,
      loggedIn: loggedIn ?? this.loggedIn,
      username: username ?? this.username,
      serverUrl: serverUrl ?? this.serverUrl,
      messages: messages ?? this.messages,
      pending: pending ?? this.pending,
      pendingStatus: pendingStatus ?? this.pendingStatus,
      pendingErrors: pendingErrors ?? this.pendingErrors,
      downloadProgress: downloadProgress ?? this.downloadProgress,
      downloadedAttachments:
          downloadedAttachments ?? this.downloadedAttachments,
      connection: connection ?? this.connection,
      loading: loading ?? this.loading,
      loadingMore: loadingMore ?? this.loadingMore,
      hasMore: hasMore ?? this.hasMore,
      error: clearError ? null : error ?? this.error,
    );
  }
}

final syncControllerProvider = NotifierProvider<SyncController, SyncState>(
  SyncController.new,
);

class SyncController extends Notifier<SyncState> {
  static const _serverKey = 'server_url';
  static const _usernameKey = 'last_username';
  static const _maxAttachment = 50 * 1024 * 1024;
  static const _maxMessage = 200 * 1024 * 1024;

  late final QueueStore _queue;
  late ApiClient _api;
  final _uuid = const Uuid();
  WebSocketChannel? _socket;
  StreamSubscription<dynamic>? _socketSubscription;
  Timer? _reconnectTimer;
  int _reconnectAttempt = 0;
  bool _flushing = false;
  bool _disposed = false;

  @override
  SyncState build() {
    _queue = createQueueStore();
    _api = ApiClient(
      baseUrl: ApiClient.defaultServerUrl(),
      credentials: CredentialStore(),
    );
    ref.onDispose(_dispose);
    Future<void>.microtask(_bootstrap);
    return SyncState(serverUrl: ApiClient.defaultServerUrl());
  }

  Future<void> _bootstrap() async {
    try {
      final preferences = await SharedPreferences.getInstance();
      final savedServer = preferences.getString(_serverKey);
      final serverUrl = kIsWeb
          ? ApiClient.defaultServerUrl()
          : savedServer ?? ApiClient.defaultServerUrl();
      _api = ApiClient(baseUrl: serverUrl, credentials: CredentialStore());
      final pending = await _queue.loadAll();
      state = state.copyWith(
        serverUrl: serverUrl,
        pending: pending,
        pendingStatus: {
          for (final item in pending)
            item.id: item.retryExhausted
                ? PendingStatus.skipped
                : PendingStatus.queued,
        },
        pendingErrors: {
          for (final item in pending)
            if (item.retryExhausted)
              item.id: '连续失败 ${PendingMessage.maxFailures} 次，已跳过',
        },
      );

      bool authenticated = false;
      try {
        authenticated = await _api.restoreSession();
      } on ApiException {
        authenticated =
            (!kIsWeb && _api.token != null) ||
            (kIsWeb && preferences.getString(_usernameKey) != null);
      }
      if (_disposed) return;
      state = state.copyWith(
        bootstrapped: true,
        loggedIn: authenticated,
        username: authenticated
            ? _api.username ?? preferences.getString(_usernameKey) ?? '已登录'
            : null,
      );
      if (authenticated) {
        await DesktopShell.authenticatedChanged(true);
        await _refreshLatest();
        _connect();
        unawaited(_flushQueue());
      }
    } catch (error) {
      if (_disposed) return;
      debugPrint('YeomaiSync bootstrap failed: $error');
      state = state.copyWith(bootstrapped: true, error: _messageFor(error));
    }
  }

  Future<void> login(String serverUrl, String username, String password) async {
    try {
      final normalized = ApiClient.normalizeServerUrl(serverUrl);
      if (state.pending.isNotEmpty && normalized != state.serverUrl) {
        throw const ApiException('请先处理当前服务器上的待发送内容，再切换服务器');
      }
      state = state.copyWith(
        loading: true,
        clearError: true,
        serverUrl: normalized,
      );
      _api = ApiClient(baseUrl: normalized, credentials: CredentialStore());
      await _api.login(normalized, username, password);
      final preferences = await SharedPreferences.getInstance();
      await preferences.setString(_serverKey, normalized);
      await preferences.setString(_usernameKey, _api.username ?? username);
      state = state.copyWith(
        loggedIn: true,
        username: _api.username ?? username,
        loading: false,
      );
      await _refreshLatest();
      _connect();
      unawaited(_flushQueue());
    } catch (error) {
      state = state.copyWith(loading: false, error: _messageFor(error));
    }
  }

  Future<bool> logout() async {
    if (state.pending.isNotEmpty) {
      state = state.copyWith(error: '请先发送或删除待发送内容');
      return false;
    }
    _closeSocket();
    await _api.logout();
    state = state.copyWith(
      loggedIn: false,
      username: null,
      messages: const [],
      downloadedAttachments: const {},
      downloadProgress: const {},
      connection: ConnectionStatus.offline,
      clearError: true,
    );
    return true;
  }

  Future<String?> updateAccount({
    required String currentPassword,
    required String username,
    required String newPassword,
  }) async {
    final cleanUsername = username.trim();
    if (cleanUsername.isEmpty) return '用户名不能为空';
    if (newPassword.isNotEmpty && newPassword.length < 8) {
      return '新密码至少需要 8 个字符';
    }
    try {
      await _api.updateAccount(
        currentPassword: currentPassword,
        username: cleanUsername,
        newPassword: newPassword,
      );
      state = state.copyWith(username: _api.username ?? cleanUsername);
      _closeSocket();
      _connect();
      return null;
    } catch (error) {
      if (error is ApiException && error.code == 'unauthorized') {
        _expireSession();
      }
      return _messageFor(error);
    }
  }

  Future<void> loadLatest() => _refreshLatest(showLoading: true);

  Future<void> resume() async {
    if (!state.loggedIn) return;
    await _refreshDownloadedAttachments();
    await _refreshLatest();
    if (_socket == null) {
      _connect();
    } else {
      unawaited(_flushQueue());
    }
  }

  String fileUrl(Attachment attachment) => _api.fileUrl(attachment);

  Map<String, String> get mediaHeaders => _api.mediaHeaders;

  Future<void> _refreshDownloadedAttachments() async {
    final attachments = state.messages
        .expand((message) => message.attachments)
        .toList(growable: false);
    try {
      final downloaded = await files.downloadedAttachmentIds(
        attachments,
        state.downloadedAttachments,
      );
      if (!_disposed) {
        state = state.copyWith(downloadedAttachments: downloaded);
      }
    } catch (error) {
      debugPrint('Failed to refresh downloaded attachments: $error');
    }
  }

  Future<void> _refreshLatest({bool showLoading = false}) async {
    if (!state.loggedIn) return;
    if (showLoading) state = state.copyWith(loading: true);
    try {
      final messages = await _api.latestMessages();
      state = state.copyWith(
        messages: messages,
        loading: false,
        hasMore: messages.isNotEmpty,
        clearError: true,
      );
      await _refreshDownloadedAttachments();
    } catch (error) {
      state = state.copyWith(loading: false, error: _messageFor(error));
      if (error is ApiException && error.isUnauthorized) _expireSession();
    }
  }

  Future<void> loadOlder() async {
    if (state.loadingMore || !state.hasMore || state.messages.isEmpty) return;
    state = state.copyWith(loadingMore: true);
    try {
      final page = await _api.olderMessages(state.messages.first.seq);
      final existing = {for (final item in state.messages) item.id};
      final merged = [
        ...page.items.where((item) => !existing.contains(item.id)),
        ...state.messages,
      ];
      state = state.copyWith(
        messages: merged,
        hasMore: page.hasMore,
        loadingMore: false,
      );
      await _refreshDownloadedAttachments();
    } catch (error) {
      state = state.copyWith(loadingMore: false, error: _messageFor(error));
    }
  }

  void _connect() {
    if (!state.loggedIn || _socket != null) return;
    _reconnectTimer?.cancel();
    state = state.copyWith(connection: ConnectionStatus.connecting);
    try {
      final channel = connectSocket(_api.websocketUrl(), _api.token);
      _socket = channel;
      unawaited(
        channel.ready.catchError((Object error) {
          _socketLost();
        }),
      );
      _socketSubscription = channel.stream.listen(
        _onSocketData,
        onError: (_) => _socketLost(),
        onDone: _socketLost,
        cancelOnError: true,
      );
    } catch (_) {
      _socketLost();
    }
  }

  void _onSocketData(dynamic raw) {
    try {
      final event = jsonDecode(raw as String) as Map<String, dynamic>;
      switch (event['type']) {
        case 'ready':
          _reconnectAttempt = 0;
          state = state.copyWith(
            connection: ConnectionStatus.online,
            clearError: true,
          );
          unawaited(_refreshLatest());
          unawaited(_flushQueue());
        case 'message.created':
          final message = Message.fromJson(
            event['message'] as Map<String, dynamic>,
          );
          _upsertMessage(message);
        case 'message.deleted':
          final id = event['id'] as String;
          state = state.copyWith(
            messages: state.messages
                .where((message) => message.id != id)
                .toList(growable: false),
          );
        case 'session.revoked':
          _expireSession();
        case 'messages.cleared':
          state = state.copyWith(
            messages: const [],
            downloadedAttachments: const {},
          );
      }
    } catch (_) {
      // Ignore malformed realtime frames and keep the connection alive.
    }
  }

  void _upsertMessage(Message message) {
    final messages = <String, Message>{
      for (final item in state.messages) item.id: item,
      message.id: message,
    }.values.toList()..sort((a, b) => a.seq.compareTo(b.seq));
    state = state.copyWith(messages: messages);
    unawaited(_refreshDownloadedAttachments());
  }

  void _socketLost() {
    _socketSubscription?.cancel();
    _socket = null;
    if (_disposed || !state.loggedIn) return;
    state = state.copyWith(connection: ConnectionStatus.offline);
    _reconnectTimer?.cancel();
    final seconds = (1 << _reconnectAttempt.clamp(0, 5)).clamp(1, 30);
    _reconnectAttempt++;
    _reconnectTimer = Timer(Duration(seconds: seconds), _connect);
  }

  Future<bool> queueMessage(String text, List<PickedFile> pickedFiles) async {
    final cleanText = text.trimRight();
    final skippedFiles = pickedFiles
        .where((file) => file.size == 0)
        .toList(growable: false);
    final sendableFiles = pickedFiles
        .where((file) => file.size > 0)
        .toList(growable: false);
    if (cleanText.trim().isEmpty && sendableFiles.isEmpty) {
      state = state.copyWith(
        error: skippedFiles.isEmpty
            ? '消息不能为空'
            : '${skippedZeroByteMessage(skippedFiles.map((file) => file.name))}，消息未发送',
      );
      return false;
    }
    if (sendableFiles.length > 4) {
      state = state.copyWith(error: '每条消息最多包含 4 个附件');
      return false;
    }
    if (cleanText.length > 10000) {
      state = state.copyWith(error: '文字不能超过 10000 个字符');
      return false;
    }
    final total = sendableFiles.fold<int>(0, (sum, file) => sum + file.size);
    if (sendableFiles.any((file) => file.size > _maxAttachment)) {
      state = state.copyWith(error: '单个附件不能超过 50 MB');
      return false;
    }
    if (total > _maxMessage) {
      state = state.copyWith(error: '单条消息附件总计不能超过 200 MB');
      return false;
    }

    final attachments = sendableFiles
        .map(
          (file) => PendingAttachment(
            id: _uuid.v7(),
            name: file.name,
            mime:
                lookupMimeType(file.name, headerBytes: file.bytes) ??
                'application/octet-stream',
            size: file.size,
            path: file.path,
            bytes: file.bytes,
          ),
        )
        .toList(growable: false);
    final message = PendingMessage(
      id: _uuid.v7(),
      text: cleanText,
      createdAt: DateTime.now(),
      attachments: attachments,
    );
    try {
      final staged = await _queue.stage(message);
      await _queue.save(staged);
      state = state.copyWith(
        pending: [...state.pending, staged],
        pendingStatus: {
          ...state.pendingStatus,
          staged.id: PendingStatus.queued,
        },
        clearError: skippedFiles.isEmpty,
        error: skippedFiles.isEmpty
            ? null
            : skippedZeroByteMessage(skippedFiles.map((file) => file.name)),
      );
      if (state.online) {
        unawaited(_flushQueue());
      } else {
        _connect();
      }
      return true;
    } catch (error) {
      state = state.copyWith(error: _messageFor(error));
      return false;
    }
  }

  Future<void> _flushQueue() async {
    if (_flushing || !state.loggedIn || !state.online) return;
    _flushing = true;
    try {
      for (final pending in [...state.pending]) {
        if (pending.retryExhausted) {
          _setPendingStatus(
            pending.id,
            PendingStatus.skipped,
            error: '连续失败 ${PendingMessage.maxFailures} 次，已跳过',
          );
          continue;
        }
        _setPendingStatus(pending.id, PendingStatus.uploading);
        try {
          final sentAttachments = <PendingAttachment>[];
          final skippedNames = <String>[];
          for (final attachment in pending.attachments) {
            if (attachment.size == 0) {
              skippedNames.add(attachment.name);
              continue;
            }
            try {
              await _api.uploadAttachment(attachment);
              sentAttachments.add(attachment);
            } on ApiException catch (error) {
              if (error.code == 'empty_file') {
                skippedNames.add(attachment.name);
                continue;
              }
              rethrow;
            }
          }
          if (pending.text.trim().isEmpty && sentAttachments.isEmpty) {
            await _queue.remove(pending.id);
            final notice = skippedNames.isEmpty
                ? '消息没有可发送内容，已跳过'
                : '${skippedZeroByteMessage(skippedNames)}，消息未发送';
            state = state.copyWith(
              pending: state.pending
                  .where((item) => item.id != pending.id)
                  .toList(growable: false),
              pendingStatus: Map.of(state.pendingStatus)..remove(pending.id),
              pendingErrors: Map.of(state.pendingErrors)..remove(pending.id),
              error: notice,
            );
            continue;
          }
          final created = await _api.createMessage(pending, sentAttachments);
          _upsertMessage(created);
          await _queue.remove(pending.id);
          final skippedMessage = skippedNames.isEmpty
              ? null
              : skippedZeroByteMessage(skippedNames);
          state = state.copyWith(
            pending: state.pending
                .where((item) => item.id != pending.id)
                .toList(growable: false),
            pendingStatus: Map.of(state.pendingStatus)..remove(pending.id),
            pendingErrors: Map.of(state.pendingErrors)..remove(pending.id),
            error: skippedMessage,
          );
        } catch (error) {
          final failedPending = pending.copyWith(
            failureCount: pending.failureCount + 1,
          );
          try {
            await _queue.save(failedPending);
          } catch (saveError) {
            debugPrint('Failed to persist pending retry count: $saveError');
          }
          final failedIndex = state.pending.indexWhere(
            (item) => item.id == pending.id,
          );
          if (failedIndex >= 0) {
            final updatedPending = [...state.pending];
            updatedPending[failedIndex] = failedPending;
            state = state.copyWith(pending: updatedPending);
          }
          final exhausted = failedPending.retryExhausted;
          final errorMessage = _messageFor(error);
          _setPendingStatus(
            pending.id,
            exhausted ? PendingStatus.skipped : PendingStatus.failed,
            error: exhausted
                ? '连续失败 ${PendingMessage.maxFailures} 次，已跳过；后续消息继续发送'
                : '$errorMessage（第 ${failedPending.failureCount}/${PendingMessage.maxFailures} 次失败）',
          );
          if (error is ApiException && error.isUnauthorized) {
            _expireSession();
          } else if (!(error is ApiException &&
              (error.statusCode ?? 0) >= 400 &&
              (error.statusCode ?? 0) < 500)) {
            _socketLost();
          }
          if (exhausted && state.online) {
            state = state.copyWith(
              error: '消息连续失败 ${PendingMessage.maxFailures} 次，已跳过并继续发送后续内容',
            );
            continue;
          }
          break;
        }
      }
    } finally {
      _flushing = false;
    }
  }

  void _setPendingStatus(String id, PendingStatus status, {String? error}) {
    final errors = Map.of(state.pendingErrors);
    if (error == null) {
      errors.remove(id);
    } else {
      errors[id] = error;
    }
    state = state.copyWith(
      pendingStatus: {...state.pendingStatus, id: status},
      pendingErrors: errors,
    );
  }

  Future<void> retryPending(String id) async {
    final index = state.pending.indexWhere((item) => item.id == id);
    if (index >= 0 && state.pending[index].retryExhausted) {
      final reset = state.pending[index].copyWith(failureCount: 0);
      try {
        await _queue.save(reset);
      } catch (error) {
        state = state.copyWith(error: _messageFor(error));
        return;
      }
      final pending = [...state.pending];
      pending[index] = reset;
      state = state.copyWith(pending: pending);
    }
    _setPendingStatus(id, PendingStatus.queued);
    if (!state.online) _connect();
    await _flushQueue();
  }

  Future<void> removePending(String id) async {
    await _queue.remove(id);
    state = state.copyWith(
      pending: state.pending
          .where((item) => item.id != id)
          .toList(growable: false),
      pendingStatus: Map.of(state.pendingStatus)..remove(id),
      pendingErrors: Map.of(state.pendingErrors)..remove(id),
    );
  }

  Future<void> deleteMessage(String id) async {
    try {
      await _api.deleteMessage(id);
      state = state.copyWith(
        messages: state.messages
            .where((message) => message.id != id)
            .toList(growable: false),
      );
      unawaited(_refreshDownloadedAttachments());
    } catch (error) {
      state = state.copyWith(error: _messageFor(error));
    }
  }

  Future<String?> clearAllMessages() async {
    try {
      await _api.clearAllMessages();
      state = state.copyWith(
        messages: const [],
        hasMore: false,
        downloadedAttachments: const {},
      );
      return null;
    } catch (error) {
      return _messageFor(error);
    }
  }

  Future<List<LoginSession>> loginSessions() => _api.loginSessions();

  Future<String?> revokeLoginSession(String id) async {
    try {
      await _api.revokeLoginSession(id);
      return null;
    } catch (error) {
      return _messageFor(error);
    }
  }

  Future<void> openAttachment(Attachment attachment) async {
    if (state.downloadProgress.containsKey(attachment.id)) return;
    if (kIsWeb) {
      try {
        if (state.downloadedAttachments.contains(attachment.id)) {
          await files.openDownloadedAttachment(_api, attachment);
        } else {
          await files.openAttachment(_api, attachment);
          _setAttachmentDownloaded(attachment.id, true);
        }
      } catch (error) {
        state = state.copyWith(error: _messageFor(error));
      }
      return;
    }
    try {
      final downloaded = await files.downloadedAttachmentIds([
        attachment,
      ], state.downloadedAttachments);
      if (downloaded.contains(attachment.id)) {
        _setAttachmentDownloaded(attachment.id, true);
        await files.openDownloadedAttachment(_api, attachment);
        return;
      }
      _setAttachmentDownloaded(attachment.id, false);
    } catch (error) {
      _setAttachmentDownloaded(attachment.id, false);
      state = state.copyWith(error: _messageFor(error));
      return;
    }
    _updateDownload(attachment.id, 0);
    try {
      await files.openAttachment(
        _api,
        attachment,
        onProgress: (received, total) {
          if (total > 0) _updateDownload(attachment.id, received / total);
        },
      );
      _setAttachmentDownloaded(attachment.id, true);
    } catch (error) {
      if (error is ApiException && error.code == 'local_file_missing') {
        _setAttachmentDownloaded(attachment.id, false);
      }
      state = state.copyWith(error: _messageFor(error));
    } finally {
      _updateDownload(attachment.id, null);
    }
  }

  void _setAttachmentDownloaded(String id, bool downloaded) {
    final values = Set<String>.of(state.downloadedAttachments);
    final changed = downloaded ? values.add(id) : values.remove(id);
    if (changed) {
      state = state.copyWith(downloadedAttachments: values);
    }
  }

  Future<Uint8List> previewImage(Attachment attachment) {
    return _api.downloadAttachment(attachment.id);
  }

  void _updateDownload(String id, double? progress) {
    final values = Map<String, double>.of(state.downloadProgress);
    if (progress == null) {
      values.remove(id);
    } else {
      values[id] = progress.clamp(0, 1);
    }
    state = state.copyWith(downloadProgress: values);
  }

  void _expireSession() {
    _closeSocket();
    unawaited(_api.forgetSession());
    state = state.copyWith(
      loggedIn: false,
      username: null,
      messages: const [],
      downloadedAttachments: const {},
      downloadProgress: const {},
      connection: ConnectionStatus.offline,
      error: '登录已过期，请重新登录；待发送内容仍保留',
    );
  }

  void clearError() => state = state.copyWith(clearError: true);

  String _messageFor(Object error) {
    if (error is ApiException) return error.message;
    if (error is StateError) return error.message;
    return '操作失败，请稍后重试';
  }

  void _closeSocket() {
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _socketSubscription?.cancel();
    _socketSubscription = null;
    _socket?.sink.close();
    _socket = null;
  }

  void _dispose() {
    _disposed = true;
    _closeSocket();
  }
}
