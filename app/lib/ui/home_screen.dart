import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../api/api_client.dart';
import '../model/message.dart';
import '../model/login_session.dart';
import '../model/picked_file.dart';
import '../model/pending_message.dart';
import '../sync/sync_controller.dart';
import 'startup_controller.dart';
import 'theme_controller.dart';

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
  bool _picking = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _scroll.addListener(_onScroll);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _scroll.dispose();
    _text.dispose();
    super.dispose();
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
      final result = await FilePicker.pickFiles(type: type);
      if (result.isEmpty) return;
      final files = <PickedFile>[];
      for (final file in result) {
        final bytes = kIsWeb ? await file.readAsBytes() : null;
        final size = await file.length() ?? bytes?.length ?? 0;
        files.add(
          PickedFile(
            name: file.name,
            size: size,
            path: file.path,
            bytes: bytes,
          ),
        );
      }
      if (!mounted) return;
      final skipped = files.where((file) => file.size == 0).toList();
      if (skipped.isNotEmpty) {
        _showError(skippedZeroByteMessage(skipped.map((file) => file.name)));
      }
      setState(() {
        _selectedFiles.addAll(files.where((file) => file.size > 0));
      });
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  Future<void> _send() async {
    final ok = await ref
        .read(syncControllerProvider.notifier)
        .queueMessage(_text.text, List.of(_selectedFiles));
    if (ok && mounted) {
      _text.clear();
      setState(_selectedFiles.clear);
    }
  }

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
      builder: (_) => const _AccountSettingsDialog(),
    );
    if (changed ?? false) {
      _showError('用户名和密码已更新，其他设备需要重新登录');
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
      builder: (_) => const _LoginDevicesDialog(),
    );
  }

  Future<void> _clearAllMessages() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('清理所有消息？'),
        content: const Text(
          '服务器上的全部消息、附件和临时上传文件都会被永久删除，其他在线设备会立即清空。账号、密码和登录状态不会删除。',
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
    _showError(error ?? '服务器上的消息和文件已清理');
  }

  void _showError(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          width: _snackBarWidth(context),
          content: Text(message, textAlign: TextAlign.center),
        ),
      );
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(syncControllerProvider);
    final themeMode = ref.watch(themeModeProvider);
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
        (pending) => _PendingCard(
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
        (message) => _MessageCard(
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
                _Header(
                  username: state.username ?? '',
                  connection: state.connection,
                  onLogout: _logout,
                  onEditAccount: _editAccount,
                  themeMode: themeMode,
                  onThemeChanged: (mode) =>
                      ref.read(themeModeProvider.notifier).setMode(mode),
                  startupSupported: startup.supported,
                  startupEnabled: startup.enabled,
                  onToggleStartup: () => _toggleStartup(startup.enabled),
                  onShowLoginDevices: _showLoginDevices,
                  onClearAllMessages: _clearAllMessages,
                  onRefresh: () =>
                      ref.read(syncControllerProvider.notifier).loadLatest(),
                ),
                Expanded(
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => FocusManager.instance.primaryFocus?.unfocus(),
                    child: state.loading && entries.isEmpty
                        ? const Center(child: CircularProgressIndicator())
                        : entries.isEmpty
                        ? const _EmptyState()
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
                _Composer(
                  controller: _text,
                  files: _selectedFiles,
                  picking: _picking,
                  online: state.online,
                  onPickFiles: _chooseFiles,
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

class _Header extends StatelessWidget {
  const _Header({
    required this.username,
    required this.connection,
    required this.onLogout,
    required this.onEditAccount,
    required this.themeMode,
    required this.onThemeChanged,
    required this.startupSupported,
    required this.startupEnabled,
    required this.onToggleStartup,
    required this.onShowLoginDevices,
    required this.onClearAllMessages,
    required this.onRefresh,
  });

  final String username;
  final ConnectionStatus connection;
  final VoidCallback onLogout;
  final VoidCallback onEditAccount;
  final ThemeMode themeMode;
  final ValueChanged<ThemeMode> onThemeChanged;
  final bool startupSupported;
  final bool startupEnabled;
  final VoidCallback onToggleStartup;
  final VoidCallback onShowLoginDevices;
  final VoidCallback onClearAllMessages;
  final VoidCallback onRefresh;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 12, 10, 12),
      child: Row(
        children: [
          SizedBox(
            width: 38,
            height: 38,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: Image.asset(
                'assets/app_icon_ui.png',
                fit: BoxFit.cover,
                semanticLabel: 'YeomaiSync 图标',
              ),
            ),
          ),
          const SizedBox(width: 11),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'YeomaiSync',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                Text(
                  username,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: scheme.onSurfaceVariant,
                    fontSize: 12,
                  ),
                ),
              ],
            ),
          ),
          _ConnectionPill(connection: connection),
          IconButton(
            tooltip: '刷新',
            onPressed: onRefresh,
            icon: const Icon(Icons.refresh_rounded),
          ),
          PopupMenuButton<String>(
            tooltip: '更多',
            position: PopupMenuPosition.under,
            offset: const Offset(0, 4),
            onSelected: (value) {
              if (value == 'light') onThemeChanged(ThemeMode.light);
              if (value == 'dark') onThemeChanged(ThemeMode.dark);
              if (value == 'startup') onToggleStartup();
              if (value == 'devices') onShowLoginDevices();
              if (value == 'clearAll') onClearAllMessages();
              if (value == 'account') onEditAccount();
              if (value == 'logout') onLogout();
            },
            itemBuilder: (_) => [
              PopupMenuItem(
                value: 'light',
                child: Row(
                  children: [
                    Icon(
                      themeMode == ThemeMode.light
                          ? Icons.check_rounded
                          : Icons.light_mode_outlined,
                    ),
                    const SizedBox(width: 10),
                    const Text('浅色主题'),
                  ],
                ),
              ),
              PopupMenuItem(
                value: 'dark',
                child: Row(
                  children: [
                    Icon(
                      themeMode == ThemeMode.dark
                          ? Icons.check_rounded
                          : Icons.dark_mode_outlined,
                    ),
                    const SizedBox(width: 10),
                    const Text('深色主题'),
                  ],
                ),
              ),
              if (startupSupported)
                PopupMenuItem(
                  value: 'startup',
                  child: Row(
                    children: [
                      Icon(
                        startupEnabled
                            ? Icons.toggle_on_rounded
                            : Icons.toggle_off_outlined,
                      ),
                      const SizedBox(width: 10),
                      const Text('开机启动'),
                    ],
                  ),
                ),
              const PopupMenuDivider(),
              const PopupMenuItem(
                value: 'devices',
                child: Row(
                  children: [
                    Icon(Icons.devices_outlined),
                    SizedBox(width: 10),
                    Text('登录设备'),
                  ],
                ),
              ),
              const PopupMenuItem(
                value: 'account',
                child: Row(
                  children: [
                    Icon(Icons.manage_accounts_outlined),
                    SizedBox(width: 10),
                    Text('修改账号密码'),
                  ],
                ),
              ),
              PopupMenuItem(
                value: 'clearAll',
                child: Row(
                  children: [
                    Icon(
                      Icons.delete_sweep_outlined,
                      color: Theme.of(context).colorScheme.error,
                    ),
                    const SizedBox(width: 10),
                    Text(
                      '清理所有消息',
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  ],
                ),
              ),
              const PopupMenuDivider(),
              const PopupMenuItem(
                value: 'logout',
                child: Row(
                  children: [
                    Icon(Icons.logout_rounded),
                    SizedBox(width: 10),
                    Text('退出登录'),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _LoginDevicesDialog extends ConsumerStatefulWidget {
  const _LoginDevicesDialog();

  @override
  ConsumerState<_LoginDevicesDialog> createState() =>
      _LoginDevicesDialogState();
}

class _LoginDevicesDialogState extends ConsumerState<_LoginDevicesDialog> {
  List<LoginSession>? _sessions;
  String? _error;
  String? _revoking;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final sessions = await ref
          .read(syncControllerProvider.notifier)
          .loginSessions();
      if (mounted) {
        setState(() {
          _sessions = sessions;
          _error = null;
        });
      }
    } catch (error) {
      if (mounted) {
        setState(() => _error = error is ApiException ? error.message : '加载失败');
      }
    }
  }

  Future<void> _revoke(LoginSession session) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('退出该设备？'),
        content: Text('${session.deviceName ?? '该设备'} 会立即退出登录，并需要重新输入账号密码。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('退出'),
          ),
        ],
      ),
    );
    if (!(confirmed ?? false)) return;
    setState(() => _revoking = session.id);
    final error = await ref
        .read(syncControllerProvider.notifier)
        .revokeLoginSession(session.id);
    if (!mounted) return;
    setState(() {
      _revoking = null;
      if (error == null) {
        _sessions = _sessions
            ?.where((item) => item.id != session.id)
            .toList(growable: false);
      } else {
        _error = error;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AlertDialog(
      title: Row(
        children: [
          const Expanded(child: Text('登录设备')),
          IconButton(
            tooltip: '刷新',
            onPressed: _load,
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      content: SizedBox(
        width: 560,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 480),
          child: _sessions == null && _error == null
              ? const Center(child: CircularProgressIndicator())
              : ListView(
                  shrinkWrap: true,
                  children: [
                    if (_error != null)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 12),
                        child: Text(
                          _error!,
                          style: TextStyle(color: scheme.error),
                        ),
                      ),
                    ...?_sessions?.map((session) {
                      final activeAt = session.lastSeenAt ?? session.createdAt;
                      return Container(
                        margin: const EdgeInsets.only(bottom: 10),
                        padding: const EdgeInsets.fromLTRB(12, 10, 6, 10),
                        decoration: BoxDecoration(
                          color: scheme.surfaceContainerLow,
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: scheme.outlineVariant),
                        ),
                        child: Row(
                          children: [
                            Container(
                              width: 42,
                              height: 42,
                              decoration: BoxDecoration(
                                color: scheme.primaryContainer,
                                borderRadius: BorderRadius.circular(11),
                              ),
                              child: Icon(
                                _platformIcon(session.platform),
                                color: scheme.onPrimaryContainer,
                              ),
                            ),
                            const SizedBox(width: 11),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      Flexible(
                                        child: Text(
                                          session.deviceName ?? '未知设备',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                      ),
                                      if (session.current) ...[
                                        const SizedBox(width: 6),
                                        const _TinyLabel('本机'),
                                      ],
                                    ],
                                  ),
                                  const SizedBox(height: 3),
                                  Text(
                                    '${_platformLabel(session.platform)} · '
                                    '${session.online ? '在线' : '离线'} · '
                                    '最后活跃 ${DateFormat('MM-dd HH:mm').format(activeAt)}',
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: scheme.onSurfaceVariant,
                                      fontSize: 12,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            if (!session.current)
                              TextButton(
                                onPressed: _revoking == null
                                    ? () => _revoke(session)
                                    : null,
                                child: _revoking == session.id
                                    ? const SizedBox.square(
                                        dimension: 16,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2,
                                        ),
                                      )
                                    : const Text('退出'),
                              ),
                          ],
                        ),
                      );
                    }),
                  ],
                ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('关闭'),
        ),
      ],
    );
  }
}

class _TinyLabel extends StatelessWidget {
  const _TinyLabel(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: scheme.primaryContainer,
        borderRadius: BorderRadius.circular(99),
      ),
      child: Text(
        text,
        style: TextStyle(color: scheme.onPrimaryContainer, fontSize: 10),
      ),
    );
  }
}

