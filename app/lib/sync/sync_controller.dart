import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/api_client.dart';
import '../api/credential_store.dart';
import '../model/login_session.dart';
import '../model/message.dart';
import '../model/picked_file.dart';
import '../model/pending_message.dart';
import '../platform/desktop_shell.dart';
import '../storage/queue_store.dart';
import 'attachment_service.dart';
import 'outbox_service.dart';
import 'realtime_connection.dart';
import 'session_service.dart';
import 'sync_state.dart';

export 'realtime_connection.dart' show ConnectionStatus;
export 'sync_state.dart' show SyncState;

final syncControllerProvider = NotifierProvider<SyncController, SyncState>(
  SyncController.new,
);

class SyncController extends Notifier<SyncState> {
  late final QueueStore _queue;
  late ApiClient _api;
  late SessionService _session;
  late OutboxService _outbox;
  late AttachmentService _attachments;
  late final RealtimeConnection _connection;
  bool _flushing = false;
  bool _disposed = false;

  @override
  SyncState build() {
    _queue = createQueueStore();
    _api = ApiClient(
      baseUrl: ApiClient.defaultServerUrl(),
      credentials: CredentialStore(),
    );
    _session = SessionService(_api);
    _outbox = OutboxService(queue: _queue, api: _api);
    _attachments = AttachmentService(_api);
    _connection = RealtimeConnection(
      onStatus: (status) {
        if (!_disposed) state = state.copyWith(connection: status);
      },
      onEvent: _onConnectionEvent,
    );
    ref.onDispose(_dispose);
    Future<void>.microtask(_bootstrap);
    return SyncState(serverUrl: ApiClient.defaultServerUrl());
  }

