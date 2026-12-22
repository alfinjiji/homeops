import 'package:web_socket_channel/io.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

/// Opens the terminal's WebSocket. Away from home the request goes through the
/// app's tunnel proxy, which refuses anything without its token header, so the
/// headers must be sent.
WebSocketChannel connectTerminalSocket(Uri uri, Map<String, String> headers) =>
    IOWebSocketChannel.connect(uri, headers: headers);
