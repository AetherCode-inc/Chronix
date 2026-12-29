import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';

/// Coordinates the two Steam sign-in methods used by Chronix.
///
/// Remembered sessions are stored by the local Windows helper and protected
/// with DPAPI. The helper keeps the files beside itself in `steam-auth/`, so
/// deleting the portable Chronix folder also deletes remembered sessions.
class AuthService {
  static const String _expectedHelperSha256 = String.fromEnvironment(
    'CHRONIX_STEAM_HELPER_SHA256',
    defaultValue: '',
  );

  AuthService({http.Client? client}) : _client = client ?? http.Client();

  static const String _mobileSteamIdKey = 'chronix.mobile.steam_id';
  static const String _mobileTokenKey = 'chronix.mobile.openid_token';
  static const String _mobileCredentialUsernameKey = 'chronix.mobile.steam_username';
  static const String _mobileCredentialTokenKey = 'chronix.mobile.steam_refresh_token';
  static const FlutterSecureStorage _mobileStorage = FlutterSecureStorage();
  static const MethodChannel _androidSteamAuthChannel = MethodChannel('com.chronix/steam_auth');
  static const MethodChannel _androidBackgroundChannel = MethodChannel('com.chronix/background');
  static const EventChannel _androidSteamAuthEvents = EventChannel('com.chronix/steam_auth_events');

  final http.Client _client;
  StreamSubscription<dynamic>? _androidSteamEventsSubscription;

  String? steamId;
  String? token;
  String? authMethod;

  bool get isAuthenticated => steamId != null && steamId!.isNotEmpty;

  void dispose() {
    unawaited(_androidSteamEventsSubscription?.cancel());
    _client.close();
  }

  Future<bool> _waitForAndroidSteamLoginIfRunning({
    Duration timeout = const Duration(seconds: 30),
  }) async {
    if (!Platform.isAndroid) return false;
    final running =
        await _androidSteamAuthChannel.invokeMethod<bool>('isRunning') ?? false;
    if (!running) return false;
    final deadline = DateTime.now().add(timeout);
    while (DateTime.now().isBefore(deadline)) {
      final connected =
          await _androidSteamAuthChannel.invokeMethod<bool>('isLoggedIn') ?? false;
      if (connected) return true;
      final stillRunning =
          await _androidSteamAuthChannel.invokeMethod<bool>('isRunning') ?? false;
      if (!stillRunning) return false;
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }
    return await _androidSteamAuthChannel.invokeMethod<bool>('isLoggedIn') ?? false;
  }

  /// Returns credentials only to the native background service. They are never
  /// displayed in Flutter UI and the service encrypts its restart copy with Keystore.
  Future<Map<String, String>?> androidBackgroundCredentials() async {
    if (!Platform.isAndroid) {
      return null;
    }
    final username = await _mobileStorage.read(key: _mobileCredentialUsernameKey);
    final refreshToken = await _mobileStorage.read(key: _mobileCredentialTokenKey);
    if (username == null || username.isEmpty ||
        refreshToken == null || refreshToken.isEmpty) return null;
    return <String, String>{
      'username': username,
      'refreshToken': refreshToken,
    };
  }