String _platformLabel(String? platform) {
  final normalized = platform?.toLowerCase();
  if (normalized == 'web' ||
      normalized == 'web_unknown' ||
      (normalized?.startsWith('web_') ?? false)) {
    return switch (normalized) {
      'web_chrome_desktop' => 'Chrome 桌面端',
      'web_chrome_mobile' => 'Chrome 移动端',
      'web_edge_desktop' => 'Edge 桌面端',
      'web_edge_mobile' => 'Edge 移动端',
      'web_firefox_desktop' => 'Firefox 桌面端',
      'web_firefox_mobile' => 'Firefox 移动端',
      'web_safari_desktop' => 'Safari 桌面端',
      'web_safari_mobile' => 'Safari 移动端',
      'web_opera_desktop' => 'Opera 桌面端',
      'web_opera_mobile' => 'Opera 移动端',
      _ => '未知网页端',
    };
  }
  return switch (normalized) {
    'macos' => 'macOS',
    'windows' => 'Windows',
    'android' => 'Android',
    'ios' => 'iOS',
    _ => '未知平台',
  };
}

IconData _platformIcon(String? platform) {
  final normalized = platform?.toLowerCase();
  if (normalized?.startsWith('web_') ?? false) return Icons.language_rounded;
  return switch (normalized) {
    'macos' => Icons.laptop_mac_rounded,
    'windows' => Icons.desktop_windows_rounded,
    'android' => Icons.phone_android_rounded,
    'ios' => Icons.phone_iphone_rounded,
    _ => Icons.devices_other_rounded,
  };
}

