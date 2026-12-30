import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../platform/external_links.dart';
import '../../sync/sync_controller.dart';
import '../theme.dart';

class HomeHeader extends StatelessWidget {
  const HomeHeader({
    super.key,
    required this.username,
    required this.connection,
    required this.onLogout,
    required this.onEditAccount,
    required this.themeMode,
    required this.onThemeChanged,
    required this.palette,
    required this.onPaletteChanged,
    required this.startupSupported,
    required this.startupEnabled,
    required this.onToggleStartup,
    this.onMicrophone,
    required this.onShowLoginDevices,
    required this.onClearAllMessages,
    required this.onRefresh,
    required this.onSearch,
    required this.onAbout,
  });

  final String username;
  final ConnectionStatus connection;
  final VoidCallback onLogout;
  final VoidCallback onEditAccount;
  final ThemeMode themeMode;
  final ValueChanged<ThemeMode> onThemeChanged;
  final AppPalette palette;
  final ValueChanged<AppPalette> onPaletteChanged;
  final bool startupSupported;
  final bool startupEnabled;
  final VoidCallback onToggleStartup;
  final VoidCallback? onMicrophone;
  final VoidCallback onShowLoginDevices;
  final VoidCallback onClearAllMessages;
  final VoidCallback onRefresh;
  final VoidCallback onSearch;
  final VoidCallback onAbout;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final themeItems = <Widget>[
      MenuItemButton(
        leadingIcon: Icon(
          themeMode == ThemeMode.light
              ? Icons.check_rounded
              : Icons.light_mode_outlined,
        ),
        onPressed: () => onThemeChanged(ThemeMode.light),
        child: const Text('浅色模式'),
      ),
      MenuItemButton(
        leadingIcon: Icon(
          themeMode == ThemeMode.dark
              ? Icons.check_rounded
              : Icons.dark_mode_outlined,
        ),
        onPressed: () => onThemeChanged(ThemeMode.dark),
        child: const Text('深色模式'),
      ),
      const Divider(height: 1),
      MenuItemButton(
        leadingIcon: Icon(
          palette == AppPalette.teal ? Icons.check_rounded : Icons.circle,
          color: AppPalette.teal.seed,
        ),
        onPressed: () => onPaletteChanged(AppPalette.teal),
        child: const Text('青绿配色'),
      ),
      MenuItemButton(
        leadingIcon: Icon(
          palette == AppPalette.blue ? Icons.check_rounded : Icons.circle,
          color: AppPalette.blue.seed,
        ),
        onPressed: () => onPaletteChanged(AppPalette.blue),
        child: const Text('蓝色配色'),
      ),
    ];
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
            tooltip: '搜索历史',
            onPressed: onSearch,
            icon: const Icon(Icons.search_rounded),
          ),
          IconButton(
            tooltip: '重新同步',
            onPressed: onRefresh,
            icon: const Icon(Icons.refresh_rounded),
          ),
          MenuAnchor(
            alignmentOffset: Offset(kIsWeb ? -164 : 0, 4),
            style: const MenuStyle(alignment: AlignmentDirectional.bottomEnd),
            menuChildren: [
              SubmenuButton(
                leadingIcon: const Icon(Icons.palette_outlined),
                menuChildren: themeItems,
                child: const Text('主题风格'),
              ),
              if (startupSupported)
                MenuItemButton(
                  leadingIcon: Icon(
                    startupEnabled
                        ? Icons.toggle_on_rounded
                        : Icons.toggle_off_outlined,
                  ),
                  onPressed: onToggleStartup,
                  child: const Text('开机启动'),
                ),
              const Divider(height: 1),
              if (onMicrophone != null)
                MenuItemButton(
                  leadingIcon: const Icon(Icons.mic_none_rounded),
                  onPressed: onMicrophone,
                  child: const Text('无线麦克风'),
                ),
              MenuItemButton(
                leadingIcon: const Icon(Icons.devices_outlined),
                onPressed: onShowLoginDevices,
                child: const Text('登录设备'),
              ),
              MenuItemButton(
                leadingIcon: const Icon(Icons.manage_accounts_outlined),
                onPressed: onEditAccount,
                child: const Text('修改个人信息'),
              ),
              MenuItemButton(
                leadingIcon: Icon(
                  Icons.delete_sweep_outlined,
                  color: scheme.error,
                ),
                onPressed: onClearAllMessages,
                child: Text('清理所有消息', style: TextStyle(color: scheme.error)),
              ),
              const Divider(height: 1),
              MenuItemButton(
                leadingIcon: const Icon(Icons.info_outline_rounded),
                onPressed: onAbout,
                child: const Text('关于 $appVersion'),
              ),
              MenuItemButton(
                leadingIcon: const Icon(Icons.logout_rounded),
                onPressed: onLogout,
                child: const Text('退出登录'),
              ),
            ],
            builder: (context, controller, child) => IconButton(
              tooltip: '更多',
              onPressed: () {
                if (controller.isOpen) {
                  controller.close();
                } else {
                  controller.open();
                }
              },
              icon: const Icon(Icons.more_horiz_rounded),
            ),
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
