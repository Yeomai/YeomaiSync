import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../model/device_presence.dart';
import '../model/message.dart';
import '../model/picked_file.dart';
import '../model/pending_message.dart';
import '../platform/clipboard_files.dart';
import '../platform/clipboard_text.dart';
import '../platform/dropped_files.dart';
import '../platform/external_links.dart';
import '../platform/native_paste.dart';
import '../platform/windows_file_drop.dart';
import '../sync/sync_controller.dart';
import 'startup_controller.dart';
import 'theme_controller.dart';
import 'ui_helpers.dart';
import 'widgets/account_settings_dialog.dart';
import 'widgets/composer.dart';
import 'widgets/microphone.dart'
    if (dart.library.js_interop) 'widgets/microphone_stub.dart';
import 'widgets/empty_state.dart';
import 'widgets/home_header.dart';
import 'widgets/lan_targets_bar.dart';
import 'widgets/login_devices_dialog.dart';
import 'widgets/message_card.dart';
import 'widgets/pending_card.dart';
import 'widgets/search_dialog.dart';

class HomeScreen extends ConsumerStatefulWidget {
  const HomeScreen({super.key});

  @override
  ConsumerState<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends ConsumerState<HomeScreen>
    with WidgetsBindingObserver {
  final _scroll = ScrollController();
  final _text = TextEditingController();
  final List<PickedFile> _selectedFiles = [];
  late final FocusNode _inputFocus;
  bool _picking = false;
  bool _pasting = false;
  bool _sendingDirect = false;
  List<String> _selectedDirectDeviceIds = [];

  @override
  void initState() {
    super.initState();
    _inputFocus = FocusNode(debugLabel: 'message-input');
    _inputFocus.addListener(_syncNativePaste);
    if (!kIsWeb &&
        (defaultTargetPlatform == TargetPlatform.macOS ||
            defaultTargetPlatform == TargetPlatform.windows)) {
      NativePaste.listen(_pasteClipboard);
    }
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.windows) {
      WindowsFileDrop.listen(_addDroppedFiles);
    }
    WidgetsBinding.instance.addObserver(this);
    _scroll.addListener(_onScroll);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _inputFocus.removeListener(_syncNativePaste);
    if (!kIsWeb &&
        (defaultTargetPlatform == TargetPlatform.macOS ||
            defaultTargetPlatform == TargetPlatform.windows)) {
      NativePaste.listen(null);
      unawaited(NativePaste.setEnabled(false));
    }
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.windows) {
      WindowsFileDrop.listen(null);
    }
    _scroll.dispose();
    _text.dispose();
    _inputFocus.dispose();
    super.dispose();
  }

  void _syncNativePaste() {
    if (kIsWeb ||
        (defaultTargetPlatform != TargetPlatform.macOS &&
            defaultTargetPlatform != TargetPlatform.windows)) {
      return;
    }
    unawaited(NativePaste.setEnabled(_inputFocus.hasFocus));
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState lifecycle) {
    if (lifecycle == AppLifecycleState.resumed) {
      ref.read(syncControllerProvider.notifier).resume();
    }
  }

  void _onScroll() {
    if (_scroll.hasClients &&
        _scroll.position.pixels >= _scroll.position.maxScrollExtent - 160) {
      ref.read(syncControllerProvider.notifier).loadOlder();
    }
  }

  Future<void> _pasteClipboard() async {
    if (_pasting) return;
    setState(() => _pasting = true);
    var handled = false;
    Object? lastError;
    if (kIsWeb) {
      try {
        final text = await _readClipboardText();
        if (!mounted) return;
        if (text != null && text.isNotEmpty) {
          _text.value = insertTextAtSelection(_text.value, text);
          handled = true;
        }
      } catch (error) {
        lastError = error;
        debugPrint('Failed to read clipboard text: $error');
      }
    }

    if (!handled) {
      try {
        final files = await readClipboardFiles();
        if (!mounted) return;
        if (files.isNotEmpty) {
          _addPickedFiles(files);
          handled = true;
        }
      } catch (error) {
        lastError = error;
        debugPrint('Failed to read clipboard files: $error');
      }
    }

    if (!handled && !kIsWeb) {
      try {
        final text = await _readClipboardText();
        if (!mounted) return;
        if (text != null && text.isNotEmpty) {
          _text.value = insertTextAtSelection(_text.value, text);
          handled = true;
        }
      } catch (error) {
        lastError = error;
        debugPrint('Failed to read clipboard text: $error');
      }
    }

    if (!handled && lastError != null && mounted) {
      _showError('无法读取剪贴板内容');
    }
    if (mounted) setState(() => _pasting = false);
  }

  Future<String?> _readClipboardText() async {
    return readClipboardText();
  }

  Future<void> _chooseFiles() async {
    final mobile =
        !kIsWeb &&
        (defaultTargetPlatform == TargetPlatform.android ||
            defaultTargetPlatform == TargetPlatform.iOS);
    if (!mobile) {
      await _pickFiles();
      return;
    }

    FocusScope.of(context).unfocus();
    final type = await showModalBottomSheet<FileType>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.photo_library_outlined),
              title: const Text('图片 / 视频'),
              subtitle: const Text('从照片中选择'),
              onTap: () => Navigator.pop(context, FileType.media),
            ),
            ListTile(
              leading: const Icon(Icons.folder_open_rounded),
              title: const Text('所有文件'),
              subtitle: const Text('支持任意类型文件'),
              onTap: () => Navigator.pop(context, FileType.any),
            ),
          ],
        ),
      ),
    );
    if (type != null) await _pickFiles(type);
  }

  Future<void> _pickFiles([FileType type = FileType.any]) async {
    if (_picking) return;
    setState(() => _picking = true);
    try {
      final result = await FilePicker.platform.pickFiles(type: type);
      if (result == null || result.files.isEmpty) return;
      final files = <PickedFile>[];
      for (final file in result.files) {
        final readBytes =
            kIsWeb ||
            defaultTargetPlatform == TargetPlatform.iOS ||
            defaultTargetPlatform == TargetPlatform.android;
        final bytes = readBytes ? await file.xFile.readAsBytes() : file.bytes;
        files.add(
          PickedFile(
            name: file.name,
            size: file.size > 0 ? file.size : bytes?.length ?? 0,
            path: file.path,
            bytes: bytes,
          ),
        );
      }
      if (!mounted) return;
      _addPickedFiles(files);
    } catch (error) {
      debugPrint('Failed to pick files: $error');
      if (mounted) _showError('无法打开文件选择器，请稍后重试');
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  Future<void> _addDroppedFiles(List<String> paths) async {
    if (_picking || _sendingDirect || paths.isEmpty) return;
    setState(() => _picking = true);
    try {
      final files = await readDroppedFiles(paths);
      if (!mounted) return;
      _addPickedFiles(files);
    } catch (error) {
      debugPrint('Failed to read dropped files: $error');
      if (mounted) _showError('无法读取拖入的文件');
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  void _addPickedFiles(List<PickedFile> files) {
    if (!mounted || files.isEmpty) return;
    final skipped = files.where((file) => file.size == 0).toList();
    final selectedKeys = _selectedFiles.map(_pickedFileKey).toSet();
    final accepted = <PickedFile>[];
    for (final file in files) {
      if (file.size <= 0) continue;
      if (selectedKeys.add(_pickedFileKey(file))) accepted.add(file);
    }
    if (accepted.isNotEmpty) {
      setState(() => _selectedFiles.addAll(accepted));
    }
    if (skipped.isNotEmpty) {
      _showError(skippedZeroByteMessage(skipped.map((file) => file.name)));
    }
  }

  String _pickedFileKey(PickedFile file) => '${file.name}\u0000${file.size}';

  void _insertDroppedText(String text) {
    if (!mounted || text.isEmpty) return;
    _text.value = insertTextAtSelection(_text.value, text);
    _inputFocus.requestFocus();
  }

  Future<void> _send() async {
    if (_sendingDirect) return;
    final state = ref.read(syncControllerProvider);
    final directTargets = state.onlineDevices
        .where((device) => device.directCapable)
        .toList(growable: false);
    final selected = <DevicePresence>[];
    for (final id in _selectedDirectDeviceIds) {
      final device = directTargets
          .where((candidate) => candidate.id == id)
          .firstOrNull;
      if (device != null) selected.add(device);
    }
    if (_selectedDirectDeviceIds.isNotEmpty && selected.isEmpty) {
      setState(_selectedDirectDeviceIds.clear);
      _showError('选中的局域网设备已离线');
      return;
    }
    if (selected.isNotEmpty) {
      final text = _text.text;
      final files = List<PickedFile>.of(_selectedFiles);
      final failedIds = <String>[];
      final failures = <String>[];
      setState(() => _sendingDirect = true);
      try {
        for (final target in selected) {
          final error = await ref
              .read(syncControllerProvider.notifier)
              .sendDirectTransfer(target, files, text);
          if (error != null) {
            failedIds.add(target.id);
            failures.add('${_displayDeviceName(target)}：$error');
          }
        }
      } finally {
        if (mounted) setState(() => _sendingDirect = false);
      }
      if (!mounted) return;
      final successCount = selected.length - failedIds.length;
      if (failedIds.isEmpty) {
        _text.clear();
        setState(() {
          _selectedFiles.clear();
          _selectedDirectDeviceIds.clear();
        });
      } else {
        setState(() => _selectedDirectDeviceIds = failedIds);
        _showError(
          successCount == 0
              ? '发送失败：${failures.join('；')}'
              : '已发送 $successCount 台，失败 ${failedIds.length} 台：'
                    '${failures.join('；')}。失败设备已保留选中',
        );
      }
      return;
    }
    final ok = await ref
        .read(syncControllerProvider.notifier)
        .queueMessage(_text.text, List.of(_selectedFiles));
    if (ok && mounted) {
      _text.clear();
      setState(_selectedFiles.clear);
    }
  }

  void _toggleDirectTarget(String deviceId) {
    setState(() {
      if (_selectedDirectDeviceIds.contains(deviceId)) {
        _selectedDirectDeviceIds.remove(deviceId);
      } else {
        _selectedDirectDeviceIds.add(deviceId);
      }
    });
  }

  String _displayDeviceName(DevicePresence device) =>
      (device.name ?? '附近设备').split('·').last.trim();

  Future<void> _logout() async {
    final pending = ref.read(syncControllerProvider).pending;
    if (pending.isNotEmpty) {
      _showError('请先发送或删除待发送内容');
      return;
    }
    await ref.read(syncControllerProvider.notifier).logout();
  }

  Future<void> _deleteMessage(Message message) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('删除这条记录？'),
        content: const Text('记录会从所有设备移除，附件原文件也会从服务器删除。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed ?? false) {
      await ref.read(syncControllerProvider.notifier).deleteMessage(message.id);
    }
  }

  Future<void> _editAccount() async {
    final changed = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => const AccountSettingsDialog(),
    );
    if (changed ?? false) {
      _showError('个人信息已更新');
    }
  }

  Future<void> _toggleStartup(bool enabled) async {
    final desired = !enabled;
    final changed = await ref
        .read(startupProvider.notifier)
        .setEnabled(desired);
    if (!mounted) return;
    _showError(
      changed
          ? desired
                ? '已开启开机启动'
                : '已关闭开机启动'
          : '设置未生效，请在系统设置的登录项中允许 YeomaiSync',
    );
  }

  Future<void> _showLoginDevices() async {
    await showDialog<void>(
      context: context,
      builder: (_) => const LoginDevicesDialog(),
    );
  }

  Future<void> _showSearch() async {
    FocusScope.of(context).unfocus();
    await showDialog<void>(
      context: context,
      builder: (_) => const SearchDialog(),
    );
  }

  Future<void> _favoriteMessage(Message message) async {
    final error = await ref
        .read(syncControllerProvider.notifier)
        .favoriteMessage(message);
    if (mounted && error != null) _showError(error);
  }

  Future<void> _unfavoriteMessage(Message message) async {
    final error = await ref
        .read(syncControllerProvider.notifier)
        .removeMessageFavorite(message.id);
    if (mounted && error != null) _showError(error);
  }

  Future<void> _openAbout() async {
    try {
      await openReleasePage();
    } catch (_) {
      if (mounted) _showError('无法打开版本发布页面');
    }
  }

  Future<void> _clearAllMessages() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('清理所有消息？'),
        content: const Text(
          '服务器上未收藏的消息、附件和临时上传文件会被永久删除；已收藏消息及其附件会保留。账号、密码和登录状态不会删除。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.error,
            ),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('全部清理'),
          ),
        ],
      ),
    );
    if (!(confirmed ?? false)) return;
    final error = await ref
        .read(syncControllerProvider.notifier)
        .clearAllMessages();
    if (!mounted) return;
    _showError(error ?? '未收藏的消息和文件已清理');
  }

  void _showError(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          width: snackBarWidth(context),
          content: Text(message, textAlign: TextAlign.center),
        ),
      );
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(syncControllerProvider);
    final directTargets = state.onlineDevices
        .where((device) => device.directCapable)
        .toList(growable: false);
    final themeMode = ref.watch(themeModeProvider);
    final palette = ref.watch(themePaletteProvider);
    final startup = ref.watch(startupProvider);
    ref.listen<String?>(syncControllerProvider.select((value) => value.error), (
      previous,
      next,
    ) {
      if (next != null && next != previous) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          _showError(next);
          ref.read(syncControllerProvider.notifier).clearError();
        });
      }
    });
    final entries = <Widget>[
      ...state.pending.reversed.map(
        (pending) => PendingCard(
          key: ValueKey('pending-${pending.id}'),
          pending: pending,
          status: state.pendingStatus[pending.id] ?? PendingStatus.queued,
          error: state.pendingErrors[pending.id],
          onRetry: () => ref
              .read(syncControllerProvider.notifier)
              .retryPending(pending.id),
          onRemove: () => ref
              .read(syncControllerProvider.notifier)
              .removePending(pending.id),
        ),
      ),
      ...state.messages.reversed.map(
        (message) => MessageCard(
          key: ValueKey('message-${message.id}'),
          message: message,
          onOpenAttachment: (attachment) => ref
              .read(syncControllerProvider.notifier)
              .openAttachment(attachment),
          onPreviewImage: (attachment) => ref
              .read(syncControllerProvider.notifier)
              .previewImage(attachment),
          onDelete: () => _deleteMessage(message),
          imageUrl: ref.read(syncControllerProvider.notifier).fileUrl,
          imageHeaders: ref.read(syncControllerProvider.notifier).mediaHeaders,
          downloadProgressFor: (id) => state.downloadProgress[id],
          isDownloaded: (id) => state.downloadedAttachments.contains(id),
          onOpenDirectFile: (file) => ref
              .read(syncControllerProvider.notifier)
              .openDirectTransferFile(file),
          directFilePath: (id) => state.directFilePaths[id],
          onPreviewDirectFile: (file) => ref
              .read(syncControllerProvider.notifier)
              .previewDirectTransferFile(file),
          isFavorite: state.isMessageFavorite(message.id),
          onFavorite: () => _favoriteMessage(message),
          onUnfavorite: () => unawaited(_unfavoriteMessage(message)),
        ),
      ),
    ];

    return Scaffold(
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 920),
            child: Column(
              children: [
                HomeHeader(
                  username: state.currentDeviceName ?? state.username ?? '',
                  connection: state.connection,
                  onLogout: _logout,
                  onEditAccount: _editAccount,
                  themeMode: themeMode,
                  onThemeChanged: (mode) =>
                      ref.read(themeModeProvider.notifier).setMode(mode),
                  palette: palette,
                  onPaletteChanged: (value) =>
                      ref.read(themePaletteProvider.notifier).setPalette(value),
                  startupSupported: startup.supported,
                  startupEnabled: startup.enabled,
                  onToggleStartup: () => _toggleStartup(startup.enabled),
                  onMicrophone: kIsWeb ? null : () => showMicrophone(context),
                  onShowLoginDevices: _showLoginDevices,
                  onClearAllMessages: _clearAllMessages,
                  onRefresh: () =>
                      ref.read(syncControllerProvider.notifier).loadLatest(),
                  onSearch: _showSearch,
                  onAbout: () => unawaited(_openAbout()),
                ),
                if (!kIsWeb) const MicBar(),
                Expanded(
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => FocusManager.instance.primaryFocus?.unfocus(),
                    child: state.loading && entries.isEmpty
                        ? const Center(child: CircularProgressIndicator())
                        : entries.isEmpty
                        ? const EmptyState()
                        : ListView.builder(
                            controller: _scroll,
                            reverse: true,
                            keyboardDismissBehavior:
                                ScrollViewKeyboardDismissBehavior.onDrag,
                            padding: const EdgeInsets.fromLTRB(16, 18, 16, 18),
                            itemCount: entries.length + (state.hasMore ? 1 : 0),
                            itemBuilder: (context, index) {
                              if (index < entries.length) return entries[index];
                              return Center(
                                child: Padding(
                                  padding: const EdgeInsets.only(bottom: 16),
                                  child: state.loadingMore
                                      ? const SizedBox.square(
                                          dimension: 22,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2,
                                          ),
                                        )
                                      : TextButton(
                                          onPressed: ref
                                              .read(
                                                syncControllerProvider.notifier,
                                              )
                                              .loadOlder,
                                          child: const Text('加载更早记录'),
                                        ),
                                ),
                              );
                            },
                          ),
                  ),
                ),
                if (directTargets.isNotEmpty)
                  LanTargetsBar(
                    devices: directTargets,
                    selectedIds: _selectedDirectDeviceIds.toSet(),
                    onSelected: _toggleDirectTarget,
                  ),
                MessageComposer(
                  controller: _text,
                  focusNode: _inputFocus,
                  files: _selectedFiles,
                  picking: _picking || _pasting,
                  sending: _sendingDirect,
                  online: state.online,
                  onPickFiles: _chooseFiles,
                  onPaste: _pasteClipboard,
                  onDropFiles: _addPickedFiles,
                  onDropText: _insertDroppedText,
                  onDropError: _showError,
                  onRemoveFile: (file) =>
                      setState(() => _selectedFiles.remove(file)),
                  onSend: _send,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
