import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import 'models/game_entry.dart';
import 'services/auth_service.dart';
import 'services/game_launcher.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const ChronixApp());
}

class ChronixApp extends StatelessWidget {
  const ChronixApp({super.key});

  static const accent = Color(0xFF9B7BFF);
  static const background = Color(0xFF090B13);

  @override
  Widget build(BuildContext context) {
    final scheme = ColorScheme.fromSeed(
      seedColor: accent,
      brightness: Brightness.dark,
      surface: const Color(0xFF171B2A),
    );

    return MaterialApp(
      title: 'Chronix',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: scheme,
        scaffoldBackgroundColor: background,
        cardTheme: CardThemeData(
          color: const Color(0xFF121726),
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
            side: const BorderSide(color: Color(0xFF252D42)),
          ),
        ),
        inputDecorationTheme: InputDecorationTheme(
          filled: true,
          fillColor: const Color(0xFF0C1120),
          hintStyle: const TextStyle(color: Color(0xFF727C94)),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(13),
            borderSide: const BorderSide(color: Color(0xFF2A334B)),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(13),
            borderSide: const BorderSide(color: Color(0xFF2A334B)),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(13),
            borderSide: const BorderSide(color: accent, width: 1.4),
          ),
        ),
      ),
      home: const ChronixHomePage(),
    );
  }
}

class ChronixHomePage extends StatefulWidget {
  const ChronixHomePage({super.key});

  @override
  State<ChronixHomePage> createState() => _ChronixHomePageState();
}

class _ChronixHomePageState extends State<ChronixHomePage> {
  static const String _authBaseUrl = String.fromEnvironment(
    'CHRONIX_AUTH_BASE_URL',
    defaultValue: '',
  );

  static const String _languageKey = 'chronix.language';
  static const String _selectedGameKey = 'chronix.selected_app_id';
  static const String _activeGamesKey = 'chronix.active_app_ids';
  static const String _legacyActiveGameKey = 'chronix.active_app_id';

  final AuthService _auth = AuthService();
  final TextEditingController _appIdController = TextEditingController();
  final TextEditingController _steamUsernameController = TextEditingController();
  final TextEditingController _steamPasswordController = TextEditingController();

  List<GameEntry> _games = [];
  String? _steamId;
  String? _selectedAppId;
  final Set<String> _activeAppIds = <String>{};
  String? _message;
  bool _messageIsError = false;
  bool _loading = true;
  bool _busy = false;
  bool _rememberSteamSession = false;
  bool _showSteamPassword = false;
  String _language = 'ru';

  bool get _isEnglish => _language == 'en';

  String _tr(String russian, String english) => _isEnglish ? english : russian;

  @override
  void initState() {
    super.initState();
    _restore();
  }

  @override
  void dispose() {
    _appIdController.dispose();
    _steamUsernameController.dispose();
    _steamPasswordController.dispose();
    _auth.dispose();
    super.dispose();
  }