class _AccountSettingsDialog extends ConsumerStatefulWidget {
  const _AccountSettingsDialog();

  @override
  ConsumerState<_AccountSettingsDialog> createState() =>
      _AccountSettingsDialogState();
}

class _AccountSettingsDialogState
    extends ConsumerState<_AccountSettingsDialog> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _username;
  final _currentPassword = TextEditingController();
  final _newPassword = TextEditingController();
  final _confirmPassword = TextEditingController();
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _username = TextEditingController(
      text: ref.read(syncControllerProvider).username ?? '',
    );
  }

  @override
  void dispose() {
    _username.dispose();
    _currentPassword.dispose();
    _newPassword.dispose();
    _confirmPassword.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (!(_formKey.currentState?.validate() ?? false) || _saving) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    final error = await ref
        .read(syncControllerProvider.notifier)
        .updateAccount(
          currentPassword: _currentPassword.text,
          username: _username.text,
          newPassword: _newPassword.text,
        );
    if (!mounted) return;
    if (error == null) {
      Navigator.pop(context, true);
    } else {
      setState(() {
        _saving = false;
        _error = error;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AlertDialog(
      title: const Text('修改账号密码'),
      content: SizedBox(
        width: 390,
        child: Form(
          key: _formKey,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextFormField(
                  controller: _username,
                  decoration: const InputDecoration(labelText: '新用户名'),
                  validator: (value) =>
                      (value ?? '').trim().isEmpty ? '请输入用户名' : null,
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _currentPassword,
                  obscureText: true,
                  decoration: const InputDecoration(labelText: '当前密码'),
                  validator: (value) =>
                      (value ?? '').isEmpty ? '请输入当前密码' : null,
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _newPassword,
                  obscureText: true,
                  decoration: const InputDecoration(
                    labelText: '新密码',
                    helperText: '留空表示不修改，至少 8 个字符',
                  ),
                  validator: (value) {
                    final text = value ?? '';
                    return text.isNotEmpty && text.length < 8
                        ? '新密码至少需要 8 个字符'
                        : null;
                  },
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _confirmPassword,
                  obscureText: true,
                  decoration: const InputDecoration(labelText: '确认新密码'),
                  validator: (value) =>
                      _newPassword.text.isNotEmpty && value != _newPassword.text
                      ? '两次输入的新密码不一致'
                      : null,
                  onFieldSubmitted: (_) => _save(),
                ),
                if (_error != null) ...[
                  const SizedBox(height: 12),
                  Text(_error!, style: TextStyle(color: scheme.error)),
                ],
                const SizedBox(height: 12),
                Text(
                  '更新后，当前设备保持登录，其他设备会被退出登录。',
                  style: TextStyle(
                    color: scheme.onSurfaceVariant,
                    fontSize: 12,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context, false),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: _saving ? null : _save,
          child: Text(_saving ? '保存中' : '保存'),
        ),
      ],
    );
  }
}

class _ConnectionPill extends StatelessWidget {
  const _ConnectionPill({required this.connection});

  final ConnectionStatus connection;

  @override
  Widget build(BuildContext context) {
    final (label, color, icon) = switch (connection) {
      ConnectionStatus.online => (
        '在线',
        const Color(0xFF15803D),
        Icons.check_circle_rounded,
      ),
      ConnectionStatus.connecting => (
        '连接中',
        const Color(0xFFB45309),
        Icons.sync_rounded,
      ),
      ConnectionStatus.offline => (
        '离线',
        const Color(0xFFB91C1C),
        Icons.cloud_off_rounded,
      ),
    };
    return Semantics(
      label: '服务器$label',
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.1),
          borderRadius: BorderRadius.circular(99),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 14, color: color),
            const SizedBox(width: 4),
            Text(
              label,
              style: TextStyle(
                color: color,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _EmptyState extends StatelessWidget {
  const _EmptyState();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.inbox_outlined, size: 54, color: scheme.outline),
            const SizedBox(height: 12),
            Text('还没有同步内容', style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 4),
            Text(
              '输入文字或选择任意文件后发送',
              textAlign: TextAlign.center,
              style: TextStyle(color: scheme.onSurfaceVariant),
            ),
          ],
        ),
      ),
    );
  }
}

