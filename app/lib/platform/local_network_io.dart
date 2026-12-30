import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:bonsoir/bonsoir.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:mime/mime.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

import '../microphone/mic_io.dart';
import '../model/direct_transfer.dart';
import '../model/picked_file.dart';
import 'direct_identity_io.dart';
import 'file_actions.dart';
import 'local_network_types.dart';

class LocalDirectNetwork {
  LocalDirectNetwork({required this.onPeersChanged, required this.onIncoming});

  static const serviceType = '_yeomaisync._tcp';
  static const preferredPort = 47821;

  final void Function(List<DirectPeer> peers) onPeersChanged;
  final void Function(DirectIncomingEvent event) onIncoming;

  DirectIdentity? _identity;
  HttpServer? _server;
  BonsoirBroadcast? _broadcast;
  BonsoirDiscovery? _discovery;
  StreamSubscription<BonsoirDiscoveryEvent>? _discoverySubscription;
  Timer? _advertisementTimer;
  Timer? _sessionCleanupTimer;
  Timer? _peerRefreshTimer;
  Timer? _discoveryRefreshTimer;
  Timer? _requestedScanTimer;
  int _requestedScanAttempt = 0;
  int _requestedScanGeneration = 0;
  int _discoveryGeneration = 0;
  bool _restartingDiscovery = false;
  bool _discoveryRestartPending = false;
  String? _deviceId;
  String? _deviceName;
  DirectTrustCheck? _isTrusted;
  bool _started = false;
  final _peers = <String, DirectPeer>{};
  final _resolvedServices = <String, BonsoirService>{};
  final _probing = <String>{};
  final _probeAgain = <String>{};
  final _sessions = <String, _ReceiveSession>{};

  // Registration must remain available even if binding or Bonjour fails.
  DirectLocalInfo? get registrationInfo {
    final identity = _identity;
    if (identity == null) return null;
    return DirectLocalInfo(
      publicKey: identity.publicKey,
      keyGeneration: identity.keyGeneration,
      tlsFingerprint: identity.tlsFingerprint,
    );
  }

  bool get supported => true;
  Map<String, Object?>? get discoveryDiagnostic => {
    'supported': true,
    'peers': _peers.length,
  };

  Future<DirectLocalInfo?> start({
    required String deviceId,
    required String deviceName,
    required String platform,
    required DirectTrustCheck isTrusted,
  }) async {
    if (_started) {
      _isTrusted = isTrusted;
      return DirectLocalInfo(
        publicKey: _identity!.publicKey,
        keyGeneration: _identity!.keyGeneration,
        tlsFingerprint: _identity!.tlsFingerprint,
      );
    }
    _deviceId = deviceId;
    _deviceName = deviceName;
    _isTrusted = isTrusted;
    _identity = await DirectIdentity.load();
    await _cleanupStaleDirectories();
    final context = SecurityContext(withTrustedRoots: false)
      ..useCertificateChain(_identity!.certificatePath)
      ..usePrivateKey(_identity!.privateKeyPath);
    try {
      _server = await HttpServer.bindSecure(
        InternetAddress.anyIPv4,
        preferredPort,
        context,
        shared: false,
      );
    } on SocketException {
      _server = await HttpServer.bindSecure(
        InternetAddress.anyIPv4,
        0,
        context,
        shared: false,
      );
    }
    Microphone.instance.dialLocal = (device) async {
      final client = _pinnedClient(device.tlsFingerprint!)
        ..findProxy = (_) => 'DIRECT';
      try {
        return await WebSocket.connect(
          Uri(
            scheme: 'wss',
            host: device.host,
            port: device.port,
            path: '/v1/microphone',
          ).toString(),
          customClient: client,
          headers: {'X-Yeomai-Source': deviceId},
          compression: CompressionOptions.compressionOff,
        ).timeout(const Duration(seconds: 3));
      } finally {
        client.close();
      }
    };
    _server!.listen(
      (request) => unawaited(_handleRequest(request)),
      onError: (_) {},
    );
    await _publishAdvertisement();
    _advertisementTimer = Timer.periodic(
      const Duration(minutes: 4),
      (_) => unawaited(_republishAdvertisement()),
    );
    _sessionCleanupTimer = Timer.periodic(
      const Duration(minutes: 1),
      (_) => unawaited(_expireReceiveSessions()),
    );
    _peerRefreshTimer = Timer.periodic(const Duration(seconds: 5), (_) {
      for (final service in _resolvedServices.values.toList(growable: false)) {
        unawaited(_acceptResolvedService(service));
      }
    });
    _discoveryRefreshTimer = Timer.periodic(
      const Duration(seconds: 10),
      (_) => unawaited(_restartDiscovery()),
    );
    _started = true;
    unawaited(_restartDiscovery());
    return DirectLocalInfo(
      publicKey: _identity!.publicKey,
      keyGeneration: _identity!.keyGeneration,
      tlsFingerprint: _identity!.tlsFingerprint,
    );
  }

