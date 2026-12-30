import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart';

import '../model/device_presence.dart';
import '../platform/direct_identity_io.dart';
import '../platform/desktop_shell.dart';

enum MicStage { idle, connecting, pending, starting, live }

bool privateAddress(String host) {
  final address = InternetAddress.tryParse(host);
  if (address == null || address.type != InternetAddressType.IPv4) return false;
  final b = address.rawAddress;
  return b[0] == 10 ||
      b[0] == 172 && b[1] >= 16 && b[1] <= 31 ||
      b[0] == 192 && b[1] == 168 ||
      address.isLinkLocal;
}

class Microphone extends ChangeNotifier {
  static final instance = Microphone._(
    Platform.isMacOS || Platform.isWindows,
    (value) async => (await DirectIdentity.load()).sign(value),
  );
  @visibleForTesting
  factory Microphone.forTesting(
    bool desktop,
    Future<String> Function(String) sign,
  ) => Microphone._(desktop, sign);
  final Future<String> Function(String) _sign;
  bool relayEnabled = false;
  bool get listening => _listener?.readyState == WebSocket.open;
  static const native = MethodChannel('yeomai/audio');
  final bool desktop;
  int volume = 100;
  bool preview = false;
  bool switching = false;
  String? previewError;

  void setVolume(int value) {
    volume = value.clamp(0, 200);
    notifyListeners();
  }

  Future<void> setPreview(bool enabled) async {
    if (!desktop || stage != MicStage.live || switching) return;
    final epoch = _epoch;
    switching = true;
    previewError = null;
    notifyListeners();
    try {
      await native.invokeMethod<void>('preview', enabled);
      if (epoch == _epoch) preview = enabled;
    } catch (_) {
      if (epoch == _epoch) _previewFailed();
    } finally {
      if (epoch == _epoch) {
        switching = false;
        notifyListeners();
      }
    }
  }

  void _previewFailed() {
    preview = false;
    previewError = '试听不可用，请将系统默认输出设为耳机或扬声器后重试。';
  }

  final level = ValueNotifier<double>(0);
  final outputStatus = ValueNotifier<({String? warning, String detail})>((
    warning: null,
    detail: '等待音频',
  ));
  Timer? _monitor;
  int _received = 0;
  bool get macOutput => desktop && Platform.isMacOS;
  Future<bool?> outputAvailable() async {
    if (!desktop) return null;
    try {
      return await native.invokeMethod<bool>('available');
    } catch (_) {
      return null;
    }
  }

  Future<void> restartOutput() async {
    if (!macOutput || stage != MicStage.live) return;
    final epoch = _epoch;
    try {
      await native.invokeMethod('restart');
    } catch (_) {
      if (epoch == _epoch) end('无法重新打开 BlackHole 2ch');
    }
  }

  void _monitorOutput() {
    final epoch = _epoch;
    int previous = 0, rendered = 0;
    bool busy = false;
    _received = 0;
    outputStatus.value = (warning: null, detail: '等待音频');
    _monitor = Timer.periodic(const Duration(seconds: 1), (_) async {
      if (busy) return;
      busy = true;
      try {
        final stats = await native.invokeListMethod<int>('stats');
        if (epoch != _epoch || stats == null || stats.length < 3) return;
        final incoming = _received - previous;
        final played = stats[0] - rendered;
        previous = _received;
        rendered = stats[0];
        if (incoming == 0) _clearMeter();
        final warning = muted
            ? null
            : incoming == 0
            ? '未收到音频'
            : played == 0
            ? '播放停滞'
            : null;
        final recovery = stats[2] > 0 ? ' · 已恢复 ${stats[2]} 次' : '';
        outputStatus.value = (
          warning: warning,
          detail: '收到 $incoming 帧 · 渲染 $played 帧$recovery',
        );
      } catch (_) {
        if (epoch == _epoch) {
          outputStatus.value = (warning: '无法获取播放状态', detail: '音频统计不可用');
        }
      } finally {
        busy = false;
      }
    });
  }

  final peaks = List<double>.filled(42, 0);
  void _clearMeter() {
    peaks.fillRange(0, peaks.length, 0);
    level.value = 0;
  }

  MicStage stage = MicStage.idle;
  bool muted = false, local = false;
  String? error;
  String _id = '', _url = '';
  String? _token;
  DevicePresence? peer;
  List<DevicePresence> devices = [];
  Future<WebSocket> Function(DevicePresence)? dialLocal;
  WebSocket? _listener, _socket;
  Timer? _retry, _deadline;
  int _epoch = 0, _registration = 0;
  DateTime? started;

