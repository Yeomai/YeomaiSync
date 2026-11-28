import 'package:web/web.dart' as web;

import '../api/api_client.dart';
import '../model/message.dart';

Future<void> openAttachment(
  ApiClient api,
  Attachment attachment, {
  void Function(int received, int total)? onProgress,
}) async {
  web.window.open(api.fileUrl(attachment, download: true), '_blank');
}

