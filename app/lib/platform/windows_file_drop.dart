import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

class WindowsFileDrop {
  static const _channel = MethodChannel(
    'site.yeomai.yeomaiSync/windows_file_drop',
  );

  static void listen(
    Future<void> Function(List<String> paths)? onFilesDropped,
  ) {
    _channel.setMethodCallHandler(
      onFilesDropped == null
          ? null
          : (call) async {
              if (call.method != 'filesDropped') return;
              final arguments = call.arguments;
              if (arguments is! List) return;
              final paths = arguments.whereType<String>().where(
                (path) => path.isNotEmpty,
              );
              final values = paths.toList(growable: false);
              if (values.isEmpty) return;
              debugPrint('Windows native file drop: ${values.length} file(s)');
              await onFilesDropped(values);
            },
    );
  }
}
