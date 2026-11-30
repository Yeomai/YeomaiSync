import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../../api/api_client.dart';
import '../../model/login_session.dart';
import '../../sync/sync_controller.dart';

class LoginDevicesDialog extends ConsumerStatefulWidget {
  const LoginDevicesDialog({super.key});

  @override
  ConsumerState<LoginDevicesDialog> createState() => _LoginDevicesDialogState();
}

class _LoginDevicesDialogState extends ConsumerState<LoginDevicesDialog> {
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
