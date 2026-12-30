import '../model/picked_file.dart';
import 'local_network_types.dart';

class LocalDirectNetwork {
  LocalDirectNetwork({
    required this.onPeersChanged,
    required this.onIncoming,
  });

  final void Function(List<DirectPeer> peers) onPeersChanged;
  final void Function(DirectIncomingEvent event) onIncoming;
  DirectLocalInfo? get registrationInfo => null;
  bool get supported => false;
  Map<String, Object?>? get discoveryDiagnostic => const {
    'supported': false,
    'reason': 'browser',
  };

  Future<DirectLocalInfo?> start({
    required String deviceId,
    required String deviceName,
    required String platform,
    required DirectTrustCheck isTrusted,
  }) async => null;

  Future<void> stop() async {}

  void requestScan() {}

  void setDeviceName(String value) {}

  Future<void> send({
    required DirectPeer peer,
    required String transferId,
    required String text,
    required List<PickedFile> files,
    required DirectPreparedCallback onPrepared,
    required DirectProgressCallback onProgress,
  }) async {
    throw UnsupportedError('网页端不支持局域网直传');
  }
}