  Future<void> _cleanupStaleDirectories() async {
    try {
      final support = await getApplicationSupportDirectory();
      final incoming = Directory(p.join(support.path, 'direct_incoming'));
      if (await incoming.exists()) await incoming.delete(recursive: true);
      final outgoing = Directory(p.join(support.path, 'direct_outgoing'));
      if (!await outgoing.exists()) return;
      final cutoff = DateTime.now().subtract(const Duration(hours: 24));
      await for (final entity in outgoing.list()) {
        final stat = await entity.stat();
        if (stat.modified.isBefore(cutoff)) {
          await entity.delete(recursive: true);
        }
      }
    } on FileSystemException {
      // Stale transfer cleanup is best effort.
    }
  }

  Future<void> _expireReceiveSessions() async {
    final cutoff = DateTime.now().subtract(const Duration(minutes: 30));
    for (final entry in _sessions.entries.toList(growable: false)) {
      if (entry.value.createdAt.isBefore(cutoff)) {
        _sessions.remove(entry.key);
        await _deleteDirectory(entry.value.workspace);
      }
    }
  }

  Future<void> stop() async {
    Microphone.instance.dialLocal = null;
    _discoveryGeneration += 1;
    _requestedScanGeneration += 1;
    _discoveryRestartPending = false;
    _advertisementTimer?.cancel();
    _advertisementTimer = null;
    _sessionCleanupTimer?.cancel();
    _sessionCleanupTimer = null;
    _peerRefreshTimer?.cancel();
    _peerRefreshTimer = null;
    _discoveryRefreshTimer?.cancel();
    _discoveryRefreshTimer = null;
    _requestedScanTimer?.cancel();
    _requestedScanTimer = null;
    await _discoverySubscription?.cancel();
    _discoverySubscription = null;
    await _discovery?.stop();
    _discovery = null;
    await _broadcast?.stop();
    _broadcast = null;
    await _server?.close(force: true);
    _server = null;
    _peers.clear();
    _resolvedServices.clear();
    _probing.clear();
    _probeAgain.clear();
    _sessions.clear();
    _started = false;
    onPeersChanged(const []);
  }

  void setDeviceName(String value) {
    if (value.trim().isNotEmpty) _deviceName = value.trim();
  }

  void requestScan() {
    if (!_started) return;
    _requestedScanTimer?.cancel();
    _requestedScanAttempt = 0;
    final generation = ++_requestedScanGeneration;
    unawaited(_runRequestedScan(generation));
  }

  Future<void> _runRequestedScan(int generation) async {
    if (!_started ||
        generation != _requestedScanGeneration ||
        _requestedScanAttempt >= 3) {
      return;
    }
    _requestedScanAttempt += 1;
    await Future.wait(
      _resolvedServices.values
          .toList(growable: false)
          .map(_acceptResolvedService),
    );
    if (_requestedScanAttempt == 1) unawaited(_restartDiscovery());
    if (_started &&
        generation == _requestedScanGeneration &&
        _requestedScanAttempt < 3) {
      _requestedScanTimer = Timer(
        Duration(milliseconds: _requestedScanAttempt == 1 ? 250 : 800),
        () => unawaited(_runRequestedScan(generation)),
      );
    }
  }

  Future<void> _startDiscovery() async {
    final generation = _discoveryGeneration;
    final discovery = BonsoirDiscovery(type: serviceType, printLogs: false);
    await discovery.initialize();
    if (!_started || generation != _discoveryGeneration) {
      await discovery.stop();
      return;
    }
    final subscription = discovery.eventStream!.listen((event) {
      switch (event) {
        case BonsoirDiscoveryServiceFoundEvent():
          final enriched = _enrichService(event.service);
          if (kDebugMode) {
            debugPrint(
              'Direct discovery found ${enriched.name} '
              'host=${enriched.hostname} port=${enriched.port} '
              'addresses=${enriched.hostAddresses}',
            );
          }
          unawaited(_acceptResolvedService(enriched));
          event.service.resolve(discovery.serviceResolver);
        case BonsoirDiscoveryServiceResolvedEvent():
          unawaited(_acceptResolvedService(_enrichService(event.service)));
        case BonsoirDiscoveryServiceUpdatedEvent():
          unawaited(_acceptResolvedService(_enrichService(event.service)));
        case BonsoirDiscoveryServiceLostEvent():
          final id = event.service.attributes['did'];
          if (id != null && _peers.remove(id) != null) {
            onPeersChanged(_peers.values.toList(growable: false));
          }
        default:
          break;
      }
    });
    if (!_started || generation != _discoveryGeneration) {
      await subscription.cancel();
      await discovery.stop();
      return;
    }
    _discoverySubscription = subscription;
    _discovery = discovery;
    await discovery.start();
  }