  String _offer = '';
  SecretKey? _key;
  final _cipher = Chacha20.poly1305Aead();
  int _sequence = 0;
  bool _encoding = false;
  String get route => local ? '局域网直连' : '服务器中继';
  String get input => Platform.isMacOS ? 'BlackHole 2ch' : 'CABLE Output';
  bool get active => stage != MicStage.idle;
  Microphone._(this.desktop, this._sign) {
    if (desktop) return;
    native.setMethodCallHandler((call) async {
      if (call.method == 'failure' && active) end('录音已中断');
      if (call.method == 'pcm' &&
          stage == MicStage.live &&
          !muted &&
          !desktop &&
          !_encoding) {
        final data = call.arguments as Uint8List;
        _encoding = true;
        final epoch = _epoch;
        try {
          _meter(data);
          final n = ByteData(12)..setUint64(4, ++_sequence);
          final box = await _cipher.encrypt(
            data,
            secretKey: _key!,
            nonce: n.buffer.asUint8List(),
          );
          if (epoch == _epoch && !muted) _socket?.add(box.concatenation());
        } catch (_) {
          if (epoch == _epoch) end('音频发送失败');
        } finally {
          _encoding = false;
        }
      }
    });
  }
  void _meter(Uint8List data) {
    final view = ByteData.sublistView(data);
    var peak = 0;
    for (int i = 0; i < data.length; i += 8) {
      peak = max(peak, view.getInt16(i, Endian.little).abs());
    }
    final value = min(1.0, peak / 14000);
    peaks.setRange(0, peaks.length - 1, peaks, 1);
    peaks.last = value;
    level.value = value;
  }

  void _show() {
    notifyListeners();
    if (desktop) {
      DesktopShell.microphone(
        active
            ? '麦克风 · ${peer?.name ?? "连接中"} · ${muted ? "静音" : route}'
            : null,
        stage == MicStage.pending,
        decline,
      );
    }
  }

  void configure(String id, String url, String? token) {
    if (_id == id && _url == url && _token == token) return;
    reset();
    _id = id;
    _url = url;
    _token = token;
  }

  void enableRelay() {
    if (relayEnabled || _id.isEmpty) return;
    relayEnabled = true;
    notifyListeners();
    if (desktop) _listen(++_registration);
  }

  void update(List<DevicePresence> values) {
    devices = values;
    if (peer != null &&
        !values.any(
          (d) => d.id == peer!.id && d.publicKey == peer!.publicKey,
        )) {
      end('设备已离线或身份已变更');
    }
  }

  void reset() {
    relayEnabled = false;
    _registration++;
    _retry?.cancel();
    _listener?.close();
    _listener = null;
    _id = '';
    _url = '';
    _token = null;
    devices = [];
    if (active || error != null) end();
  }

  Future<WebSocket> _relay([String? target]) async {
    if (!relayEnabled || _token == null || _url.isEmpty) {
      throw StateError('服务器中继未就绪');
    }
    return WebSocket.connect(
      _url,
      headers: {
        'Authorization': 'Bearer $_token',
        'X-Yeomai-Audio': '1',
        'X-Yeomai-Target': ?target,
      },
      compression: CompressionOptions.compressionOff,
    );
  }

  Future<void> _listen(int reg) async {
    if (reg != _registration || _id.isEmpty) return;
    bool paired = false;
    WebSocket? connection;
    try {
      final ws = await _relay();
      connection = ws;
      if (reg != _registration) {
        await ws.close();
        return;
      }
      _listener = ws;
      notifyListeners();
      ws.pingInterval = const Duration(seconds: 12);
      final stream = StreamIterator<dynamic>(ws);
      if (await stream.moveNext() && reg == _registration && !active) {
        final id = jsonDecode(stream.current as String)['peer'];
        if (id is! String) throw const FormatException();
        paired = true;
        _listener = null;
        await _receive(ws, stream, id, false);
      }
    } catch (_) {
      // A gateway may disconnect idle receivers. Re-register after backoff.
    } finally {
      await connection?.close();
    }
    if (reg == _registration) {
      _listener = null;
      notifyListeners();
      _retry = Timer(
        paired ? Duration.zero : const Duration(seconds: 4),
        () => _listen(reg),
      );
    }
  }