  Future<void> restoreSession() async {
    if (Platform.isAndroid) {
      // Restore account identity locally and return immediately. A Steam CM
      // connection is opened only by Start or an already-active background service.
      try {
        final username = await _mobileStorage.read(key: _mobileCredentialUsernameKey);
        final refreshToken = await _mobileStorage.read(key: _mobileCredentialTokenKey);
        final savedSteamId = await _mobileStorage.read(key: _mobileSteamIdKey);

        if (username != null && username.isNotEmpty &&
            refreshToken != null && refreshToken.isNotEmpty &&
            savedSteamId != null && savedSteamId.isNotEmpty) {
          steamId = savedSteamId;
          token = refreshToken;
          authMethod = 'credentials';
          return;
        }

        // Do not erase a possibly valid refresh token just because the previous
        // CM login did not finish or the device currently has no network access.
        final storedSteamId = await _mobileStorage.read(key: _mobileSteamIdKey);
        final storedToken = await _mobileStorage.read(key: _mobileTokenKey);
        if (storedSteamId != null &&
            storedSteamId.isNotEmpty &&
            storedToken != null &&
            _isValidMobileToken(storedToken, storedSteamId)) {
          steamId = storedSteamId;
          token = storedToken;
          authMethod = 'openid';
          return;
        }

        if (username == null || username.isEmpty ||
            refreshToken == null || refreshToken.isEmpty) {
          await _clearAndroidCredentialSession();
        }
        if (storedSteamId == null || storedToken == null ||
            !_isValidMobileToken(storedToken, storedSteamId)) {
          await _clearMobileSession();
        }
      } catch (_) {
        // A transient secure-storage read issue must not trigger a network
        // login, hold the splash screen, or clear a potentially valid token.
      }

      steamId = null;
      token = null;
      authMethod = null;
      return;
    }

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
    if (!Platform.isWindows && !Platform.isAndroid) {
      throw Exception('Вход через Steam доступен в Windows и Android-версиях Chronix.');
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
    final pollKey = startData['pollKey'] as String?;
    if (requestId == null || authUrl == null || pollKey == null || pollKey.isEmpty) {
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
          .get(
            Uri.parse('$base/api/auth/poll/$requestId'),
            headers: {'x-chronix-poll-key': pollKey},
          )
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

        if (Platform.isWindows) {
          await _runSteamHelperWithInput('save-openid-session', {
            'steamId': receivedSteamId,
            'token': receivedToken,
          });
        } else if (Platform.isAndroid) {
          await _clearAndroidCredentialSession();
          await _mobileStorage.write(key: _mobileSteamIdKey, value: receivedSteamId);
          await _mobileStorage.write(key: _mobileTokenKey, value: receivedToken);
        }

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
    if (Platform.isAndroid) {
      final result = await _runAndroidSteamAuth(
        method: 'startLogin',
        arguments: {
          'username': username.trim(),
          'password': password,
          'rememberSession': rememberSession,
        },
        rememberSession: rememberSession,
        requestGuardCode: requestGuardCode,
        onStatus: onStatus,
      );
      steamId = result;
      token = rememberSession ? await _mobileStorage.read(key: _mobileCredentialTokenKey) : null;
      authMethod = 'credentials';
      return result;
    }

    if (!Platform.isWindows) {
      throw Exception('Вход по логину доступен только в Windows и Android-версиях Chronix.');
    }

    final helper = await _requireVerifiedSteamHelper();
    final process = await Process.start(helper.path, ['login'], runInShell: false);
    final completer = Completer<String>();
    // Drain stderr without retaining it. Sensitive data must never be copied
    // into app-side diagnostic buffers or logs.
    final stderrSubscription = process.stderr.listen((_) {});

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
          completer.completeError(Exception(
            'Помощник авторизации неожиданно завершился.',
          ));
        }
      },
    );

    try {
      var credentialPayload = jsonEncode({
        'username': username.trim(),
        'password': password,
        'rememberSession': rememberSession,
      });
      password = '';
      process.stdin.writeln(credentialPayload);
      credentialPayload = '';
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
    if (Platform.isAndroid) {
      try {
        await _androidSteamAuthChannel.invokeMethod<void>('stop');
      } catch (_) {
        // A missing native bridge must not prevent local sign-out.
      }
      await _clearMobileSession();
      await _clearAndroidCredentialSession();
    }
    if (Platform.isWindows) {
      try {
        final helper = await _requireVerifiedSteamHelper();
        await Process.run(helper.path, ['logout'], runInShell: false)
            .timeout(const Duration(seconds: 5));
      } catch (_) {
        // Never execute an unverified helper. The in-memory state is cleared;
        // if the helper was tampered with, the user can delete the app folder.
      }
    }

    token = null;
    steamId = null;
    authMethod = null;
  }

  Future<void> _clearMobileSession() async {
    try {
      await _mobileStorage.delete(key: _mobileSteamIdKey);
      await _mobileStorage.delete(key: _mobileTokenKey);
    } catch (_) {
      // A stale local token is ignored even if the secure store cannot be cleared.
    }
  }

