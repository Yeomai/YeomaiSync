import 'dart:io';

import '../model/pending_message.dart';

Future<Object> attachmentRequestBody(PendingAttachment attachment) async {
  final path = attachment.path;
  if (path == null) throw StateError('待发送附件缺少本地文件');
  return File(path).openRead();
}