  Future<void> _restartDiscovery() async {
    if (_restartingDiscovery) {
      _discoveryRestartPending = true;
      return;
    }
    _restartingDiscovery = true;
    try {
      _discoveryGeneration += 1;
      await _discoverySubscription?.cancel();
      _discoverySubscription = null;
      await _discovery?.stop();
      _discovery = null;
      await _startDiscovery();
    } catch (error) {
      if (kDebugMode) debugPrint('Direct discovery restart failed: $error');
    } finally {
      _restartingDiscovery = false;
      if (_discoveryRestartPending && _started) {
        _discoveryRestartPending = false;
        unawaited(_restartDiscovery());
      }
    }
  }

  BonsoirService _enrichService(BonsoirService service) {
    final attributes = service.attributes;
    final advertisedPort = int.tryParse(attributes['port'] ?? '');
    final advertisedIps = (attributes['ips'] ?? '')
        .split(',')
        .where((value) => value.trim().isNotEmpty)
        .toList(growable: false);
    return BonsoirService.ignoreNorms(
      name: service.name,
      type: service.type,
      hostAddresses: service.hostAddresses.isEmpty
          ? advertisedIps
          : service.hostAddresses,
      hostname: service.hostname,
      port: service.port > 0 ? service.port : advertisedPort ?? 0,
      attributes: attributes,
    );
  }

  Future<void> _acceptResolvedService(BonsoirService service) async {
    final attributes = service.attributes;
    final deviceId = attributes['did'];
    final publicKey = attributes['pk'];
    final tlsFingerprint = attributes['tls'];
    final signature = attributes['sig'];
    final generation = int.tryParse(attributes['kg'] ?? '');
    final timestamp = int.tryParse(attributes['ts'] ?? '');
    final port = int.tryParse(attributes['port'] ?? '') ?? service.port;
    final advertisedIps = attributes['ips'] ?? '';
    final advertisedHost = attributes['host'] ?? '';
    if (deviceId == null ||
        publicKey == null ||
        tlsFingerprint == null ||
        signature == null ||
        generation == null ||
        timestamp == null ||
        advertisedHost.isEmpty ||
        port <= 0 ||
        advertisedIps.isEmpty ||
        deviceId == _deviceId ||
        service.hostAddresses.isEmpty) {
      if (kDebugMode) {
        debugPrint(
          'Direct discovery ignored ${service.name}: '
          'attrs=${attributes.keys.toList()} '
          'addresses=${service.hostAddresses}',
        );
      }
      return;
    }
    _resolvedServices[deviceId] = service;
    if ((DateTime.now().millisecondsSinceEpoch - timestamp).abs() >
        const Duration(minutes: 10).inMilliseconds) {
      return;
    }
    final canonical = _advertisementPayload(
      deviceId: deviceId,
      publicKey: publicKey,
      keyGeneration: generation,
      tlsFingerprint: tlsFingerprint,
      port: port,
      ips: advertisedIps,
      host: advertisedHost,
      timestamp: timestamp,
    );
    if (!await DirectIdentity.verify(
      publicKey: publicKey,
      value: canonical,
      signature: signature,
    )) {
      if (kDebugMode) {
        debugPrint('Direct discovery signature failed: $deviceId');
      }
      return;
    }
    if (!(_isTrusted?.call(deviceId, publicKey, generation) ?? false)) {
      if (kDebugMode) {
        debugPrint(
          'Direct discovery not trusted yet: $deviceId '
          'keygen=$generation',
        );
      }
      return;
    }
    if (!_probing.add(deviceId)) {
      _probeAgain.add(deviceId);
      return;
    }
    _probeAgain.remove(deviceId);
    final hostAddresses = <String>{...service.hostAddresses};
    try {
      for (final address in await InternetAddress.lookup(advertisedHost)) {
        hostAddresses.add(address.address);
      }
    } on SocketException {
      // Cached addresses are still useful when mDNS resolution is unavailable.
    }
    try {
      final hosts = hostAddresses.toList(growable: false);
      final results = await Future.wait(
        hosts.map(
          (host) => _probe(
            host: host,
            port: port,
            deviceId: deviceId,
            keyGeneration: generation,
            tlsFingerprint: tlsFingerprint,
          ),
        ),
      );
      final index = results.indexOf(true);
      if (index >= 0) {
        final host = hosts[index];
        _peers[deviceId] = DirectPeer(
          deviceId: deviceId,
          publicKey: publicKey,
          keyGeneration: generation,
          tlsFingerprint: tlsFingerprint,
          host: host,
          port: service.port,
          lastSeenAt: DateTime.now(),
        );
        if (kDebugMode) {
          debugPrint('Direct peer available: $deviceId at $host:$port');
        }
        onPeersChanged(_peers.values.toList(growable: false));
        return;
      }
      if (_peers.remove(deviceId) != null) {
        onPeersChanged(_peers.values.toList(growable: false));
      }
    } finally {
      _probing.remove(deviceId);
      if (_probeAgain.remove(deviceId)) {
        final latest = _resolvedServices[deviceId];
        if (latest != null) unawaited(_acceptResolvedService(latest));
      }
    }
  }