  Future<void> _clearAndroidCredentialSession() async {
    try {
      await _mobileStorage.delete(key: _mobileCredentialUsernameKey);
      await _mobileStorage.delete(key: _mobileCredentialTokenKey);
    } catch (_) {
      // In-memory state is still cleared if secure storage is unavailable.
    }
  }

  Future<String> _runAndroidSteamAuth({
    required String method,
    required Map<String, Object?> arguments,
    required bool rememberSession,
    required Future<String?> Function({
      required String codeType,
      required String email,
      required bool previousCodeWasIncorrect,
    }) requestGuardCode,
    required void Function(String message) onStatus,
  }) async {
    await _androidSteamEventsSubscription?.cancel();

    final completer = Completer<String>();
    var authenticated = false;
    String? pendingSteamId;
    var eventQueue = Future<void>.value();

    Future<void> processEvent(dynamic rawEvent) async {
      if (rawEvent is! String || (completer.isCompleted && authenticated)) return;
      Map<String, dynamic> event;
      try {
        event = jsonDecode(rawEvent) as Map<String, dynamic>;
      } catch (_) {
        return;
      }

      final type = event['type'];
      if (type == 'status' || type == 'mobile_confirmation_required') {
        onStatus(event['message'] as String? ??
            (type == 'mobile_confirmation_required'
                ? 'Запрос отправлен в Steam Guard. Открой Steam Mobile и подтверди вход.'
                : 'Связываемся со Steam…'));
        return;
      }

      if (type == 'account') {
        final receivedSteamId = event['steamId'] as String?;
        if (receivedSteamId != null && receivedSteamId.isNotEmpty) {
          pendingSteamId = receivedSteamId;
          if (rememberSession) {
            await _mobileStorage.write(
              key: _mobileSteamIdKey,
              value: receivedSteamId,
            );
          }
        }
        return;
      }

      if (type == 'guard_code_required') {
        try {
          final code = await requestGuardCode(
            codeType: event['codeType'] as String? ?? 'device',
            email: event['email'] as String? ?? '',
            previousCodeWasIncorrect:
                event['previousCodeWasIncorrect'] as bool? ?? false,
          );
          if (code == null || code.trim().isEmpty) {
            await _androidSteamAuthChannel.invokeMethod<void>('stop');
            if (!completer.isCompleted) {
              completer.completeError(Exception('Ввод кода Steam Guard отменён.'));
            }
            return;
          }
          final submitError = await _androidSteamAuthChannel.invokeMethod<String>(
            'submitGuardCode',
            {'code': code.trim()},
          );
          if (submitError != null && submitError.isNotEmpty && !completer.isCompleted) {
            completer.completeError(Exception(submitError));
            await _androidSteamAuthChannel.invokeMethod<void>('stop');
          }
        } catch (error) {
          if (!completer.isCompleted) completer.completeError(error);
          try {
            await _androidSteamAuthChannel.invokeMethod<void>('stop');
          } catch (_) {}
        }
        return;
      }

      if (type == 'token') {
        final refreshToken = event['refreshToken'] as String?;
        final accountName = event['username'] as String?;
        if (refreshToken == null || refreshToken.isEmpty) {
          if (!completer.isCompleted) {
            completer.completeError(Exception('Steam не вернул токен сессии.'));
          }
          return;
        }
        if (rememberSession && accountName != null && accountName.isNotEmpty) {
          await _mobileStorage.write(
            key: _mobileCredentialUsernameKey,
            value: accountName,
          );
          await _mobileStorage.write(
            key: _mobileCredentialTokenKey,
            value: refreshToken,
          );
        }
        if (pendingSteamId != null && pendingSteamId!.isNotEmpty) {
          steamId = pendingSteamId;
          token = rememberSession ? refreshToken : null;
          authMethod = 'credentials';
          if (!completer.isCompleted) {
            completer.complete(pendingSteamId!);
          }
        }
        return;
      }

      if (type == 'authenticated') {
        final receivedSteamId = event['steamId'] as String? ?? pendingSteamId;
        if (receivedSteamId == null || receivedSteamId.isEmpty) {
          if (!completer.isCompleted) {
            completer.completeError(Exception('Steam не вернул идентификатор аккаунта.'));
          }
          return;
        }
        authenticated = true;
        steamId = receivedSteamId;
        authMethod = 'credentials';
        if (rememberSession) {
          await _mobileStorage.write(
            key: _mobileSteamIdKey,
            value: receivedSteamId,
          );
          await _mobileStorage.delete(key: _mobileTokenKey);
        } else {
          token = null;
          await _clearAndroidCredentialSession();
          await _mobileStorage.delete(key: _mobileSteamIdKey);
        }
        if (!completer.isCompleted) completer.complete(receivedSteamId);
        return;
      }

      if (type == 'error' && !completer.isCompleted) {
        completer.completeError(Exception(
          event['message'] as String? ?? 'Не удалось войти в Steam.',
        ));
        return;
      }

      if (type == 'disconnected' && !completer.isCompleted) {
        completer.completeError(Exception(
          event['message'] as String? ?? 'Соединение со Steam было прервано.',
        ));
      }
    }

    _androidSteamEventsSubscription =
        _androidSteamAuthEvents.receiveBroadcastStream().listen(
      (rawEvent) {
        eventQueue = eventQueue.then((_) => processEvent(rawEvent)).catchError(
          (Object error, StackTrace stackTrace) {
            if (!completer.isCompleted) completer.completeError(error, stackTrace);
          },
        );
      },
      onError: (Object error) {
        if (!completer.isCompleted) {
          completer.completeError(
            Exception('Не удалось получить состояние авторизации Steam.'),
          );
        }
      },
      onDone: () {
        unawaited(eventQueue.whenComplete(() {
          if (!completer.isCompleted) {
            completer.completeError(
              Exception('Канал авторизации Steam завершился неожиданно.'),
            );
          }
        }));
      },
    );

    try {
      final startError =
          await _androidSteamAuthChannel.invokeMethod<String>(method, arguments);
      if (startError != null && startError.isNotEmpty) {
        throw Exception(startError);
      }
      return await completer.future.timeout(const Duration(minutes: 9));
    } on TimeoutException {
      try {
        await _androidSteamAuthChannel.invokeMethod<void>('stop');
      } catch (_) {}
      throw Exception('Истекло время ожидания входа в Steam. Попробуйте ещё раз.');
    } finally {
      await _androidSteamEventsSubscription?.cancel();
      _androidSteamEventsSubscription = null;
    }
  }

