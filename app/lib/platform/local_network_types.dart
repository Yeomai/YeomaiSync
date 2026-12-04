import '../model/direct_transfer.dart';

class DirectPeer {
  const DirectPeer({
    required this.deviceId,
    required this.publicKey,
    required this.keyGeneration,
    required this.tlsFingerprint,
    required this.host,
    required this.port,
    required this.lastSeenAt,
  });

  final String deviceId;
  final String publicKey;
  final int keyGeneration;
  final String tlsFingerprint;
  final String host;
  final int port;
  final DateTime lastSeenAt;
}

class DirectLocalInfo {
  const DirectLocalInfo({
    required this.publicKey,
    required this.keyGeneration,
    required this.tlsFingerprint,
  });

  final String publicKey;
  final int keyGeneration;
  final String tlsFingerprint;
}

class DirectTransferProgress {
  const DirectTransferProgress({
    required this.phase,
    required this.sent,
    required this.total,
    this.currentFile,
  });

  final DirectTransferStatus phase;
  final int sent;
  final int total;
  final String? currentFile;

  double get fraction => total <= 0 ? 0 : (sent / total).clamp(0, 1);
}

class DirectIncomingEvent {
  const DirectIncomingEvent({
    required this.transferId,
    required this.senderDeviceId,
    required this.senderName,
    required this.files,
    required this.completed,
    this.error,
  });

  final String transferId;
  final String senderDeviceId;
  final String senderName;
  final List<DirectIncomingFile> files;
  final bool completed;
  final String? error;
}

class DirectIncomingFile {
  const DirectIncomingFile({
    required this.id,
    required this.name,
    required this.mime,
    required this.size,
    required this.path,
  });

  final String id;
  final String name;
  final String mime;
  final int size;
  final String path;
}

typedef DirectTrustCheck = bool Function(
  String deviceId,
  String publicKey,
  int keyGeneration,
);

typedef DirectProgressCallback = Future<void> Function(
  DirectTransferProgress progress,
);
typedef DirectPreparedCallback = Future<void> Function(
  String transferId,
  List<DirectTransferFile> files,
);
