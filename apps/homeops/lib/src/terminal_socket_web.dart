import 'package:web_socket_channel/web_socket_channel.dart';

/// A browser cannot add headers to a WebSocket, and it never needs the tunnel.
WebSocketChannel connectTerminalSocket(Uri uri, Map<String, String> headers) =>
    WebSocketChannel.connect(uri);
