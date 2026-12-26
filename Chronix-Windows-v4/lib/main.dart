import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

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

  final AuthService _auth = AuthService();
  final TextEditingController _appIdController = TextEditingController();

  List<GameEntry> _games = [];
  String? _steamId;
  String? _message;
  bool _messageIsError = false;
  bool _loading = true;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _restore();
  }

  @override
  void dispose() {
    _appIdController.dispose();
    _auth.dispose();
    super.dispose();
  }

  Future<void> _restore() async {
    try {
      final preferences = await SharedPreferences.getInstance();
      // Remove the legacy editable server address saved by older Chronix builds.
      await preferences.remove('apiBaseUrl');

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

      await _auth.restoreSession();
      _steamId = _auth.steamId;
    } catch (error) {
      _setMessage('Не удалось загрузить настройки: $error', isError: true);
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

  Future<void> _signIn() async {
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _message = null;
    });

    try {
      final server = _authBaseUrl.trim();
      if (server.isEmpty) {
        throw Exception(
          'Сервис входа Steam ещё не настроен для этой сборки. Разработчику нужно задать CHRONIX_AUTH_BASE_URL в настройках GitHub Actions.',
        );
      }
      final steamId = await _auth.signIn(server);
      if (!mounted) return;
      setState(() {
        _steamId = steamId;
        _message = 'Аккаунт Steam успешно подключён.';
        _messageIsError = false;
      });
    } catch (error) {
      _setMessage(_cleanError(error), isError: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _signOut() async {
    setState(() => _busy = true);
    try {
      await _auth.signOut();
      if (!mounted) return;
      setState(() {
        _steamId = null;
        _message = 'Вы вышли из аккаунта Steam.';
        _messageIsError = false;
      });
    } catch (error) {
      _setMessage('Не удалось выйти из аккаунта: $error', isError: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _addGame() async {
    final appId = _appIdController.text.trim();
    if (!RegExp(r'^\d{1,12}$').hasMatch(appId)) {
      _setMessage('AppID должен содержать от 1 до 12 цифр.', isError: true);
      return;
    }
    if (_games.any((game) => game.appId == appId)) {
      _setMessage('Игра с AppID $appId уже добавлена.', isError: true);
      return;
    }

    setState(() {
      _games = [..._games, GameEntry(appId: appId)];
      _appIdController.clear();
      _message = 'Игра $appId добавлена в список.';
      _messageIsError = false;
    });
    await _saveGames();
  }

  Future<void> _removeGame(String appId) async {
    setState(() {
      _games = _games.where((game) => game.appId != appId).toList();
      _message = 'Игра $appId удалена из списка.';
      _messageIsError = false;
    });
    await _saveGames();
  }

  Future<void> _launchGame(String appId) async {
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      await GameLauncher.launchLocal(appId);
      _setMessage(
        'Команда запуска $appId отправлена Steam. Убедись, что клиент Steam открыт и игра действительно запустилась.',
        isError: false,
      );
    } catch (error) {
      _setMessage(_cleanError(error), isError: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _setMessage(String message, {required bool isError}) {
    if (!mounted) return;
    setState(() {
      _message = message;
      _messageIsError = isError;
    });
  }

  String _cleanError(Object error) =>
      error.toString().replaceFirst('Exception: ', '').replaceFirst('Bad state: ', '');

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
          if (_steamId != null)
            IconButton(
              tooltip: 'Выйти из Steam',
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
              if (_steamId == null) _buildLoginCard() else ...[
                _buildAccountCard(),
                const SizedBox(height: 16),
                _buildLibraryCard(),
              ],
              const SizedBox(height: 24),
              const Center(
                child: Text(
                  'CHRONIX  •  STEAM GAME LAUNCHER',
                  style: TextStyle(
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
          const SizedBox(height: 2),
          const Text(
            'Chronix не запрашивает и не сохраняет ваши логин и пароль: вход проходит на официальной странице Steam. Программа отправляет Steam команду запуска выбранной игры и не изменяет её файлы. Мы не можем гарантировать отсутствие VAC- или иных ограничений — всегда соблюдайте правила Steam и конкретной игры. Исходный код открыт на GitHub и доступен для проверки. Приложение бесплатное. Возможность добровольно поддержать разработчика можно будет добавить после настройки ссылки поддержки.',
            style: TextStyle(color: Color(0xFFADB5C7), height: 1.55, fontSize: 13),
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

  Widget _steamCredentialHint(String label, String hint, IconData icon) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
      decoration: BoxDecoration(
        color: const Color(0xFF0C1120),
        borderRadius: BorderRadius.circular(13),
        border: Border.all(color: const Color(0xFF2A334B)),
      ),
      child: Row(
        children: [
          Icon(icon, size: 19, color: const Color(0xFF9B7BFF)),
          const SizedBox(width: 11),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
                const SizedBox(height: 3),
                Text(hint, style: const TextStyle(color: Color(0xFF929CB2), fontSize: 11)),
              ],
            ),
          ),
          const Icon(Icons.open_in_new_rounded, size: 15, color: Color(0xFF68728A)),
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
            _sectionTitle(Icons.lock_outline_rounded, 'Вход в Steam'),
            const SizedBox(height: 9),
            const Text(
              'После нажатия кнопки откроется официальная страница Steam. Введите данные там и подтвердите вход через Steam Guard. Chronix не получает и не сохраняет ваш пароль.',
              style: TextStyle(color: Color(0xFFA7B0C4), fontSize: 12, height: 1.5),
            ),
            const SizedBox(height: 18),
            _steamCredentialHint(
              'Логин',
              'Вводится на официальной странице Steam',
              Icons.account_circle_outlined,
            ),
            const SizedBox(height: 10),
            _steamCredentialHint(
              'Пароль',
              'Вводится только на официальной странице Steam',
              Icons.lock_outline_rounded,
            ),
            const SizedBox(height: 15),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: (_busy || !authConfigured) ? null : _signIn,
                icon: _busy
                    ? const SizedBox(width: 17, height: 17, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.verified_user_outlined, size: 19),
                label: Text(
                  _busy
                      ? 'Ожидание подтверждения Steam Guard…'
                      : 'Подтвердить вход через Steam Guard',
                ),
                style: FilledButton.styleFrom(
                  backgroundColor: ChronixApp.accent,
                  foregroundColor: Colors.white,
                  disabledBackgroundColor: const Color(0xFF343047),
                  disabledForegroundColor: const Color(0xFF9A94AE),
                  padding: const EdgeInsets.symmetric(vertical: 16),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(13)),
                ),
              ),
            ),
            const SizedBox(height: 12),
            Text(
              authConfigured
                  ? 'Логин, пароль и код Steam Guard вводятся на домене steamcommunity.com. После подтверждения вернитесь в Chronix.'
                  : 'Авторизация пока не настроена владельцем сборки. Разработчику нужно подключить HTTPS-сервис входа в настройках GitHub Actions.',
              style: const TextStyle(color: Color(0xFF7E879C), fontSize: 11, height: 1.45),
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
                  const Text('Steam подключён', style: TextStyle(fontWeight: FontWeight.w700)),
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
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(22),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(child: _sectionTitle(Icons.library_music_outlined, 'Мои игры')),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  decoration: BoxDecoration(
                    color: const Color(0xFF9B7BFF).withValues(alpha: .13),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Text(
                    '${_games.length} ${_games.length == 1 ? 'ИГРА' : 'ИГР'}',
                    style: const TextStyle(color: Color(0xFFC9BAFF), fontSize: 10, fontWeight: FontWeight.w800),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 9),
            const Text(
              'Укажи AppID из адреса страницы игры в Steam Store. Например, для Counter-Strike 2 — 730.',
              style: TextStyle(color: Color(0xFFA7B0C4), fontSize: 12, height: 1.5),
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
                    decoration: const InputDecoration(
                      hintText: 'Steam AppID, например 730',
                      prefixIcon: Icon(Icons.tag_rounded),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                FilledButton.icon(
                  onPressed: _addGame,
                  icon: const Icon(Icons.add_rounded, size: 19),
                  label: const Text('Добавить'),
                  style: FilledButton.styleFrom(
                    backgroundColor: ChronixApp.accent,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(horizontal: 17, vertical: 17),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(13)),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 17),
            if (_games.isEmpty)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(vertical: 28, horizontal: 18),
                decoration: BoxDecoration(
                  color: const Color(0xFF0C1120),
                  borderRadius: BorderRadius.circular(15),
                  border: Border.all(color: const Color(0xFF252D42)),
                ),
                child: const Column(
                  children: [
                    Icon(Icons.sports_esports_outlined, size: 30, color: Color(0xFF747F98)),
                    SizedBox(height: 9),
                    Text('Список пока пуст', style: TextStyle(fontWeight: FontWeight.w700)),
                    SizedBox(height: 4),
                    Text('Добавь первую игру по её AppID.', style: TextStyle(color: Color(0xFF828DA4), fontSize: 11)),
                  ],
                ),
              )
            else
              Column(
                children: [
                  for (var index = 0; index < _games.length; index++) ...[
                    if (index > 0) const Divider(height: 1, color: Color(0xFF273047)),
                    _gameRow(_games[index]),
                  ],
                ],
              ),
            const SizedBox(height: 16),
            const Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.info_outline_rounded, color: Color(0xFF929CB2), size: 16),
                SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Chronix отправляет Steam команду запуска. Чтобы часы засчитывались, Steam должен быть запущен, а игра — действительно работать.',
                    style: TextStyle(color: Color(0xFF929CB2), fontSize: 11, height: 1.45),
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
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 11),
      child: Row(
        children: [
          Container(
            width: 42,
            height: 42,
            decoration: BoxDecoration(
              color: const Color(0xFF24203A),
              borderRadius: BorderRadius.circular(12),
            ),
            child: const Icon(Icons.sports_esports_rounded, color: Color(0xFFB9A5FF), size: 21),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Steam AppID ${game.appId}', style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
                const SizedBox(height: 4),
                const Text('Запуск через клиент Steam', style: TextStyle(color: Color(0xFF929CB2), fontSize: 11)),
              ],
            ),
          ),
          FilledButton.icon(
            onPressed: _busy ? null : () => _launchGame(game.appId),
            icon: const Icon(Icons.play_arrow_rounded, size: 18),
            label: const Text('Запустить'),
            style: FilledButton.styleFrom(
              backgroundColor: const Color(0xFF7654D8),
              foregroundColor: Colors.white,
              padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 12),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(11)),
            ),
          ),
          const SizedBox(width: 3),
          IconButton(
            tooltip: 'Удалить игру',
            onPressed: _busy ? null : () => _removeGame(game.appId),
            icon: const Icon(Icons.delete_outline_rounded, color: Color(0xFF929CB2)),
          ),
        ],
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