  Future<void> incoming(WebSocket ws, String source) async {
    if (active || !desktop || _id.isEmpty) {
      await ws.close();
      return;
    }
    await _receive(ws, StreamIterator<dynamic>(ws), source, true);
  }

  DevicePresence _trusted(String id) {
    return devices.firstWhere(
      (d) =>
          !d.current &&
          d.id == id &&
          d.publicKey != null &&
          d.trustedAt != null &&
          DateTime.now().difference(d.trustedAt!) < const Duration(days: 30),
    );
  }

  void _timeout(int seconds) {
    _deadline?.cancel();
    _deadline = Timer(Duration(seconds: seconds), () => end('连接超时'));
  }

  Future<String> _public(SimpleKeyPair pair) async =>
      base64Encode((await pair.extractPublicKey()).bytes);
  Future<SecretKey> _derive(SimpleKeyPair pair, String key) =>
      X25519().sharedSecretKey(
        keyPair: pair,
        remotePublicKey: SimplePublicKey(
          base64Decode(key),
          type: KeyPairType.x25519,
        ),
      );
  Future<void> _receive(
    WebSocket ws,
    StreamIterator<dynamic> stream,
    String id,
    bool lan,
  ) async {
    if (active) {
      await ws.close();
      return;
    }
    try {
      final source = _trusted(id);
      if (source.platform != 'ios' && source.platform != 'android') {
        await ws.close();
        return;
      }
      peer = source;
    } catch (_) {
      await ws.close();
      return;
    }
    final epoch = ++_epoch;
    local = lan;
    stage = MicStage.connecting;
    _socket = ws;
    error = null;
    _timeout(6);
    try {
      final pair = await X25519().newKeyPair();
      final challenge = await _public(pair);
      if (epoch != _epoch) return;

      ws.add(challenge);
      if (!await stream.moveNext()) throw const FormatException();
      final data = jsonDecode(stream.current as String);
      final offer = jsonEncode(['mic1', id, _id, challenge, data['key']]);
      if (!await DirectIdentity.verify(
        publicKey: peer!.publicKey!,
        value: offer,
        signature: data['sig'],
      )) {
        throw const FormatException();
      }
      final key = await _derive(pair, data['key']);
      if (epoch != _epoch) return;
      _offer = offer;
      _key = key;
      stage = MicStage.pending;
      _timeout(40);
      _show();
      while (await stream.moveNext()) {
        if (epoch != _epoch) return;
        final raw = stream.current;
        if (stage != MicStage.live) throw const FormatException();
        if (raw == 'mute' || raw == 'resume') {
          muted = raw == 'mute';
          _clearMeter();
          _show();
          continue;
        }
        if (raw is! List<int> ||
            raw.length < 30 ||
            raw.length > 4096 ||
            raw.length.isOdd) {
          throw const FormatException();
        }
        final box = SecretBox.fromConcatenation(
          raw,
          nonceLength: 12,
          macLength: 16,
        );
        final seq = ByteData.sublistView(Uint8List.fromList(box.nonce))
            .getUint64(4);
        if (seq <= _sequence) throw const FormatException();
        final pcm = Uint8List.fromList(
          await _cipher.decrypt(box, secretKey: key),
        );
        if (epoch != _epoch) return;
        _sequence = seq;
        if (!muted) {
          _received++;
          _meter(pcm);
          if (volume != 100) {
            final samples = ByteData.sublistView(pcm);
            for (var i = 0; i + 1 < pcm.length; i += 2) {
              final scaled = samples.getInt16(i, Endian.little) * volume ~/ 100;
              samples.setInt16(i, scaled.clamp(-32768, 32767), Endian.little);
            }
          }
          final ok = await native.invokeMethod<bool>('write', pcm);
          if (epoch == _epoch && ok == false) {
            _previewFailed();
            notifyListeners();
          }
        }
      }
    } catch (_) {
      if (epoch == _epoch && stage == MicStage.live) end('音频接收失败');
    } finally {
      if (epoch == _epoch) end();
    }
  }

  Future<void> accept() async {
    if (stage != MicStage.pending || !desktop) return;
    final epoch = _epoch;
    stage = MicStage.starting;
    _show();
    try {
      final signature = await _sign('accept:$_offer');
      if (epoch != _epoch) return;
      await native.invokeMethod('start');
      if (epoch != _epoch) return;
      _live();
      _socket!.add(signature);
    } catch (_) {
      if (epoch == _epoch) {
        _socket?.add('output-unavailable');
        end('无法打开 $input，请检查虚拟声卡');
      }
    }
  }