class _Composer extends StatelessWidget {
  const _Composer({
    required this.controller,
    required this.files,
    required this.picking,
    required this.online,
    required this.onPickFiles,
    required this.onRemoveFile,
    required this.onSend,
  });

  final TextEditingController controller;
  final List<PickedFile> files;
  final bool picking;
  final bool online;
  final VoidCallback onPickFiles;
  final ValueChanged<PickedFile> onRemoveFile;
  final VoidCallback onSend;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 14),
      color: Theme.of(context).scaffoldBackgroundColor,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (files.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: files
                    .map(
                      (file) => InputChip(
                        label: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 190),
                          child: Text(
                            file.name,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        avatar: Icon(_attachmentIcon(file.name), size: 18),
                        onDeleted: () => onRemoveFile(file),
                      ),
                    )
                    .toList(),
              ),
            ),
          Container(
            decoration: BoxDecoration(
              color: scheme.surface,
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: scheme.outlineVariant),
              boxShadow: const [
                BoxShadow(
                  color: Color(0x0A000000),
                  blurRadius: 18,
                  offset: Offset(0, 5),
                ),
              ],
            ),
            padding: const EdgeInsets.all(6),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                IconButton(
                  tooltip: '选择文件',
                  onPressed: picking ? null : onPickFiles,
                  icon: picking
                      ? const SizedBox.square(
                          dimension: 20,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.attach_file_rounded),
                ),
                Expanded(
                  child: TextField(
                    controller: controller,
                    minLines: 1,
                    maxLines: 6,
                    keyboardType: TextInputType.multiline,
                    textInputAction: TextInputAction.newline,
                    decoration: const InputDecoration(
                      hintText: '输入要同步的文字',
                      filled: false,
                      border: InputBorder.none,
                      enabledBorder: InputBorder.none,
                      focusedBorder: InputBorder.none,
                      contentPadding: EdgeInsets.symmetric(vertical: 12),
                    ),
                  ),
                ),
                const SizedBox(width: 4),
                IconButton.filled(
                  tooltip: online ? '发送' : '离线发送，联网后自动同步',
                  onPressed: onSend,
                  icon: const Icon(Icons.arrow_upward_rounded),
                ),
              ],
            ),
          ),
          const SizedBox(height: 7),
          Text(
            online ? '支持任意类型文件，最多 4 个，单文件 50 MB' : '当前离线，发送内容会保存在本机并自动重试',
            textAlign: TextAlign.center,
            style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 11),
          ),
        ],
      ),
    );
  }
}