  Future<void> _publishAdvertisement() async {
    if (_server == null || _identity == null || _deviceId == null) return;
    final timestamp = DateTime.now().millisecondsSinceEpoch;
    final id = _deviceId!;
    final publicKey = _identity!.publicKey;
    final generation = _identity!.keyGeneration;
    final tlsFingerprint = _identity!.tlsFingerprint;
    final port = _server!.port;
    final ips = await _localIpv4Addresses();
    final ipsText = ips.join(',');
    final hostname = Platform.localHostname.endsWith('.local')
        ? Platform.localHostname
        : '${Platform.localHostname}.local';
    final signature = await _identity!.sign(
      _advertisementPayload(
        deviceId: id,
        publicKey: publicKey,
        keyGeneration: generation,
        tlsFingerprint: tlsFingerprint,
        port: port,
        ips: ipsText,
        host: hostname,
        timestamp: timestamp,
      ),
    );
    final service = BonsoirService(
      name: id,
      type: serviceType,
      port: _server!.port,
      attributes: {
        'v': '1',
        'did': id,
        'kg': '$generation',
        'pk': publicKey,
        'tls': tlsFingerprint,
        'port': '$port',
        'ips': ipsText,
        'host': hostname,
        'ts': '$timestamp',
        'sig': signature,
      },
    );
    final broadcast = BonsoirBroadcast(service: service, printLogs: false);
    await broadcast.initialize();
    await broadcast.start();
    _broadcast = broadcast;
  }

  Future<void> _republishAdvertisement() async {
    await _broadcast?.stop();
    _broadcast = null;
    await _publishAdvertisement();
  }

  String _advertisementPayload({
    required String deviceId,
    required String publicKey,
    required int keyGeneration,
    required String tlsFingerprint,
    required int port,
    required String ips,
    required String host,
    required int timestamp,
  }) {
    return [
      'yeomaisync-lan-v1',
      '1',
      deviceId,
      '$keyGeneration',
      publicKey,
      tlsFingerprint,
      '$port',
      ips,
      host,
      '$timestamp',
    ].join('\n');
  }

  Future<List<String>> _localIpv4Addresses() async {
    final interfaces = await NetworkInterface.list(
      type: InternetAddressType.IPv4,
      includeLinkLocal: false,
      includeLoopback: false,
    );
    final addresses = <String>{
      for (final interface in interfaces)
        for (final address in interface.addresses) address.address,
    }.toList(growable: false);
    addresses.sort((left, right) {
      final leftPrivate = left.startsWith('192.168.') || left.startsWith('10.');
      final rightPrivate =
          right.startsWith('192.168.') || right.startsWith('10.');
      if (leftPrivate != rightPrivate) return leftPrivate ? -1 : 1;
      return left.compareTo(right);
    });
    return addresses;
  }

  Future<bool> _probe({
    required String host,
    required int port,
    required String deviceId,
    required int keyGeneration,
    required String tlsFingerprint,
  }) async {
    final client = _pinnedClient(tlsFingerprint);
    try {
      final request = await client
          .getUrl(
            Uri(scheme: 'https', host: host, port: port, path: '/v1/ping'),
          )
          .timeout(const Duration(milliseconds: 1500));
      final response = await request.close().timeout(
        const Duration(milliseconds: 1800),
      );
      final body = await utf8.decoder.bind(response).join();
      if (response.statusCode != 200) return false;
      final data = jsonDecode(body) as Map<String, dynamic>;
      return data['deviceId'] == deviceId &&
          (data['keyGeneration'] as num?)?.toInt() == keyGeneration;
    } catch (_) {
      return false;
    } finally {
      client.close(force: true);
    }
  }

