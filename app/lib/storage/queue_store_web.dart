import 'dart:js_interop';
import 'dart:typed_data';

import 'package:idb_shim/idb.dart' as idb;
import 'package:idb_shim/idb_browser.dart';
import 'package:web/web.dart' as web;

import '../model/pending_message.dart';
import 'queue_store_base.dart';

class WebQueueStore implements QueueStore {
  static const _database = 'yeomai_sync';
  static const _messages = 'pending_messages';
  static const _attachments = 'pending_attachments';
  idb.Database? _db;

  Future<idb.Database> _open() async {
    if (_db != null) return _db!;
    return _db = await idbFactoryBrowser.open(
      _database,
      version: 2,
      onUpgradeNeeded: (event) {
        final db = (event.target as idb.OpenDBRequest).result;
        if (!db.objectStoreNames.contains(_messages)) {
          db.createObjectStore(_messages, keyPath: 'id');
        }
        if (!db.objectStoreNames.contains(_attachments)) {
          db.createObjectStore(_attachments);
        }
      },
    );
  }

  @override
  Future<bool> ensurePersistent() async {
    try {
      final storage = web.window.navigator.storage;
      if ((await storage.persisted().toDart).toDart) return true;
      return (await storage.persist().toDart).toDart;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<List<PendingMessage>> loadAll() async {
    final db = await _open();
    final store = db.transaction(_messages, 'readonly').objectStore(_messages);
    final values = await store.getAll();
    return values
        .map((value) => _fromMap(Map<String, dynamic>.from(value as Map)))
        .toList(growable: false)
      ..sort((a, b) => a.createdAt.compareTo(b.createdAt));
  }

  @override
  Future<PendingMessage> stage(PendingMessage message) async => message;

  @override
  Future<PendingAttachment> loadAttachment(PendingAttachment attachment) async {
    if (attachment.bytes != null) return attachment;
    final db = await _open();
    final store = db
        .transaction(_attachments, 'readonly')
        .objectStore(_attachments);
    final value = await store.getObject(attachment.id);
    final bytes = switch (value) {
      Uint8List value => value,
      List<dynamic> value => Uint8List.fromList(value.cast<int>()),
      _ => null,
    };
    if (bytes == null) {
      throw StateError('待发送附件数据已丢失，请删除后重新发送');
    }
    return PendingAttachment(
      id: attachment.id,
      name: attachment.name,
      mime: attachment.mime,
      size: attachment.size,
      bytes: bytes,
    );
  }

  @override
  Future<void> save(PendingMessage message) async {
    final db = await _open();
    final transaction = db.transaction([_messages, _attachments], 'readwrite');
    final messages = transaction.objectStore(_messages);
    final attachments = transaction.objectStore(_attachments);
    final writes = <Future<void>>[messages.put(_toMap(message))];
    for (final attachment in message.attachments) {
      final bytes = attachment.bytes;
      if (bytes == null) continue;
      writes.add(attachments.put(bytes, attachment.id));
    }
    await Future.wait(writes);
  }

  @override
  Future<void> remove(String id) async {
    final db = await _open();
    final value = await db
        .transaction(_messages, 'readonly')
        .objectStore(_messages)
        .getObject(id);
    final transaction = db.transaction([_messages, _attachments], 'readwrite');
    final messages = transaction.objectStore(_messages);
    final attachmentStore = transaction.objectStore(_attachments);
    final deletes = <Future<void>>[messages.delete(id)];
    if (value is Map) {
      final attachments = Map<String, dynamic>.from(value)['attachments'];
      if (attachments is List) {
        for (final item in attachments) {
          final attachment = Map<String, dynamic>.from(item as Map);
          deletes.add(attachmentStore.delete(attachment['id'] as String));
        }
      }
    }
    await Future.wait(deletes);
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