class _MessageCard extends StatefulWidget {
  const _MessageCard({
    super.key,
    required this.message,
    required this.onOpenAttachment,
    required this.onPreviewImage,
    required this.onDelete,
    required this.imageUrl,
    required this.imageHeaders,
    required this.downloadProgressFor,
    required this.isDownloaded,
  });

  final Message message;
  final ValueChanged<Attachment> onOpenAttachment;
  final Future<Uint8List> Function(Attachment) onPreviewImage;
  final VoidCallback onDelete;
  final String Function(Attachment) imageUrl;
  final Map<String, String> imageHeaders;
  final double? Function(String) downloadProgressFor;
  final bool Function(String) isDownloaded;

  @override
  State<_MessageCard> createState() => _MessageCardState();
}

class _MessageCardState extends State<_MessageCard> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Align(
      alignment: Alignment.centerLeft,
      child: MouseRegion(
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          curve: Curves.easeOut,
          constraints: const BoxConstraints(maxWidth: 680),
          margin: const EdgeInsets.only(bottom: 12),
          padding: const EdgeInsets.fromLTRB(14, 11, 8, 10),
          decoration: BoxDecoration(
            color: _hovered
                ? Color.alphaBlend(
                    scheme.primary.withValues(alpha: 0.07),
                    scheme.surface,
                  )
                : scheme.surface,
            borderRadius: BorderRadius.circular(18),
            border: Border.all(
              color: _hovered
                  ? scheme.primary.withValues(alpha: 0.55)
                  : scheme.outlineVariant,
            ),
            boxShadow: _hovered
                ? [
                    BoxShadow(
                      color: scheme.primary.withValues(alpha: 0.11),
                      blurRadius: 18,
                      spreadRadius: 1,
                    ),
                  ]
                : const [],
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (widget.message.text.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8, right: 6),
                  child: _TextCard(
                    text: widget.message.text,
                    showBorder: widget.message.attachments.isNotEmpty,
                  ),
                ),
              ...widget.message.attachments.map(
                (attachment) => Padding(
                  padding: const EdgeInsets.only(bottom: 8, right: 6),
                  child: _AttachmentCard(
                    attachment: attachment,
                    thumbnailUrl: attachment.mime.startsWith('image/')
                        ? widget.imageUrl(attachment)
                        : null,
                    thumbnailHeaders: widget.imageHeaders,
                    progress: widget.downloadProgressFor(attachment.id),
                    downloaded: widget.isDownloaded(attachment.id),
                    onOpen: () => widget.onOpenAttachment(attachment),
                    onPreview: () => widget.onPreviewImage(attachment),
                  ),
                ),
              ),
              Row(
                children: [
                  Text(
                    DateFormat('MM-dd HH:mm').format(widget.message.createdAt),
                    style: TextStyle(
                      color: scheme.onSurfaceVariant,
                      fontSize: 11,
                    ),
                  ),
                  const Spacer(),
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: IconButton(
                      tooltip: '删除记录',
                      onPressed: widget.onDelete,
                      icon: const Icon(Icons.delete_outline_rounded, size: 20),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _TextCard extends StatefulWidget {
  const _TextCard({required this.text, required this.showBorder});

  final String text;
  final bool showBorder;

  @override
  State<_TextCard> createState() => _TextCardState();
}

class _TextCardState extends State<_TextCard> {
  final _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: widget.text));
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          width: _snackBarWidth(context),
          content: const Text('已复制文字', textAlign: TextAlign.center),
          duration: const Duration(seconds: 2),
        ),
      );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Stack(
      children: [
        Container(
          width: double.infinity,
          constraints: const BoxConstraints(maxHeight: 180),
          padding: const EdgeInsets.fromLTRB(8, 8, 54, 8),
          decoration: BoxDecoration(
            color: widget.showBorder
                ? scheme.surfaceContainerLowest
                : Colors.transparent,
            borderRadius: BorderRadius.circular(13),
            border: widget.showBorder
                ? Border.all(color: scheme.outlineVariant)
                : null,
          ),
          child: SingleChildScrollView(
            controller: _scroll,
            padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 2),
            child: Text(
              widget.text,
              style: Theme.of(context).textTheme.bodyMedium,
            ),
          ),
        ),
        Positioned(
          right: 2,
          top: 0,
          bottom: 0,
          child: Center(
            child: IconButton(
              tooltip: '复制文字',
              onPressed: _copy,
              icon: const Icon(Icons.copy_rounded, size: 20),
            ),
          ),
        ),
      ],
    );
  }
}