  HttpClient _pinnedClient(String fingerprint) {
    final client = HttpClient(
      context: SecurityContext(withTrustedRoots: false),
    );
    client.connectionTimeout = const Duration(milliseconds: 1500);
    client.idleTimeout = const Duration(seconds: 15);
    client.badCertificateCallback = (certificate, host, port) {
      final actual = base64Url
          .encode(sha256.convert(certificate.der).bytes)
          .replaceAll('=', '');
      return actual == fingerprint;
    };
    return client;
  }

  Future<void> send({
    required DirectPeer peer,
    required String transferId,
    required String text,
    required List<PickedFile> files,
    required DirectPreparedCallback onPrepared,
    required DirectProgressCallback onProgress,
  }) async {
    if (files.length > 4 || (files.isEmpty && text.trim().isEmpty)) {
      throw const FormatException('每次直传最多包含 4 个文件，且消息不能为空');
    }
    final support = await getApplicationSupportDirectory();
    final staging = Directory(
      p.join(support.path, 'direct_outgoing', transferId),
    );
    await staging.create(recursive: true);
    final preparedFiles = <DirectTransferFile>[];
    var total = 0;
    try {
      await onProgress(
        const DirectTransferProgress(
          phase: DirectTransferStatus.waiting,
          sent: 0,
          total: 0,
          currentFile: '正在准备文件',
        ),
      );
      for (final file in files) {
        if (file.size <= 0 || (file.path == null && file.bytes == null)) {
          throw FormatException('${file.name} 缺少可读取的本地文件');
        }
        final id = const Uuid().v4();
        final target = File(p.join(staging.path, '$id.payload'));
        final sink = target.openWrite();
        final hash = _DigestSink();
        try {
          if (file.bytes != null) {
            sink.add(file.bytes!);
            hash.add(file.bytes!);
          } else {
            final source = File(file.path!);
            await for (final chunk in source.openRead()) {
              sink.add(chunk);
              hash.add(chunk);
            }
          }
        } on FileSystemException catch (error) {
          throw FormatException('无法读取 ${file.name}：${error.message}');
        } finally {
          await sink.close();
        }
        preparedFiles.add(
          DirectTransferFile(
            id: id,
            name: file.name,
            mime: lookupMimeType(file.name) ?? 'application/octet-stream',
            size: file.size,
            sha256: hash.digest.toString(),
          ),
        );
        total += file.size;
      }
      if (total > 200 * 1024 * 1024 ||
          preparedFiles.any((file) => file.size > 50 * 1024 * 1024)) {
        throw const FormatException('直传文件超过 50 MB / 200 MB 限制');
      }
      await onPrepared(transferId, preparedFiles);
      final client = _pinnedClient(peer.tlsFingerprint);
      String? sessionId;
      try {
        final issuedAt = DateTime.now().millisecondsSinceEpoch;
        final signature = await _identity!.sign(
          _offerPayload(
            transferId: transferId,
            senderDeviceId: _deviceId!,
            recipientDeviceId: peer.deviceId,
            issuedAt: issuedAt,
            text: text,
            files: preparedFiles,
          ),
        );
        final request = await client.postUrl(
          Uri(
            scheme: 'https',
            host: peer.host,
            port: peer.port,
            path: '/v1/prepare',
          ),
        );
        request.headers.contentType = ContentType.json;
        request.write(
          jsonEncode({
            'transferId': transferId,
            'senderDeviceId': _deviceId,
            'senderName': _deviceName,
            'senderPublicKey': _identity!.publicKey,
            'senderKeyGeneration': _identity!.keyGeneration,
            'issuedAt': issuedAt,
            'text': text,
            'files': preparedFiles.map(_fileJson).toList(growable: false),
            'signature': signature,
          }),
        );
        final response = await request.close();
        final body = await utf8.decoder.bind(response).join();
        final data = jsonDecode(body) as Map<String, dynamic>;
        if (response.statusCode != 200) {
          throw StateError(data['message'] as String? ?? '接收端拒绝了局域网直传');
        }
        sessionId = data['sessionId'] as String;
        final tokens = (data['files'] as Map<String, dynamic>).map(
          (key, value) => MapEntry(key, value as String),
        );
        await onProgress(
          DirectTransferProgress(
            phase: DirectTransferStatus.transferring,
            sent: 0,
            total: total,
          ),
        );
        var sentTotal = 0;
        for (var index = 0; index < preparedFiles.length; index += 1) {
          final file = preparedFiles[index];
          final source = File(p.join(staging.path, '${file.id}.payload'));
          final upload = await client.putUrl(
            Uri(
              scheme: 'https',
              host: peer.host,
              port: peer.port,
              path: '/v1/upload',
              queryParameters: {
                'sessionId': sessionId,
                'fileId': file.id,
                'token': tokens[file.id],
              },
            ),
          );
          upload.headers.contentType = ContentType.binary;
          upload.contentLength = file.size;
          await for (final chunk in source.openRead()) {
            upload.add(chunk);
            sentTotal += chunk.length;
            await onProgress(
              DirectTransferProgress(
                phase: DirectTransferStatus.transferring,
                sent: sentTotal,
                total: total,
                currentFile: file.name,
              ),
            );
          }
          final uploadResponse = await upload.close();
          if (uploadResponse.statusCode != 204) {
            final message = await utf8.decoder.bind(uploadResponse).join();
            throw StateError(message.isEmpty ? '文件传输失败' : message);
          }
        }
        await onProgress(
          DirectTransferProgress(
            phase: DirectTransferStatus.verifying,
            sent: total,
            total: total,
          ),
        );
        final complete = await client.postUrl(
          Uri(
            scheme: 'https',
            host: peer.host,
            port: peer.port,
            path: '/v1/complete',
            queryParameters: {'sessionId': sessionId},
          ),
        );
        final completeResponse = await complete.close();
        if (completeResponse.statusCode != 204) {
          final message = await utf8.decoder.bind(completeResponse).join();
          throw StateError(message.isEmpty ? '接收端校验失败' : message);
        }
        await onProgress(
          DirectTransferProgress(
            phase: DirectTransferStatus.completed,
            sent: total,
            total: total,
          ),
        );
      } catch (_) {
        if (sessionId != null) {
          try {
            final cancel = await client.postUrl(
              Uri(
                scheme: 'https',
                host: peer.host,
                port: peer.port,
                path: '/v1/cancel',
                queryParameters: {'sessionId': sessionId},
              ),
            );
            await (await cancel.close()).drain<void>();
          } catch (_) {
            // The receiver also expires abandoned sessions in memory.
          }
        }
        rethrow;
      } finally {
        client.close(force: true);
      }
      var retained = true;
      for (final file in preparedFiles) {
        final source = File(p.join(staging.path, '${file.id}.payload'));
        try {
          final targetPath = await incomingDirectTransferPath(
            fileId: file.id,
            name: file.name,
            mime: file.mime,
            size: file.size,
          );
          final target = File(targetPath);
          if (await target.exists()) await target.delete();
          try {
            await source.rename(targetPath);
          } on FileSystemException {
            await source.copy(targetPath);
            await source.delete();
          }
        } catch (error) {
          retained = false;
          if (kDebugMode) {
            debugPrint(
              'Failed to retain sent direct file ${file.name}: $error',
            );
          }
        }
      }
      if (retained) await staging.delete(recursive: true);
    } catch (_) {
      rethrow;
    }
  }

