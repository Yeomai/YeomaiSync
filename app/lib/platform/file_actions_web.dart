import 'package:web/web.dart' as web;

import '../api/api_client.dart';
import '../model/message.dart';

Future<Set<String>> downloadedAttachmentIds(
  Iterable<Attachment> attachments,
  Set<String> known,
) async {
  final current = {for (final attachment in attachments) attachment.id};
  return known.intersection(current);
}

Future<void> openAttachment(
  ApiClient api,
  Attachment attachment, {
  void Function(int received, int total)? onProgress,
}) async {
  web.window.open(api.fileUrl(attachment, download: true), '_blank');
}

Future<void> openDownloadedAttachment(
  ApiClient api,
  Attachment attachment,
) async {
  web.window.open(api.fileUrl(attachment), '_blank');
}
