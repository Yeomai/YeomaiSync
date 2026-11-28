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
  });

  final String id;
  final String text;
  final DateTime createdAt;
  final List<PendingAttachment> attachments;

  int get totalSize =>
      attachments.fold<int>(0, (total, attachment) => total + attachment.size);
}

enum PendingStatus { queued, uploading, failed }

