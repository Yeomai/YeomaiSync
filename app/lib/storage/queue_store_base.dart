import '../model/pending_message.dart';

abstract interface class QueueStore {
  Future<bool> ensurePersistent();

  Future<List<PendingMessage>> loadAll();

  Future<PendingMessage> stage(PendingMessage message);

  Future<PendingAttachment> loadAttachment(PendingAttachment attachment);

  Future<void> save(PendingMessage message);

  Future<void> remove(String id);
}