  bool _isValidMobileToken(String value, String expectedSteamId) {
    final parts = value.split('.');
    if (parts.length != 3) return false;
    try {
      final payloadBytes = base64Url.decode(base64Url.normalize(parts[1]));
      final payload = jsonDecode(utf8.decode(payloadBytes)) as Map<String, dynamic>;
      final subject = payload['sub'];
      final issuer = payload['iss'];
      final expiry = payload['exp'];
      if (subject != expectedSteamId || issuer != 'chronix-auth' || expiry is! num) {
        return false;
      }
      final nowSeconds = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      return expiry.toInt() > nowSeconds + 30;
    } catch (_) {
      return false;
    }
  }

  /// Returns the helper only after verifying it against the build-pinned SHA-256.
  Future<File> verifiedSteamHelper() => _requireVerifiedSteamHelper();

  /// Farming by Steam presence requires the direct SteamKit2 refresh-token session.
  /// OpenID proves identity but does not provide a Steam CM access token.
  Future<bool> hasRememberedCredentialSession(String expectedSteamId) async {
    if (expectedSteamId.isEmpty) return false;
    if (Platform.isAndroid) {
      final username = await _mobileStorage.read(key: _mobileCredentialUsernameKey);
      final refreshToken = await _mobileStorage.read(key: _mobileCredentialTokenKey);
      return username != null && username.isNotEmpty &&
          refreshToken != null && refreshToken.isNotEmpty;
    }
    if (!Platform.isWindows) return false;
    final session = await _runSteamHelper('get-session');
    return session['status'] == 'success' && session['steamId'] == expectedSteamId;
  }

