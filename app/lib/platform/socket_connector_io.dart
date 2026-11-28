import 'package:web_socket_channel/io.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

WebSocketChannel connectSocket(String url, String? token) {
  return IOWebSocketChannel.connect(
    Uri.parse(url),
    headers: token == null ? const {} : {'Authorization': 'Bearer $token'},
    pingInterval: const Duration(seconds: 25),
  );
}

