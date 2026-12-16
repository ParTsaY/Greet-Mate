import 'dart:js_interop';

import 'package:web/web.dart' as web;

@JS('Notification')
external JSAny? get _notificationApi;

Future<bool> enableNotifications() async {
  if (_notificationApi.isUndefinedOrNull) return false;
  return (await web.Notification.requestPermission().toDart).toDart ==
      'granted';
}

void showNotification(String id, String title) {
  if (!_notificationApi.isUndefinedOrNull &&
      web.Notification.permission == 'granted' &&
      web.document.hidden) {
    web.Notification(title, web.NotificationOptions(tag: 'greet-$id'));
  }
}
