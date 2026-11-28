import 'package:web_socket_channel/web_socket_channel.dart';

WebSocketChannel connectSocket(String url, String? token) {
  return WebSocketChannel.connect(Uri.parse(url));
}

