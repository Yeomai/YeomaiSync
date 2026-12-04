import 'dart:typed_data';

import '../api/api_client.dart';
import '../model/direct_transfer.dart';
import '../model/message.dart';
import '../platform/file_actions.dart' as files;

class AttachmentService {
  AttachmentService(this.api);

  final ApiClient api;

  Future<Set<String>> downloadedIds(
    Iterable<Attachment> attachments,
    Set<String> known,
  ) => files.downloadedAttachmentIds(attachments, known);

  Future<void> download(
    Attachment attachment, {
    void Function(int received, int total)? onProgress,
  }) => files.openAttachment(api, attachment, onProgress: onProgress);

  Future<void> openDownloaded(Attachment attachment) =>
      files.openDownloadedAttachment(api, attachment);

  Future<Uint8List> preview(Attachment attachment) =>
      api.downloadAttachment(attachment.id);

  Future<bool> directTransferFileExists(DirectTransferFile file) =>
      files.directTransferFileExists(file);

  Future<String?> directTransferFilePath(DirectTransferFile file) =>
      files.directTransferFilePath(file);

  Future<void> openDirectTransferFile(DirectTransferFile file) =>
      files.openDirectTransferFile(file);

  Future<Uint8List> readDirectTransferFile(DirectTransferFile file) =>
      files.readDirectTransferFile(file);
}
