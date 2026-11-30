import 'package:flutter/foundation.dart';
import 'package:mime/mime.dart';
import 'package:uuid/uuid.dart';

import '../api/api_client.dart';
import '../model/picked_file.dart';
import '../model/pending_message.dart';
import '../storage/queue_store.dart';

typedef PreparedOutbox = ({
  PendingMessage message,
  List<String> skippedNames,
  String? persistenceWarning,
});

typedef UploadedOutbox = ({
  List<PendingAttachment> sent,
  List<String> skippedNames,
});

class OutboxService {
  OutboxService({required this.queue, required this.api});

  static const maxAttachment = 50 * 1024 * 1024;
  static const maxMessage = 200 * 1024 * 1024;

  final QueueStore queue;
  final ApiClient api;
  final _uuid = const Uuid();
  bool _persistenceWarned = false;

  Future<PreparedOutbox> prepare(
    String text,
    List<PickedFile> pickedFiles,
    Iterable<PendingMessage> pending,
  ) async {
    final cleanText = text.trimRight();
    final skipped = pickedFiles
        .where((file) => file.size == 0)
        .toList(growable: false);
    final sendable = pickedFiles
        .where((file) => file.size > 0)
        .toList(growable: false);
    if (cleanText.trim().isEmpty && sendable.isEmpty) {
      throw ApiException(
        skipped.isEmpty
            ? '消息不能为空'
            : '${skippedZeroByteMessage(skipped.map((file) => file.name))}，消息未发送',
      );
    }
    if (sendable.length > 4) {
      throw const ApiException('每条消息最多包含 4 个附件');
    }
    if (cleanText.length > 10_000) {
      throw const ApiException('文字不能超过 10000 个字符');
    }
    if (sendable.any((file) => file.size > maxAttachment)) {
      throw const ApiException('单个附件不能超过 50 MB');
    }
    final total = sendable.fold<int>(0, (sum, file) => sum + file.size);
    if (total > maxMessage) {
      throw const ApiException('单条消息附件总计不能超过 200 MB');
    }
    final queueLimit = pendingQueueLimitError(pending, total);
    if (queueLimit != null) throw ApiException(queueLimit);

    final message = PendingMessage(
      id: _uuid.v7(),
      text: cleanText,
      createdAt: DateTime.now(),
      attachments: sendable
          .map(
            (file) => PendingAttachment(
              id: _uuid.v7(),
              name: file.name,
              mime:
                  lookupMimeType(file.name, headerBytes: file.bytes) ??
                  'application/octet-stream',
              size: file.size,
              path: file.path,
              bytes: file.bytes,
            ),
          )
          .toList(growable: false),
    );
    final persistenceWarning = await _persistenceWarning();
    final staged = await queue.stage(message);
    await queue.save(staged);
    return (
      message: staged,
      skippedNames: skipped.map((file) => file.name).toList(growable: false),
      persistenceWarning: persistenceWarning,
    );
  }

  Future<UploadedOutbox> uploadAttachments(PendingMessage pending) async {
    final sent = <PendingAttachment>[];
    final skipped = <String>[];
    for (final attachment in pending.attachments) {
      if (attachment.size == 0) {
        skipped.add(attachment.name);
        continue;
      }
      try {
        final loaded = await queue.loadAttachment(attachment);
        await api.uploadAttachment(loaded);
        sent.add(loaded);
      } on ApiException catch (error) {
        if (error.code == 'empty_file') {
          skipped.add(attachment.name);
          continue;
        }
        rethrow;
      }
    }
    return (sent: sent, skippedNames: skipped);
  }

  Future<String?> _persistenceWarning() async {
    if (!kIsWeb) return null;
    if (await queue.ensurePersistent()) return null;
    if (_persistenceWarned) return null;
    _persistenceWarned = true;
    return '浏览器未授予持久存储，离线待发送内容可能被清理';
  }
}
