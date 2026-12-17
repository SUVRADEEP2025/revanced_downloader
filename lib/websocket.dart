import 'dart:async';
import 'dart:convert';
import 'package:rd_manager/notifications.dart';
import 'package:web_socket_channel/web_socket_channel.dart';
import 'secrets.dart';
import 'package:rd_manager/services/logger.dart';

class WebSocketService {
  static WebSocketChannel? _channel;
  static Timer? _reconnectTimer;
  static bool _shouldReconnect = false;
  static int _retryCount = 0;

  static void init() {
    _shouldReconnect = true;
    _connect();
  }

  static Uri _buildUri(String host) {
    var raw = host.trim();
    if (!raw.contains('://')) {
      raw = 'wss://$raw';
    } else if (raw.startsWith('https://')) {
      raw = 'wss://${raw.substring('https://'.length)}';
    } else if (raw.startsWith('http://')) {
      raw = 'ws://${raw.substring('http://'.length)}';
    }
    final uri = Uri.parse(raw);
    var path = uri.path;
    if (path.endsWith('/')) {
      path = '${path}ws';
    } else if (!path.endsWith('/ws')) {
      path = '$path/ws';
    }
    return uri.replace(path: path);
  }

  static void _connect() {
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    try {
      final channel = WebSocketChannel.connect(_buildUri(ntfyHost));
      _channel = channel;
      channel.stream.listen(
        (message) {
          _retryCount = 0;
          if (message.contains('sequence_id')) {
            try {
              final Map<String, dynamic> jsonMessage = json.decode(message);
              final String? messageContent = jsonMessage['message'] as String?;
              final String title =
                  jsonMessage['title'] as String? ?? 'New Message';
              if (messageContent != null) {
                unawaited(
                  NotificationsService.showNotification(
                    id: DateTime.now().millisecondsSinceEpoch ~/ 1000,
                    title: title,
                    body: messageContent,
                  ).catchError((Object e) {
                    AppLog.error('Failed to show notification', exception: e);
                  }),
                );
              }
            } catch (e) {
              AppLog.error('Failed to parse websocket message', exception: e);
            }
          }
        },
        onError: (error) {
          AppLog.error('Websocket error', exception: error);
          if (identical(_channel, channel)) {
            _channel = null;
            _scheduleReconnect();
          }
        },
        onDone: () {
          AppLog.info('WebSocket Connection Closed');
          if (identical(_channel, channel)) {
            _channel = null;
            _scheduleReconnect();
          }
        },
        cancelOnError: true,
      );
    } catch (e) {
      AppLog.error('Failed to init websocket', exception: e);
      _scheduleReconnect();
    }
  }

  static void _scheduleReconnect() {
    if (!_shouldReconnect) return;
    _reconnectTimer?.cancel();
    _retryCount++;
    final seconds = _retryCount.clamp(1, 5) * 3;
    _reconnectTimer = Timer(Duration(seconds: seconds), _connect);
  }

  static void dispose() {
    _shouldReconnect = false;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _channel?.sink.close();
    _channel = null;
  }

  static void sendMessage(String message) {
    _channel?.sink.add(message);
  }
}
