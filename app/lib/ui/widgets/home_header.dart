import 'package:material_ui/material_ui.dart';

import '../../sync/sync_controller.dart';

class HomeHeader extends StatelessWidget {
  const HomeHeader({
    super.key,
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
                    Icon(Icons.delete_sweep_outlined, color: scheme.error),
                    const SizedBox(width: 10),
                    Text('清理所有消息', style: TextStyle(color: scheme.error)),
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