  Future<void> _bootstrap() async {
    try {
      final savedServer = await _session.savedServer();
      final serverUrl = kIsWeb
          ? ApiClient.defaultServerUrl()
          : savedServer ?? ApiClient.defaultServerUrl();
      _api = ApiClient(baseUrl: serverUrl, credentials: CredentialStore());
      _session = SessionService(_api);
      _outbox = OutboxService(queue: _queue, api: _api);
      _attachments = AttachmentService(_api);
      final persistent = await _queue.ensurePersistent();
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
      if (kIsWeb && !persistent && pending.isNotEmpty) {
        state = state.copyWith(error: '浏览器未授予持久存储，离线待发送内容可能被清理');
      }

      final restored = await _session.restore();
      if (_disposed) return;
      state = state.copyWith(
        bootstrapped: true,
        loggedIn: restored.authenticated,
        username: restored.username,
      );
      if (restored.authenticated) {
        await DesktopShell.authenticatedChanged(true);
        await _refreshLatest();
        await _refreshFavorites();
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
      _session = SessionService(_api);
      _outbox = OutboxService(queue: _queue, api: _api);
      _attachments = AttachmentService(_api);
      final resolvedUsername = await _session.login(
        normalized,
        username,
        password,
      );
      state = state.copyWith(
        loggedIn: true,
        username: resolvedUsername,
        loading: false,
      );
      await _refreshLatest();
      await _refreshFavorites();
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
    await _session.logout();
    state = state.copyWith(
      loggedIn: false,
      username: null,
      messages: const [],
      favorites: const [],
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
      final resolvedUsername = await _session.updateAccount(
        currentPassword: currentPassword,
        username: cleanUsername,
        newPassword: newPassword,
      );
      state = state.copyWith(username: resolvedUsername);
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
    await _refreshFavorites();
    if (!_connection.isConnected) {
      _connect();
    } else {
      unawaited(_flushQueue());
    }
  }

  String fileUrl(Attachment attachment) => _api.fileUrl(attachment);

  Map<String, String> get mediaHeaders => _api.mediaHeaders;

  Future<void> _refreshDownloadedAttachments() async {
    final attachments = [
      ...state.messages,
      ...state.favorites.map((favorite) => favorite.message),
    ].expand((message) => message.attachments).toList(growable: false);
    try {
      final downloaded = await _attachments.downloadedIds(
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

  Future<void> _refreshFavorites() async {
    if (!state.loggedIn) return;
    try {
      final snapshot = await _api.favorites();
      if (_disposed) return;
      state = state.copyWith(favorites: snapshot.items);
      await _refreshDownloadedAttachments();
    } catch (error) {
      state = state.copyWith(error: _messageFor(error));
      if (error is ApiException && error.isUnauthorized) _expireSession();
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

  Future<MessagePage> searchMessages(String query, {int? before}) async {
    try {
      return await _api.searchMessages(query.trim(), before: before);
    } catch (error) {
      if (error is ApiException && error.isUnauthorized) _expireSession();
      rethrow;
    }
  }

  void _connect() {
    if (!state.loggedIn || _connection.isConnected) return;
    _connection.connect(_api.websocketUrl(), _api.token);
  }

  void _onConnectionEvent(Map<String, dynamic> event) {
    switch (event['type']) {
      case 'ready':
        state = state.copyWith(clearError: true);
        unawaited(_refreshLatest());
        unawaited(_refreshFavorites());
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
          favorites: state.favorites
              .where((favorite) => favorite.message.id != id)
              .toList(growable: false),
        );
      case 'session.revoked':
        _expireSession();
      case 'messages.cleared':
        unawaited(_refreshLatest());
        unawaited(_refreshFavorites());
      case 'favorites.changed':
        unawaited(_refreshFavorites());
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

  void _socketLost() => _connection.lost();

  Future<bool> queueMessage(String text, List<PickedFile> pickedFiles) async {
    try {
      final prepared = await _outbox.prepare(text, pickedFiles, state.pending);
      final message = prepared.message;
      state = state.copyWith(
        pending: [...state.pending, message],
        pendingStatus: {
          ...state.pendingStatus,
          message.id: PendingStatus.queued,
        },
        clearError:
            prepared.skippedNames.isEmpty &&
            prepared.persistenceWarning == null,
        error: [
          if (prepared.skippedNames.isNotEmpty)
            skippedZeroByteMessage(prepared.skippedNames),
          ?prepared.persistenceWarning,
        ].join('；'),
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
          final uploaded = await _outbox.uploadAttachments(pending);
          if (pending.text.trim().isEmpty && uploaded.sent.isEmpty) {
            await _queue.remove(pending.id);
            final notice = uploaded.skippedNames.isEmpty
                ? '消息没有可发送内容，已跳过'
                : '${skippedZeroByteMessage(uploaded.skippedNames)}，消息未发送';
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
          final created = await _api.createMessage(pending, uploaded.sent);
          _upsertMessage(created);
          await _queue.remove(pending.id);
          final skippedMessage = uploaded.skippedNames.isEmpty
              ? null
              : skippedZeroByteMessage(uploaded.skippedNames);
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
        favorites: state.favorites
            .where((favorite) => favorite.message.id != id)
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
      await _refreshLatest();
      await _refreshFavorites();
      return null;
    } catch (error) {
      return _messageFor(error);
    }
  }

  Future<List<LoginSession>> loginSessions() => _session.loginSessions();

  Future<String?> favoriteMessage(String messageId) async {
    try {
      await _api.favoriteMessage(messageId);
      await _refreshFavorites();
      return null;
    } catch (error) {
      return _messageFor(error);
    }
  }

  Future<String?> removeMessageFavorite(String messageId) async {
    try {
      await _api.removeMessageFavorite(messageId);
      await _refreshFavorites();
      return null;
    } catch (error) {
      return _messageFor(error);
    }
  }

  Future<String?> revokeLoginSession(String id) async {
    try {
      await _session.revokeLoginSession(id);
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
          await _attachments.openDownloaded(attachment);
        } else {
          await _attachments.download(attachment);
          _setAttachmentDownloaded(attachment.id, true);
        }
      } catch (error) {
        state = state.copyWith(error: _messageFor(error));
      }
      return;
    }
    try {
      final downloaded = await _attachments.downloadedIds([
        attachment,
      ], state.downloadedAttachments);
      if (downloaded.contains(attachment.id)) {
        _setAttachmentDownloaded(attachment.id, true);
        await _attachments.openDownloaded(attachment);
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
      await _attachments.download(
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
    return _attachments.preview(attachment);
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
    unawaited(_session.forget());
    state = state.copyWith(
      loggedIn: false,
      username: null,
      messages: const [],
      favorites: const [],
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
    _connection.disconnect();
  }

  void _dispose() {
    _disposed = true;
    _closeSocket();
  }
}