  Future<void> _restore() async {
    try {
      final preferences = await SharedPreferences.getInstance();
      await preferences.remove('apiBaseUrl');

      final savedLanguage = preferences.getString(_languageKey);
      if (savedLanguage == 'ru' || savedLanguage == 'en') {
        _language = savedLanguage!;
      }

      final savedGames = preferences.getString('games') ?? '[]';
      try {
        final decoded = jsonDecode(savedGames) as List<dynamic>;
        _games = decoded
            .map((item) => GameEntry.fromJson(item as Map<String, dynamic>))
            .toList();
      } catch (_) {
        _games = [];
        await preferences.remove('games');
      }

      _selectedAppId = preferences.getString(_selectedGameKey);

      if (_selectedAppId == null ||
          !_games.any((game) => game.appId == _selectedAppId)) {
        _selectedAppId = _games.isEmpty ? null : _games.first.appId;
      }

      // Migrate the previous single-active-game preference, then verify the
      // corresponding process is still alive before showing it as active.
      final savedActiveGames = preferences.getString(_activeGamesKey);
      final candidates = <String>{};
      if (savedActiveGames != null) {
        try {
          candidates.addAll((jsonDecode(savedActiveGames) as List<dynamic>).whereType<String>());
        } catch (_) {
          await preferences.remove(_activeGamesKey);
        }
      } else {
        final legacyActive = preferences.getString(_legacyActiveGameKey);
        if (legacyActive != null) candidates.add(legacyActive);
      }
      for (final appId in candidates) {
        if (_games.any((game) => game.appId == appId)) {
          try {
            if (await GameLauncher.isRunningLocal(appId)) _activeAppIds.add(appId);
          } catch (_) {
            // A process-query failure should not make startup fail.
          }
        }
      }
      await preferences.remove(_legacyActiveGameKey);
      await _persistActiveGames();

      await _auth.restoreSession();
      _steamId = _auth.steamId;
    } catch (error) {
      _setMessage(
        _tr('Не удалось загрузить настройки: $error', 'Could not load settings: $error'),
        isError: true,
      );
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _saveGames() async {
    final preferences = await SharedPreferences.getInstance();
    await preferences.setString(
      'games',
      jsonEncode(_games.map((game) => game.toJson()).toList()),
    );
  }

  Future<void> _persistActiveGames() async {
    final preferences = await SharedPreferences.getInstance();
    final ids = _activeAppIds.toList()..sort();
    await preferences.setString(_activeGamesKey, jsonEncode(ids));
  }

  Future<void> _setLanguage(String language) async {
    if (language != 'ru' && language != 'en') return;
    setState(() => _language = language);
    final preferences = await SharedPreferences.getInstance();
    await preferences.setString(_languageKey, language);
  }

  Future<void> _signIn() async {
    FocusScope.of(context).unfocus();
    final server = _authBaseUrl.trim();
    if (server.isEmpty) {
      _setMessage(
        _tr(
          'Вход пока не настроен. Разработчику нужно подключить HTTPS-сервис авторизации в GitHub Actions.',
          'Sign-in is not configured yet. The developer must set up the HTTPS authentication service in GitHub Actions.',
        ),
        isError: true,
      );
      return;
    }

    setState(() {
      _busy = true;
      _message = null;
    });

    // Steam controls whether Steam Guard is required. Chronix displays this
    // waiting dialog while the official Steam sign-in flow is in progress.
    unawaited(
      showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) => AlertDialog(
          backgroundColor: const Color(0xFF171B2A),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox(height: 8),
              const CircularProgressIndicator(color: ChronixApp.accent),
              const SizedBox(height: 22),
              Text(
                _tr(
                  'Ожидание подтверждения входа на стороне Steam',
                  'Waiting for sign-in confirmation from Steam',
                ),
                textAlign: TextAlign.center,
                style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16),
              ),
              const SizedBox(height: 10),
              Text(
                _tr(
                  'Заверши авторизацию на официальном сайте Steam. Chronix получит только подтверждённый SteamID.',
                  'Complete sign-in on the official Steam website. Chronix receives only the verified SteamID.',
                ),
                textAlign: TextAlign.center,
                style: const TextStyle(color: Color(0xFFA7B0C4), height: 1.5, fontSize: 12),
              ),
            ],
          ),
        ),
      ),
    );

    // Let Flutter render the dialog before the browser opens.
    await Future<void>.delayed(const Duration(milliseconds: 120));
    try {
      final steamId = await _auth.signIn(server);
      if (!mounted) return;
      setState(() {
        _steamId = steamId;
        _message = _tr('Аккаунт Steam успешно подключён.', 'Steam account connected successfully.');
        _messageIsError = false;
      });
    } catch (error) {
      _setMessage(_cleanError(error), isError: true);
    } finally {
      if (mounted) {
        final navigator = Navigator.of(context, rootNavigator: true);
        if (navigator.canPop()) navigator.pop();
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _signInByLogin() async {
    FocusScope.of(context).unfocus();
    final username = _steamUsernameController.text.trim();
    var password = _steamPasswordController.text;
    if (username.isEmpty || password.isEmpty) {
      _setMessage(
        _tr('Введи логин и пароль Steam.', 'Enter your Steam username and password.'),
        isError: true,
      );
      return;
    }

    setState(() {
      _busy = true;
      _message = null;
      _showSteamPassword = false;
    });

    final authProgress = ValueNotifier<String>(
      _tr('Подключение к Steam', 'Connecting to Steam'),
    );
    unawaited(
      showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) => AlertDialog(
          backgroundColor: const Color(0xFF171B2A),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox(height: 8),
              const CircularProgressIndicator(color: ChronixApp.accent),
              const SizedBox(height: 22),
              ValueListenableBuilder<String>(
                valueListenable: authProgress,
                builder: (context, progress, child) => Text(
                  progress,
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16),
                ),
              ),
              const SizedBox(height: 10),
              Text(
                _tr(
                  'Если Steam Guard запросит подтверждение, открой Steam Mobile и одобри вход. Если потребуется код, Chronix покажет отдельное окно.',
                  'If Steam Guard requests approval, open Steam Mobile and approve the sign-in. If a code is required, Chronix will show a separate dialog.',
                ),
                textAlign: TextAlign.center,
                style: const TextStyle(color: Color(0xFFA7B0C4), height: 1.5, fontSize: 12),
              ),
            ],
          ),
        ),
      ),
    );

    await Future<void>.delayed(const Duration(milliseconds: 120));
    try {
      final signInOperation = _auth.signInWithCredentials(
        username: username,
        password: password,
        rememberSession: _rememberSteamSession,
        onStatus: (message) {
          if (!mounted) return;
          if (message.toLowerCase().contains('steam mobile')) {
            authProgress.value = _tr(
              'Ожидание подтверждения входа через Steam Guard',
              'Waiting for Steam Guard sign-in approval',
            );
          } else if (message.toLowerCase().contains('запрос входа отправлен')) {
            authProgress.value = _tr('Ожидание ответа Steam', 'Waiting for Steam response');
          } else {
            authProgress.value = _tr('Подключение к Steam', 'Connecting to Steam');
          }
        },
        requestGuardCode: ({
          required String codeType,
          required String email,
          required bool previousCodeWasIncorrect,
        }) => _requestSteamGuardCode(
          codeType: codeType,
          email: email,
          previousCodeWasIncorrect: previousCodeWasIncorrect,
        ),
      );
      // Remove the UI/controller copies as soon as the local helper has been
      // handed the credential request. The helper still needs its own copy
      // until SteamKit2 finishes the credential submission.
      password = '';
      _steamPasswordController.clear();
      final steamId = await signInOperation;
      if (!mounted) return;
      setState(() {
        _steamId = steamId;
        _message = _rememberSteamSession
            ? _tr('Вход выполнен. Сессия сохранена на этом устройстве.', 'Signed in. The session was saved on this device.')
            : _tr('Вход выполнен. Сессия не будет сохранена после закрытия Chronix.', 'Signed in. The session will not be kept after Chronix closes.');
        _messageIsError = false;
      });
    } catch (error) {
      _steamPasswordController.clear();
      _setMessage(_cleanError(error), isError: true);
    } finally {
      authProgress.dispose();
      if (mounted) {
        final navigator = Navigator.of(context, rootNavigator: true);
        if (navigator.canPop()) navigator.pop();
        setState(() => _busy = false);
      }
    }
  }

  Future<String?> _requestSteamGuardCode({
    required String codeType,
    required String email,
    required bool previousCodeWasIncorrect,
  }) async {
    final controller = TextEditingController();
    final isEmail = codeType == 'email';
    final result = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: const Color(0xFF171B2A),
        title: Text(_tr('Подтверждение Steam Guard', 'Steam Guard verification')),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              previousCodeWasIncorrect
                  ? _tr('Предыдущий код не подошёл. Введи новый код.', 'The previous code was incorrect. Enter a new code.')
                  : isEmail
                      ? _tr('Введи код из письма Steam${email.isEmpty ? '' : ' ($email)'}.', 'Enter the code from the Steam email${email.isEmpty ? '' : ' ($email)'}.')
                      : _tr('Введи код из приложения Steam Mobile.', 'Enter the code from the Steam Mobile app.'),
              style: const TextStyle(color: Color(0xFFA7B0C4), height: 1.45),
            ),
            const SizedBox(height: 14),
            TextField(
              controller: controller,
              autofocus: true,
              maxLength: 12,
              enableSuggestions: false,
              autocorrect: false,
              enableIMEPersonalizedLearning: false,
              textCapitalization: TextCapitalization.characters,
              decoration: InputDecoration(
                labelText: _tr('Код Steam Guard', 'Steam Guard code'),
                counterText: '',
              ),
              onSubmitted: (value) => Navigator.of(dialogContext).pop(value.trim()),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: Text(_tr('Отмена', 'Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(controller.text.trim()),
            child: Text(_tr('Подтвердить', 'Submit')),
          ),
        ],
      ),
    );
    controller.dispose();
    return result;
  }

  Future<void> _signOut() async {
    setState(() => _busy = true);
    try {
      await _auth.signOut();
      if (!mounted) return;
      setState(() {
        _steamId = null;
        _message = _tr('Вы вышли из аккаунта Steam.', 'You signed out of Steam.');
        _messageIsError = false;
      });
    } catch (error) {
      _setMessage(
        _tr('Не удалось выйти из аккаунта: $error', 'Could not sign out: $error'),
        isError: true,
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _addGame() async {
    final appId = _appIdController.text.trim();
    if (!RegExp(r'^\d{1,12}$').hasMatch(appId)) {
      _setMessage(
        _tr('AppID должен содержать от 1 до 12 цифр.', 'AppID must contain 1 to 12 digits.'),
        isError: true,
      );
      return;
    }
    if (_games.any((game) => game.appId == appId)) {
      _setMessage(
        _tr('Игра с AppID $appId уже добавлена.', 'AppID $appId is already in your list.'),
        isError: true,
      );
      return;
    }

    setState(() {
      _games = [..._games, GameEntry(appId: appId)];
      _selectedAppId ??= appId;
      _appIdController.clear();
      _message = _tr('Игра $appId добавлена в список.', 'Game $appId was added.');
      _messageIsError = false;
    });
    await _saveGames();
    final preferences = await SharedPreferences.getInstance();
    if (_selectedAppId != null) {
      await preferences.setString(_selectedGameKey, _selectedAppId!);
    }
  }

  Future<void> _removeGame(String appId) async {
    if (_activeAppIds.contains(appId)) return;
    setState(() {
      _games = _games.where((game) => game.appId != appId).toList();
      if (_selectedAppId == appId) {
        _selectedAppId = _games.isEmpty ? null : _games.first.appId;
      }
      _message = _tr('Игра $appId удалена из списка.', 'Game $appId was removed.');
      _messageIsError = false;
    });
    await _saveGames();
    final preferences = await SharedPreferences.getInstance();
    if (_selectedAppId == null) {
      await preferences.remove(_selectedGameKey);
    } else {
      await preferences.setString(_selectedGameKey, _selectedAppId!);
    }
  }

  Future<void> _selectGame(String appId) async {
    if (_busy) return;
    setState(() => _selectedAppId = appId);
    final preferences = await SharedPreferences.getInstance();
    await preferences.setString(_selectedGameKey, appId);
  }

  Future<void> _startGame(String appId) async {
    if (_activeAppIds.contains(appId)) return;
    await GameLauncher.launchLocal(appId);
    _activeAppIds.add(appId);
    await _persistActiveGames();
    if (mounted) setState(() {});
  }

  Future<bool> _stopGame(String appId) async {
    if (!_activeAppIds.contains(appId)) return false;
    final stopped = await GameLauncher.stopLocal(appId);
    _activeAppIds.remove(appId);
    await _persistActiveGames();
    if (mounted) setState(() {});
    return stopped;
  }

  Future<void> _toggleFarming() async {
    if (_busy) return;
    final appId = _selectedAppId;
    if (appId == null) {
      _setMessage(_tr('Сначала добавь и выбери игру.', 'Add and select a game first.'), isError: true);
      return;
    }
    setState(() { _busy = true; _message = null; });
    try {
      if (_activeAppIds.contains(appId)) {
        final stopped = await _stopGame(appId);
        _setMessage(
          stopped
              ? _tr('Игра AppID $appId остановлена.', 'Game AppID $appId was stopped.')
              : _tr('Процесс игры уже не запущен.', 'The game process is no longer running.'),
          isError: false,
        );
      } else {
        await _startGame(appId);
        _setMessage(
          _tr('Команда запуска AppID $appId отправлена Steam.', 'Launch command for AppID $appId was sent to Steam.'),
          isError: false,
        );
      }
    } catch (error) {
      _setMessage(_cleanError(error), isError: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _startAllGames() async {
    if (_busy || _games.isEmpty) return;
    setState(() { _busy = true; _message = null; });
    var started = 0;
    final failures = <String>[];
    try {
      final alreadyActive = _activeAppIds.length;
      for (final game in _games) {
        if (_activeAppIds.contains(game.appId)) continue;
        try {
          await _startGame(game.appId);
          started++;
          await Future<void>.delayed(const Duration(milliseconds: 650));
        } catch (error) {
          failures.add('${game.appId}: ${_cleanError(error)}');
        }
      }
      final summary = _tr(
        'Отправлено команд запуска: $started. Уже запущено: $alreadyActive.',
        'Launch commands sent: $started. Already active: $alreadyActive.',
      );
      _setMessage(failures.isEmpty ? summary : '$summary ${failures.join(' | ')}', isError: failures.isNotEmpty);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _stopAllGames() async {
    if (_busy || _activeAppIds.isEmpty) return;
    setState(() { _busy = true; _message = null; });
    var processed = 0;
    final failures = <String>[];
    try {
      for (final appId in _activeAppIds.toList()) {
        try {
          await _stopGame(appId);
          processed++;
        } catch (error) {
          failures.add('$appId: ${_cleanError(error)}');
        }
      }
      final summary = _tr('Обработано игр: $processed.', 'Games processed: $processed.');
      _setMessage(failures.isEmpty ? summary : '$summary ${failures.join(' | ')}', isError: failures.isNotEmpty);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _editGameName(GameEntry game) async {
    final controller = TextEditingController(text: game.customName ?? '');
    final result = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(_tr('Название игры', 'Game display name')),
        content: TextField(
          controller: controller,
          autofocus: true,
          maxLength: 48,
          decoration: InputDecoration(
            labelText: _tr('Пользовательское название', 'Custom name'),
            hintText: _tr('Например: CS2 основной аккаунт', 'For example: CS2 main account'),
          ),
          onSubmitted: (value) => Navigator.of(dialogContext).pop(value),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(dialogContext).pop(''), child: Text(_tr('Сбросить', 'Reset'))),
          TextButton(onPressed: () => Navigator.of(dialogContext).pop(), child: Text(_tr('Отмена', 'Cancel'))),
          FilledButton(onPressed: () => Navigator.of(dialogContext).pop(controller.text), child: Text(_tr('Сохранить', 'Save'))),
        ],
      ),
    );
    controller.dispose();
    if (result == null) return;
    final trimmed = result.trim();
    setState(() {
      _games = _games.map((entry) => entry.appId == game.appId
          ? GameEntry(appId: entry.appId, customName: trimmed.isEmpty ? null : trimmed)
          : entry).toList();
      _message = _tr('Название игры обновлено.', 'Game name updated.');
      _messageIsError = false;
    });
    await _saveGames();
  }

  void _setMessage(String message, {required bool isError}) {
    if (!mounted) return;
    setState(() {
      _message = message;
      _messageIsError = isError;
    });
  }

  Future<void> _openDonationPage() async {
    final uri = Uri.parse('https://dalink.to/whygrogu');
    try {
      final opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
      if (!opened && mounted) {
        _setMessage(
          _tr('Не удалось открыть страницу поддержки.', 'Could not open the support page.'),
          isError: true,
        );
      }
    } catch (_) {
      if (mounted) {
        _setMessage(
          _tr('Не удалось открыть страницу поддержки.', 'Could not open the support page.'),
          isError: true,
        );
      }
    }
  }

  String _cleanError(Object error) {
    final value = error
        .toString()
        .replaceFirst('Exception: ', '')
        .replaceFirst('Bad state: ', '');
    if (!_isEnglish) return value;

    const translations = <String, String>{
      'Не удалось начать вход.': 'Could not start sign-in.',
      'Сервер авторизации вернул неполный ответ.': 'The authentication server returned an incomplete response.',
      'Не удалось открыть страницу входа Steam.': 'Could not open the Steam sign-in page.',
      'Запрос входа истёк. Попробуйте ещё раз.': 'The sign-in request expired. Please try again.',
      'Ошибка проверки входа.': 'An error occurred while checking sign-in.',
      'Steam не подтвердил вход. Повторите попытку.': 'Steam did not confirm the sign-in. Please try again.',
      'Сервер не вернул данные авторизации.': 'The server did not return authentication data.',
      'Время ожидания входа истекло. Попробуйте ещё раз.': 'Sign-in timed out. Please try again.',
      'Укажите корректный HTTPS-адрес сервера авторизации.': 'A valid HTTPS authentication server URL is required.',
      'Для сервера авторизации требуется HTTPS.': 'The authentication server must use HTTPS.',
      'Введи логин и пароль Steam.': 'Enter your Steam username and password.',
      'Ввод кода Steam Guard отменён.': 'Steam Guard code entry was cancelled.',
      'Неверный логин или пароль Steam.': 'Incorrect Steam username or password.',
      'Steam временно ограничил попытки входа. Попробуй позже.': 'Steam temporarily limited sign-in attempts. Try again later.',
      'Сервис авторизации Steam временно недоступен.': 'Steam authentication is temporarily unavailable.',
      'Steam требует подтверждение Steam Guard.': 'Steam requires Steam Guard verification.',
      'Время ожидания Steam истекло. Попробуй войти ещё раз.': 'Steam sign-in timed out. Please try again.',
      'Не удалось войти в Steam. Проверь подключение, логин, пароль и подтверждение Steam Guard.': 'Could not sign in to Steam. Check your connection, username, password and Steam Guard approval.',
      'Не найден компонент steam-auth. Скачай полный архив Chronix и распакуй всю папку, не только chronix.exe.': 'The steam-auth component was not found. Extract the complete Chronix folder, not only chronix.exe.',
      'Не удалось найти установленную игру в библиотеках Steam.': 'Could not find the installed game in Steam libraries.',
      'Не удалось определить путь к Steam.': 'Could not locate the Steam installation.',
      'Не удалось закрыть процесс игры через Windows.': 'Windows could not stop the game process.',
      'Не удалось определить папку игры в библиотеках Steam. Проверь установку игры и путь к библиотеке Steam.': 'Could not locate the game folder in Steam libraries. Check the game installation and Steam library path.',
      'Не удалось передать команду запуска клиенту Steam. Установи Steam и запусти его перед повторной попыткой.': 'Could not send the launch command to Steam. Install and start Steam, then try again.',
    };
    for (final entry in translations.entries) {
      if (value.contains(entry.key)) return value.replaceFirst(entry.key, entry.value);
    }
    if (value.startsWith('AppID')) return value;
    return value;
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }

    return Scaffold(
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        titleSpacing: 22,
        title: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(9),
              child: Image.asset(
                'assets/chronix_icon.png',
                width: 35,
                height: 35,
                fit: BoxFit.cover,
                filterQuality: FilterQuality.medium,
              ),
            ),
            const SizedBox(width: 11),
            const Text('Chronix', style: TextStyle(fontWeight: FontWeight.w800)),
            const SizedBox(width: 9),
            const Text(
              'WINDOWS',
              style: TextStyle(
                fontSize: 9,
                letterSpacing: 1.5,
                color: Color(0xFF8F98AE),
                fontWeight: FontWeight.w800,
              ),
            ),
          ],
        ),
        actions: [
          PopupMenuButton<String>(
            tooltip: _tr('Язык', 'Language'),
            initialValue: _language,
            onSelected: _setLanguage,
            itemBuilder: (context) => const [
              PopupMenuItem(value: 'ru', child: Text('Русский')),
              PopupMenuItem(value: 'en', child: Text('English')),
            ],
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Center(
                child: Row(
                  children: [
                    const Icon(Icons.language_rounded, size: 18),
                    const SizedBox(width: 5),
                    Text(_language.toUpperCase(), style: const TextStyle(fontWeight: FontWeight.w800)),
                  ],
                ),
              ),
            ),
          ),
          if (_steamId != null)
            IconButton(
              tooltip: _tr('Выйти из Steam', 'Sign out of Steam'),
              onPressed: _busy ? null : _signOut,
              icon: const Icon(Icons.logout_rounded),
            ),
          const SizedBox(width: 10),
        ],
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 900),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(22, 14, 22, 38),
            children: [
              _buildHero(),
              if (_message != null) ...[
                const SizedBox(height: 16),
                _buildMessage(),
              ],
              const SizedBox(height: 18),
              if (_steamId == null)
                _buildLoginCard()
              else ...[
                _buildAccountCard(),
                const SizedBox(height: 16),
                _buildLibraryCard(),
              ],
              const SizedBox(height: 24),
              Center(
                child: Text(
                  'CHRONIX  •  STEAM GAME LAUNCHER',
                  style: const TextStyle(
                    color: Color(0xFF68728A),
                    fontSize: 10,
                    letterSpacing: 1.7,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildHero() {
    return Container(
      padding: const EdgeInsets.fromLTRB(26, 27, 26, 27),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(24),
        gradient: const LinearGradient(
          colors: [Color(0xFF2D2450), Color(0xFF191B31), Color(0xFF111827)],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        border: Border.all(color: const Color(0xFF4A3B75)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
            decoration: BoxDecoration(
              color: const Color(0xFF9B7BFF).withValues(alpha: .16),
              borderRadius: BorderRadius.circular(30),
            ),
            child: const Text(
              'STEAM SESSION LAUNCHER',
              style: TextStyle(
                color: Color(0xFFD1C4FF),
                fontSize: 10,
                letterSpacing: 1.4,
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
          const SizedBox(height: 17),
          Text(
            _tr(
              'При входе по логину пароль обрабатывается локальным компонентом Chronix и отправляется напрямую Steam в зашифрованном виде. При входе через Steam авторизация проходит на официальном сайте. Chronix не отправляет ваши пароль и Steam-сессию на сервер разработчика. Программа только передаёт Steam команду запуска игры и не вмешивается в игровой процесс. Исходный код открыт на GitHub, приложение бесплатно. Сам по себе запуск игры через Steam не является использованием читов, однако мы не можем гарантировать решения VAC или правил отдельных игр.',
              'For username sign-in, the password is handled by a local Chronix component and sent directly to Steam in encrypted form. For Steam sign-in, authentication takes place on the official Steam website. Chronix does not send your password or Steam session to the developer server. The app only asks Steam to launch a game and does not interfere with gameplay. The source code is open on GitHub and the app is free. Launching a game through Steam is not, by itself, cheating, but we cannot guarantee decisions made by VAC or individual games.',
            ),
            style: const TextStyle(color: Color(0xFFADB5C7), height: 1.55, fontSize: 13),
          ),
          const SizedBox(height: 17),
          OutlinedButton.icon(
            onPressed: _openDonationPage,
            icon: const Icon(Icons.volunteer_activism_rounded, size: 18),
            label: Text(_tr('Поддержать разработчика', 'Support the developer')),
            style: OutlinedButton.styleFrom(
              foregroundColor: const Color(0xFFE0D7FF),
              side: const BorderSide(color: Color(0xFF66528F)),
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMessage() {
    final color = _messageIsError ? const Color(0xFFFF8C9B) : const Color(0xFF8FE0B6);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: .09),
        borderRadius: BorderRadius.circular(13),
        border: Border.all(color: color.withValues(alpha: .28)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            _messageIsError ? Icons.error_outline_rounded : Icons.check_circle_outline_rounded,
            color: color,
            size: 19,
          ),
          const SizedBox(width: 9),
          Expanded(child: Text(_message!, style: TextStyle(color: color, fontSize: 12, height: 1.45))),
          IconButton(
            tooltip: _tr('Закрыть сообщение', 'Dismiss message'),
            visualDensity: VisualDensity.compact,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 24, minHeight: 24),
            onPressed: () => setState(() => _message = null),
            icon: Icon(Icons.close, color: color, size: 16),
          ),
        ],
      ),
    );
  }

  Widget _buildLoginCard() {
    final authConfigured = _authBaseUrl.trim().isNotEmpty;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(22),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _sectionTitle(Icons.lock_outline_rounded, _tr('Вход в Steam', 'Sign in to Steam')),
            const SizedBox(height: 9),
            Text(
              _tr(
                'Выбери удобный способ входа. Пароль при входе по логину обрабатывается локальным компонентом Chronix и не отправляется на сервер разработчика.',
                'Choose your preferred sign-in method. For username sign-in, the password is handled by a local Chronix component and is not sent to the developer server.',
              ),
              style: const TextStyle(color: Color(0xFFA7B0C4), fontSize: 12, height: 1.5),
            ),
            const SizedBox(height: 18),
            Text(_tr('Вход по логину', 'Sign in with username'),
                style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14)),
            const SizedBox(height: 10),
            TextField(
              controller: _steamUsernameController,
              enabled: !_busy,
              textInputAction: TextInputAction.next,
              autocorrect: false,
              decoration: InputDecoration(
                labelText: _tr('Логин Steam', 'Steam username'),
                prefixIcon: const Icon(Icons.person_outline_rounded),
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _steamPasswordController,
              enabled: !_busy,
              obscureText: !_showSteamPassword,
              enableSuggestions: false,
              autocorrect: false,
              enableIMEPersonalizedLearning: false,
              textInputAction: TextInputAction.done,
              onSubmitted: (_) => _busy ? null : _signInByLogin(),
              decoration: InputDecoration(
                labelText: _tr('Пароль Steam', 'Steam password'),
                prefixIcon: const Icon(Icons.lock_outline_rounded),
                suffixIcon: IconButton(
                  tooltip: _showSteamPassword
                      ? _tr('Скрыть пароль', 'Hide password')
                      : _tr('Показать пароль', 'Show password'),
                  onPressed: _busy
                      ? null
                      : () => setState(() => _showSteamPassword = !_showSteamPassword),
                  icon: Icon(
                    _showSteamPassword
                        ? Icons.visibility_off_rounded
                        : Icons.visibility_rounded,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 6),
            Row(
              children: [
                Checkbox(
                  value: _rememberSteamSession,
                  onChanged: _busy ? null : (value) => setState(() => _rememberSteamSession = value ?? false),
                  activeColor: ChronixApp.accent,
                ),
                Expanded(
                  child: Text(
                    _tr('Запомнить сессию на этом устройстве', 'Remember this session on this device'),
                    style: const TextStyle(fontSize: 12, color: Color(0xFFC5CCDA)),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: _busy ? null : _signInByLogin,
                icon: _busy
                    ? const SizedBox(width: 17, height: 17, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.login_rounded, size: 19),
                label: Text(_tr('Войти', 'Sign in')),
                style: FilledButton.styleFrom(
                  backgroundColor: ChronixApp.accent,
                  foregroundColor: Colors.white,
                  disabledBackgroundColor: const Color(0xFF343047),
                  disabledForegroundColor: const Color(0xFF9A94AE),
                  padding: const EdgeInsets.symmetric(vertical: 15),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(13)),
                ),
              ),
            ),
            const SizedBox(height: 10),
            Text(
              _tr(
                'Для прямого входа используется сторонняя библиотека SteamKit2. Она не является официальным продуктом Valve. Пароль передаётся непосредственно Steam после шифрования; Chronix не пересылает его на свой сервер.',
                'Direct sign-in uses the third-party SteamKit2 library, which is not an official Valve product. The password is encrypted before being sent directly to Steam; Chronix does not forward it to its server.',
              ),
              style: const TextStyle(color: Color(0xFF7E879C), fontSize: 10.5, height: 1.45),
            ),
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 18),
              child: Divider(color: Color(0xFF252D42)),
            ),
            Text(_tr('Вход через Steam', 'Sign in through Steam'),
                style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14)),
            const SizedBox(height: 8),
            Text(
              _tr(
                'Откроется официальный сайт Steam. После входа Chronix получит подтверждённый SteamID.',
                'The official Steam website will open. After sign-in, Chronix receives the verified SteamID.',
              ),
              style: const TextStyle(color: Color(0xFFA7B0C4), fontSize: 12, height: 1.45),
            ),
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                onPressed: (_busy || !authConfigured) ? null : _signIn,
                icon: const Icon(Icons.open_in_browser_rounded, size: 19),
                label: Text(_tr('Войти через Steam', 'Sign in through Steam')),
                style: OutlinedButton.styleFrom(
                  foregroundColor: const Color(0xFFD8CCFF),
                  side: const BorderSide(color: Color(0xFF55447C)),
                  padding: const EdgeInsets.symmetric(vertical: 15),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(13)),
                ),
              ),
            ),
            if (!authConfigured) ...[
              const SizedBox(height: 9),
              Text(
                _tr(
                  'Вход через сайт пока не настроен. Вход по логину работает отдельно и не требует сайта авторизации.',
                  'Website sign-in has not been configured. Username sign-in works separately and does not require the authentication website.',
                ),
                style: const TextStyle(color: Color(0xFF7E879C), fontSize: 10.5, height: 1.4),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildAccountCard() {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Row(
          children: [
            Container(
              width: 45,
              height: 45,
              decoration: BoxDecoration(
                color: const Color(0xFF75D6A5).withValues(alpha: .12),
                borderRadius: BorderRadius.circular(14),
              ),
              child: const Icon(Icons.verified_user_outlined, color: Color(0xFF75D6A5)),
            ),
            const SizedBox(width: 13),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(_tr('Steam подключён', 'Steam connected'), style: const TextStyle(fontWeight: FontWeight.w700)),
                  const SizedBox(height: 4),
                  Text('SteamID64: $_steamId', style: const TextStyle(color: Color(0xFF9EA8BD), fontSize: 11)),
                ],
              ),
            ),
            const Icon(Icons.check_circle, color: Color(0xFF75D6A5)),
          ],
        ),
      ),
    );
  }

  Widget _buildLibraryCard() {
    final hasActiveGames = _activeAppIds.isNotEmpty;
    final selectedIsActive = _selectedAppId != null && _activeAppIds.contains(_selectedAppId);
    GameEntry? selectedGame;
    for (final game in _games) {
      if (game.appId == _selectedAppId) { selectedGame = game; break; }
    }
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(22),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(child: _sectionTitle(Icons.library_music_outlined, _tr('Мои игры', 'My games'))),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  decoration: BoxDecoration(
                    color: const Color(0xFF9B7BFF).withValues(alpha: .13),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Text('${_games.length} ${_tr('ИГР', 'GAMES')}', style: const TextStyle(color: Color(0xFFC9BAFF), fontSize: 10, fontWeight: FontWeight.w800)),
                ),
              ],
            ),
            const SizedBox(height: 9),
            Text(
              _tr(
                'Добавляй игры по AppID, задавай им свои названия и запускай несколько игр. Выбирай игру в списке, чтобы управлять ей отдельно.',
                'Add games by AppID, give them custom names, and launch multiple games. Select a game to control it individually.',
              ),
              style: const TextStyle(color: Color(0xFFA7B0C4), fontSize: 12, height: 1.5),
            ),
            const SizedBox(height: 17),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _appIdController,
                    keyboardType: TextInputType.number,
                    inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(12)],
                    onSubmitted: (_) => _addGame(),
                    decoration: InputDecoration(hintText: _tr('Steam AppID, например 730', 'Steam AppID, e.g. 730'), prefixIcon: const Icon(Icons.tag_rounded)),
                  ),
                ),
                const SizedBox(width: 10),
                FilledButton.icon(
                  onPressed: _busy ? null : _addGame,
                  icon: const Icon(Icons.add_rounded, size: 19),
                  label: Text(_tr('Добавить', 'Add')),
                  style: FilledButton.styleFrom(backgroundColor: ChronixApp.accent, foregroundColor: Colors.white, padding: const EdgeInsets.symmetric(horizontal: 17, vertical: 17), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(13))),
                ),
              ],
            ),
            const SizedBox(height: 18),
            if (_games.isEmpty)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(vertical: 28, horizontal: 18),
                decoration: BoxDecoration(color: const Color(0xFF0C1120), borderRadius: BorderRadius.circular(15), border: Border.all(color: const Color(0xFF252D42))),
                child: Column(
                  children: [
                    const Icon(Icons.sports_esports_outlined, size: 30, color: Color(0xFF747F98)),
                    const SizedBox(height: 9),
                    Text(_tr('Список пока пуст', 'Your list is empty'), style: const TextStyle(fontWeight: FontWeight.w700)),
                    const SizedBox(height: 4),
                    Text(_tr('Добавь первую игру по её AppID.', 'Add your first game using its AppID.'), style: const TextStyle(color: Color(0xFF828DA4), fontSize: 11)),
                  ],
                ),
              )
            else ...[
              Container(
                padding: const EdgeInsets.all(15),
                decoration: BoxDecoration(
                  color: hasActiveGames ? const Color(0xFF14251F) : const Color(0xFF0C1120),
                  borderRadius: BorderRadius.circular(15),
                  border: Border.all(color: hasActiveGames ? const Color(0xFF2B7655) : const Color(0xFF252D42)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      hasActiveGames
                          ? _tr('Запущено игр: ${_activeAppIds.length}', 'Running games: ${_activeAppIds.length}')
                          : selectedGame == null
                              ? _tr('Выбери игру', 'Select a game')
                              : _tr('Выбрана: ${selectedGame.displayName}', 'Selected: ${selectedGame.displayName}'),
                      style: TextStyle(color: hasActiveGames ? const Color(0xFF8FE0B6) : const Color(0xFFC9BAFF), fontWeight: FontWeight.w800, fontSize: 13),
                    ),
                    if (selectedGame != null) ...[
                      const SizedBox(height: 4),
                      Text('AppID ${selectedGame.appId}', style: const TextStyle(color: Color(0xFF929CB2), fontSize: 11)),
                    ],
                    const SizedBox(height: 12),
                    SizedBox(
                      width: double.infinity,
                      child: FilledButton.icon(
                        onPressed: _busy || _selectedAppId == null ? null : _toggleFarming,
                        icon: _busy
                            ? const SizedBox(width: 17, height: 17, child: CircularProgressIndicator(strokeWidth: 2))
                            : Icon(selectedIsActive ? Icons.stop_rounded : Icons.play_arrow_rounded, size: 21),
                        label: Text(selectedIsActive ? _tr('Стоп', 'Stop') : _tr('Старт', 'Start'), style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
                        style: FilledButton.styleFrom(
                          backgroundColor: selectedIsActive ? const Color(0xFFB84B63) : const Color(0xFF7654D8),
                          foregroundColor: Colors.white,
                          disabledBackgroundColor: const Color(0xFF343047),
                          padding: const EdgeInsets.symmetric(vertical: 15),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                        ),
                      ),
                    ),
                    const SizedBox(height: 9),
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: _busy || _games.every((game) => _activeAppIds.contains(game.appId)) ? null : _startAllGames,
                            icon: const Icon(Icons.play_arrow_rounded, size: 18),
                            label: Text(_tr('Запустить все', 'Start all')),
                          ),
                        ),
                        const SizedBox(width: 9),
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: _busy || _activeAppIds.isEmpty ? null : _stopAllGames,
                            icon: const Icon(Icons.stop_rounded, size: 18),
                            label: Text(_tr('Остановить все', 'Stop all')),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 7),
                    Text(
                      _tr(
                        'Старт/Стоп управляет выбранной игрой. «Запустить все» отправляет Steam команды запуска для всех игр по очереди. Steam остаётся открытым.',
                        'Start/Stop controls the selected game. “Start all” sends launch commands to every game in sequence. Steam stays open.',
                      ),
                      style: const TextStyle(color: Color(0xFF929CB2), fontSize: 11, height: 1.45),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 14),
              for (var index = 0; index < _games.length; index++) ...[
                if (index > 0) const SizedBox(height: 7),
                _gameRow(_games[index]),
              ],
            ],
            const SizedBox(height: 16),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Icon(Icons.info_outline_rounded, color: Color(0xFF929CB2), size: 16),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _tr(
                      'Chronix запускает настоящие игры через Steam. Часы учитываются, пока Steam и игровой процесс действительно работают. Для остановки Chronix использует папку игры; для CS2 (AppID 730) добавлен запасной поиск процессов cs2.exe/csgo.exe.',
                      'Chronix launches real games through Steam. Playtime is counted while Steam and the game process are actually running. Chronix stops games by their install folder; CS2 (AppID 730) also has a fallback lookup for cs2.exe/csgo.exe.',
                    ),
                    style: const TextStyle(color: Color(0xFF929CB2), fontSize: 11, height: 1.45),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _gameRow(GameEntry game) {
    final selected = game.appId == _selectedAppId;
    final active = _activeAppIds.contains(game.appId);
    return Material(
      color: selected ? const Color(0xFF211C39) : const Color(0xFF0C1120),
      borderRadius: BorderRadius.circular(13),
      child: InkWell(
        onTap: _busy ? null : () => _selectGame(game.appId),
        borderRadius: BorderRadius.circular(13),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(13),
            border: Border.all(color: active ? const Color(0xFF2B7655) : selected ? const Color(0xFF8064D8) : const Color(0xFF252D42)),
          ),
          child: Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(color: const Color(0xFF24203A), borderRadius: BorderRadius.circular(11)),
                child: Icon(active ? Icons.equalizer_rounded : Icons.sports_esports_rounded, color: active ? const Color(0xFF8FE0B6) : const Color(0xFFB9A5FF), size: 21),
              ),
              const SizedBox(width: 11),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(game.displayName, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
                    const SizedBox(height: 4),
                    Text(
                      'Steam AppID ${game.appId} · ${active ? _tr('Запущена', 'Running') : selected ? _tr('Выбрана', 'Selected') : _tr('Нажми, чтобы выбрать', 'Click to select')}',
                      style: const TextStyle(color: Color(0xFF929CB2), fontSize: 11),
                    ),
                  ],
                ),
              ),
              if (selected)
                const Icon(Icons.radio_button_checked_rounded, color: Color(0xFFB9A5FF), size: 20)
              else
                const Icon(Icons.radio_button_unchecked_rounded, color: Color(0xFF59647D), size: 20),
              const SizedBox(width: 2),
              IconButton(
                tooltip: _tr('Изменить название', 'Edit custom name'),
                onPressed: _busy ? null : () => _editGameName(game),
                icon: const Icon(Icons.edit_outlined, color: Color(0xFFB9A5FF), size: 19),
              ),
              IconButton(
                tooltip: _tr('Удалить игру', 'Remove game'),
                onPressed: (_busy || active) ? null : () => _removeGame(game.appId),
                icon: const Icon(Icons.delete_outline_rounded, color: Color(0xFF929CB2)),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _sectionTitle(IconData icon, String title) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, color: const Color(0xFFB9A5FF), size: 19),
        const SizedBox(width: 9),
        Text(title, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
      ],
    );
  }
}