  void _live() {
    _deadline?.cancel();
    started = DateTime.now();
    stage = MicStage.live;
    if (macOutput) _monitorOutput();
    _show();
  }

  Future<void> request(DevicePresence device) async {
    if (active || desktop) return;
    final epoch = ++_epoch;
    peer = device;
    error = null;
    stage = MicStage.connecting;
    local =
        device.directCapable &&
        privateAddress(device.host!) &&
        dialLocal != null;
    _show();
    _timeout(45);
    try {
      final current = _trusted(device.id);
      if (current.publicKey != device.publicKey ||
          !['windows', 'macos'].contains(current.platform)) {
        end('电脑身份已变更，请重新选择');
        return;
      }
      if (!local && !relayEnabled) {
        end('服务器中继未就绪，请检查连接和服务器版本');
        return;
      }
      await native.invokeMethod('permission');
      if (epoch != _epoch) return;
      WebSocket? ws;
      if (local) {
        try {
          ws = await dialLocal!(device);
        } catch (_) {
          if (epoch != _epoch) return;
          local = false;
          _show();
        }
      }
      ws ??= await _relay(device.id);
      if (epoch != _epoch) {
        await ws.close();
        return;
      }
      _socket = ws;
      ws.pingInterval = const Duration(seconds: 6);
      final stream = StreamIterator<dynamic>(ws);
      if (!local) {
        if (!await stream.moveNext()) {
          if (epoch == _epoch) {
            end(
              ws.closeCode == 1013 ? '电脑中继通道未就绪或已占用，请稍后重试' : '中继连接失败，请检查服务器连接',
            );
          }
          return;
        }
        if (jsonDecode(stream.current)['peer'] != device.id) {
          throw const FormatException();
        }
      }
      if (!await stream.moveNext()) throw const FormatException();
      final challenge = stream.current as String;
      final pair = await X25519().newKeyPair();
      final pub = await _public(pair);
      final offer = jsonEncode(['mic1', _id, device.id, challenge, pub]);
      final sig = await _sign(offer);
      final key = await _derive(pair, challenge);
      if (epoch != _epoch) return;
      ws.add(jsonEncode({'key': pub, 'sig': sig}));
      stage = MicStage.pending;
      _show();
      if (!await stream.moveNext()) {
        if (epoch == _epoch) end('电脑在确认前断开连接，请重试');
        return;
      }
      if (epoch != _epoch) return;
      if (stream.current == 'output-unavailable' ||
          stream.current == 'declined') {
        end(stream.current == 'declined' ? '电脑已拒绝连接' : '电脑无法打开虚拟声卡，请检查电脑端提示');
        return;
      }
      if (!await DirectIdentity.verify(
        publicKey: device.publicKey!,
        value: 'accept:$offer',
        signature: stream.current as String,
      )) {
        if (epoch == _epoch) end('电脑身份校验失败，请刷新设备列表');
        return;
      }
      if (epoch != _epoch) return;
      _key = key;
      stage = MicStage.starting;
      _show();
      await native.invokeMethod('start');
      if (epoch != _epoch) return;
      _live();
      await stream.moveNext();
      if (epoch == _epoch) {
        end(
          ws.closeCode == WebSocketStatus.abnormalClosure
              ? '连接中断，请重新发起连接'
              : null,
        );
      }
    } on PlatformException catch (_) {
      if (epoch == _epoch) end('无法录音，请检查麦克风权限');
    } catch (_) {
      if (epoch == _epoch) {
        end(stage == MicStage.pending ? '电脑未接受连接' : '无法连接，请检查电脑端和服务器版本');
      }
    }
  }

  void toggle() {
    if (!desktop && stage == MicStage.live) {
      muted = !muted;
      _clearMeter();
      _socket?.add(muted ? 'mute' : 'resume');
      _show();
    }
  }

  void decline() {
    if (desktop && stage == MicStage.pending) _socket?.add('declined');
    end();
  }

  void end([String? message]) {
    _epoch++;
    _monitor?.cancel();
    _deadline?.cancel();
    _socket?.close();
    _socket = null;
    if (stage == MicStage.live || stage == MicStage.starting) {
      unawaited(native.invokeMethod<void>('stop').catchError((_) {}));
    }
    _key = null;
    _sequence = 0;
    _offer = '';
    started = null;
    peer = null;
    stage = MicStage.idle;
    muted = false;
    preview = switching = false;
    previewError = null;
    error = message;
    _clearMeter();
    _show();
  }
}
