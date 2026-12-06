import 'package:flutter/services.dart';

Future<String?> readClipboardText() async {
  final data = await Clipboard.getData(Clipboard.kTextPlain);
  return data?.text;
}

Future<void> writeClipboardText(String text) async {
  await Clipboard.setData(ClipboardData(text: text));
}