  String _offerPayload({
    required String transferId,
    required String senderDeviceId,
    required String recipientDeviceId,
    required int issuedAt,
    required String text,
    required List<DirectTransferFile> files,
  }) {
    return [
      'yeomaisync-direct-v1',
      transferId,
      senderDeviceId,
      recipientDeviceId,
      '$issuedAt',
      text,
      ...files.map(
        (file) =>
            '${file.id}\n${file.name}\n${file.mime}\n${file.size}\n${file.sha256}',
      ),
    ].join('\n');
  }

  Map<String, Object> _fileJson(DirectTransferFile file) => {
    'id': file.id,
    'name': file.name,
    'mime': file.mime,
    'size': file.size,
    'sha256': file.sha256,
  };

  Future<void> _handleRequest(HttpRequest request) async {
    try {
      if (request.uri.path == '/v1/microphone' &&
          WebSocketTransformer.isUpgradeRequest(request) &&
          privateAddress(request.connectionInfo?.remoteAddress.address ?? '')) {
        final source = request.headers.value('X-Yeomai-Source') ?? '';
        final ws = await WebSocketTransformer.upgrade(
          request,
          compression: CompressionOptions.compressionOff,
        );
        ws.pingInterval = const Duration(seconds: 6);
        unawaited(Microphone.instance.incoming(ws, source));
        return;
      }
      if (request.method == 'GET' && request.uri.path == '/v1/ping') {
        await _sendJson(request.response, HttpStatus.ok, {
          'deviceId': _deviceId,
          'keyGeneration': _identity?.keyGeneration,
          'tlsFingerprint': _identity?.tlsFingerprint,
        });
        return;
      }
      if (request.method == 'POST' && request.uri.path == '/v1/prepare') {
        await _handlePrepare(request);
        return;
      }
      if (request.method == 'PUT' && request.uri.path == '/v1/upload') {
        await _handleUpload(request);
        return;
      }
      if (request.method == 'POST' && request.uri.path == '/v1/complete') {
        await _handleComplete(request);
        return;
      }
      if (request.method == 'POST' && request.uri.path == '/v1/cancel') {
        await _handleCancel(request);
        return;
      }
      await _sendJson(request.response, HttpStatus.notFound, {
        'message': '接口不存在',
      });
    } catch (error) {
      try {
        await _sendJson(request.response, HttpStatus.badRequest, {
          'message': error is FormatException
              ? error.message
              : error is StateError
              ? error.message
              : '局域网直传失败',
        });
      } catch (_) {
        await request.response.close();
      }
    }
  }

