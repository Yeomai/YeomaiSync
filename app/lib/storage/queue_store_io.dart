import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqlite3/sqlite3.dart';

import '../model/pending_message.dart';
import 'queue_store_base.dart';

class IoQueueStore implements QueueStore {
  late final Directory _root;
  late final Database _db;
  bool _initialized = false;

  Future<void> _open() async {
    final support = await getApplicationSupportDirectory();
    _root = Directory(p.join(support.path, 'pending_media'));
    await _root.create(recursive: true);
    _db = sqlite3.open(p.join(support.path, 'pending.db'));
    _db.execute('''
      PRAGMA journal_mode = WAL;
      PRAGMA busy_timeout = 5000;
      CREATE TABLE IF NOT EXISTS pending (
        id TEXT PRIMARY KEY,
        payload TEXT NOT NULL,
        created_at TEXT NOT NULL
      );
    ''');
    _initialized = true;
  }

  Future<void> _ensureOpen() async {
    if (!_initialized) await _open();
  }

  @override
  Future<bool> ensurePersistent() async => true;

  @override
  Future<List<PendingMessage>> loadAll() async {
    await _ensureOpen();
    final rows = _db.select(
      'SELECT payload FROM pending ORDER BY created_at ASC',
    );
    return rows
        .map(
          (row) => _messageFromMap(
            jsonDecode(row['payload'] as String) as Map<String, dynamic>,
          ),
        )
        .toList(growable: false);
  }

  @override
  Future<PendingMessage> stage(PendingMessage message) async {
    await _ensureOpen();
    final attachments = <PendingAttachment>[];
    try {
      for (final attachment in message.attachments) {
        final extension = p.extension(attachment.name);
        final destination = p.join(_root.path, '${attachment.id}$extension');
        attachments.add(await stageAttachmentFile(attachment, destination));
      }
    } catch (_) {
      for (final attachment in attachments) {
        if (attachment.path != null) {
          try {
            await File(attachment.path!).delete();
          } on FileSystemException {
            // Best effort cleanup after a failed preparation.
          }
        }
      }
      rethrow;
    }
    return PendingMessage(
      id: message.id,
      text: message.text,
      createdAt: message.createdAt,
      attachments: attachments,
      failureCount: message.failureCount,
    );
  }

  @override
  Future<PendingAttachment> loadAttachment(
    PendingAttachment attachment,
  ) async => attachment;

  @override
  Future<void> save(PendingMessage message) async {
    await _ensureOpen();
    _db.execute(
      'INSERT OR REPLACE INTO pending (id, payload, created_at) VALUES (?, ?, ?)',
      [
        message.id,
        jsonEncode(_messageToMap(message)),
        message.createdAt.toIso8601String(),
      ],
    );
  }

  @override
  Future<void> remove(String id) async {
    await _ensureOpen();
    final row = _db.select('SELECT payload FROM pending WHERE id = ?', [id]);
    _db.execute('DELETE FROM pending WHERE id = ?', [id]);
    for (final result in row) {
      final message = _messageFromMap(
        jsonDecode(result['payload'] as String) as Map<String, dynamic>,
      );
      for (final attachment in message.attachments) {
        final path = attachment.path;
        if (path != null) {
          try {
            await File(path).delete();
          } on FileSystemException {
            // The metadata can still be removed if the log was already gone.
          }
        }
      }
    }
  }

  Map<String, dynamic> _messageToMap(PendingMessage message) {
    return {
      'id': message.id,
      'text': message.text,
      'createdAt': message.createdAt.toIso8601String(),
      'failureCount': message.failureCount,
      'attachments': message.attachments
          .map(
            (attachment) => {
              'id': attachment.id,
              'name': attachment.name,
              'mime': attachment.mime,
              'size': attachment.size,
              'path': attachment.path,
            },
          )
          .toList(),
    };
  }

  PendingMessage _messageFromMap(Map<String, dynamic> map) {
    return PendingMessage(
      id: map['id'] as String,
      text: map['text'] as String,
      createdAt: DateTime.parse(map['createdAt'] as String),
      failureCount: (map['failureCount'] as num?)?.toInt() ?? 0,
      attachments: (map['attachments'] as List<dynamic>)
          .map((item) {
            final attachment = item as Map<String, dynamic>;
            return PendingAttachment(
              id: attachment['id'] as String,
              name: attachment['name'] as String,
              mime: attachment['mime'] as String,
              size: (attachment['size'] as num).toInt(),
              path: attachment['path'] as String?,
            );
          })
          .toList(growable: false),
    );
  }
}

Future<PendingAttachment> stageAttachmentFile(
  PendingAttachment attachment,
  String destination,
) async {
  final source = attachment.path;
  if (source != null) {
    try {
      await File(source).copy(destination);
      return PendingAttachment(
        id: attachment.id,
        name: attachment.name,
        mime: attachment.mime,
        size: attachment.size,
        path: destination,
      );
    } on FileSystemException {
      if (attachment.bytes == null) rethrow;
    }
  }

  final bytes = attachment.bytes;
  if (bytes == null) {
    throw StateError('附件缺少本地内容，请重新添加');
  }
  await File(destination).writeAsBytes(bytes, flush: true);
  return PendingAttachment(
    id: attachment.id,
    name: attachment.name,
    mime: attachment.mime,
    size: attachment.size,
    path: destination,
  );
}

QueueStore createQueueStore() => IoQueueStore();
