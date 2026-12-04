import 'direct_transfer.dart';

class Attachment {
  const Attachment({
    required this.id,
    required this.name,
    required this.mime,
    required this.size,
  });

  final String id;
  final String name;
  final String mime;
  final int size;

  factory Attachment.fromJson(Map<String, dynamic> json) {
    return Attachment(
      id: json['id'] as String,
      name: json['name'] as String,
      mime: json['mime'] as String,
      size: (json['size'] as num).toInt(),
    );
  }
}

class Message {
  const Message({
    required this.id,
    required this.seq,
    required this.text,
    required this.attachments,
    this.kind = MessageKind.shared,
    this.directTransfer,
    required this.createdAt,
  });

  final String id;
  final int seq;
  final String text;
  final List<Attachment> attachments;
  final MessageKind kind;
  final DirectTransfer? directTransfer;
  final DateTime createdAt;

  bool get isDirectTransfer =>
      kind == MessageKind.lanTransfer && directTransfer != null;

  factory Message.fromJson(Map<String, dynamic> json) {
    return Message(
      id: json['id'] as String,
      seq: (json['seq'] as num).toInt(),
      text: json['text'] as String,
      attachments: (json['attachments'] as List<dynamic>)
          .map((item) => Attachment.fromJson(item as Map<String, dynamic>))
          .toList(growable: false),
      kind: json['kind'] == 'lan_transfer'
          ? MessageKind.lanTransfer
          : MessageKind.shared,
      directTransfer: json['directTransfer'] is Map<String, dynamic>
          ? DirectTransfer.fromJson(
              json['directTransfer'] as Map<String, dynamic>,
            )
          : null,
      createdAt: DateTime.parse(json['createdAt'] as String).toLocal(),
    );
  }
}

enum MessageKind { shared, lanTransfer }

class MessagePage {
  const MessagePage({required this.items, required this.hasMore});

  final List<Message> items;
  final bool hasMore;

  factory MessagePage.fromJson(Map<String, dynamic> json) {
    return MessagePage(
      items: (json['items'] as List<dynamic>)
          .map((item) => Message.fromJson(item as Map<String, dynamic>))
          .toList(growable: false),
      hasMore: json['hasMore'] as bool,
    );
  }
}
