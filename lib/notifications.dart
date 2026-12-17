import 'package:rd_manager/services/logger.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

class NotificationsService {
  static final FlutterLocalNotificationsPlugin _plugin =
      FlutterLocalNotificationsPlugin();
  static bool _initialized = false;

  static const AndroidNotificationChannel _channel = AndroidNotificationChannel(
    'basic_channel',
    'Basic Notifications',
    description: 'Channel for basic app notifications',
    importance: Importance.high,
    playSound: true,
  );

  static Future<void> init() async {
    if (_initialized) return;

    try {
      const AndroidInitializationSettings androidInit =
          AndroidInitializationSettings('@mipmap/ic_launcher');

      final InitializationSettings initSettings = InitializationSettings(
        android: androidInit,
      );

      await _plugin.initialize(settings: initSettings);

      final androidPlugin = _plugin
          .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin
          >();
      await androidPlugin?.createNotificationChannel(_channel);

      _initialized = true;
    } catch (e) {
      AppLog.error('Failed to init notifications', exception: e);
    }
  }

  static Future<void> showNotification({
    required int id,
    required String title,
    required String body,
  }) async {
    await init();

    if (!_initialized) {
      AppLog.warn('Notifications not initialized, skipping notification');
      return;
    }

    const AndroidNotificationDetails androidDetails =
        AndroidNotificationDetails(
          'basic_channel',
          'Basic Notifications',
          channelDescription: 'Channel for basic app notifications',
          importance: Importance.high,
          priority: Priority.high,
          playSound: true,
        );

    const NotificationDetails details = NotificationDetails(
      android: androidDetails,
    );

    try {
      await _plugin.show(
        id: id,
        title: title,
        body: body,
        notificationDetails: details,
      );
    } catch (e) {
      AppLog.error('Failed to show notification', exception: e);
    }
  }

  static Future<void> register() async {
    await init();

    if (!_initialized) {
      AppLog.warn('Notifications not initialized, skipping registration');
      return;
    }

    try {
      final androidPlugin = _plugin
          .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin
          >();
      await androidPlugin?.requestNotificationsPermission();
    } catch (e) {
      AppLog.error('Failed to request notification permission', exception: e);
    }
  }
}
