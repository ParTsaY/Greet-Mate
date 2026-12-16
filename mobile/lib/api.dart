import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

typedef Json = Map<String, dynamic>;

List<Json> items(Json data) => (data['items'] as List).cast<Json>();
List<String> strings(Object? value) => (value as List? ?? []).cast<String>();

class ApiException implements Exception {
  const ApiException(this.message, [this.status]);
  final String message;
  final int? status;
  @override
  String toString() => message;
}

class Api {
  final _client = http.Client();
  String? token;
  String? accountId;
  String? profileVersion;
  VoidCallback? onUnauthorized;

  static const _override = String.fromEnvironment('API_BASE_URL');
  static final _base = _override.isNotEmpty
      ? _override
      : kIsWeb
      ? Uri.base.origin
      : 'http://10.0.2.2:8000';

  Map<String, String> get headers => {
    if (token != null) 'Authorization': 'Bearer $token',
    'X-Greet-Account': ?accountId,
  };

  Uri uri(String path, [Map<String, String>? query]) =>
      Uri.parse('$_base/api/v1$path').replace(queryParameters: query);

  Future<http.Response> _run(http.BaseRequest request) async {
    request.headers.addAll(headers);
    final http.Response result;
    try {
      result = await _client
          .send(request)
          .then(http.Response.fromStream)
          .timeout(const Duration(seconds: 12));
    } on TimeoutException {
      throw const ApiException('Сервер долго не отвечает. Повторите попытку.');
    } on http.ClientException {
      throw const ApiException('Не удалось подключиться к серверу.');
    }
    if (result.statusCode >= 400) {
      if (result.statusCode == 401) onUnauthorized?.call();
      var message = 'Запрос не выполнен. Повторите попытку.';
      try {
        final detail =
            (jsonDecode(utf8.decode(result.bodyBytes)) as Json)['detail'];
        if (detail is Json && detail['message'] is String) {
          message = detail['message'] as String;
        } else if (detail is List && detail.isNotEmpty) {
          final field = (detail.first as Json)['loc'] as List;
          message = switch (field.last) {
            'email' => 'Проверьте адрес электронной почты.',
            'password' => 'Пароль должен содержать от 12 до 128 символов.',
            'birth_date' => 'Проверьте дату рождения.',
            _ => 'Проверьте введённые данные.',
          };
        }
      } on FormatException {
        // The server may return a non-JSON response when unavailable.
      }
      throw ApiException(message, result.statusCode);
    }
    return result;
  }

  Future<Json> call(
    String method,
    String path, {
    Json? body,
    Map<String, String>? query,
    bool versioned = false,
  }) async {
    final request = http.Request(method, uri(path, query));
    if (kIsWeb &&
        const {'/auth/login', '/auth/register', '/auth/demo'}.contains(path)) {
      request.headers['X-Greet-Session'] = 'cookie';
    }
    if (body != null) {
      request.headers['Content-Type'] = 'application/json; charset=utf-8';
      request.bodyBytes = utf8.encode(jsonEncode(body));
    }
    if (versioned && profileVersion != null) {
      request.headers['If-Match'] = profileVersion!;
    }
    final result = await _run(request);
    if (path == '/users/me' || path == '/users/me/visibility') {
      profileVersion = result.headers['etag'];
    }
    return result.bodyBytes.isEmpty
        ? {}
        : jsonDecode(utf8.decode(result.bodyBytes)) as Json;
  }

  Future<Uint8List> photo(
    String id, {
    String mode = 'NORMAL',
    String? chatId,
  }) async {
    final request = http.Request(
      'GET',
      uri('/media/photos/$id', {'mode': mode, 'chat_id': ?chatId}),
    );
    return (await _run(request)).bodyBytes;
  }

  Future<void> uploadPhoto(Uint8List bytes, String name) async {
    final request = http.MultipartRequest('POST', uri('/users/me/photos'));
    request.files.add(
      http.MultipartFile.fromBytes('file', bytes, filename: name),
    );
    await _run(request);
  }
}

String messageId() {
  final random = Random.secure();
  final bytes = List.generate(16, (_) => random.nextInt(256));
  bytes[6] = (bytes[6] & 0x0f) | 0x40;
  bytes[8] = (bytes[8] & 0x3f) | 0x80;
  final hex = bytes
      .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
      .join();
  return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-'
      '${hex.substring(16, 20)}-${hex.substring(20)}';
}
