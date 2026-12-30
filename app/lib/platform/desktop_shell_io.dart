// The legacy tray bridge is pinned for Flutter 3.47 compatibility.
// shortcut: migrate to tray_manager's native API when Flutter is upgraded, not needed for v1.
// ignore_for_file: deprecated_member_use

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:tray_manager/legacy.dart';
import 'package:window_manager/legacy.dart';

class _DesktopController with TrayListener, WindowListener {
  bool _initialized = false;
  bool _isMac = false;
  bool _launchedAtLogin = false;

  Future<void> initialize(List<String> args) async {
    if (kIsWeb || _initialized) return;
    _isMac = defaultTargetPlatform == TargetPlatform.macOS;
    if (!_isMac && defaultTargetPlatform != TargetPlatform.windows) return;
    _initialized = true;
    if (_isMac) {
      try {
        _launchedAtLogin =
            await const MethodChannel('site.yeomai.yeomaiSync/startup')
                .invokeMethod<bool>('launchedAtLogin') ??
            false;
      } on PlatformException {
        _launchedAtLogin = false;
      }
    } else {
      _launchedAtLogin = args.contains('--autostart');
    }
    await windowManager.ensureInitialized();
    const options = WindowOptions(
      size: Size(460, 720),
      minimumSize: Size(380, 560),
      center: true,
      title: 'YeomaiSync',
      skipTaskbar: false,
    );
    windowManager.addListener(this);
    trayManager.addListener(this);
    await windowManager.waitUntilReadyToShow(options, () async {
      await windowManager.setPreventClose(true);
      if (_launchedAtLogin) {
        await windowManager.hide();
      } else {
        await windowManager.show();
        await windowManager.focus();
      }
    });

    final assetName = _isMac ? 'assets/tray_icon.png' : 'assets/tray_icon.ico';
    final asset = await rootBundle.load(assetName);
    final temp = await getTemporaryDirectory();
    final iconPath = p.join(temp.path, p.basename(assetName));
    await Directory(p.dirname(iconPath)).create(recursive: true);
    await File(iconPath).writeAsBytes(asset.buffer.asUint8List(), flush: true);
    await trayManager.setIcon(iconPath);
    await trayManager.setToolTip('YeomaiSync');
    await setAudioMenu(null, false, null);
  }

  VoidCallback? endAudio;
  Future<void> setAudioMenu(
    String? label,
    bool pending,
    VoidCallback? stop,
  ) async {
    if (!_initialized) return;
    endAudio = stop;
    if (pending) await _toggleWindow(forceShow: true);
    await trayManager.setContextMenu(
      Menu(
        items: [
          MenuItem(key: 'show', label: '打开 YeomaiSync'),
          if (label != null) ...[
            MenuItem(key: 'audio', label: label),
            MenuItem(key: 'stopAudio', label: pending ? '拒绝连接' : '结束麦克风'),
          ],
          MenuItem.separator(),
          MenuItem(key: 'exit', label: '退出'),
        ],
      ),
    );
  }

  Future<void> setAuthenticated(bool authenticated) async {
    if (!_initialized) return;
    if (authenticated && _launchedAtLogin) {
      await windowManager.hide();
      return;
    }
    await windowManager.show();
    await windowManager.focus();
  }

  @override
  void onWindowClose() {
    windowManager.hide();
  }

  @override
  void onTrayIconMouseDown() {
    _toggleWindow();
  }

  @override
  void onTrayIconRightMouseDown() {
    trayManager.popUpContextMenu();
  }

  @override
  void onTrayMenuItemClick(MenuItem menuItem) {
    switch (menuItem.key) {
      case 'stopAudio':
        endAudio?.call();
      case 'audio':
      case 'show':
        _toggleWindow(forceShow: true);
      case 'exit':
        endAudio?.call();
        Timer.run(() async {
          await trayManager.destroy();
          await windowManager.destroy();
          exit(0);
        });
    }
  }

  Future<void> _toggleWindow({bool forceShow = false}) async {
    if (await windowManager.isVisible() && !forceShow) {
      await windowManager.hide();
      return;
    }
    await windowManager.show();
    await windowManager.focus();
  }
}

class DesktopShell {
  static void microphone(String? label, bool pending, VoidCallback stop) =>
      unawaited(_controller.setAudioMenu(label, pending, stop));
  static final _controller = _DesktopController();

  static Future<void> initialize(List<String> args) =>
      _controller.initialize(args);

  static Future<void> authenticatedChanged(bool authenticated) =>
      _controller.setAuthenticated(authenticated);
}
