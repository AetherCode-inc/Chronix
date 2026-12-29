import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:window_manager/window_manager.dart';

import 'models/game_entry.dart';
import 'services/app_update_service.dart';
import 'services/auth_service.dart';
import 'services/steam_presence_service.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (Platform.isWindows) {
    await windowManager.ensureInitialized();
    const windowOptions = WindowOptions(
      size: Size(1000, 820),
      minimumSize: Size(820, 650),
      center: true,
      title: 'Chronix',
    );
    windowManager.waitUntilReadyToShow(windowOptions, () async {
      await windowManager.center();
      await windowManager.show();
      await windowManager.focus();
    });
  }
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
  static const MethodChannel _androidBackgroundChannel = MethodChannel('com.chronix/background');
  static const MethodChannel _androidUpdaterChannel = MethodChannel('com.chronix/updater');
  static const String _authBaseUrl = String.fromEnvironment(
    'CHRONIX_AUTH_BASE_URL',
    defaultValue: '',
  );

  static const String _languageKey = 'chronix.language';
  static const String _selectedGamesKey = 'chronix.selected_app_ids';
  static const String _legacySelectedGameKey = 'chronix.selected_app_id';
  static const String _emptyLibraryMigrationKey = 'chronix.migration.remove_default_cs2_v1';
  static const String _activeGamesKey = 'chronix.active_app_ids';
  static const String _statsRunsKey = 'chronix.stats.status_runs';
  static const String _statsTotalSecondsKey = 'chronix.stats.active_status_seconds';
  static const String _statsSessionStartedAtKey = 'chronix.stats.session_started_at_ms';
  static const String _statsSessionPersistedSecondsKey = 'chronix.stats.session_persisted_seconds';
  static const int _maxConcurrentGames = 32;

  final AuthService _auth = AuthService();
  final AppUpdateService _updateService = AppUpdateService();
  late final SteamPresenceService _presence = SteamPresenceService(
    helperProvider: _auth.verifiedSteamHelper,
    onDisconnected: (message) {
      _presenceReady = false;
      _presenceConnecting = false;
      _presenceError = message;
      unawaited(_finishStatsSession(notify: true));
      _activeAppIds.clear();
      unawaited(_persistActiveGames());
      _setMessage(message, isError: true);
    },
  );
  final TextEditingController _appIdController = TextEditingController();
  final TextEditingController _steamUsernameController = TextEditingController();
  final TextEditingController _steamPasswordController = TextEditingController();

  List<GameEntry> _games = [];
  String? _steamId;
  final Set<String> _selectedAppIds = <String>{};
  final Set<String> _activeAppIds = <String>{};
  String? _message;
  bool _messageIsError = false;
  String? _androidAuthErrorMessage;
  bool _loading = true;
  bool _busy = false;
  bool _emergencyStopInProgress = false;
  bool _presenceReady = false;
  bool _presenceConnecting = false;
  String? _presenceError;
  bool _rememberSteamSession = false;
  bool _showSteamPassword = false;
  static const String _androidBackgroundPermissionKey = 'chronix.android.background_permission_requested';
  static const String _androidStopNotificationsKey = 'chronix.android.stop_notifications';
  bool _androidBackgroundPermissionRequested = false;
  bool _androidStopNotifications = true;
  String _language = 'ru';
  int _statsRunCount = 0;
  int _statsTotalSeconds = 0;
  DateTime? _statsSessionStartedAt;
  int _statsSessionPersistedSeconds = 0;
  Timer? _statsTimer;
  bool _statsCheckpointInFlight = false;
  bool _statsResetInProgress = false;
  
  ChronixUpdate? _availableUpdate;
  String? _downloadedUpdatePath;
  String? _updateStatus;
  bool _checkingForUpdates = false;
  bool _downloadingUpdate = false;
  int _updateBytesReceived = 0;
  int _updateBytesTotal = 0;

  bool get _isEnglish => _language == 'en';

  // Emergency stop is relevant only for the credential-based SteamKit2 session.
  bool get _canShowEmergencyStop => _steamId != null && _auth.authMethod == 'credentials';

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
    _statsTimer?.cancel();

    // The Android foreground service owns an active farming session. Destroying
    // the Flutter Activity must detach the UI, not disconnect the Steam client.
    final keepAndroidSession = Platform.isAndroid && _activeAppIds.isNotEmpty;
    if (keepAndroidSession) {
      unawaited(_checkpointStats());
      unawaited(_presence.detachForBackground());
    } else {
      unawaited(_finishStatsSession());
      unawaited(_presence.close());
    }
    _auth.dispose();
    _updateService.dispose();
    super.dispose();
  }

  Future<void> _restore() async {
    try {
      final preferences = await SharedPreferences.getInstance();
      await preferences.remove('apiBaseUrl');

      _statsRunCount = (preferences.getInt(_statsRunsKey) ?? 0).clamp(0, 2147483647).toInt();
      _statsTotalSeconds = (preferences.getInt(_statsTotalSecondsKey) ?? 0).clamp(0, 2147483647).toInt();

      if (Platform.isAndroid) {
        _androidBackgroundPermissionRequested =
            preferences.getBool(_androidBackgroundPermissionKey) ?? false;
        _androidStopNotifications =
            preferences.getBool(_androidStopNotificationsKey) ?? true;
      }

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

      // Earlier beta builds inserted CS2 automatically. Remove that one-time test preset
      // from existing libraries, then leave future user-added games untouched.
      if (!(preferences.getBool(_emptyLibraryMigrationKey) ?? false)) {
        final previousLength = _games.length;
        _games = _games.where((game) => game.appId != '730').toList();
        if (_games.length != previousLength) {
          await preferences.setString(
            'games',
            jsonEncode(_games.map((game) => game.toJson()).toList()),
          );
        }
        await preferences.setBool(_emptyLibraryMigrationKey, true);
      }
      // Multi-select migration from the previous single-selected-AppID key.
      final savedSelectedGames = preferences.getString(_selectedGamesKey);
      if (savedSelectedGames != null) {
        try {
          _selectedAppIds.addAll(
            (jsonDecode(savedSelectedGames) as List<dynamic>).whereType<String>(),
          );
        } catch (_) {
          await preferences.remove(_selectedGamesKey);
        }
      } else {
        final legacySelected = preferences.getString(_legacySelectedGameKey);
        if (legacySelected != null) _selectedAppIds.add(legacySelected);
      }
      _selectedAppIds.removeWhere((id) => !_games.any((game) => game.appId == id));
      if (_selectedAppIds.length > _maxConcurrentGames) {
        final cappedSelection = _selectedAppIds.toList()..sort();
        _selectedAppIds
          ..clear()
          ..addAll(cappedSelection.take(_maxConcurrentGames));
      }
      // Remove the previous beta's automatic CS2 selection flag.
      await preferences.remove('chronix.test_preset.cs2.1_3_12');
      await preferences.remove(_legacySelectedGameKey);
      await _persistSelectedGames();

      // The Android foreground service persists active AppIDs while the
      // Flutter Activity may be destroyed. Restore that state from native storage.
      if (Platform.isAndroid) {
        try {
          final savedIds = await _androidBackgroundChannel.invokeListMethod<String>('getActiveGames');
          if (savedIds != null) _activeAppIds.addAll(savedIds);
        } catch (_) {
          // A missing service store is treated as an inactive session.
        }
      } else {
        _activeAppIds.clear();
        await preferences.remove(_activeGamesKey);
        await preferences.remove('chronix.active_app_id');
      }

      await _auth.restoreSession();
      _steamId = _auth.steamId;
      _rememberSteamSession = _auth.authMethod == 'credentials';

      if (Platform.isAndroid && _activeAppIds.isNotEmpty && _steamId != null) {
        // Reattach the service after Android recreates the Activity or the app
        // is opened again. The native service takes over future reconnections.
        await _startAndroidForegroundService(_activeAppIds);
      }

      final savedSessionStart = preferences.getInt(_statsSessionStartedAtKey);
      if (Platform.isAndroid && _activeAppIds.isNotEmpty && savedSessionStart != null) {
        _statsSessionStartedAt = DateTime.fromMillisecondsSinceEpoch(savedSessionStart);
        _statsSessionPersistedSeconds =
            (preferences.getInt(_statsSessionPersistedSecondsKey) ?? 0)
                .clamp(0, 2147483647).toInt();
      } else {
        _statsSessionStartedAt = null;
        _statsSessionPersistedSeconds = 0;
        await preferences.remove(_statsSessionStartedAtKey);
        await preferences.remove(_statsSessionPersistedSecondsKey);
      }
    } catch (error) {
      _setMessage(
        _tr('Не удалось загрузить настройки: $error', 'Could not load settings: $error'),
        isError: true,
      );
    } finally {
      if (mounted) {
        setState(() => _loading = false);
        if (Platform.isAndroid && _statsSessionStartedAt != null) {
          _startStatsTimer();
        }
        if (!Platform.isAndroid && _auth.authMethod == 'credentials' && _steamId != null) {
          unawaited(_preparePresenceConnection());
        }
      }
    }
  }

  /// Opens the background SteamKit2 connection before the user presses Start.
  /// This confirms a live Steam CM login only; it does not prove playtime credit.
  Future<void> _ensurePresenceConnected() async {
    final steamId = _steamId;
    if (steamId == null || _auth.authMethod != 'credentials') {
      throw StateError(_tr(
        'Для фонового соединения нужен вход через «Вход по логину».',
        'Background connection requires “Sign in with username”.',
      ));
    }

    if (_presenceReady && _presence.isConnected && !Platform.isAndroid) return;

    if (mounted) {
      setState(() {
        _presenceConnecting = true;
        _presenceError = null;
      });
    }

    try {
      final hasSavedSession = await _auth.hasRememberedCredentialSession(steamId);
      if (!hasSavedSession) {
        throw StateError(_tr(
          'Включи «Запомнить сессию на этом устройстве» и войди заново. Это нужно для фонового соединения со Steam.',
          'Enable “Remember this session on this device” and sign in again. This is required for the background Steam connection.',
        ));
      }

      if (Platform.isAndroid) {
        await _auth.ensureAndroidCredentialConnection(
          onStatus: (message) => _setMessage(message, isError: false),
        );
      }
      await _presence.start();
      if (mounted) {
        setState(() {
          _presenceReady = true;
          _presenceError = null;
        });
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _presenceReady = false;
          _presenceError = _cleanError(error);
        });
      }
      rethrow;
    } finally {
      if (mounted) setState(() => _presenceConnecting = false);
    }
  }

  Future<void> _preparePresenceConnection() async {
    try {
      await _ensurePresenceConnected();
    } catch (_) {
      // The account card shows the connection error; Start can retry on demand.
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

  Future<void> _persistSelectedGames() async {
    final preferences = await SharedPreferences.getInstance();
    final ids = _selectedAppIds.toList()..sort();
    await preferences.setString(_selectedGamesKey, jsonEncode(ids));
  }

  Future<void> _saveStatsCounters() async {
    final preferences = await SharedPreferences.getInstance();
    await preferences.setInt(_statsRunsKey, _statsRunCount);
    await preferences.setInt(_statsTotalSecondsKey, _statsTotalSeconds);
  }

  void _beginStatsSession() {
    if (_statsSessionStartedAt != null) return;

    final startedAt = DateTime.now();
    _statsSessionStartedAt = startedAt;
    _statsSessionPersistedSeconds = 0;
    _statsRunCount += 1;
    unawaited(_saveStatsCounters());
    unawaited(() async {
      final preferences = await SharedPreferences.getInstance();
      await preferences.setInt(_statsSessionStartedAtKey, startedAt.millisecondsSinceEpoch);
      await preferences.setInt(_statsSessionPersistedSecondsKey, 0);
    }());
    _startStatsTimer();
  }

  void _startStatsTimer() {
    _statsTimer?.cancel();
    _statsTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      setState(() {});
      final startedAt = _statsSessionStartedAt;
      if (startedAt == null) return;
      final elapsed = DateTime.now().difference(startedAt).inSeconds;
      if (elapsed - _statsSessionPersistedSeconds >= 10) {
        unawaited(_checkpointStats());
      }
    });
  }

  Future<void> _checkpointStats() async {
    final startedAt = _statsSessionStartedAt;
    if (startedAt == null || _statsCheckpointInFlight || _statsResetInProgress) return;

    final elapsed = DateTime.now().difference(startedAt).inSeconds;
    final delta = elapsed - _statsSessionPersistedSeconds;
    if (delta <= 0) return;

    _statsCheckpointInFlight = true;
    try {
      final nextTotal = _statsTotalSeconds + delta;
      final preferences = await SharedPreferences.getInstance();
      await preferences.setInt(_statsRunsKey, _statsRunCount);
      await preferences.setInt(_statsTotalSecondsKey, nextTotal);
      await preferences.setInt(_statsSessionStartedAtKey, startedAt.millisecondsSinceEpoch);
      await preferences.setInt(_statsSessionPersistedSecondsKey, elapsed);
      _statsTotalSeconds = nextTotal;
      _statsSessionPersistedSeconds = elapsed;
    } catch (_) {
      // Keep the uncommitted interval; the next checkpoint will retry it.
    } finally {
      _statsCheckpointInFlight = false;
    }
  }

  Future<void> _startAndroidForegroundService(Iterable<String> appIds) async {
    if (!Platform.isAndroid) return;
    final credentials = await _auth.androidBackgroundCredentials();
    if (credentials == null) {
      throw StateError(_tr(
        'Не найдена сохранённая Steam-сессия. Включи «Запомнить сессию на этом устройстве» и войди заново.',
        'No remembered Steam session was found. Enable “Remember this session on this device” and sign in again.',
      ));
    }
    await _androidBackgroundChannel.invokeMethod<void>('start', {
      'username': credentials['username'],
      'refreshToken': credentials['refreshToken'],
      'appIds': jsonEncode(appIds.toList()..sort()),
    });
  }

  Future<void> _finishStatsSession({bool notify = false}) async {
    _statsTimer?.cancel();
    _statsTimer = null;
    await _checkpointStats();
    if (Platform.isAndroid) {
      try {
        await _androidBackgroundChannel.invokeMethod<void>('stop', {
          'notify': notify && _androidStopNotifications,
        });
      } catch (_) {
        // Do not block local session cleanup on notification failures.
      }
    }
    _statsSessionStartedAt = null;
    _statsSessionPersistedSeconds = 0;
    final preferences = await SharedPreferences.getInstance();
    await preferences.remove(_statsSessionStartedAtKey);
    await preferences.remove(_statsSessionPersistedSecondsKey);
    if (mounted) setState(() {});
  }

  int get _currentStatsSeconds {
    final startedAt = _statsSessionStartedAt;
    if (startedAt == null) return _statsTotalSeconds;
    final liveSeconds = DateTime.now().difference(startedAt).inSeconds;
    final unpersisted = (liveSeconds - _statsSessionPersistedSeconds).clamp(0, 2147483647).toInt();
    return _statsTotalSeconds + unpersisted;
  }

  String _formatStatsHours(int seconds) => (seconds / 3600).toStringAsFixed(2);

  Future<void> _showStatistics() async {
    await _checkpointStats();
    if (!mounted) return;

    final trackedSeconds = _currentStatsSeconds;
    final hours = _formatStatsHours(trackedSeconds);
    showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: const Color(0xFF171B2A),
        title: Text(_tr('Статистика Chronix', 'Chronix statistics')),
        content: SizedBox(
          width: 390,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _statisticsValue(
                _tr('Запусков активного статуса', 'Active-status sessions'),
                '$_statsRunCount',
              ),
              const SizedBox(height: 12),
              _statisticsValue(
                _tr('Время активного статуса Chronix', 'Chronix active-status time'),
                '$hours ${_tr('ч', 'h')}',
              ),
              const SizedBox(height: 16),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: const Color(0xFF0C1120),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: const Color(0xFF3B3452)),
                ),
                child: Text(
                  _tr(
                    'Важно: это время, в течение которого Chronix поддерживал подключение и отправленный статус. Steam не предоставляет Chronix подтверждение начисления игрового времени, поэтому это значение нельзя считать часами, подтверждёнными Steam.',
                    'Important: this is the time Chronix maintained the connection and submitted status. Steam does not provide Chronix with confirmation that playtime was credited, so this value is not Steam-confirmed playtime.',
                  ),
                  style: const TextStyle(
                    color: Color(0xFFB7BFD0),
                    fontSize: 11,
                    height: 1.5,
                  ),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton.icon(
            onPressed: () => _confirmStatisticsReset(dialogContext),
            icon: const Icon(Icons.delete_sweep_outlined, size: 18),
            label: Text(_tr('Сбросить статистику', 'Reset statistics')),
            style: TextButton.styleFrom(foregroundColor: const Color(0xFFFF9AAA)),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: Text(_tr('Закрыть', 'Close')),
          ),
        ],
      ),
    );
  }

  Future<void> _confirmStatisticsReset(BuildContext dialogContext) async {
    final confirmed = await showDialog<bool>(
      context: dialogContext,
      builder: (confirmationContext) => AlertDialog(
        backgroundColor: const Color(0xFF171B2A),
        title: Text(_tr('Сбросить статистику?', 'Reset statistics?')),
        content: Text(_tr(
          'Количество запусков и накопленное время Chronix будут обнулены. Текущая активная сессия продолжит работу и начнёт считаться заново.',
          'Chronix session count and accumulated time will be cleared. An active session will continue and start counting from zero.',
        )),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(confirmationContext).pop(false),
            child: Text(_tr('Отмена', 'Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(confirmationContext).pop(true),
            style: FilledButton.styleFrom(
              backgroundColor: const Color(0xFF9A4054),
              foregroundColor: Colors.white,
            ),
            child: Text(_tr('Сбросить', 'Reset')),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    _statsResetInProgress = true;
    try {
      // Let any already-running checkpoint finish before writing the reset values.
      while (_statsCheckpointInFlight) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }

      final sessionIsActive = _statsSessionStartedAt != null;
      _statsRunCount = sessionIsActive ? 1 : 0;
      _statsTotalSeconds = 0;
      _statsSessionStartedAt = sessionIsActive ? DateTime.now() : null;
      _statsSessionPersistedSeconds = 0;
      await _saveStatsCounters();
      final preferences = await SharedPreferences.getInstance();
      if (_statsSessionStartedAt != null) {
        await preferences.setInt(
          _statsSessionStartedAtKey,
          _statsSessionStartedAt!.millisecondsSinceEpoch,
        );
        await preferences.setInt(_statsSessionPersistedSecondsKey, 0);
      } else {
        await preferences.remove(_statsSessionStartedAtKey);
        await preferences.remove(_statsSessionPersistedSecondsKey);
      }
    } finally {
      _statsResetInProgress = false;
    }

    if (!mounted) return;
    if (dialogContext.mounted) {
      Navigator.of(dialogContext).pop();
    }
    setState(() {});
    _setMessage(
      _tr('Статистика Chronix сброшена.', 'Chronix statistics have been reset.'),
      isError: false,
    );
  }

  Widget _statisticsValue(String label, String value) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xFF0C1120),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFF252D42)),
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              style: const TextStyle(color: Color(0xFFA7B0C4), fontSize: 12),
            ),
          ),
          const SizedBox(width: 12),
          Text(
            value,
            style: const TextStyle(
              color: Color(0xFFD8CCFF),
              fontSize: 20,
              fontWeight: FontWeight.w800,
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _showUserAgreement() async {
    final asset = _isEnglish
        ? 'assets/legal/eula_en.txt'
        : 'assets/legal/eula_ru.txt';
    final agreement = await rootBundle.loadString(asset);
    if (!mounted) return;

    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: const Color(0xFF171B2A),
        title: Text(_tr('Пользовательское соглашение', 'End User License Agreement')),
        content: SizedBox(
          width: 680,
          height: MediaQuery.of(dialogContext).size.height * 0.66,
          child: Scrollbar(
            child: SingleChildScrollView(
              padding: const EdgeInsets.only(right: 10),
              child: SelectableText(
                agreement,
                style: const TextStyle(
                  color: Color(0xFFC5CCDA),
                  fontSize: 12,
                  height: 1.55,
                ),
              ),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: Text(_tr('Закрыть', 'Close')),
          ),
        ],
      ),
    );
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
      _setAuthErrorMessage(_tr(
        'Вход пока не настроен. Разработчику нужно подключить HTTPS-сервис авторизации в GitHub Actions.',
        'Sign-in is not configured yet. The developer must set up the HTTPS authentication service in GitHub Actions.',
      ));
      return;
    }

    setState(() {
      _busy = true;
      _message = null;
      _androidAuthErrorMessage = null;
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
      _setAuthErrorMessage(_cleanError(error));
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
      _setAuthErrorMessage(_tr('Введи логин и пароль Steam.', 'Enter your Steam username and password.'));
      return;
    }

    setState(() {
      _busy = true;
      _message = null;
      _androidAuthErrorMessage = null;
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

    var preparePresenceAfterSignIn = false;
    await Future<void>.delayed(const Duration(milliseconds: 120));
    try {
      final signInOperation = _auth.signInWithCredentials(
        username: username,
        password: password,
        rememberSession: _rememberSteamSession,
        onStatus: (message) {
          if (!mounted) return;
          final lowerMessage = message.toLowerCase();
          if (lowerMessage.contains('ответ от устройства') ||
              lowerMessage.contains('remote interaction')) {
            authProgress.value = _tr(
              'Steam Guard получил ответ. Проверяем результат входа…',
              'Steam Guard received a response. Checking sign-in…',
            );
          } else if (lowerMessage.contains('steam mobile') ||
              lowerMessage.contains('steam guard')) {
            authProgress.value = _tr(
              'Запрос отправлен в Steam Guard. Открой Steam Mobile и подтверди вход.',
              'Steam Guard request sent. Open Steam Mobile and approve the sign-in.',
            );
          } else if (lowerMessage.contains('запрос входа отправлен')) {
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
        _presenceReady = false;
        _presenceError = null;
        _androidAuthErrorMessage = null;
        preparePresenceAfterSignIn = _rememberSteamSession && !Platform.isAndroid;
        _message = Platform.isAndroid
            ? (_rememberSteamSession
                ? _tr('Вход выполнен. Защищённая сессия Steam сохранена на устройстве.', 'Signed in. The protected Steam session was saved on this device.')
                : _tr('Вход выполнен. Сессия не сохранена — при следующем запуске потребуется войти снова.', 'Signed in. The session was not saved; sign in again next time.'))
            : (_rememberSteamSession
                ? _tr('Вход выполнен. Подготавливаю фоновое соединение со Steam…', 'Signed in. Preparing the background Steam connection…')
                : _tr('Вход выполнен. Сессия не сохранена: включи запоминание, чтобы запускать фоновый режим.', 'Signed in. Session not saved: enable remembering to use background mode.'));
        _messageIsError = false;
      });
    } catch (error) {
      _steamPasswordController.clear();
      _setAuthErrorMessage(_cleanError(error));
    } finally {
      authProgress.dispose();
      if (mounted) {
        final navigator = Navigator.of(context, rootNavigator: true);
        if (navigator.canPop()) navigator.pop();
        setState(() => _busy = false);
      }
    }
    if (preparePresenceAfterSignIn && mounted) {
      unawaited(_preparePresenceConnection());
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
      await _presence.close();
      await _finishStatsSession();
      _activeAppIds.clear();
      await _persistActiveGames();
      await _auth.signOut();
      if (!mounted) return;
      setState(() {
        _steamId = null;
        _presenceReady = false;
        _presenceConnecting = false;
        _presenceError = null;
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

  void _showGameSelectionLimitNotice() {
    if (!mounted || Platform.isAndroid) return;
    final messenger = ScaffoldMessenger.of(context);
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(_tr(
            'Ограничение 32 игры одновременно',
            'Limit: 32 games at once',
          )),
          duration: const Duration(seconds: 3),
        ),
      );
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

    final canSelectImmediately = _selectedAppIds.length < _maxConcurrentGames;
    setState(() {
      _games = [..._games, GameEntry(appId: appId)];
      if (canSelectImmediately) _selectedAppIds.add(appId);
      _appIdController.clear();
      _message = canSelectImmediately
          ? _tr('Игра $appId добавлена и выбрана.', 'Game $appId was added and selected.')
          : _tr('Игра $appId добавлена, но не выбрана.', 'Game $appId was added but not selected.');
      _messageIsError = !canSelectImmediately;
    });
    await _saveGames();
    await _persistSelectedGames();
    unawaited(_fetchSteamGameName(appId));
    if (!canSelectImmediately) _showGameSelectionLimitNotice();
  }

  Future<void> _fetchSteamGameName(String appId) async {
    try {
      final uri = Uri.https(
        'store.steampowered.com',
        '/api/appdetails',
        {'appids': appId, 'l': _isEnglish ? 'english' : 'russian'},
      );
      final response = await http.get(
        uri,
        headers: const {'Accept': 'application/json'},
      ).timeout(const Duration(seconds: 8));
      if (response.statusCode != 200) return;

      final decoded = jsonDecode(response.body);
      if (decoded is! Map) return;
      final app = decoded[appId];
      if (app is! Map || app['success'] != true) return;
      final data = app['data'];
      if (data is! Map) return;
      final rawName = data['name'];
      if (rawName is! String) return;
      final steamName = rawName.trim();
      if (steamName.isEmpty || !mounted) return;

      final index = _games.indexWhere((entry) => entry.appId == appId);
      if (index < 0) return;
      final current = _games[index];
      if (current.steamName == steamName) return;

      setState(() {
        _games = _games.map((entry) => entry.appId == appId
            ? GameEntry(
                appId: entry.appId,
                steamName: steamName,
                customName: entry.customName,
              )
            : entry).toList();
      });
      await _saveGames();
    } catch (_) {
      // Name lookup is optional. Keep the saved AppID if Steam Store is unavailable.
    }
  }

  Future<void> _removeGame(String appId) async {
    if (_activeAppIds.contains(appId)) return;
    setState(() {
      _games = _games.where((game) => game.appId != appId).toList();
      _selectedAppIds.remove(appId);
      _message = _tr('Игра $appId удалена из списка.', 'Game $appId was removed.');
      _messageIsError = false;
    });
    await _saveGames();
    await _persistSelectedGames();
  }

  Future<void> _selectGame(String appId) async {
    if (_busy) return;
    final isSelected = _selectedAppIds.contains(appId);
    if (!isSelected && _selectedAppIds.length >= _maxConcurrentGames) {
      _showGameSelectionLimitNotice();
      return;
    }
    setState(() {
      if (isSelected) {
        _selectedAppIds.remove(appId);
      } else {
        _selectedAppIds.add(appId);
      }
    });
    await _persistSelectedGames();
  }

  Future<void> _startAllGames() async {
    if (_busy || _emergencyStopInProgress || _activeAppIds.isNotEmpty || _games.isEmpty) return;

    final wasAlreadyActive = _activeAppIds.isNotEmpty;
    final availableIds = _games.map((game) => game.appId).toSet();
    final targets = _selectedAppIds.isEmpty
        ? availableIds
        : _selectedAppIds.intersection(availableIds);
    if (targets.isEmpty) {
      _setMessage(_tr('Выбери хотя бы одну игру или очисти выбор, чтобы запустить всю библиотеку.',
          'Select at least one game, or clear the selection to start the whole library.'), isError: true);
      return;
    }
    if (targets.length > _maxConcurrentGames) {
      _showGameSelectionLimitNotice();
      return;
    }

    if (_auth.authMethod != 'credentials' || _steamId == null) {
      _setMessage(
        _tr('Для фонового режима войди через «Вход по логину». Вход через OpenID не выдаёт токен SteamKit2.',
            'Background mode requires “Sign in with username”. OpenID does not provide a SteamKit2 token.'),
        isError: true,
      );
      return;
    }

    setState(() { _busy = true; _message = null; });
    try {
      final combined = <String>{..._activeAppIds, ...targets};
      // Promote the native service immediately on the user's Start action.
      // It persists the AppIDs and owns reconnection independently of Flutter.
      if (Platform.isAndroid) {
        if (_androidStopNotifications) {
          final notificationStatus = await Permission.notification.status;
          if (!notificationStatus.isGranted) {
            final requestedStatus = await Permission.notification.request();
            if (!requestedStatus.isGranted && mounted) {
              _setMessage(
                _tr(
                  'Разреши уведомления Chronix, чтобы получать сообщение со временем остановки накрутки.',
                  'Allow Chronix notifications to receive the farming stop-time alert.',
                ),
                isError: false,
              );
            }
          }
        }
        await _startAndroidForegroundService(combined);
        // From this point the foreground service has durably accepted the
        // requested AppIDs. Mark the session active before any login wait so
        // Activity disposal cannot mistake it for an idle app and stop Steam.
        _activeAppIds
          ..clear()
          ..addAll(combined);
        if (!wasAlreadyActive) _beginStatsSession();
        await _persistActiveGames();
      }
      if (!Platform.isAndroid) {
        await _ensurePresenceConnected();
        await _presence.setGames(combined);
        _activeAppIds
          ..clear()
          ..addAll(combined);
        if (!wasAlreadyActive) _beginStatsSession();
        await _persistActiveGames();
      }
      _setMessage(
        _tr(
          Platform.isAndroid
              ? 'Команда отправки статуса для ${combined.length} AppID передана мобильному Steam-клиенту. Steam не подтвердил принятие статуса или начисление времени.'
              : 'Команда отправки статуса для ${combined.length} AppID передана помощнику SteamKit2. Steam не подтвердил принятие статуса или начисление времени.',
          Platform.isAndroid
              ? 'The status request for ${combined.length} AppID(s) was sent to the mobile Steam client. Steam has not confirmed acceptance or playtime credit.'
              : 'The status request for ${combined.length} AppID(s) was sent to the SteamKit2 helper. Steam has not confirmed acceptance or playtime credit.',
        ),
        isError: false,
      );
    } catch (error) {
      _setMessage(_cleanError(error), isError: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _stopAllGames() async {
    if (_busy || _emergencyStopInProgress || _activeAppIds.isEmpty) return;
    if (_auth.authMethod != 'credentials' || _steamId == null) {
      _setMessage(
        _tr('Для фонового режима войди через «Вход по логину» и включи сохранение сессии.',
            'Background mode requires username sign-in with a remembered session.'),
        isError: true,
      );
      return;
    }
    setState(() { _busy = true; _message = null; });
    try {
      final hasSavedSession = await _auth.hasRememberedCredentialSession(_steamId!);
      if (!hasSavedSession) {
        throw StateError(_tr(
          'Включи «Запомнить сессию на этом устройстве» и войди заново.',
          'Enable “Remember this session on this device” and sign in again.',
        ));
      }
      final stoppedCount = _activeAppIds.length;
      if (Platform.isAndroid) {
        // The native service owns the Android bridge and clears its active list
        // as part of the stop request, even if Steam is temporarily disconnected.
        await _finishStatsSession(notify: true);
      } else {
        await _presence.setGames(const <String>[]);
        await _finishStatsSession(notify: true);
      }
      _activeAppIds.clear();
      await _persistActiveGames();
      _setMessage(
        _tr('Пустой список отправлен в Steam. Локально отслеживаемых AppID: $stoppedCount.',
            'An empty list was sent to Steam. Locally tracked AppIDs: $stoppedCount.'),
        isError: false,
      );
    } catch (error) {
      _setMessage(_cleanError(error), isError: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }



  Future<void> _emergencyStop() async {
    if (_emergencyStopInProgress) return;

    setState(() {
      _emergencyStopInProgress = true;
      _message = null;
    });

    try {
      // Send a best-effort empty AppID list, then close the native Android
      // session or stop the Windows helper, depending on the current platform.
      final result = await _presence.emergencyStop();
      _presenceReady = false;
      _presenceConnecting = false;
      _presenceError = null;
      await _finishStatsSession(notify: true);
      _activeAppIds.clear();
      await _persistActiveGames();

      final message = switch (result) {
        EmergencyStopResult.clearAccepted => _tr(
            'Экстренная остановка завершена: помощник принял команду отправки пустого списка и завершился. Steam не подтверждает сброс статуса.',
            'Emergency stop completed: the helper accepted the empty-list command and exited. Steam does not confirm that the status was cleared.',
          ),
        EmergencyStopResult.clearNotConfirmed => _tr(
            Platform.isAndroid
                ? 'Соединение Steam отключено после отправки команды очистки. Steam не подтверждает, что прежний статус уже исчез.'
                : 'Процесс Chronix остановлен, но помощник не подтвердил отправку пустого списка. Steam может ещё некоторое время отображать прежний статус.',
            Platform.isAndroid
                ? 'The Steam connection was disconnected after submitting the clear command. Steam does not confirm that the previous status has disappeared.'
                : 'The Chronix helper process was stopped, but it did not confirm sending the empty list. Steam may continue showing the previous status for a while.',
          ),
        EmergencyStopResult.noProcess => _tr(
            Platform.isAndroid
                ? 'Подключение Steam уже не было активно. Локальный список очищен, текущее состояние статуса проверить нельзя.'
                : 'Фоновый процесс Chronix уже не запущен. Локальный список очищен, но текущее состояние статуса в Steam проверить нельзя.',
            Platform.isAndroid
                ? 'The Steam connection was already inactive. The local list was cleared, but the current Steam status cannot be checked.'
                : 'The Chronix background process was already stopped. The local list was cleared, but the current Steam status cannot be verified.',
          ),
      };
      _setMessage(
        message,
        isError: result != EmergencyStopResult.clearAccepted,
      );
    } catch (error) {
      _setMessage(
        _tr(
          'Не удалось завершить экстренную остановку: $error',
          'Emergency stop failed: $error',
        ),
        isError: true,
      );
    } finally {
      if (mounted) {
        setState(() => _emergencyStopInProgress = false);
      }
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
          ? GameEntry(
              appId: entry.appId,
              steamName: entry.steamName,
              customName: trimmed.isEmpty ? null : trimmed,
            )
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

  void _setAuthErrorMessage(String message) {
    if (!mounted) return;
    if (Platform.isAndroid) {
      setState(() => _androidAuthErrorMessage = message);
    } else {
      _setMessage(message, isError: true);
    }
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
      'Steam не вернул токен после подтверждения за 8 минут. Проверь запрос «Chronix Android» в Steam Mobile и повтори вход.': 'Steam did not return a session token within 8 minutes after approval. Check the “Chronix Android” request in Steam Mobile and try again.',
      'Время ожидания Steam Guard истекло за 8 минут. Подтверди запрос «Chronix Android» в Steam Mobile сразу после входа и повтори попытку.': 'Steam Guard timed out after 8 minutes. Approve the “Chronix Android” request in Steam Mobile right after signing in, then try again.',
      'Не удалось войти в Steam. Проверь подключение, логин, пароль и подтверждение Steam Guard.': 'Could not sign in to Steam. Check your connection, username, password and Steam Guard approval.',
      'Не найден компонент steam-auth. Скачай полный архив Chronix и распакуй всю папку, не только chronix.exe.': 'The steam-auth component was not found. Extract the complete Chronix folder, not only chronix.exe.',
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
    if (Platform.isAndroid) return _buildAndroidHomePage();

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

  Widget _buildAndroidHomePage() {
    return Scaffold(
      appBar: AppBar(
        titleSpacing: 16,
        title: Row(
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: Image.asset('assets/chronix_icon.png', width: 32, height: 32),
            ),
            const SizedBox(width: 10),
            const Text('Chronix', style: TextStyle(fontWeight: FontWeight.w800)),
          ],
        ),
        actions: [
          if (Platform.isAndroid)
            IconButton(
              tooltip: _tr('Настройки', 'Settings'),
              onPressed: _showAndroidSettings,
              icon: const Icon(Icons.settings_outlined),
            ),
          PopupMenuButton<String>(
            tooltip: _tr('Язык', 'Language'),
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
          const SizedBox(width: 4),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 620),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 28),
              children: [
                if (_steamId == null) ...[
                  const SizedBox(height: 12),
                  _buildAndroidLoginCard(),
                  if (_androidAuthErrorMessage != null) ...[
                    const SizedBox(height: 12),
                    _buildMessage(message: _androidAuthErrorMessage!, forceError: true, authError: true),
                  ],
                ] else ...[
                  _buildAndroidHero(),
                  if (_androidAuthErrorMessage != null) ...[
                    const SizedBox(height: 12),
                    _buildMessage(message: _androidAuthErrorMessage!, forceError: true, authError: true),
                  ],
                  const SizedBox(height: 14),
                  _buildAndroidAccountCard(),
                  const SizedBox(height: 12),
                  _buildAndroidLibraryCard(),
                ],
                const SizedBox(height: 18),
                Center(
                  child: Text(
                    'CHRONIX • ANDROID',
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
      ),
    );
  }

  Widget _buildAndroidHero() {
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(22),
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
          const Text(
            'CHRONIX FOR ANDROID',
            style: TextStyle(
              color: Color(0xFFD1C4FF),
              fontSize: 10,
              letterSpacing: 1.4,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 11),
          Text(
            _tr(
              'Мобильная версия Chronix: вход через официальный Steam, управление библиотекой AppID и выбор до 32 игр.',
              'Chronix mobile: official Steam sign-in, AppID library management, and selection of up to 32 games.',
            ),
            style: const TextStyle(color: Color(0xFFADB5C7), height: 1.5, fontSize: 13),
          ),
          const SizedBox(height: 14),
          SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              onPressed: _openDonationPage,
              icon: const Icon(Icons.volunteer_activism_rounded, size: 18),
              label: Text(_tr('Поддержать разработчика', 'Support the developer')),
              style: OutlinedButton.styleFrom(
                foregroundColor: const Color(0xFFE0D7FF),
                side: const BorderSide(color: Color(0xFF66528F)),
                padding: const EdgeInsets.symmetric(vertical: 12),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              ),
            ),
          ),
          if (_canShowEmergencyStop) ...[
            const SizedBox(height: 10),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                onPressed: _emergencyStopInProgress ? null : _emergencyStop,
                icon: _emergencyStopInProgress
                    ? const SizedBox(
                        width: 17,
                        height: 17,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.power_settings_new_rounded, size: 18),
                label: Text(_tr('Экстренный стоп', 'Emergency stop')),
                style: OutlinedButton.styleFrom(
                  foregroundColor: const Color(0xFFFF9AAA),
                  side: const BorderSide(color: Color(0xFF9A4054)),
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                ),
              ),
            ),
            const SizedBox(height: 8),
            Text(
              _tr(
                'Отправляет команду очистки статуса и отключает мобильное соединение Steam.',
                'Submits a status-clear command and disconnects the mobile Steam session.',
              ),
              style: const TextStyle(color: Color(0xFF929CB2), fontSize: 11, height: 1.45),
            ),
          ],
        ],
      ),
    );
  }

  Future<void> _checkForAndroidUpdates(void Function() refreshSheet) async {
    if (_checkingForUpdates || _downloadingUpdate) return;
    setState(() {
      _checkingForUpdates = true;
      _updateStatus = _tr('Проверяем GitHub Releases…', 'Checking GitHub Releases…');
    });
    refreshSheet();

    try {
      final update = await _updateService.checkForUpdates();
      if (!mounted) return;
      setState(() {
        _availableUpdate = update;
        _downloadedUpdatePath = null;
        _updateStatus = update == null
            ? _tr('Установлена последняя версия Chronix.', 'Chronix is up to date.')
            : _tr('Найдена новая версия. APK можно скачать здесь.', 'A new version is available. Download the APK here.');
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _availableUpdate = null;
        _updateStatus = _tr(
          'Не удалось проверить обновления: ${_cleanError(error)}',
          'Could not check for updates: ${_cleanError(error)}',
        );
      });
    } finally {
      if (mounted) {
        setState(() => _checkingForUpdates = false);
        refreshSheet();
      }
    }
  }

  Future<void> _downloadOrInstallAndroidUpdate(void Function() refreshSheet) async {
    final update = _availableUpdate;
    if (update == null || _downloadingUpdate) return;
    final existingPath = _downloadedUpdatePath;
    if (existingPath != null && await File(existingPath).exists()) {
      await _installDownloadedAndroidUpdate(refreshSheet);
      return;
    }

    setState(() {
      _downloadingUpdate = true;
      _updateBytesReceived = 0;
      _updateBytesTotal = 0;
      _updateStatus = _tr('Скачиваем Chronix ${update.version}…', 'Downloading Chronix ${update.version}…');
    });
    refreshSheet();

    var lastProgressUpdate = DateTime.fromMillisecondsSinceEpoch(0);
    try {
      final path = await _updateService.downloadUpdate(
        update,
        onProgress: (received, total) {
          final now = DateTime.now();
          if (now.difference(lastProgressUpdate).inMilliseconds < 250 &&
              (total <= 0 || received < total)) {
            return;
          }
          lastProgressUpdate = now;
          if (!mounted) return;
          setState(() {
            _updateBytesReceived = received;
            _updateBytesTotal = total;
          });
          refreshSheet();
        },
      );
      if (!mounted) return;
      setState(() {
        _downloadedUpdatePath = path;
        _updateStatus = _tr(
          'APK скачан и проверен. Открой системное окно установки.',
          'APK downloaded and verified. Continue in the Android installer.',
        );
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _updateStatus = _tr(
          'Не удалось скачать обновление: ${_cleanError(error)}',
          'Update download failed: ${_cleanError(error)}',
        );
      });
    } finally {
      if (mounted) {
        setState(() => _downloadingUpdate = false);
        refreshSheet();
      }
    }

    if (mounted && _downloadedUpdatePath != null) {
      await _installDownloadedAndroidUpdate(refreshSheet);
    }
  }

  Future<void> _installDownloadedAndroidUpdate(void Function() refreshSheet) async {
    final path = _downloadedUpdatePath;
    if (path == null || !await File(path).exists()) {
      if (!mounted) return;
      setState(() {
        _downloadedUpdatePath = null;
        _updateStatus = _tr('APK не найден. Скачай обновление ещё раз.', 'APK not found. Download the update again.');
      });
      refreshSheet();
      return;
    }

    try {
      final canInstall =
          await _androidUpdaterChannel.invokeMethod<bool>('canInstallPackages') ?? false;
      if (!canInstall) {
        await _androidUpdaterChannel.invokeMethod<bool>('requestInstallPermission');
        if (!mounted) return;
        setState(() {
          _updateStatus = _tr(
            'Разреши Chronix устанавливать обновления в системных настройках, вернись сюда и нажми «Установить обновление».',
            'Allow Chronix to install updates in Android settings, return here, and tap “Install update”.',
          );
        });
        refreshSheet();
        return;
      }

      await _androidUpdaterChannel.invokeMethod<bool>('installApk', {'path': path});
      if (!mounted) return;
      setState(() {
        _updateStatus = _tr('Открыто системное окно установки Android.', 'Android system installer opened.');
      });
    } on PlatformException catch (error) {
      if (!mounted) return;
      setState(() {
        _updateStatus = _tr(
          'Не удалось открыть установщик: ${error.message ?? error.code}',
          'Could not open installer: ${error.message ?? error.code}',
        );
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _updateStatus = _tr(
          'Ошибка установки: ${_cleanError(error)}',
          'Install error: ${_cleanError(error)}',
        );
      });
    }
    refreshSheet();
  }

  Future<void> _showAndroidSettings() async {
    if (!Platform.isAndroid) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF171B2A),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (sheetContext) => StatefulBuilder(
        builder: (context, setSheetState) => SafeArea(
          child: Padding(
            padding: EdgeInsets.fromLTRB(
              20, 18, 20, 24 + MediaQuery.of(context).viewInsets.bottom,
            ),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Icon(Icons.settings_rounded, color: ChronixApp.accent),
                    const SizedBox(width: 10),
                    Text(
                      _tr('Настройки Android', 'Android settings'),
                      style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
                    ),
                    const Spacer(),
                    IconButton(
                      onPressed: () => Navigator.pop(sheetContext),
                      icon: const Icon(Icons.close_rounded),
                    ),
                  ],
                ),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: const Color(0xFF0C1120),
                    borderRadius: BorderRadius.circular(13),
                    border: Border.all(color: const Color(0xFF30384D)),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          const Icon(Icons.system_update_alt_rounded, color: ChronixApp.accent, size: 19),
                          const SizedBox(width: 9),
                          Expanded(
                            child: Text(
                              _tr('Обновления Chronix', 'Chronix updates'),
                              style: const TextStyle(fontWeight: FontWeight.w700),
                            ),
                          ),
                          Text(
                            'v${_updateService.currentVersion}',
                            style: const TextStyle(color: Color(0xFF9EA8BD), fontSize: 11),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Text(
                        _updateStatus ?? _tr(
                          'Проверяй новые версии прямо здесь.',
                          'Check for new versions here.',
                        ),
                        style: const TextStyle(color: Color(0xFFA7B0C4), fontSize: 11, height: 1.4),
                      ),
                      if (_downloadingUpdate) ...[
                        const SizedBox(height: 10),
                        LinearProgressIndicator(
                          value: _updateBytesTotal > 0
                              ? (_updateBytesReceived / _updateBytesTotal).clamp(0.0, 1.0).toDouble()
                              : null,
                          color: ChronixApp.accent,
                          backgroundColor: const Color(0xFF30384D),
                        ),
                        const SizedBox(height: 5),
                        Text(
                          _updateBytesTotal > 0
                              ? '${(_updateBytesReceived / (1024 * 1024)).toStringAsFixed(1)} / ${(_updateBytesTotal / (1024 * 1024)).toStringAsFixed(1)} MB'
                              : '${(_updateBytesReceived / (1024 * 1024)).toStringAsFixed(1)} MB',
                          style: const TextStyle(color: Color(0xFF9EA8BD), fontSize: 10),
                        ),
                      ],
                      if (_availableUpdate != null) ...[
                        const SizedBox(height: 10),
                        Text(
                          _tr(
                            'Доступна версия ${_availableUpdate!.version}',
                            'Version ${_availableUpdate!.version} is available',
                          ),
                          style: const TextStyle(
                            color: Color(0xFFD8CCFF),
                            fontWeight: FontWeight.w700,
                            fontSize: 12,
                          ),
                        ),
                      ],
                      const SizedBox(height: 10),
                      OutlinedButton.icon(
                        onPressed: _checkingForUpdates || _downloadingUpdate
                            ? null
                            : () => _checkForAndroidUpdates(() {
                              if (sheetContext.mounted) setSheetState(() {});
                            }),
                        icon: _checkingForUpdates
                            ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                            : const Icon(Icons.refresh_rounded, size: 18),
                        label: Text(_checkingForUpdates
                            ? _tr('Проверяем…', 'Checking…')
                            : _tr('Проверить обновления', 'Check for updates')),
                      ),
                      if (_availableUpdate != null) ...[
                        const SizedBox(height: 4),
                        FilledButton.icon(
                          onPressed: _downloadingUpdate
                              ? null
                              : () => _downloadOrInstallAndroidUpdate(
                                  () {
                              if (sheetContext.mounted) setSheetState(() {});
                            },
                                ),
                          icon: _downloadingUpdate
                              ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                              : Icon(_downloadedUpdatePath == null
                                  ? Icons.download_rounded
                                  : Icons.system_update_alt_rounded),
                          label: Text(_downloadedUpdatePath == null
                              ? _tr('Скачать и установить', 'Download and install')
                              : _tr('Установить обновление', 'Install update')),
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: 14),
                const Divider(color: Color(0xFF30384D)),
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  value: _androidBackgroundPermissionRequested,
                  onChanged: (value) async {
                    if (value) {
                      final status = await Permission.ignoreBatteryOptimizations.request();
                      if (status.isGranted) {
                        final prefs = await SharedPreferences.getInstance();
                        await prefs.setBool(_androidBackgroundPermissionKey, true);
                        if (!mounted) return;
                        setState(() => _androidBackgroundPermissionRequested = true);
                        setSheetState(() {});
                      } else {
                        await openAppSettings();
                        if (!mounted) return;
                        final current = await Permission.ignoreBatteryOptimizations.status;
                        final granted = current.isGranted;
                        final prefs = await SharedPreferences.getInstance();
                        await prefs.setBool(_androidBackgroundPermissionKey, granted);
                        setState(() => _androidBackgroundPermissionRequested = granted);
                        setSheetState(() {});
                      }
                    } else {
                      await openAppSettings();
                    }
                  },
                  title: Text(_tr('Разрешить работу в фоне', 'Allow background operation')),
                  subtitle: Text(
                    _tr(
                      'Исключение из оптимизации батареи помогает Android не ограничивать сетевую сессию. Постоянное уведомление запускается автоматически при нажатии «Начать».',
                      'Exempting Chronix from battery optimization helps Android keep the network session alive. The foreground notification starts automatically when you tap Start.',
                    ),
                    style: const TextStyle(color: Color(0xFFA7B0C4), fontSize: 11, height: 1.4),
                  ),
                  activeColor: ChronixApp.accent,
                ),
                const Divider(color: Color(0xFF30384D)),
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  value: _androidStopNotifications,
                  onChanged: (value) async {
                    if (value) {
                      final status = await Permission.notification.request();
                      if (!status.isGranted && !status.isLimited) {
                        await openAppSettings();
                      }
                    }
                    final prefs = await SharedPreferences.getInstance();
                    await prefs.setBool(_androidStopNotificationsKey, value);
                    if (!mounted) return;
                    setState(() => _androidStopNotifications = value);
                    setSheetState(() {});
                  },
                  title: Text(_tr('Уведомлять при остановке', 'Notify when activity stops')),
                  subtitle: Text(
                    _tr(
                      'Показывает только время остановки накрутки, например: «Накрутка остановилась в 00:00».',
                      'Shows only the farming stop time, for example: “Farming stopped at 00:00”.',
                    ),
                    style: const TextStyle(color: Color(0xFFA7B0C4), fontSize: 11, height: 1.4),
                  ),
                  activeColor: ChronixApp.accent,
                ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildAndroidLoginCard() {
    final authConfigured = _authBaseUrl.trim().isNotEmpty;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _sectionTitle(Icons.lock_outline_rounded, _tr('Вход в Steam', 'Sign in to Steam')),
            const SizedBox(height: 8),
            Text(
              _tr(
                'Введи логин и пароль Steam прямо в Chronix. Пароль шифруется на устройстве ключом Steam и отправляется напрямую в Steam — сервер Chronix его не получает.',
                'Enter your Steam username and password in Chronix. The password is encrypted on this device with Steam’s public key and sent directly to Steam — Chronix servers never receive it.',
              ),
              style: const TextStyle(color: Color(0xFFA7B0C4), fontSize: 12, height: 1.5),
            ),
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: const Color(0xFF201B35),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: const Color(0xFF59477E)),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Icon(
                    Icons.info_outline_rounded,
                    color: Color(0xFFD1C4FF),
                    size: 19,
                  ),
                  const SizedBox(width: 9),
                  Expanded(
                    child: Text(
                      _tr(
                        'Попробуйте отключить VPN, если появляется ошибка входа.',
                        'Try disabling your VPN if a sign-in error appears.',
                      ),
                      style: const TextStyle(
                        color: Color(0xFFD5CBEF),
                        fontSize: 12,
                        height: 1.45,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),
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
                    _tr('Запомнить сессию на этом устройстве (обязательно для накрутки)', 'Remember this session on this device (required for farming)'),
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
                label: Text(_tr('Войти по логину и паролю', 'Sign in with username and password')),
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
            const SizedBox(height: 8),
            Text(
              _tr(
                'Подтверждение Steam Guard придёт в Steam Mobile или кодом на почту. Chronix покажет окно для кода, если он потребуется.',
                'Steam Guard will ask for approval in Steam Mobile or send a code by email. Chronix will show a code prompt when needed.',
              ),
              style: const TextStyle(color: Color(0xFF929CB2), fontSize: 11, height: 1.45),
            ),
            if (authConfigured) ...[
              const Divider(height: 24, color: Color(0xFF30384D)),
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  onPressed: _busy ? null : _signIn,
                  icon: const Icon(Icons.open_in_browser_rounded, size: 18),
                  label: Text(_tr('Другой способ: сайт Steam', 'Alternative: Steam website')),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: const Color(0xFFE0D7FF),
                    side: const BorderSide(color: Color(0xFF66528F)),
                    padding: const EdgeInsets.symmetric(vertical: 13),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                  ),
                ),
              ),
            ],
            const SizedBox(height: 8),
            Center(
              child: TextButton.icon(
                onPressed: _showUserAgreement,
                icon: const Icon(Icons.description_outlined, size: 17),
                label: Text(_tr('Пользовательское соглашение', 'End User License Agreement')),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildAndroidAccountCard() {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          children: [
            Container(
              width: 42,
              height: 42,
              decoration: BoxDecoration(
                color: const Color(0xFF75D6A5).withValues(alpha: .12),
                borderRadius: BorderRadius.circular(13),
              ),
              child: const Icon(Icons.verified_user_outlined, color: Color(0xFF75D6A5)),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(_tr('Steam ID подтверждён', 'Steam ID verified'),
                      style: const TextStyle(fontWeight: FontWeight.w800)),
                  const SizedBox(height: 4),
                  Text('SteamID64: $_steamId',
                      style: const TextStyle(color: Color(0xFF9EA8BD), fontSize: 11)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildAndroidLibraryCard() {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(17),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _sectionTitle(Icons.library_music_outlined, _tr('Моя библиотека', 'My library')),
            const SizedBox(height: 12),
            Wrap(
              spacing: 14,
              runSpacing: 6,
              children: [
                Text(
                  _tr('Игр в списке: ${_games.length}', 'Games in list: ${_games.length}'),
                  style: const TextStyle(color: Color(0xFFC9BAFF), fontWeight: FontWeight.w800, fontSize: 12),
                ),
                Text(
                  _tr('Игр выбрано: ${_selectedAppIds.length} / $_maxConcurrentGames',
                      'Games selected: ${_selectedAppIds.length} / $_maxConcurrentGames'),
                  style: const TextStyle(color: Color(0xFFAFA1E8), fontWeight: FontWeight.w700, fontSize: 12),
                ),
              ],
            ),
            const SizedBox(height: 9),
            Text(
              _tr(
                'Библиотека изначально пустая. Добавляй игры по Steam AppID и отмечай нужные. Одновременно можно выбрать не более 32 игр.',
                'The library starts empty. Add games by Steam AppID and select the ones you need. You can select up to 32 games at once.',
              ),
              style: const TextStyle(color: Color(0xFFA7B0C4), fontSize: 11, height: 1.45),
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _appIdController,
                    keyboardType: TextInputType.number,
                    inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(12)],
                    onSubmitted: (_) => _addGame(),
                    decoration: InputDecoration(
                      hintText: _tr('Steam AppID', 'Steam AppID'),
                      prefixIcon: const Icon(Icons.tag_rounded),
                      isDense: true,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: _busy ? null : _addGame,
                  style: FilledButton.styleFrom(
                    backgroundColor: ChronixApp.accent,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 15),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                  ),
                  child: Text(_tr('Добавить', 'Add')),
                ),
              ],
            ),
            const SizedBox(height: 14),
            if (_games.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 18),
                child: Center(
                  child: Text(_tr('Список пока пуст.', 'The list is empty.'),
                      style: const TextStyle(color: Color(0xFF929CB2))),
                ),
              )
            else
              for (final game in _games) ...[
                _androidGameRow(game),
                const SizedBox(height: 7),
              ],
            const SizedBox(height: 12),
            _buildStartStopButtons(),
            const SizedBox(height: 8),
            Text(
              _tr(
                '«Начать» доступна после добавления хотя бы одной игры. «Стоп» отправляет Steam пустой список AppID. Ответ не подтверждает начисление игрового времени.',
                '“Start” becomes available after you add at least one game. “Stop” sends Steam an empty AppID list. A response does not confirm playtime credit.',
              ),
              style: const TextStyle(color: Color(0xFF929CB2), fontSize: 11, height: 1.45),
            ),
          ],
        ),
      ),
    );
  }

  Widget _androidGameRow(GameEntry game) {
    final selected = _selectedAppIds.contains(game.appId);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 5),
      decoration: BoxDecoration(
        color: selected ? const Color(0xFF211C39) : const Color(0xFF0C1120),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: selected ? const Color(0xFF8064D8) : const Color(0xFF252D42)),
      ),
      child: Row(
        children: [
          Checkbox(
            value: selected,
            onChanged: _busy ? null : (_) => _selectGame(game.appId),
            activeColor: ChronixApp.accent,
            visualDensity: VisualDensity.compact,
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(game.displayName,
                    maxLines: 2, overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 12)),
                const SizedBox(height: 3),
                Text('AppID ${game.appId}',
                    style: const TextStyle(color: Color(0xFF929CB2), fontSize: 10)),
              ],
            ),
          ),
          IconButton(
            tooltip: _tr('Изменить название', 'Edit name'),
            visualDensity: VisualDensity.compact,
            onPressed: _busy ? null : () => _editGameName(game),
            icon: const Icon(Icons.edit_outlined, color: Color(0xFFB9A5FF), size: 18),
          ),
          IconButton(
            tooltip: _tr('Удалить игру', 'Remove game'),
            visualDensity: VisualDensity.compact,
            onPressed: _busy ? null : () => _removeGame(game.appId),
            icon: const Icon(Icons.delete_outline_rounded, color: Color(0xFF929CB2), size: 18),
          ),
        ],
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
              'При входе по логину пароль обрабатывается локальным компонентом Chronix и отправляется Steam в зашифрованном виде. При входе через Steam авторизация проходит на официальном сайте. Chronix не отправляет пароль на сервер разработчика. В фоновом режиме Chronix передаёт AppID как статус активных игр; это не подтверждает начисление времени. Такой способ не является официальной функцией Steam. Соглашение Steam запрещает автоматизацию для подделки игрового времени. Игровые файлы Chronix не запускает.',
              'For username sign-in, the password is handled by a local Chronix component and sent to Steam in encrypted form. Browser sign-in takes place on the official Steam website. Chronix does not send the password to the developer server. In background mode, Chronix submits AppIDs as an active-games status; this does not confirm playtime credit. This is not an official Steam feature. The Steam Subscriber Agreement prohibits automation used to fake playtime. Chronix does not launch game files.',
            ),
            style: const TextStyle(color: Color(0xFFADB5C7), height: 1.55, fontSize: 13),
          ),
          const SizedBox(height: 17),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _openDonationPage,
                  icon: const Icon(Icons.volunteer_activism_rounded, size: 18),
                  label: Text(_tr('Поддержать разработчика', 'Support the developer')),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: const Color(0xFFE0D7FF),
                    side: const BorderSide(color: Color(0xFF66528F)),
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 13),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                  ),
                ),
              ),
              if (_canShowEmergencyStop) ...[
                const SizedBox(width: 10),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _emergencyStopInProgress ? null : _emergencyStop,
                    icon: _emergencyStopInProgress
                        ? const SizedBox(
                            width: 17,
                            height: 17,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.power_settings_new_rounded, size: 18),
                    label: Text(_tr('Экстренный стоп', 'Emergency stop')),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: const Color(0xFFFF9AAA),
                      side: const BorderSide(color: Color(0xFF9A4054)),
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 13),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                    ),
                  ),
                ),
              ],
            ],
          ),
          if (_canShowEmergencyStop) ...[
            const SizedBox(height: 8),
            Text(
              _tr(
                'Экстренный стоп попробует отправить пустой список и завершит фоновый процесс Chronix, если обычная остановка зависла.',
                'Emergency stop attempts to send an empty list and terminates the Chronix background process if regular stop hangs.',
              ),
              style: const TextStyle(color: Color(0xFF929CB2), fontSize: 11, height: 1.45),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildMessage({
    String? message,
    bool forceError = false,
    bool authError = false,
  }) {
    final displayMessage = message ?? _message!;
    final isError = forceError || _messageIsError;
    final color = isError ? const Color(0xFFFF8C9B) : const Color(0xFF8FE0B6);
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
            isError ? Icons.error_outline_rounded : Icons.check_circle_outline_rounded,
            color: color,
            size: 19,
          ),
          const SizedBox(width: 9),
          Expanded(child: Text(displayMessage, style: TextStyle(color: color, fontSize: 12, height: 1.45))),
          IconButton(
            tooltip: _tr('Закрыть сообщение', 'Dismiss message'),
            visualDensity: VisualDensity.compact,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 24, minHeight: 24),
            onPressed: () => setState(() {
              if (authError) {
                _androidAuthErrorMessage = null;
              } else {
                _message = null;
              }
            }),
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
                    _tr('Запомнить сессию на этом устройстве (обязательно для накрутки)', 'Remember this session on this device (required for farming)'),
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
            const SizedBox(height: 8),
            Center(
              child: TextButton.icon(
                onPressed: _showUserAgreement,
                icon: const Icon(Icons.description_outlined, size: 17),
                label: Text(_tr('Пользовательское соглашение', 'End User License Agreement')),
              ),
            ),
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
                  const SizedBox(height: 7),
                  Row(
                    children: [
                      Icon(
                        _presenceConnecting
                            ? Icons.sync_rounded
                            : _presenceReady && _presence.isConnected
                                ? Icons.cloud_done_rounded
                                : Icons.cloud_off_rounded,
                        size: 14,
                        color: _presenceConnecting
                            ? const Color(0xFFD8CC7A)
                            : _presenceReady && _presence.isConnected
                                ? const Color(0xFF75D6A5)
                                : const Color(0xFFE0A0A0),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          _presenceConnecting
                              ? _tr('Подключение к Steam для фонового режима…', 'Connecting to Steam for background mode…')
                              : _presenceReady && _presence.isConnected
                                  ? _tr('Фоновое соединение со Steam готово', 'Background Steam connection is ready')
                                  : _presenceError ??
                                      (_auth.authMethod == 'credentials'
                                          ? _tr('Фоновое соединение не готово. «Начать» повторит подключение.', 'Background connection is not ready. Start will retry.')
                                          : _tr('Для фонового режима нужен вход по логину.', 'Background mode requires username sign-in.')),
                          style: const TextStyle(color: Color(0xFF9EA8BD), fontSize: 10.5),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const Icon(Icons.check_circle, color: Color(0xFF75D6A5)),
          ],
        ),
      ),
    );
  }

  Widget _buildStartStopButtons() {
    final hasActiveGames = _activeAppIds.isNotEmpty;
    return Row(
      children: [
        Expanded(
          child: FilledButton.icon(
            onPressed: _busy || _emergencyStopInProgress || hasActiveGames || _games.isEmpty
                ? null
                : _startAllGames,
            icon: _busy || _emergencyStopInProgress
                ? const SizedBox(width: 17, height: 17, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.play_arrow_rounded, size: 20),
            label: Text(_tr('Начать', 'Start'), style: const TextStyle(fontWeight: FontWeight.w800)),
            style: FilledButton.styleFrom(
              backgroundColor: const Color(0xFF7654D8),
              foregroundColor: Colors.white,
              padding: const EdgeInsets.symmetric(vertical: 14),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            ),
          ),
        ),
        const SizedBox(width: 9),
        Expanded(
          child: OutlinedButton.icon(
            onPressed: _busy || _emergencyStopInProgress || !hasActiveGames
                ? null
                : _stopAllGames,
            icon: const Icon(Icons.stop_rounded, size: 18),
            label: Text(_tr('Стоп', 'Stop'), style: const TextStyle(fontWeight: FontWeight.w800)),
            style: OutlinedButton.styleFrom(
              foregroundColor: const Color(0xFFFF9AAA),
              side: const BorderSide(color: Color(0xFF8A4054)),
              padding: const EdgeInsets.symmetric(vertical: 14),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildLibraryCard() {
    final hasActiveGames = _activeAppIds.isNotEmpty;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(22),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(child: _sectionTitle(Icons.library_music_outlined, _tr('Мои игры', 'My games'))),
                TextButton.icon(
                  onPressed: _showStatistics,
                  icon: const Icon(Icons.query_stats_rounded, size: 17),
                  label: Text(_tr('Статистика', 'Statistics')),
                  style: TextButton.styleFrom(foregroundColor: const Color(0xFFD1C4FF)),
                ),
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
                'Библиотека изначально пустая. Добавь игры по Steam AppID и выбери нужные. «Начать» отправляет выбранные AppID, а «Стоп» отправляет пустой список. Steam не подтверждает начисление часов.',
                'The library starts empty. Add games by Steam AppID and select the ones you need. “Start” submits the selected AppIDs, while “Stop” sends an empty list. Steam does not confirm playtime credit.',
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
            if (_games.isEmpty) ...[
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
              ),
              const SizedBox(height: 12),
              _buildStartStopButtons(),
            ]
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
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            _tr('Игр в списке: ${_games.length}',
                                'Games in list: ${_games.length}'),
                            style: TextStyle(color: hasActiveGames ? const Color(0xFF8FE0B6) : const Color(0xFFC9BAFF), fontWeight: FontWeight.w800, fontSize: 13),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Text(
                          _tr('Игр выбрано: ${_selectedAppIds.length} / $_maxConcurrentGames',
                              'Games selected: ${_selectedAppIds.length} / $_maxConcurrentGames'),
                          textAlign: TextAlign.end,
                          style: const TextStyle(color: Color(0xFFAFA1E8), fontWeight: FontWeight.w700, fontSize: 12),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: FilledButton.icon(
                            onPressed: _busy || _emergencyStopInProgress || hasActiveGames || _games.isEmpty
                                ? null
                                : _startAllGames,
                            icon: _busy || _emergencyStopInProgress
                                ? const SizedBox(width: 17, height: 17, child: CircularProgressIndicator(strokeWidth: 2))
                                : const Icon(Icons.play_arrow_rounded, size: 20),
                            label: Text(_tr('Начать', 'Start'), style: const TextStyle(fontWeight: FontWeight.w800)),
                            style: FilledButton.styleFrom(
                              backgroundColor: const Color(0xFF7654D8),
                              foregroundColor: Colors.white,
                              padding: const EdgeInsets.symmetric(vertical: 14),
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                            ),
                          ),
                        ),
                        const SizedBox(width: 9),
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: _busy || _emergencyStopInProgress || !hasActiveGames
                                ? null
                                : _stopAllGames,
                            icon: const Icon(Icons.stop_rounded, size: 18),
                            label: Text(_tr('Стоп', 'Stop'), style: const TextStyle(fontWeight: FontWeight.w800)),
                            style: OutlinedButton.styleFrom(
                              foregroundColor: const Color(0xFFFF9AAA),
                              side: const BorderSide(color: Color(0xFF8A4054)),
                              padding: const EdgeInsets.symmetric(vertical: 14),
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Text(
                      _tr(
                        'Chronix отправляет выбранные AppID через SteamKit2 как статус активных игр. Ответ helper подтверждает только отправку команды, а не принятие статуса Steam или начисление часов. Для этого режима требуется вход по логину с сохранённой сессией.',
                        'Chronix submits selected AppIDs through SteamKit2 as an active-games status. The helper response confirms only that the command was sent, not that Steam accepted the status or credited playtime. This mode requires username sign-in with a remembered session.',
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
                      'Этот режим отправляет статус активных игр через сторонний SteamKit2. Steam может игнорировать статус или изменить протокол. Ответ об отправке команды не подтверждает начисление часов; способ не поддерживается Valve официально.',
                      'This mode sends an active-games status through the third-party SteamKit2 library. Steam may ignore the status or change its protocol. A successful send does not confirm that hours were recorded; Valve does not officially support this method.',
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
    final selected = _selectedAppIds.contains(game.appId);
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
                      'Steam AppID ${game.appId} · ${active ? _tr('Запрос статуса отправлен', 'Status request sent') : selected ? _tr('Выбрана', 'Selected') : _tr('Нажми, чтобы выбрать', 'Click to select')}',
                      style: const TextStyle(color: Color(0xFF929CB2), fontSize: 11),
                    ),
                  ],
                ),
              ),
              Icon(
                selected ? Icons.check_box_rounded : Icons.check_box_outline_blank_rounded,
                color: selected ? const Color(0xFFB9A5FF) : const Color(0xFF59647D),
                size: 21,
              ),
              const SizedBox(width: 7),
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