  Future<void> _handlePrepare(HttpRequest request) async {
    final raw = await utf8.decoder.bind(request).join();
    if (raw.length > 512 * 1024) {
      throw const FormatException('直传清单过大');
    }
    final body = jsonDecode(raw) as Map<String, dynamic>;
    final transferId = body['transferId'] as String?;
    final senderId = body['senderDeviceId'] as String?;
    final senderPublicKey = body['senderPublicKey'] as String?;
    final generation = (body['senderKeyGeneration'] as num?)?.toInt();
    final issuedAt = (body['issuedAt'] as num?)?.toInt();
    final signature = body['signature'] as String?;
    final text = body['text'] is String ? body['text'] as String : '';
    final rawFiles = body['files'];
    if (transferId == null ||
        senderId == null ||
        generation == null ||
        issuedAt == null ||
        signature == null ||
        rawFiles is! List ||
        text.length > 10_000 ||
        rawFiles.length > 4 ||
        (text.trim().isEmpty && rawFiles.isEmpty) ||
        (DateTime.now().millisecondsSinceEpoch - issuedAt).abs() >
            const Duration(minutes: 5).inMilliseconds) {
      throw const FormatException('直传申请不合法或已过期');
    }
    final files = rawFiles
        .map((value) {
          final data = value as Map<String, dynamic>;
          final file = DirectTransferFile.fromJson(data);
          if (p.basename(file.name) != file.name ||
              file.size <= 0 ||
              file.size > 50 * 1024 * 1024 ||
              !RegExp(r'^[0-9a-f]{64}$').hasMatch(file.sha256)) {
            throw const FormatException('文件清单不合法');
          }
          return file;
        })
        .toList(growable: false);
    if (files.fold<int>(0, (sum, file) => sum + file.size) >
        200 * 1024 * 1024) {
      throw const FormatException('文件总大小超过限制');
    }
    if (senderPublicKey == null ||
        !(_isTrusted?.call(senderId, senderPublicKey, generation) ?? false)) {
      throw StateError('发送设备不在可信列表中');
    }
    final canonical = _offerPayload(
      transferId: transferId,
      senderDeviceId: senderId,
      recipientDeviceId: _deviceId!,
      issuedAt: issuedAt,
      text: text,
      files: files,
    );
    if (!await DirectIdentity.verify(
      publicKey: senderPublicKey,
      value: canonical,
      signature: signature,
    )) {
      throw StateError('发送设备签名无效');
    }
    if (_sessions.isNotEmpty) {
      throw StateError('接收端正在处理另一项传输');
    }
    final sessionId = const Uuid().v4();
    final support = await getApplicationSupportDirectory();
    final workspace = Directory(
      p.join(support.path, 'direct_incoming', sessionId),
    );
    await workspace.create(recursive: true);
    final tokens = {
      for (final file in files) file.id: base64Url.encode(_randomBytes(32)),
    };
    final session = _ReceiveSession(
      transferId: transferId,
      senderId: senderId,
      senderName: body['senderName'] as String? ?? '未知设备',
      files: {for (final file in files) file.id: file},
      tokens: tokens,
      workspace: workspace,
      createdAt: DateTime.now(),
    );
    _sessions[sessionId] = session;
    await _sendJson(request.response, HttpStatus.ok, {
      'sessionId': sessionId,
      'files': tokens,
    });
  }

