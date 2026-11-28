import 'dart:typed_data';

import 'package:idb_shim/idb.dart' as idb;
import 'package:idb_shim/idb_browser.dart';

import '../model/pending_message.dart';
import 'queue_store_base.dart';

class WebQueueStore implements QueueStore {
  static const _database = 'yeomai_sync';
  static const _store = 'pending_messages';
  idb.Database? _db;

  Future<idb.Database> _open() async {
    if (_db != null) return _db!;
    return _db = await idbFactoryBrowser.open(
      _database,
      version: 1,
      onUpgradeNeeded: (event) {
        final db = (event.target as idb.OpenDBRequest).result;
        if (!db.objectStoreNames.contains(_store)) {
          db.createObjectStore(_store, keyPath: 'id');
        }
      },
    );
  }

  @override
  Future<List<PendingMessage>> loadAll() async {
    final db = await _open();
    final store = db.transaction(_store, 'readonly').objectStore(_store);
    final values = await store.getAll();
    return values
        .map((value) => _fromMap(Map<String, dynamic>.from(value as Map)))
        .toList(growable: false)
      ..sort((a, b) => a.createdAt.compareTo(b.createdAt));
  }

  @override
  Future<PendingMessage> stage(PendingMessage message) async => message;

  @override
  Future<void> save(PendingMessage message) async {
    final db = await _open();
    final store = db.transaction(_store, 'readwrite').objectStore(_store);
    await store.put(_toMap(message));
  }

  @override
  Future<void> remove(String id) async {
    final db = await _open();
    final store = db.transaction(_store, 'readwrite').objectStore(_store);
    await store.delete(id);
  }

  Map<String, dynamic> _toMap(PendingMessage message) {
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
              'bytes': attachment.bytes,
            },
          )
          .toList(),
    };
  }

  PendingMessage _fromMap(Map<String, dynamic> map) {
    return PendingMessage(
      id: map['id'] as String,
      text: map['text'] as String,
      createdAt: DateTime.parse(map['createdAt'] as String),
      failureCount: (map['failureCount'] as num?)?.toInt() ?? 0,
      attachments: (map['attachments'] as List<dynamic>)
          .map((value) {
            final attachment = Map<String, dynamic>.from(value as Map);
            final rawBytes = attachment['bytes'];
            final bytes = rawBytes is Uint8List
                ? rawBytes
                : rawBytes is List
                ? Uint8List.fromList(rawBytes.cast<int>())
                : null;
            return PendingAttachment(
              id: attachment['id'] as String,
              name: attachment['name'] as String,
              mime: attachment['mime'] as String,
              size: (attachment['size'] as num).toInt(),
              bytes: bytes,
            );
          })
          .toList(growable: false),
    );
  }
}

QueueStore createQueueStore() => WebQueueStore();
