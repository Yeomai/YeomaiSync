import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

class StartupService {
  static const _channel = MethodChannel('site.yeomai.yeomaiSync/startup');
  static const _runKey =
      r'HKCU\Software\Microsoft\Windows\CurrentVersion\Run';
  static const _valueName = 'YeomaiSync';

  static bool get supported =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.macOS ||
          defaultTargetPlatform == TargetPlatform.windows);

  static Future<bool> isEnabled() async {
    if (!supported) return false;
    if (defaultTargetPlatform == TargetPlatform.macOS) {
      try {
        return await _channel.invokeMethod<bool>('isEnabled') ?? false;
      } on PlatformException {
        return false;
      }
    }
    final result = await Process.run('reg.exe', [
      'query',
      _runKey,
      '/v',
      _valueName,
    ]);
    return result.exitCode == 0 &&
        result.stdout.toString().contains(Platform.resolvedExecutable);
  }

  static Future<bool> setEnabled(bool enabled) async {
    if (!supported) return false;
    if (defaultTargetPlatform == TargetPlatform.macOS) {
      await _channel.invokeMethod<bool>('setEnabled', {'enabled': enabled});
      return isEnabled();
    }

    final command = enabled
        ? [
            'add',
            _runKey,
            '/v',
            _valueName,
            '/t',
            'REG_SZ',
            '/d',
            '"${Platform.resolvedExecutable}"',
            '/f',
          ]
        : ['delete', _runKey, '/v', _valueName, '/f'];
    final result = await Process.run('reg.exe', command);
    if (result.exitCode != 0 && enabled) {
      throw StateError(result.stderr.toString().trim());
    }
    return isEnabled();
  }
}