  Future<void> _handleUpload(HttpRequest request) async {
    final sessionId = request.uri.queryParameters['sessionId'];
    final fileId = request.uri.queryParameters['fileId'];
    final token = request.uri.queryParameters['token'];
    final session = sessionId == null ? null : _sessions[sessionId];
    final file = fileId == null ? null : session?.files[fileId];
    if (session == null ||
        file == null ||
        token == null ||
        session.tokens[fileId] != token) {
      throw StateError('传输令牌无效');
    }
    final tempDirectory = Directory(p.join(session.workspace.path, file.id));
    await tempDirectory.create(recursive: true);
    final part = File(p.join(tempDirectory.path, '${file.id}.part'));
    final sink = part.openWrite();
    var size = 0;
    final hash = _DigestSink();
    try {
      await for (final chunk in request) {
        size += chunk.length;
        if (size > file.size) throw const FormatException('文件大小超过声明值');
        sink.add(chunk);
        hash.add(chunk);
      }
    } finally {
      await sink.close();
    }
    if (size != file.size || hash.digest.toString() != file.sha256) {
      try {
        await part.delete();
      } on FileSystemException {
        // Best effort cleanup after a failed checksum.
      }
      throw const FormatException('文件大小或 SHA-256 校验失败');
    }
    final finalPath = await incomingDirectTransferPath(
      fileId: file.id,
      name: file.name,
      mime: file.mime,
      size: file.size,
    );
    await part.rename(finalPath);
    session.finalPaths[file.id] = finalPath;
    request.response.statusCode = HttpStatus.noContent;
    await request.response.close();
  }

  Future<void> _handleComplete(HttpRequest request) async {
    final sessionId = request.uri.queryParameters['sessionId'];
    final session = sessionId == null ? null : _sessions[sessionId];
    if (session == null || session.finalPaths.length != session.files.length) {
      throw StateError('文件尚未全部接收');
    }
    _sessions.remove(sessionId);
    request.response.statusCode = HttpStatus.noContent;
    await request.response.close();
    onIncoming(
      DirectIncomingEvent(
        transferId: session.transferId,
        senderDeviceId: session.senderId,
        senderName: session.senderName,
        files: session.files.values
            .map(
              (file) => DirectIncomingFile(
                id: file.id,
                name: file.name,
                mime: file.mime,
                size: file.size,
                path: session.finalPaths[file.id]!,
              ),
            )
            .toList(growable: false),
        completed: true,
      ),
    );
    unawaited(_deleteDirectory(session.workspace));
  }

  Future<void> _handleCancel(HttpRequest request) async {
    final sessionId = request.uri.queryParameters['sessionId'];
    final session = sessionId == null ? null : _sessions.remove(sessionId);
    if (session != null) {
      await _deleteDirectory(session.workspace);
    }
    request.response.statusCode = HttpStatus.noContent;
    await request.response.close();
  }

  Future<void> _sendJson(
    HttpResponse response,
    int status,
    Map<String, Object?> body,
  ) async {
    response.statusCode = status;
    response.headers.contentType = ContentType.json;
    response.write(jsonEncode(body));
    await response.close();
  }

  Uint8List _randomBytes(int length) {
    final random = Random.secure();
    return Uint8List.fromList(
      List<int>.generate(length, (_) => random.nextInt(256)),
    );
  }

  Future<void> _deleteDirectory(Directory directory) async {
    try {
      await directory.delete(recursive: true);
    } on FileSystemException {
      // Best effort cleanup.
    }
  }
}

class _ReceiveSession {
  _ReceiveSession({
    required this.transferId,
    required this.senderId,
    required this.senderName,
    required this.files,
    required this.tokens,
    required this.workspace,
    required this.createdAt,
  });

  final String transferId;
  final String senderId;
  final String senderName;
  final Map<String, DirectTransferFile> files;
  final Map<String, String> tokens;
  final Map<String, String> finalPaths = {};
  final Directory workspace;
  final DateTime createdAt;
}

class _DigestSink {
  final _collector = _DigestCollector();
  late final _hasher = sha256.startChunkedConversion(_collector);

  void add(List<int> bytes) {
    _hasher.add(bytes);
  }

  Digest get digest {
    _hasher.close();
    return _collector.digest;
  }
}

class _DigestCollector implements Sink<Digest> {
  late Digest digest;

  @override
  void add(Digest data) => digest = data;

  @override
  void close() {}
}
