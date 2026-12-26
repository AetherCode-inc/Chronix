import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';

/// Coordinates the two Steam sign-in methods used by Chronix.
///
/// Remembered sessions are stored by the local Windows helper and protected
/// with DPAPI. The helper keeps the files beside itself in `steam-auth/`, so
/// deleting the portable Chronix folder also deletes remembered sessions.
class AuthService {
  AuthService({http.Client? client}) : _client = client ?? http.Client();

  final http.Client _client;

  String? steamId;
  String? token;
  String? authMethod;

  bool get isAuthenticated => steamId != null && steamId!.isNotEmpty;

  void dispose() {
    _client.close();
  }

  Future<void> restoreSession() async {
    if (!Platform.isWindows) {
      steamId = null;
      token = null;
      authMethod = null;
      return;
    }

    // Credential sign-in stores a Steam refresh token in a DPAPI-protected
    // file. The helper returns only the account metadata needed by the UI.
    final credentialSession = await _runSteamHelper('validate-session');
    final credentialSteamId = credentialSession['steamId'] as String?;
    if ((credentialSession['status'] == 'success' ||
            credentialSession['status'] == 'unverified') &&
        credentialSteamId != null &&
        credentialSteamId.isNotEmpty) {
      steamId = credentialSteamId;
      token = null;
      authMethod = 'credentials';
      return;
    }

    // Browser OpenID is a separate method. Its Chronix API token is also
    // protected with DPAPI by the helper, not stored in Windows Credential
    // Manager, so deleting the portable app folder removes this session.
    final openIdSession = await _runSteamHelper('get-openid-session');
    final openIdSteamId = openIdSession['steamId'] as String?;
    final openIdToken = openIdSession['token'] as String?;
    if (openIdSession['status'] == 'success' &&
        openIdSteamId != null &&
        openIdSteamId.isNotEmpty &&
        openIdToken != null &&
        openIdToken.isNotEmpty) {
      steamId = openIdSteamId;
      token = openIdToken;
      authMethod = 'openid';
      return;
    }

    await _runSteamHelper('logout');
    steamId = null;
    token = null;
    authMethod = null;
  }

