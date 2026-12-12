import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'web_notifications_stub.dart'
    if (dart.library.js_interop) 'web_notifications.dart'
    as web;

const _channel = MethodChannel('greet/platform');

bool get _android => !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
bool get canNotify => kIsWeb || _android;

Future<String?> readSession() async =>
    _android ? _channel.invokeMethod<String>('readSession') : null;

Future<void> saveSession(String? token) async {
  if (_android) {
    await _channel.invokeMethod<void>('saveSession', token);
  }
}

Future<bool> enableNotifications() async {
  if (kIsWeb) return web.enableNotifications();
  return _android &&
      (await _channel.invokeMethod<bool>('enableNotifications') ?? false);
}

Future<void> showNotification(String id, String title) async {
  if (kIsWeb) {
    web.showNotification(id, title);
  } else if (_android) {
    await _channel.invokeMethod<void>('showNotification', {
      'id': id,
      'title': title,
    });
  }
}
