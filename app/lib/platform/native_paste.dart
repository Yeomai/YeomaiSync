import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

class NativePaste {
  static const _channel = MethodChannel('site.yeomai.yeomaiSync/native_paste');

  static void listen(Future<void> Function()? onPaste) {
    _channel.setMethodCallHandler(
      onPaste == null
          ? null
          : (call) async {
              if (call.method != 'paste') return;
              debugPrint('Native clipboard paste shortcut received');
              await onPaste();
            },
    );
  }

  static Future<void> setEnabled(bool enabled) {
    return _channel.invokeMethod<void>('setEnabled', enabled);
  }
}
