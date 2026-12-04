import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:open_filex/open_filex.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../api/api_client.dart';
import '../model/direct_transfer.dart';
import '../model/message.dart';

const _fileChannel = MethodChannel('site.yeomai.yeomaiSync/files');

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

Future<Directory> _directTransferDirectory() async {
  if (defaultTargetPlatform == TargetPlatform.macOS ||
      defaultTargetPlatform == TargetPlatform.windows) {
    return _attachmentDirectory();
  }
  final support = await getApplicationSupportDirectory();
  final directory = Directory(p.join(support.path, 'direct_files'));
  await directory.create(recursive: true);
  return directory;
}

Attachment _directAttachment(DirectTransferFile file) =>
    Attachment(id: file.id, name: file.name, mime: file.mime, size: file.size);

bool _isCompleteFile(File file, int size) {
  final stat = file.statSync();
  return stat.type == FileSystemEntityType.file && stat.size == size;
}

Future<File> _directTransferFile(DirectTransferFile file) async {
  final attachment = _directAttachment(file);
  final directory = await _directTransferDirectory();
  final target = File(_attachmentPath(directory, attachment));
  if (_isCompleteFile(target, file.size)) return target;

  final legacyDirectory = await _attachmentDirectory();
  if (p.equals(directory.path, legacyDirectory.path)) return target;
  final legacy = File(_attachmentPath(legacyDirectory, attachment));
  if (!_isCompleteFile(legacy, file.size)) return target;

  await directory.create(recursive: true);
  try {
    await legacy.rename(target.path);
  } on FileSystemException {
    await legacy.copy(target.path);
    await legacy.delete();
  }
  return target;
}

Future<String> incomingDirectTransferPath({
  required String fileId,
  required String name,
  required String mime,
  required int size,
}) async {
  final directory = await _directTransferDirectory();
  return _attachmentPath(
    directory,
    Attachment(id: fileId, name: name, mime: mime, size: size),
  );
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
  var failureMessage = '系统无法打开该文件';
  try {
    final result = await OpenFilex.open(path, type: mime);
    if (result.type == ResultType.done) return;
    if (result.message.isNotEmpty) failureMessage = result.message;
  } on PlatformException {
    // Android falls back to sharing when no app can open the file directly.
  }
  if (defaultTargetPlatform == TargetPlatform.android) {
    await _shareWithSystem(path, mime);
    return;
  }
  throw ApiException(failureMessage);
}

Future<void> _shareWithSystem(String path, String mime) async {
  try {
    final shared = await _fileChannel.invokeMethod<bool>('shareFile', {
      'path': path,
      'mime': mime,
    });
    if (shared == true) return;
  } on PlatformException catch (error) {
    throw ApiException(error.message ?? '无法分享文件', code: error.code);
  }
  throw const ApiException('当前系统不支持分享文件');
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
    final opened = await _fileChannel.invokeMethod<bool>(method, {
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

Future<bool> directTransferFileExists(DirectTransferFile file) async {
  return await directTransferFilePath(file) != null;
}

Future<String?> directTransferFilePath(DirectTransferFile file) async {
  final localFile = await _directTransferFile(file);
  return _isCompleteFile(localFile, file.size) ? localFile.path : null;
}

Future<void> openDirectTransferFile(DirectTransferFile file) async {
  final localFile = await _directTransferFile(file);
  if (!_isCompleteFile(localFile, file.size)) {
    throw const ApiException('直接传输的本地文件已不存在', code: 'direct_file_missing');
  }
  if (defaultTargetPlatform == TargetPlatform.macOS ||
      defaultTargetPlatform == TargetPlatform.windows ||
      defaultTargetPlatform == TargetPlatform.linux) {
    await _revealInFileManager(localFile.path);
  } else {
    await _openWithSystem(localFile.path, file.mime);
  }
}

Future<Uint8List> readDirectTransferFile(DirectTransferFile file) async {
  final localFile = await _directTransferFile(file);
  final bytes = await localFile.readAsBytes();
  if (bytes.length != file.size) {
    throw const ApiException('直接传输的本地文件不完整', code: 'direct_file_incomplete');
  }
  return bytes;
}
