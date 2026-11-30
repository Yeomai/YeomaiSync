import 'dart:async';
import 'dart:convert';

import 'package:web_socket_channel/web_socket_channel.dart';

import '../platform/socket_connector.dart';

enum ConnectionStatus { connecting, online, offline }

class RealtimeConnection {
  RealtimeConnection({required this.onStatus, required this.onEvent});

  final void Function(ConnectionStatus status) onStatus;
  final void Function(Map<String, dynamic> event) onEvent;

  WebSocketChannel? _socket;
  StreamSubscription<dynamic>? _subscription;
  Timer? _reconnectTimer;
  String? _url;
  String? _token;
  int _attempt = 0;
  bool _enabled = false;

  bool get isConnected => _socket != null;

  void connect(String url, String? token) {
    _url = url;
    _token = token;
    _enabled = true;
    _reconnectTimer?.cancel();
    if (_socket != null) return;
    onStatus(ConnectionStatus.connecting);
    try {
      final channel = connectSocket(url, token);
      _socket = channel;
      unawaited(channel.ready.catchError((Object _) => _lost()));
      _subscription = channel.stream.listen(
        _receive,
        onError: (_) => _lost(),
        onDone: _lost,
        cancelOnError: true,
      );
    } catch (_) {
      _lost();
    }
  }

  void lost() => _lost();

  void disconnect() {
    _enabled = false;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _subscription?.cancel();
    _subscription = null;
    _socket?.sink.close();
    _socket = null;
  }

  void _receive(dynamic raw) {
    try {
      final event = jsonDecode(raw as String) as Map<String, dynamic>;
      if (event['type'] == 'ready') {
        _attempt = 0;
        onStatus(ConnectionStatus.online);
      }
      onEvent(event);
    } catch (_) {
      // Ignore malformed realtime frames and keep the connection alive.
    }
  }

  void _lost() {
    _subscription?.cancel();
    _subscription = null;
    _socket = null;
    onStatus(ConnectionStatus.offline);
    if (!_enabled || _url == null) return;
    _reconnectTimer?.cancel();
    final seconds = (1 << _attempt.clamp(0, 5)).clamp(1, 30);
    _attempt += 1;
    _reconnectTimer = Timer(
      Duration(seconds: seconds),
      () => connect(_url!, _token),
    );
  }
}
