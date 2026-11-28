import '../model/pending_message.dart';

Future<Object> attachmentRequestBody(PendingAttachment attachment) async {
  final bytes = attachment.bytes;
  if (bytes == null) throw StateError('待发送附件缺少本地内容');
  return bytes;
}

