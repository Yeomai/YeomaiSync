import 'package:flutter/services.dart';
import 'package:pasteboard/pasteboard.dart';

Future<String?> readClipboardText() => Pasteboard.text;

Future<void> writeClipboardText(String text) async {
  try {
    await Clipboard.setData(ClipboardData(text: text));
  } catch (_) {
    Pasteboard.writeText(text);
  }
}
