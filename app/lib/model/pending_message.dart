import 'dart:typed_data';

class PendingAttachment {
  const PendingAttachment({
    required this.id,
    required this.name,
    required this.mime,
    required this.size,
    this.path,
    this.bytes,
  });

  final String id;
  final String name;
  final String mime;
  final int size;
  final String? path;
  final Uint8List? bytes;
}

class PendingMessage {
  const PendingMessage({
    required this.id,
    required this.text,
    required this.createdAt,
    required this.attachments,
    this.failureCount = 0,
  });

  static const maxFailures = 3;

  final String id;
  final String text;
  final DateTime createdAt;
  final List<PendingAttachment> attachments;
  final int failureCount;

  int get totalSize =>
      attachments.fold<int>(0, (total, attachment) => total + attachment.size);

  bool get retryExhausted => failureCount >= maxFailures;

  PendingMessage copyWith({int? failureCount}) {
    return PendingMessage(
      id: id,
      text: text,
      createdAt: createdAt,
      attachments: attachments,
      failureCount: failureCount ?? this.failureCount,
    );
  }
}

enum PendingStatus { queued, uploading, failed, skipped }

const maxPendingQueueBytes = 200 * 1024 * 1024;
const maxPendingQueueMessages = 100;

String? pendingQueueLimitError(
  Iterable<PendingMessage> pending,
  int additionalBytes,
) {
  final messages = pending.toList(growable: false);
  if (messages.length >= maxPendingQueueMessages) {
    return '待发送消息已达 $maxPendingQueueMessages 条，请先同步或清理';
  }
  final total = messages.fold<int>(
    0,
    (sum, message) => sum + message.totalSize,
  );
  if (total + additionalBytes > maxPendingQueueBytes) {
    return '待发送附件合计不能超过 200 MB';
  }
  return null;
}

String skippedZeroByteMessage(Iterable<String> names) {
  final values = names.toList(growable: false);
  return '已跳过 ${values.length} 个 0 KB 文件：${values.join('、')}';
}