  /// Official Steam OpenID path. The browser handles Steam credentials; this
  /// app receives a verified SteamID and a Chronix API session token.
  Future<String> signIn(String apiBaseUrl) async {
    if (!Platform.isWindows) {
      throw Exception('Вход через Steam пока доступен только в Windows-версии Chronix.');
    }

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

        await _runSteamHelperWithInput('save-openid-session', {
          'steamId': receivedSteamId,
          'token': receivedToken,
        });

        token = receivedToken;
        steamId = receivedSteamId;
        authMethod = 'openid';
        return receivedSteamId;
      }
    }

    throw Exception('Время ожидания входа истекло. Попробуйте ещё раз.');
  }

  /// Direct credential sign-in handled by a local SteamKit2 sidecar.
  /// Password data is written to the helper's stdin, never to the Chronix
  /// backend or process command-line arguments. SteamKit2 encrypts the
  /// password with Steam's RSA public key before submitting the auth request.
  Future<String> signInWithCredentials({
    required String username,
    required String password,
    required bool rememberSession,
    required Future<String?> Function({
      required String codeType,
      required String email,
      required bool previousCodeWasIncorrect,
    }) requestGuardCode,
    required void Function(String message) onStatus,
  }) async {
    if (!Platform.isWindows) {
      throw Exception('Вход по логину пока доступен только в Windows-версии Chronix.');
    }

    final helper = _steamHelperFile;
    if (!await helper.exists()) {
      throw Exception(
        'Не найден компонент steam-auth. Скачай полный архив Chronix и распакуй всю папку, не только chronix.exe.',
      );
    }

    final process = await Process.start(helper.path, ['login'], runInShell: false);
    final completer = Completer<String>();
    var processError = '';

    final stderrSubscription = process.stderr
        .transform(utf8.decoder)
        .listen((chunk) => processError += chunk);

    final stdoutSubscription = process.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(
      (line) async {
        Map<String, dynamic> data;
        try {
          data = jsonDecode(line) as Map<String, dynamic>;
        } catch (_) {
          // Ignore non-JSON diagnostics; the helper must never echo secrets.
          return;
        }

        final status = data['status'];
        if (status == 'connecting' ||
            status == 'auth_started' ||
            status == 'waiting_for_confirmation') {
          onStatus(data['message'] as String? ?? 'Связываемся со Steam…');
          return;
        }

        if (status == 'code_required') {
          final codeType = data['codeType'] as String? ?? 'device';
          final email = data['email'] as String? ?? '';
          final previousIncorrect = data['previousCodeWasIncorrect'] as bool? ?? false;
          try {
            final code = await requestGuardCode(
              codeType: codeType,
              email: email,
              previousCodeWasIncorrect: previousIncorrect,
            );
            if (code == null || code.trim().isEmpty) {
              process.stdin.writeln(jsonEncode({'type': 'cancel'}));
              if (!completer.isCompleted) {
                completer.completeError(Exception('Ввод кода Steam Guard отменён.'));
              }
              process.kill();
            } else {
              process.stdin.writeln(jsonEncode({'type': 'guard_code', 'code': code.trim()}));
              await process.stdin.flush();
            }
          } catch (error) {
            if (!completer.isCompleted) completer.completeError(error);
            process.kill();
          }
          return;
        }

        if (status == 'success') {
          final receivedSteamId = data['steamId'] as String?;
          if (receivedSteamId == null || receivedSteamId.isEmpty) {
            if (!completer.isCompleted) {
              completer.completeError(Exception('Steam не вернул идентификатор аккаунта.'));
            }
          } else if (!completer.isCompleted) {
            completer.complete(receivedSteamId);
          }
          return;
        }

        if (status == 'error' && !completer.isCompleted) {
          completer.completeError(Exception(data['message'] as String? ?? 'Не удалось войти в Steam.'));
        }
      },
      onError: (Object error) {
        if (!completer.isCompleted) {
          completer.completeError(Exception('Ошибка связи с помощником авторизации Steam.'));
        }
      },
      onDone: () {
        if (!completer.isCompleted) {
          final detail = processError.trim();
          completer.completeError(Exception(
            detail.isNotEmpty
                ? 'Помощник авторизации завершился до ответа Steam.'
                : 'Помощник авторизации неожиданно завершился.',
          ));
        }
      },
    );

    try {
      process.stdin.writeln(jsonEncode({
        'username': username.trim(),
        'password': password,
        'rememberSession': rememberSession,
      }));
      await process.stdin.flush();

      final result = await completer.future.timeout(const Duration(minutes: 6));
      final exitCode = await process.exitCode.timeout(const Duration(seconds: 8));
      if (exitCode != 0) {
        throw Exception('Не удалось завершить авторизацию Steam.');
      }

      steamId = result;
      token = null;
      authMethod = 'credentials';
      return result;
    } on TimeoutException {
      process.kill();
      throw Exception('Время ожидания входа в Steam истекло.');
    } finally {
      await stdoutSubscription.cancel();
      await stderrSubscription.cancel();
    }
  }

  Future<void> signOut() async {
    if (Platform.isWindows) {
      final helper = _steamHelperFile;
      if (await helper.exists()) {
        try {
          await Process.run(helper.path, ['logout'], runInShell: false)
              .timeout(const Duration(seconds: 5));
        } catch (_) {
          // Clear the in-memory state even if the helper cannot be reached.
        }
      }
    }

    token = null;
    steamId = null;
    authMethod = null;
  }

  File get _steamHelperFile {
    final executableDirectory = File(Platform.resolvedExecutable).parent;
    return File('${executableDirectory.path}${Platform.pathSeparator}steam-auth'
        '${Platform.pathSeparator}Chronix.SteamAuth.exe');
  }

  Future<Map<String, dynamic>> _runSteamHelper(String command) async {
    if (!Platform.isWindows) return <String, dynamic>{'status': 'none'};
    final helper = _steamHelperFile;
    if (!await helper.exists()) return <String, dynamic>{'status': 'none'};
    try {
      final result = await Process.run(helper.path, [command], runInShell: false)
          .timeout(const Duration(seconds: 8));
      if (result.exitCode != 0) return <String, dynamic>{'status': 'none'};
      return jsonDecode(result.stdout.toString().trim()) as Map<String, dynamic>;
    } catch (_) {
      return <String, dynamic>{'status': 'none'};
    }
  }

  Future<Map<String, dynamic>> _runSteamHelperWithInput(
    String command,
    Map<String, String> input,
  ) async {
    if (!Platform.isWindows) {
      throw Exception('Локальное хранилище сессии доступно только в Windows-версии Chronix.');
    }
    final helper = _steamHelperFile;
    if (!await helper.exists()) {
      throw Exception('Не найден компонент steam-auth. Переустанови полный архив Chronix.');
    }

    final process = await Process.start(helper.path, [command], runInShell: false);
    final stdoutFuture = process.stdout.transform(utf8.decoder).join();
    final stderrFuture = process.stderr.transform(utf8.decoder).join();
    try {
      process.stdin.writeln(jsonEncode(input));
      await process.stdin.flush();
      await process.stdin.close();

      final stdout = await stdoutFuture.timeout(const Duration(seconds: 8));
      await stderrFuture.timeout(const Duration(seconds: 8));
      final exitCode = await process.exitCode.timeout(const Duration(seconds: 8));
      Map<String, dynamic> result;
      try {
        result = jsonDecode(stdout.trim()) as Map<String, dynamic>;
      } catch (_) {
        throw Exception('Не удалось сохранить локальную сессию Chronix.');
      }
      if (exitCode != 0 || result['status'] != 'success') {
        throw Exception(result['message'] as String? ?? 'Не удалось сохранить локальную сессию Chronix.');
      }
      return result;
    } on TimeoutException {
      process.kill();
      throw Exception('Истекло время сохранения локальной сессии.');
    }
  }

  String _normaliseBaseUrl(String value) {
    final trimmed = value.trim().replaceAll(RegExp(r'/+$'), '');
    final uri = Uri.tryParse(trimmed);
    if (uri == null || !uri.hasScheme || uri.host.isEmpty) {
      throw Exception('Сервис входа через Steam не настроен.');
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
