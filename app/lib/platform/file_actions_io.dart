import 'package:open_filex/open_filex.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../api/api_client.dart';
import '../model/message.dart';

Future<void> openAttachment(
  ApiClient api,
  Attachment attachment, {
  void Function(int received, int total)? onProgress,
}) async {
  final dir = await getTemporaryDirectory();
  final safeName = attachment.name.replaceAll(
    RegExp(r'[\\/:*?"<>|\u0000-\u001f]'),
    '_',
  );
  final path = p.join(dir.path, '${attachment.id}-$safeName');
  await api.downloadAttachmentToPath(
    attachment.id,
    path,
    onProgress: onProgress,
  );
  final result = await OpenFilex.open(path, type: attachment.mime);
  if (result.type == ResultType.done) return;
  throw ApiException(result.message.isEmpty ? '系统无法打开该文件' : result.message);
}