class _AttachmentCard extends StatelessWidget {
  const _AttachmentCard({
    required this.attachment,
    required this.thumbnailUrl,
    required this.thumbnailHeaders,
    required this.progress,
    required this.downloaded,
    required this.onOpen,
    required this.onPreview,
  });

  final Attachment attachment;
  final String? thumbnailUrl;
  final Map<String, String> thumbnailHeaders;
  final double? progress;
  final bool downloaded;
  final VoidCallback onOpen;
  final Future<Uint8List> Function() onPreview;

  void _previewImage(BuildContext context) {
    showDialog<void>(
      context: context,
      barrierColor: Colors.black,
      builder: (context) =>
          _ImagePreviewDialog(name: attachment.name, load: onPreview),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final video = attachment.mime.startsWith('video/');
    final image = attachment.mime.startsWith('image/');
    final icon = image
        ? Icons.image_outlined
        : video
        ? Icons.movie_outlined
        : Icons.insert_drive_file_outlined;
    final label = image
        ? '图片'
        : video
        ? '视频'
        : '文件';
    final desktop =
        !kIsWeb &&
        (defaultTargetPlatform == TargetPlatform.macOS ||
            defaultTargetPlatform == TargetPlatform.windows ||
            defaultTargetPlatform == TargetPlatform.linux);
    final actionLabel = downloaded
        ? (desktop ? '打开文件所在文件夹' : '查看文件')
        : '下载原文件';
    return Stack(
      children: [
        Container(
          padding: const EdgeInsets.fromLTRB(8, 8, 54, 8),
          decoration: BoxDecoration(
            color: scheme.surfaceContainerLowest,
            borderRadius: BorderRadius.circular(13),
            border: Border.all(color: scheme.outlineVariant),
          ),
          child: Row(
            children: [
              Semantics(
                button: image && thumbnailUrl != null,
                label: image && thumbnailUrl != null
                    ? '预览图片 ${attachment.name}'
                    : null,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: image && thumbnailUrl != null
                      ? () => _previewImage(context)
                      : null,
                  child: Tooltip(
                    message: image && thumbnailUrl != null ? '预览图片' : label,
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(10),
                      child: SizedBox.square(
                        dimension: 54,
                        child: thumbnailUrl == null
                            ? ColoredBox(
                                color: scheme.primaryContainer,
                                child: Icon(
                                  icon,
                                  color: scheme.onPrimaryContainer,
                                ),
                              )
                            : Image.network(
                                thumbnailUrl!,
                                headers: thumbnailHeaders,
                                fit: BoxFit.cover,
                                cacheWidth: 160,
                                semanticLabel: attachment.name,
                                errorBuilder: (context, error, stackTrace) =>
                                    ColoredBox(
                                      color: scheme.primaryContainer,
                                      child: Icon(
                                        Icons.image_outlined,
                                        color: scheme.onPrimaryContainer,
                                      ),
                                    ),
                              ),
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 11),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      attachment.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                    Text(
                      '$label · ${_formatBytes(attachment.size)}',
                      style: TextStyle(
                        color: scheme.onSurfaceVariant,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        Positioned(
          right: 2,
          top: 0,
          bottom: 0,
          child: Center(
            child: IconButton(
              tooltip: actionLabel,
              onPressed: progress == null ? onOpen : null,
              icon: progress == null
                  ? Icon(
                      downloaded
                          ? Icons.visibility_outlined
                          : Icons.download_rounded,
                    )
                  : SizedBox.square(
                      dimension: 18,
                      child: CircularProgressIndicator(
                        value: progress,
                        strokeWidth: 2,
                      ),
                    ),
            ),
          ),
        ),
      ],
    );
  }
}

class _ImagePreviewDialog extends StatefulWidget {
  const _ImagePreviewDialog({required this.name, required this.load});

  final String name;
  final Future<Uint8List> Function() load;

  @override
  State<_ImagePreviewDialog> createState() => _ImagePreviewDialogState();
}

class _ImagePreviewDialogState extends State<_ImagePreviewDialog> {
  MemoryImage? _provider;
  late final Future<MemoryImage> _image;

  @override
  void initState() {
    super.initState();
    _image = widget.load().then((bytes) {
      final provider = MemoryImage(bytes);
      if (mounted) _provider = provider;
      return provider;
    });
  }

  @override
  void dispose() {
    final provider = _provider;
    if (provider != null) {
      PaintingBinding.instance.imageCache.evict(provider);
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Dialog.fullscreen(
      backgroundColor: Colors.black,
      child: Stack(
        children: [
          Positioned.fill(
            child: FutureBuilder<MemoryImage>(
              future: _image,
              builder: (context, snapshot) {
                if (snapshot.connectionState != ConnectionState.done) {
                  return const Center(
                    child: CircularProgressIndicator(color: Colors.white),
                  );
                }
                if (snapshot.hasError || snapshot.data == null) {
                  return const Center(
                    child: Text(
                      '图片加载失败',
                      style: TextStyle(color: Colors.white),
                    ),
                  );
                }
                return InteractiveViewer(
                  minScale: 0.5,
                  maxScale: 4,
                  child: Center(
                    child: Image(
                      image: snapshot.data!,
                      fit: BoxFit.contain,
                      semanticLabel: widget.name,
                    ),
                  ),
                );
              },
            ),
          ),
          SafeArea(
            child: Align(
              alignment: Alignment.topRight,
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: IconButton(
                  tooltip: '关闭预览',
                  style: IconButton.styleFrom(
                    backgroundColor: Colors.black54,
                    foregroundColor: Colors.white,
                  ),
                  onPressed: () => Navigator.pop(context),
                  icon: const Icon(Icons.close_rounded),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _PendingCard extends StatelessWidget {
  const _PendingCard({
    super.key,
    required this.pending,
    required this.status,
    required this.error,
    required this.onRetry,
    required this.onRemove,
  });

  final PendingMessage pending;
  final PendingStatus status;
  final String? error;
  final VoidCallback onRetry;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final label = switch (status) {
      PendingStatus.queued => '待发送',
      PendingStatus.uploading => '同步中',
      PendingStatus.failed => '发送失败',
      PendingStatus.skipped => '已跳过',
    };
    return Align(
      alignment: Alignment.centerRight,
      child: Container(
        constraints: const BoxConstraints(maxWidth: 680),
        margin: const EdgeInsets.only(bottom: 12),
        padding: const EdgeInsets.all(13),
        decoration: BoxDecoration(
          color: scheme.primaryContainer.withValues(alpha: 0.55),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: scheme.primary.withValues(alpha: 0.18)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (pending.text.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 7),
                child: SelectableText(pending.text),
              ),
            if (pending.attachments.isNotEmpty)
              Text(
                pending.attachments.map((item) => item.name).join(' · '),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12),
              ),
            const SizedBox(height: 7),
            Row(
              children: [
                if (status == PendingStatus.uploading)
                  const Padding(
                    padding: EdgeInsets.only(right: 6),
                    child: SizedBox.square(
                      dimension: 13,
                      child: CircularProgressIndicator(strokeWidth: 1.5),
                    ),
                  ),
                Text(
                  error ?? label,
                  style: TextStyle(
                    color:
                        status == PendingStatus.failed ||
                            status == PendingStatus.skipped
                        ? scheme.error
                        : scheme.onPrimaryContainer,
                    fontSize: 12,
                  ),
                ),
                const Spacer(),
                if (status == PendingStatus.failed ||
                    status == PendingStatus.skipped)
                  TextButton(onPressed: onRetry, child: const Text('重试')),
                IconButton(
                  tooltip: '删除待发送内容',
                  onPressed: onRemove,
                  icon: const Icon(Icons.close_rounded, size: 19),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

bool _isVideo(String name) {
  final lower = name.toLowerCase();
  return const [
    '.mp4',
    '.mov',
    '.webm',
    '.mkv',
    '.avi',
    '.m4v',
  ].any(lower.endsWith);
}

bool _isImage(String name) {
  final lower = name.toLowerCase();
  return const [
    '.png',
    '.jpg',
    '.jpeg',
    '.gif',
    '.webp',
    '.heic',
    '.heif',
    '.avif',
  ].any(lower.endsWith);
}

IconData _attachmentIcon(String name) {
  if (_isVideo(name)) return Icons.movie_outlined;
  if (_isImage(name)) return Icons.image_outlined;
  return Icons.insert_drive_file_outlined;
}

String _formatBytes(int bytes) {
  if (bytes >= 1024 * 1024) {
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
  if (bytes >= 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  return '$bytes B';
}

double _snackBarWidth(BuildContext context) {
  final availableWidth = MediaQuery.sizeOf(context).width - 32;
  return availableWidth < 360 ? availableWidth : 360;
}
