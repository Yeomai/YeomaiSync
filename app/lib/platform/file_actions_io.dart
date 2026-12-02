import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:open_filex/open_filex.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../api/api_client.dart';
import '../model/message.dart';

const _macFileChannel = MethodChannel('site.yeomai.yeomaiSync/files');

String _safeName(Attachment attachment) {
  return attachment.name.replaceAll(RegExp(r'[\\/:*?"<>|\u0000-\u001f]'), '_');
}

String _attachmentPath(Directory directory, Attachment attachment) {
  return p.join(directory.path, '${attachment.id}-${_safeName(attachment)}');
}

Future<Directory> _attachmentDirectory() async {
  if (defaultTargetPlatform == TargetPlatform.macOS ||
      defaultTargetPlatform == TargetPlatform.windows) {
    final downloads = await getDownloadsDirectory();
    if (downloads != null) return downloads;
    throw const ApiException('无法获取系统下载目录');
  }
  return getTemporaryDirectory();
}

Future<File?> _completeDownload(Attachment attachment) async {
  final directory = await _attachmentDirectory();
  final file = File(_attachmentPath(directory, attachment));
  final stat = await file.stat();
  if (stat.type == FileSystemEntityType.file && stat.size == attachment.size) {
    return file;
  }
  return null;
}

Future<Set<String>> downloadedAttachmentIds(
  Iterable<Attachment> attachments,
  Set<String> known,
) async {
  final downloaded = <String>{};
  for (final attachment in attachments) {
    if (await _completeDownload(attachment) != null) {
      downloaded.add(attachment.id);
    }
  }
  return downloaded;
}

Future<void> _openWithSystem(String path, String mime) async {
  if (defaultTargetPlatform == TargetPlatform.macOS) {
    await _invokeMacFileAction('openFile', path, '系统无法打开该文件');
    return;
  }
  final result = await OpenFilex.open(path, type: mime);
  if (result.type == ResultType.done) return;
  throw ApiException(result.message.isEmpty ? '系统无法打开该文件' : result.message);
}

Future<void> _revealInFileManager(String path) async {
  if (defaultTargetPlatform == TargetPlatform.macOS) {
    await _invokeMacFileAction('revealInFinder', path, '无法打开文件所在文件夹');
    return;
  }
  final result = await OpenFilex.open(p.dirname(path));
  if (result.type == ResultType.done) return;
  throw ApiException(result.message.isEmpty ? '无法打开文件所在文件夹' : result.message);
}

Future<void> _invokeMacFileAction(
  String method,
  String path,
  String fallbackMessage,
) async {
  try {
    final opened = await _macFileChannel.invokeMethod<bool>(method, {
      'path': path,
    });
    if (opened == true) return;
  } on PlatformException catch (error) {
    throw ApiException(error.message ?? fallbackMessage, code: error.code);
  }
  throw ApiException(fallbackMessage);
}

Future<void> openAttachment(
  ApiClient api,
  Attachment attachment, {
  void Function(int received, int total)? onProgress,
}) async {
  final directory = await _attachmentDirectory();
  final path = _attachmentPath(directory, attachment);
  if (await _completeDownload(attachment) == null) {
    await api.downloadAttachmentToPath(
      attachment.id,
      path,
      onProgress: onProgress,
    );
  }
}

Future<void> openDownloadedAttachment(
  ApiClient api,
  Attachment attachment,
) async {
  final file = await _completeDownload(attachment);
  if (file == null) {
    throw const ApiException('本地文件已被清理，请重新下载', code: 'local_file_missing');
  }
  if (defaultTargetPlatform == TargetPlatform.macOS ||
      defaultTargetPlatform == TargetPlatform.windows ||
      defaultTargetPlatform == TargetPlatform.linux) {
    await _revealInFileManager(file.path);
  } else {
    await _openWithSystem(file.path, attachment.mime);
  }
}
