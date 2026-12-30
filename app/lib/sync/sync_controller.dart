import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import '../api/api_client.dart';
import '../api/credential_store.dart';
import '../microphone/mic.dart';
import '../model/device_presence.dart';
import '../model/direct_transfer.dart';
import '../model/login_session.dart';
import '../model/message.dart';
import '../model/picked_file.dart';
import '../model/pending_message.dart';
import '../platform/desktop_shell.dart';
import '../platform/device_identity.dart';
import '../platform/local_network.dart';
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
  late final LocalDirectNetwork _directNetwork;
  DirectLocalInfo? _directInfo;
  final _localPeers = <String, DirectPeer>{};
  final _knownDevices = <String, DevicePresence>{};
  bool _registeringDevice = false;
  bool _flushingDirectMetadata = false;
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
    _directNetwork = LocalDirectNetwork(
      onPeersChanged: _applyLocalPeers,
      onIncoming: _onIncomingDirectTransfer,
    );
    _connection = RealtimeConnection(
      onStatus: (status) {
        if (!_disposed) state = state.copyWith(connection: status);
      },
      onEvent: _onConnectionEvent,
    );
    ref.onDispose(_dispose);
    Future<void>.microtask(_bootstrap);
    return SyncState(serverUrl: ApiClient.defaultDisplayServerUrl());
  }

  Future<void> _bootstrap() async {
    try {
      final savedServer = await _session.savedServer();
      final apiServerUrl = kIsWeb
          ? ApiClient.defaultServerUrl()
          : savedServer ?? ApiClient.defaultServerUrl();
      _api = ApiClient(baseUrl: apiServerUrl, credentials: CredentialStore());
      _session = SessionService(_api);
      _outbox = OutboxService(queue: _queue, api: _api);
      _attachments = AttachmentService(_api);
      final persistent = await _queue.ensurePersistent();
      final pending = await _queue.loadAll();
      state = state.copyWith(
        serverUrl: ApiClient.defaultDisplayServerUrl(),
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
      final device = await DeviceIdentity.load();
      state = state.copyWith(
        bootstrapped: true,
        loggedIn: restored.authenticated,
        username: restored.username,
        currentDeviceName: device.name,
      );
      if (restored.authenticated) {
        await DesktopShell.authenticatedChanged(true);
        await _initializeDirectNetwork();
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
      // Web 在浏览器中运行，必须通过当前 NAS 的同源网关访问服务端。
      final apiServerUrl = kIsWeb ? ApiClient.defaultServerUrl() : normalized;
      _api = ApiClient(baseUrl: apiServerUrl, credentials: CredentialStore());
      _session = SessionService(_api);
      _outbox = OutboxService(queue: _queue, api: _api);
      _attachments = AttachmentService(_api);
      final resolvedUsername = await _session.login(
        apiServerUrl,
        username,
        password,
      );
      final device = await DeviceIdentity.load();
      state = state.copyWith(
        loggedIn: true,
        username: resolvedUsername,
        currentDeviceName: device.name,
        loading: false,
      );
      await _refreshLatest();
      await _refreshFavorites();
      await _initializeDirectNetwork();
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
    await _directNetwork.stop();
    await _session.logout();
    state = state.copyWith(
      loggedIn: false,
      username: null,
      currentDeviceName: null,
      messages: const [],
      favorites: const [],
      downloadedAttachments: const {},
      downloadProgress: const {},
      connection: ConnectionStatus.offline,
      onlineDevices: const [],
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
      await _initializeDirectNetwork();
      _connect();
      return null;
    } catch (error) {
      if (error is ApiException && error.code == 'unauthorized') {
        _expireSession();
      }
      return _messageFor(error);
    }
  }

  Future<String?> updateDeviceName(String value) async {
    final cleanName = value.trim();
    if (cleanName.isEmpty) return '设备名称不能为空';
    if (cleanName.length > 100) return '设备名称不能超过 100 个字符';
    try {
      final identity = await DeviceIdentity.updateName(cleanName);
      _directNetwork.setDeviceName(identity.name);
      state = state.copyWith(currentDeviceName: identity.name);
      try {
        await _api.updateCurrentDeviceMetadata();
      } catch (error) {
        if (error is ApiException && error.isUnauthorized) {
          _expireSession();
          return error.message;
        }
        debugPrint('Device name saved locally; server sync deferred: $error');
      }
      if (!kIsWeb && _directInfo != null) {
        await _registerDevice();
      }
      await _refreshDevices();
      return null;
    } catch (error) {
      return _messageFor(error);
    }
  }

  Future<void> loadLatest() => _refreshLatest(showLoading: true);

  Future<void> resume() async {
    if (!state.loggedIn) return;
    // Focusing the approval dialog also resumes the app. Do not erase
    // live presence or tear down the listener during an audio session.
    if (!kIsWeb && Microphone.instance.active) {
      _directNetwork.requestScan();
      await _refreshDevices();
    } else if (!kIsWeb) {
      await _directNetwork.stop();
      _localPeers.clear();
      _directInfo = null;
      await _initializeDirectNetwork();
    }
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

  Future<void> _refreshDirectFileAvailability() async {
    final files =
        [
              ...state.messages,
              ...state.favorites.map((favorite) => favorite.message),
            ]
            .where((message) => message.isDirectTransfer)
            .expand((message) => message.directTransfer!.files)
            .toList(growable: false);
    if (files.isEmpty) return;
    final paths = Map<String, String>.of(state.directFilePaths);
    for (final file in files) {
      if (paths.containsKey(file.id)) continue;
      try {
        final path = await _attachments.directTransferFilePath(file);
        if (path != null) paths[file.id] = path;
      } catch (error) {
        debugPrint('Failed to inspect direct file ${file.id}: $error');
      }
    }
    if (!_disposed && paths.length != state.directFilePaths.length) {
      state = state.copyWith(directFilePaths: paths);
    }
  }

  Future<void> _refreshFavorites() async {
    if (!state.loggedIn) return;
    try {
      final snapshot = await _api.favorites();
      if (_disposed) return;
      state = state.copyWith(favorites: snapshot.items);
      await _refreshDownloadedAttachments();
      await _refreshDirectFileAvailability();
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
      await _refreshDirectFileAvailability();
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

  Future<void> _initializeDirectNetwork() async {
    if (kIsWeb || !state.loggedIn) return;
    if (_knownDevices.isEmpty) {
      final preferences = await SharedPreferences.getInstance();
      if (_knownDevices.isEmpty) await _loadCachedDevices(preferences);
    }
    try {
      final identity = await DeviceIdentity.load();
      Microphone.instance.configure(
        identity.id,
        _api.websocketUrl(),
        _api.token,
      );
      Microphone.instance.update(state.onlineDevices);
      _directInfo = await _directNetwork.start(
        deviceId: identity.id,
        deviceName: identity.name,
        platform: identity.platform,
        isTrusted: (deviceId, publicKey, keyGeneration) {
          if (deviceId == identity.id) return false;
          final device = _knownDevices[deviceId];
          if (device == null ||
              device.publicKey != publicKey ||
              device.keyGeneration != keyGeneration ||
              device.trustedAt == null) {
            return false;
          }
          return DateTime.now().difference(device.trustedAt!) <=
              const Duration(days: 30);
        },
      );
      state = state.copyWith(localDirectSupported: _directInfo != null);
      if (_directInfo != null) {
        await _registerDevice();
        await _refreshDevices();
      }
    } catch (error) {
      debugPrint('Local direct network initialization failed: $error');
      state = state.copyWith(
        localDirectSupported: false,
        error: '局域网直传暂不可用：${_messageFor(error)}',
      );
    }
  }

  Future<void> _registerDevice() async {
    final registration = _directInfo ?? _directNetwork.registrationInfo;
    if (_registeringDevice || registration == null || !state.loggedIn) return;
    _registeringDevice = true;
    try {
      await _api.registerDevice(
        publicKey: registration.publicKey,
        keyGeneration: registration.keyGeneration,
      );
    } catch (error) {
      if (error is ApiException && error.isUnauthorized) {
        _expireSession();
      } else {
        debugPrint('Device registration deferred: $error');
      }
    } finally {
      _registeringDevice = false;
    }
  }

  Future<void> _refreshDevices() async {
    if (!state.loggedIn) return;
    try {
      final devices = await _api.devices();
      _applyServerDevices(devices, refreshTrust: true);
    } catch (error) {
      if (error is ApiException && error.isUnauthorized) _expireSession();
    }
  }

  void _applyServerDevices(
    List<DevicePresence> devices, {
    bool refreshTrust = false,
  }) {
    final now = DateTime.now();
    if (refreshTrust) {
      final activeIds = devices.map((device) => device.id).toSet();
      _knownDevices.removeWhere((id, _) => !activeIds.contains(id));
    }
    for (final device in devices) {
      final peer = _localPeers[device.id];
      final previous = _knownDevices[device.id];
      final localNetwork = device.current
          ? LocalNetworkState.onlineOnly
          : device.isWeb
          ? LocalNetworkState.unsupported
          : peer != null
          ? LocalNetworkState.available
          : LocalNetworkState.onlineOnly;
      _knownDevices[device.id] = device.copyWith(
        localNetwork: localNetwork,
        host: peer?.host,
        port: peer?.port,
        tlsFingerprint: peer?.tlsFingerprint,
        trustedAt: device.current
            ? null
            : device.publicKey != null && refreshTrust
            ? now
            : device.publicKey != null
            ? previous?.trustedAt ?? now
            : null,
      );
    }
    _refreshVisibleDevices();
    unawaited(_persistKnownDevices());
  }

  void _applyLocalPeers(List<DirectPeer> peers) {
    _localPeers
      ..clear()
      ..addEntries(peers.map((peer) => MapEntry(peer.deviceId, peer)));
    for (final entry in _knownDevices.entries.toList(growable: false)) {
      final peer = _localPeers[entry.key];
      _knownDevices[entry.key] = entry.value.copyWith(
        online: peer != null ? true : entry.value.online,
        localNetwork: entry.value.isWeb
            ? LocalNetworkState.unsupported
            : peer != null
            ? LocalNetworkState.available
            : LocalNetworkState.onlineOnly,
        host: peer?.host,
        port: peer?.port,
        tlsFingerprint: peer?.tlsFingerprint,
      );
    }
    _refreshVisibleDevices();
  }

  void _refreshVisibleDevices() {
    final values =
        _knownDevices.values
            .where(
              (device) =>
                  device.online ||
                  device.localNetwork == LocalNetworkState.available,
            )
            .toList(growable: false)
          ..sort((left, right) {
            if (left.current != right.current) return left.current ? -1 : 1;
            final leftScore = _networkScore(left.localNetwork);
            final rightScore = _networkScore(right.localNetwork);
            if (leftScore != rightScore) return rightScore.compareTo(leftScore);
            return (left.name ?? '').compareTo(right.name ?? '');
          });
    Microphone.instance.update(values);
    state = state.copyWith(onlineDevices: values);
  }

  int _networkScore(LocalNetworkState value) => switch (value) {
    LocalNetworkState.available => 4,
    LocalNetworkState.checking => 3,
    LocalNetworkState.onlineOnly => 2,
    LocalNetworkState.unsupported => 1,
    LocalNetworkState.permissionDenied => 0,
    LocalNetworkState.trustExpired => -1,
  };

  Future<void> _loadCachedDevices(SharedPreferences preferences) async {
    final raw = preferences.getString('trusted_devices_v1');
    if (raw == null) return;
    try {
      final values = jsonDecode(raw) as List<dynamic>;
      for (final value in values) {
        final map = value as Map<String, dynamic>;
        final trustedAt = DateTime.tryParse(map['trustedAt'] as String? ?? '');
        if (trustedAt == null ||
            DateTime.now().difference(trustedAt) > const Duration(days: 30)) {
          continue;
        }
        final device = DevicePresence.fromJson(map).copyWith(
          online: false,
          localNetwork: map['platform'] == 'web'
              ? LocalNetworkState.unsupported
              : LocalNetworkState.onlineOnly,
          trustedAt: trustedAt,
        );
        _knownDevices.putIfAbsent(device.id, () => device);
      }
      _refreshVisibleDevices();
    } catch (error) {
      debugPrint('Failed to read trusted device cache: $error');
    }
  }

  Future<void> _persistKnownDevices() async {
    try {
      final preferences = await SharedPreferences.getInstance();
      final values = _knownDevices.values
          .where((device) => device.current || device.trustedAt != null)
          .map(
            (device) => {
              'id': device.id,
              'name': device.name,
              'platform': device.platform,
              'online': device.online,
              'current': device.current,
              'lastSeenAt': device.lastSeenAt?.toIso8601String(),
              'publicKey': device.publicKey,
              'keyGeneration': device.keyGeneration,
              'trustedAt': device.trustedAt?.toIso8601String(),
            },
          )
          .toList(growable: false);
      await preferences.setString('trusted_devices_v1', jsonEncode(values));
    } catch (error) {
      debugPrint('Failed to save trusted device cache: $error');
    }
  }

  Future<String?> sendDirectTransfer(
    DevicePresence target,
    List<PickedFile> files,
    String text,
  ) async {
    final peer = _localPeers[target.id];
    if (peer == null || !target.directCapable) {
      const message = '目标设备当前不可局域直连';
      state = state.copyWith(error: message);
      return message;
    }
    final transferId = const Uuid().v4();
    var created = false;
    var preparedFiles = const <DirectTransferFile>[];
    DirectTransferStatus? lastServerStatus;
    state = state.copyWith(
      directTransferName: target.name,
      directTransferStatus: '正在准备',
      directTransferProgress: 0,
      clearError: true,
    );
    try {
      await _directNetwork.send(
        peer: peer,
        transferId: transferId,
        text: text,
        files: files,
        onPrepared: (id, readyFiles) async {
          preparedFiles = readyFiles;
          await _upsertQueuedDirectAttempt(
            transferId: id,
            recipientDeviceId: target.id,
            text: text,
            files: preparedFiles,
            status: DirectTransferStatus.waiting,
          );
          try {
            final message = await _api.createDirectTransfer(
              transferId: id,
              recipientDeviceId: target.id,
              text: text,
              files: preparedFiles,
            );
            created = true;
            lastServerStatus = DirectTransferStatus.waiting;
            _upsertMessage(message);
            await _removeQueuedDirectAttempt(id);
          } on ApiException catch (error) {
            if (error.isUnauthorized) rethrow;
            debugPrint('Direct transfer metadata queued: $error');
          }
        },
        onProgress: (progress) async {
          if (!_disposed) {
            state = state.copyWith(
              directTransferStatus: switch (progress.phase) {
                DirectTransferStatus.waiting => '正在准备',
                DirectTransferStatus.transferring =>
                  progress.currentFile == null
                      ? '正在传输'
                      : '正在传输 ${progress.currentFile}',
                DirectTransferStatus.verifying => '正在校验',
                DirectTransferStatus.completed => '发送完成',
                _ => '正在传输',
              },
              directTransferProgress: progress.fraction,
            );
          }
          if (created &&
              progress.phase != DirectTransferStatus.waiting &&
              progress.phase != lastServerStatus) {
            try {
              lastServerStatus = progress.phase;
              await _notifyDirectTransfer(transferId, progress.phase);
            } catch (error) {
              created = false;
              lastServerStatus = null;
              await _upsertQueuedDirectAttempt(
                transferId: transferId,
                recipientDeviceId: target.id,
                text: text,
                files: preparedFiles,
                status: progress.phase,
              );
              debugPrint('Direct metadata update queued: $error');
            }
          } else if (!created &&
              progress.phase != DirectTransferStatus.waiting) {
            await _upsertQueuedDirectAttempt(
              transferId: transferId,
              recipientDeviceId: target.id,
              text: text,
              files: preparedFiles,
              status: progress.phase,
            );
          }
        },
      );
      unawaited(_flushQueuedDirectMetadata());
      final directPaths = Map<String, String>.of(state.directFilePaths);
      for (final file in preparedFiles) {
        try {
          final path = await _attachments.directTransferFilePath(file);
          if (path != null) directPaths[file.id] = path;
        } catch (error) {
          debugPrint('Failed to remember sent direct file ${file.id}: $error');
        }
      }
      if (!_disposed) {
        state = state.copyWith(directFilePaths: directPaths);
      }
      state = state.copyWith(directTransferProgress: 1);
      unawaited(
        Future<void>.delayed(const Duration(seconds: 2), () {
          if (!_disposed) {
            state = state.copyWith(clearDirectState: true);
          }
        }),
      );
      return null;
    } catch (error) {
      debugPrint('Direct transfer failed: $error');
      final message = _messageFor(error);
      if (created &&
          lastServerStatus != null &&
          !{
            DirectTransferStatus.completed,
            DirectTransferStatus.failed,
            DirectTransferStatus.canceled,
            DirectTransferStatus.expired,
            DirectTransferStatus.rejected,
          }.contains(lastServerStatus)) {
        try {
          await _notifyDirectTransfer(
            transferId,
            DirectTransferStatus.failed,
            errorCode: 'direct_transfer_failed',
            errorMessage: message,
          );
        } catch (_) {
          // The server will expire the metadata if it cannot be updated.
        }
      } else if (!created) {
        await _upsertQueuedDirectAttempt(
          transferId: transferId,
          recipientDeviceId: target.id,
          text: text,
          files: preparedFiles,
          status: DirectTransferStatus.failed,
          errorCode: 'direct_transfer_failed',
          errorMessage: message,
        );
      }
      state = state.copyWith(
        error: message,
        directTransferStatus: '发送失败',
        clearDirectState: false,
      );
      return message;
    }
  }

  Future<void> _notifyDirectTransfer(
    String transferId,
    DirectTransferStatus status, {
    String? errorCode,
    String? errorMessage,
  }) async {
    final message = await _api.updateDirectTransfer(
      transferId,
      status,
      errorCode: errorCode,
      errorMessage: errorMessage,
    );
    _upsertMessage(message);
  }

  static const _queuedDirectKey = 'pending_direct_attempts_v1';

  Future<void> _upsertQueuedDirectAttempt({
    required String transferId,
    required String recipientDeviceId,
    required String text,
    required List<DirectTransferFile> files,
    required DirectTransferStatus status,
    String? errorCode,
    String? errorMessage,
  }) async {
    if (files.isEmpty && text.trim().isEmpty) return;
    final preferences = await SharedPreferences.getInstance();
    final current = _decodeQueuedDirectAttempts(
      preferences.getString(_queuedDirectKey),
    );
    current.removeWhere((item) => item['transferId'] == transferId);
    current.add({
      'transferId': transferId,
      'recipientDeviceId': recipientDeviceId,
      'text': text,
      'status': status.name,
      'errorCode': errorCode,
      'errorMessage': errorMessage,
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
    });
    final limited = current.length > 100
        ? current.sublist(current.length - 100)
        : current;
    await preferences.setString(_queuedDirectKey, jsonEncode(limited));
  }

  List<Map<String, dynamic>> _decodeQueuedDirectAttempts(String? raw) {
    if (raw == null) return [];
    try {
      return (jsonDecode(raw) as List<dynamic>)
          .map((item) => Map<String, dynamic>.from(item as Map))
          .toList();
    } catch (_) {
      return [];
    }
  }

  Future<void> _removeQueuedDirectAttempt(String transferId) async {
    final preferences = await SharedPreferences.getInstance();
    final current = _decodeQueuedDirectAttempts(
      preferences.getString(_queuedDirectKey),
    )..removeWhere((item) => item['transferId'] == transferId);
    await preferences.setString(_queuedDirectKey, jsonEncode(current));
  }

  Future<void> _flushQueuedDirectMetadata() async {
    if (_flushingDirectMetadata || !state.loggedIn || !state.online) return;
    _flushingDirectMetadata = true;
    try {
      final preferences = await SharedPreferences.getInstance();
      final queued = _decodeQueuedDirectAttempts(
        preferences.getString(_queuedDirectKey),
      );
      for (final item in queued) {
        try {
          final transferId = item['transferId'] as String;
          final files = (item['files'] as List<dynamic>)
              .map(
                (value) => DirectTransferFile.fromJson(
                  Map<String, dynamic>.from(value as Map),
                ),
              )
              .toList(growable: false);
          var message = await _api.createDirectTransfer(
            transferId: transferId,
            recipientDeviceId: item['recipientDeviceId'] as String,
            text: item['text'] as String? ?? '',
            files: files,
          );
          _upsertMessage(message);
          final target = directTransferStatusFromJson(
            item['status'] as String? ?? 'waiting',
          );
          final statuses = switch (target) {
            DirectTransferStatus.transferring => const [
              DirectTransferStatus.transferring,
            ],
            DirectTransferStatus.verifying => const [
              DirectTransferStatus.transferring,
              DirectTransferStatus.verifying,
            ],
            DirectTransferStatus.completed => const [
              DirectTransferStatus.transferring,
              DirectTransferStatus.verifying,
              DirectTransferStatus.completed,
            ],
            DirectTransferStatus.rejected ||
            DirectTransferStatus.canceled ||
            DirectTransferStatus.failed ||
            DirectTransferStatus.expired => [target],
            DirectTransferStatus.waiting => const <DirectTransferStatus>[],
          };
          for (final status in statuses) {
            if (message.directTransfer?.status == status) continue;
            message = await _api.updateDirectTransfer(
              transferId,
              status,
              errorCode: item['errorCode'] as String?,
              errorMessage: item['errorMessage'] as String?,
            );
            _upsertMessage(message);
          }
          await _removeQueuedDirectAttempt(transferId);
        } on ApiException catch (error) {
          if (error.isUnauthorized) {
            _expireSession();
            break;
          }
          debugPrint('Direct metadata sync deferred: $error');
          break;
        }
      }
    } finally {
      _flushingDirectMetadata = false;
    }
  }

  void _onIncomingDirectTransfer(DirectIncomingEvent event) {
    if (!event.completed) {
      state = state.copyWith(error: event.error ?? '局域网文件接收失败');
      return;
    }
    final paths = Map<String, String>.of(state.directFilePaths);
    for (final file in event.files) {
      paths[file.id] = file.path;
    }
    state = state.copyWith(directFilePaths: paths);
  }

  void _onConnectionEvent(Map<String, dynamic> event) {
    switch (event['type']) {
      case 'ready':
        if (!kIsWeb && event['audioRelay'] == 1) {
          Microphone.instance.enableRelay();
        }
        state = state.copyWith(clearError: true);
        unawaited(_registerDevice());
        unawaited(_refreshDevices());
        unawaited(_flushQueuedDirectMetadata());
        unawaited(_refreshLatest());
        unawaited(_refreshFavorites());
        unawaited(_flushQueue());
      case 'message.created':
        final message = Message.fromJson(
          event['message'] as Map<String, dynamic>,
        );
        _upsertMessage(message);
      case 'message.updated':
        final message = Message.fromJson(
          event['message'] as Map<String, dynamic>,
        );
        _upsertMessage(message);
      case 'devices.snapshot':
      case 'devices.changed':
        _applyServerDevices(
          (event['items'] as List<dynamic>)
              .map(
                (item) => DevicePresence.fromJson(item as Map<String, dynamic>),
              )
              .toList(growable: false),
          refreshTrust: true,
        );
        if (!kIsWeb) _directNetwork.requestScan();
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

  Future<String?> favoriteMessage(Message message) async {
    try {
      final direct = message.directTransfer;
      List<String>? attachmentIds;
      if (message.isDirectTransfer && direct != null) {
        if (direct.status != DirectTransferStatus.completed) {
          return '直传尚未完成，暂时不能收藏到服务器';
        }
        attachmentIds = [];
        for (final file in direct.files) {
          final path =
              state.directFilePaths[file.id] ??
              await _attachments.directTransferFilePath(file);
          if (path == null) {
            return '该直传文件未保存在当前设备，无法上传；请在接收文件的设备上收藏';
          }
          await _api.uploadAttachment(
            PendingAttachment(
              id: file.id,
              name: file.name,
              mime: file.mime,
              size: file.size,
              path: path,
            ),
          );
          attachmentIds.add(file.id);
        }
      }
      await _api.favoriteMessage(message.id, attachmentIds: attachmentIds);
      await Future.wait([_refreshLatest(), _refreshFavorites()]);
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

  Future<void> openDirectTransferFile(DirectTransferFile file) async {
    try {
      await _attachments.openDirectTransferFile(file);
    } catch (error) {
      state = state.copyWith(error: _messageFor(error));
    }
  }

  Future<Uint8List> previewDirectTransferFile(DirectTransferFile file) =>
      _attachments.readDirectTransferFile(file);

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
    unawaited(_directNetwork.stop());
    unawaited(_session.forget());
    state = state.copyWith(
      loggedIn: false,
      username: null,
      currentDeviceName: null,
      messages: const [],
      favorites: const [],
      downloadedAttachments: const {},
      downloadProgress: const {},
      connection: ConnectionStatus.offline,
      onlineDevices: const [],
      error: '登录已过期，请重新登录；待发送内容仍保留',
    );
  }

  void clearError() => state = state.copyWith(clearError: true);

  String _messageFor(Object error) {
    if (error is ApiException) return error.message;
    if (error is StateError) return error.message;
    if (error is FormatException) return error.message;
    return '操作失败，请稍后重试';
  }

  void _closeSocket() {
    Microphone.instance.reset();
    _knownDevices.clear();
    _connection.disconnect();
  }

  void _dispose() {
    _disposed = true;
    _closeSocket();
    unawaited(_directNetwork.stop());
  }
}