  /// Re-establishes the native Android Steam CM session after emergency stop.
  /// The refresh token stays in Android secure storage and is never exposed to Flutter UI.
  Future<void> ensureAndroidCredentialConnection({
    void Function(String message)? onStatus,
  }) async {
    if (!Platform.isAndroid) {
      return;
    }

    final connected =
        await _androidSteamAuthChannel.invokeMethod<bool>('isLoggedIn') ?? false;
    if (connected || await _waitForAndroidSteamLoginIfRunning()) {
      authMethod = 'credentials';
      return;
    }

    final previousAttemptStillRunning =
        await _androidSteamAuthChannel.invokeMethod<bool>('isRunning') ?? false;
    if (previousAttemptStillRunning) {
      await _androidSteamAuthChannel.invokeMethod<void>('stop');
    }

    final username = await _mobileStorage.read(key: _mobileCredentialUsernameKey);
    final refreshToken = await _mobileStorage.read(key: _mobileCredentialTokenKey);
    if (username == null || username.isEmpty ||
        refreshToken == null || refreshToken.isEmpty) {
      throw StateError(
        'Не найдена сохранённая сессия Steam. Войди по логину и включи запоминание сессии.',
      );
    }

    final restoredSteamId = await _runAndroidSteamAuth(
      method: 'startWithToken',
      arguments: {'username': username, 'refreshToken': refreshToken},
      rememberSession: true,
      requestGuardCode: ({required codeType, required email, required previousCodeWasIncorrect}) async => null,
      onStatus: onStatus ?? (_) {},
    );

    steamId = restoredSteamId;
    token = refreshToken;
    authMethod = 'credentials';
    await _mobileStorage.write(key: _mobileSteamIdKey, value: restoredSteamId);
  }

  File get _steamHelperFile {
    final executableDirectory = File(Platform.resolvedExecutable).parent;
    return File('${executableDirectory.path}${Platform.pathSeparator}steam-auth'
        '${Platform.pathSeparator}Chronix.SteamAuth.exe');
  }

  Future<File> _requireVerifiedSteamHelper() async {
    if (!Platform.isWindows) {
      throw StateError('Локальная авторизация Steam доступна только в Windows-версии Chronix.');
    }

    final helper = _steamHelperFile;
    if (!await helper.exists()) {
      throw StateError(
        'Не найден компонент steam-auth. Скачай полный архив Chronix и распакуй всю папку.',
      );
    }

    final expected = _expectedHelperSha256.trim().toLowerCase();
    if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(expected)) {
      throw StateError(
        'Невозможно проверить подлинность компонента авторизации Chronix. ' 
        'Установи официальную сборку из GitHub Releases.',
      );
    }

    final actual = (await sha256.bind(helper.openRead()).first).toString();
    if (!_constantTimeHexEquals(actual, expected)) {
      throw StateError(
        'Проверка безопасности не пройдена: компонент авторизации изменён. ' 
        'Не вводи пароль и скачай Chronix заново из официального GitHub Releases.',
      );
    }

    return helper;
  }

  bool _constantTimeHexEquals(String left, String right) {
    if (left.length != right.length) return false;
    var difference = 0;
    for (var index = 0; index < left.length; index++) {
      difference |= left.codeUnitAt(index) ^ right.codeUnitAt(index);
    }
    return difference == 0;
  }

  Future<Map<String, dynamic>> _runSteamHelper(String command) async {
    if (!Platform.isWindows) return <String, dynamic>{'status': 'none'};
    final helper = await _requireVerifiedSteamHelper();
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
    final helper = await _requireVerifiedSteamHelper();
    final process = await Process.start(helper.path, [command], runInShell: false);
    final stdoutFuture = process.stdout.transform(utf8.decoder).join();
    final stderrSubscription = process.stderr.listen((_) {});
    try {
      process.stdin.writeln(jsonEncode(input));
      await process.stdin.flush();
      await process.stdin.close();

      final stdout = await stdoutFuture.timeout(const Duration(seconds: 8));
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
    } finally {
      await stderrSubscription.cancel();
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
