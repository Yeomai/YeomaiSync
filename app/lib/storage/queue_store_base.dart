import '../model/pending_message.dart';

abstract interface class QueueStore {
  Future<List<PendingMessage>> loadAll();

  Future<PendingMessage> stage(PendingMessage message);

  Future<void> save(PendingMessage message);

  Future<void> remove(String id);
}

