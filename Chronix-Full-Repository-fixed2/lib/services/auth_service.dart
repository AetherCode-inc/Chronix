import 'dart:async';
import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';

class AuthService {
  AuthService({http.Client? client, FlutterSecureStorage? storage})
      : _client = client ?? http.Client(),
        _storage = storage ?? FlutterSecureStorage();

  final http.Client _client;
  final FlutterSecureStorage _storage;

  static const _tokenKey = 'chronix.session.token';
  static const _steamIdKey = 'chronix.session.steam_id';

  String? steamId;
  String? token;

  bool get isAuthenticated => steamId != null && token != null;

  void dispose() {
    _client.close();
  }

  Future<void> restoreSession() async {
    token = await _storage.read(key: _tokenKey);
    steamId = await _storage.read(key: _steamIdKey);
    if (token == null || steamId == null) {
      await signOut();
    }
  }

  Future<String> signIn(String apiBaseUrl) async {
    final base = _normaliseBaseUrl(apiBaseUrl);
    final startResponse = await _client
        .post(Uri.parse('$base/api/auth/start'))
        .timeout(const Duration(seconds: 15));

    if (startResponse.statusCode != 200) {
      throw Exception(_readError(startResponse.body, 'Не удалось начать вход.'));
    }

    final startData = jsonDecode(startResponse.body) as Map<String, dynamic>;
    final requestId = startData['requestId'] as String?;
    final authUrl = startData['authUrl'] as String?;
    if (requestId == null || authUrl == null) {
      throw Exception('Сервер авторизации вернул неполный ответ.');
    }

    final launched = await launchUrl(
      Uri.parse(authUrl),
      mode: LaunchMode.externalApplication,
    );
    if (!launched) {
      throw Exception('Не удалось открыть страницу входа Steam.');
    }

    final deadline = DateTime.now().add(const Duration(minutes: 5));
    while (DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(seconds: 2));
      final response = await _client
          .get(Uri.parse('$base/api/auth/poll/$requestId'))
          .timeout(const Duration(seconds: 12));

      if (response.statusCode == 404) {
        throw Exception('Запрос входа истёк. Попробуйте ещё раз.');
      }
      if (response.statusCode != 200) {
        throw Exception(_readError(response.body, 'Ошибка проверки входа.'));
      }

      final data = jsonDecode(response.body) as Map<String, dynamic>;
      final status = data['status'];
      if (status == 'failed') {
        throw Exception('Steam не подтвердил вход. Повторите попытку.');
      }
      if (status == 'authorized') {
        final receivedToken = data['token'] as String?;
        final receivedSteamId = data['steamId'] as String?;
        if (receivedToken == null || receivedSteamId == null) {
          throw Exception('Сервер не вернул данные авторизации.');
        }
        await _storage.write(key: _tokenKey, value: receivedToken);
        await _storage.write(key: _steamIdKey, value: receivedSteamId);
        token = receivedToken;
        steamId = receivedSteamId;
        return receivedSteamId;
      }
    }

    throw Exception('Время ожидания входа истекло. Попробуйте ещё раз.');
  }

  Future<void> signOut() async {
    token = null;
    steamId = null;
    await _storage.delete(key: _tokenKey);
    await _storage.delete(key: _steamIdKey);
  }

  String _normaliseBaseUrl(String value) {
    final trimmed = value.trim().replaceAll(RegExp(r'/+$'), '');
    final uri = Uri.tryParse(trimmed);
    if (uri == null || !uri.hasScheme || uri.host.isEmpty) {
      throw Exception('Укажите корректный HTTPS-адрес сервера авторизации.');
    }
    if (uri.scheme != 'https' && uri.host != 'localhost' && uri.host != '127.0.0.1') {
      throw Exception('Для сервера авторизации требуется HTTPS.');
    }
    return trimmed;
  }

  String _readError(String body, String fallback) {
    try {
      final data = jsonDecode(body) as Map<String, dynamic>;
      return data['error'] as String? ?? fallback;
    } catch (_) {
      return fallback;
    }
  }
}
