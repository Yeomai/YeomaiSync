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

String skippedZeroByteMessage(Iterable<String> names) {
  final values = names.toList(growable: false);
  return '已跳过 ${values.length} 个 0 KB 文件：${values.join('、')}';
}
