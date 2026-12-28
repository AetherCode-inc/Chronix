import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';

enum EmergencyStopResult { noProcess, clearAccepted, clearNotConfirmed }

/// Keeps a verified SteamKit2 sidecar connected and updates the list of AppIDs
/// Steam is told are currently being played. No game executable is launched.
class SteamPresenceService {
  SteamPresenceService({required this.helperProvider, this.onDisconnected});

  final Future<File> Function() helperProvider;
  final void Function(String message)? onDisconnected;

  Process? _process;
  StreamSubscription<String>? _stdoutSubscription;
  StreamSubscription<List<int>>? _stderrSubscription;
  Completer<void>? _readyCompleter;
  Future<void>? _startFuture;
  bool _expectedShutdown = false;
  final Map<int, Completer<void>> _pendingRequests = <int, Completer<void>>{};
  static const MethodChannel _androidSteamChannel = MethodChannel('com.chronix/steam_auth');
  bool _androidConnected = false;
  Timer? _androidHealthTimer;
  bool _androidHealthCheckInFlight = false;
  int _nextRequestId = 0;

  bool get isConnected => Platform.isAndroid
      ? _androidConnected
      : _process != null && (_readyCompleter?.isCompleted ?? false);

  /// Starts one SteamKit2 sidecar and waits until Steam has accepted its login.
  /// Concurrent callers share the same in-flight startup and cannot send a
  /// request before the ready callback has arrived.
  Future<void> start() async {
    if (Platform.isAndroid) {
      final connected = await _androidSteamChannel.invokeMethod<bool>('isLoggedIn') ?? false;
      _androidConnected = connected;
      if (!connected) {
        throw StateError('Нет активного соединения со Steam. Повтори вход или нажми «Начать» ещё раз.');
      }
      // The native foreground service owns Android health monitoring and
      // reconnection. A Dart timer must not stop that service on a transient drop.
      return;
    }

    final pendingStart = _startFuture;
    if (pendingStart != null) return pendingStart;

    final process = _process;
    if (process != null) {
      final ready = _readyCompleter;
      if (ready == null) {
        return Future<void>.error(
          StateError('Steam presence helper is running without a readiness signal.'),
        );
      }
      return ready.future;
    }

    late final Future<void> startFuture;
    startFuture = _startInternal();
    _startFuture = startFuture;
    return startFuture.whenComplete(() {
      if (identical(_startFuture, startFuture)) {
        _startFuture = null;
      }
    });
  }

  void _startAndroidConnectionMonitor() {
    if (!Platform.isAndroid || _androidHealthTimer != null) return;

    _androidHealthTimer = Timer.periodic(const Duration(seconds: 15), (_) async {
      if (_androidHealthCheckInFlight) return;
      _androidHealthCheckInFlight = true;
      try {
        final connected =
            await _androidSteamChannel.invokeMethod<bool>('isLoggedIn') ?? false;
        final wasConnected = _androidConnected;
        _androidConnected = connected;
        if (wasConnected && !connected) {
          _androidHealthTimer?.cancel();
          _androidHealthTimer = null;
          onDisconnected?.call(
            'Соединение со Steam на Android завершилось. Нажми «Начать», чтобы подключиться заново.',
          );
        }
      } catch (_) {
        final wasConnected = _androidConnected;
        _androidConnected = false;
        if (wasConnected) {
          _androidHealthTimer?.cancel();
          _androidHealthTimer = null;
          onDisconnected?.call(
            'Не удалось проверить соединение со Steam на Android. Нажми «Начать», чтобы подключиться заново.',
          );
        }
      } finally {
        _androidHealthCheckInFlight = false;
      }
    });
  }

  Future<void> _startInternal() async {
    final helper = await helperProvider();
    final process = await Process.start(helper.path, const ['presence'], runInShell: false);
    _process = process;
    final ready = Completer<void>();
    _readyCompleter = ready;

    _stdoutSubscription = process.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(
      _handleLine,
      onError: (Object error) => _failPending(error),
      onDone: () => _failPending(StateError('Steam presence helper closed its output stream.')),
    );
    _stderrSubscription = process.stderr.listen((_) {});

    process.exitCode.then((code) {
      if (identical(_process, process)) {
        final wasReady = ready.isCompleted;
        final error = StateError('Steam presence connection ended (exit code $code).');
        if (!ready.isCompleted) ready.completeError(error);
        _failPending(error);
        _process = null;
        _readyCompleter = null;
        if (wasReady && !_expectedShutdown) {
          onDisconnected?.call('Соединение со Steam helper завершилось (код $code).');
        }
      }
    });

    try {
      await ready.future.timeout(const Duration(seconds: 45));
    } catch (_) {
      if (identical(_process, process)) {
        process.kill();
        _process = null;
        _readyCompleter = null;
      }
      await _stdoutSubscription?.cancel();
      await _stderrSubscription?.cancel();
      _stdoutSubscription = null;
      _stderrSubscription = null;
      rethrow;
    }
  }

  Future<void> setGames(Iterable<String> appIds) async {
    final parsed = appIds.map(int.tryParse).toList();
    if (parsed.length > 64 || parsed.any((id) => id == null || id <= 0 || id > 0xFFFFFFFF)) {
      throw ArgumentError('Steam AppID list may contain up to 64 valid positive IDs; an empty list clears all games.');
    }
    final ids = parsed.cast<int>().toSet().toList()..sort();

    if (Platform.isAndroid) {
      await start();
      final error = await _androidSteamChannel.invokeMethod<String>(
        'setGamesPlayed',
        {'appIds': jsonEncode(ids.map((id) => id.toString()).toList())},
      );
      if (error != null && error.trim().isNotEmpty) {
        throw StateError(error);
      }
      return;
    }

    await start();
    final process = _process;
    if (process == null) throw StateError('Steam presence connection is not available.');

    final requestId = ++_nextRequestId;
    final completer = Completer<void>();
    _pendingRequests[requestId] = completer;
    try {
      process.stdin.writeln(jsonEncode({'requestId': requestId, 'appIds': ids}));
      await process.stdin.flush();
      await completer.future.timeout(const Duration(seconds: 12));
    } finally {
      _pendingRequests.remove(requestId);
    }
  }

  void _handleLine(String line) {
    Map<String, dynamic> data;
    try {
      data = jsonDecode(line) as Map<String, dynamic>;
    } catch (_) {
      return;
    }

    final status = data['status'];
    if (status == 'disconnected') {
      final message = data['message'] as String? ?? 'Соединение со Steam было прервано.';
      final process = _process;
      _process = null;
      _readyCompleter = null;
      _failPending(StateError(message));
      if (!_expectedShutdown) onDisconnected?.call(message);
      if (process != null) process.kill();
      return;
    }

    if (status == 'ready') {
      final ready = _readyCompleter;
      if (ready != null && !ready.isCompleted) ready.complete();
      return;
    }

    final requestId = data['requestId'];
    if (requestId is int) {
      final pending = _pendingRequests[requestId];
      if (pending != null && !pending.isCompleted) {
        if (status == 'games_sent') {
          pending.complete();
        } else if (status == 'error') {
          pending.completeError(StateError(data['message'] as String? ?? 'Steam rejected the game list.'));
        }
      }
    }

    if (status == 'error') {
      final ready = _readyCompleter;
      if (ready != null && !ready.isCompleted) {
        ready.completeError(StateError(data['message'] as String? ?? 'Could not connect to Steam.'));
      }
    }
  }

  void _failPending(Object error) {
    final ready = _readyCompleter;
    if (ready != null && !ready.isCompleted) ready.completeError(error);
    for (final completer in _pendingRequests.values) {
      if (!completer.isCompleted) completer.completeError(error);
    }
  }

  Future<void> detachForBackground() async {
    if (!Platform.isAndroid) return;
    _androidHealthTimer?.cancel();
    _androidHealthTimer = null;
    _androidConnected = false;
  }

  Future<void> close() async {
    if (Platform.isAndroid) {
      _androidHealthTimer?.cancel();
      _androidHealthTimer = null;
      try {
        await emergencyStop();
      } catch (_) {
        // App teardown must not be blocked by a native bridge shutdown error.
      }
      return;
    }

    final pendingStart = _startFuture;
    if (_process == null && pendingStart != null) {
      try {
        await pendingStart;
      } catch (_) {
        return;
      }
    }

    final process = _process;
    if (process == null) return;

    _expectedShutdown = true;
    try {
      try {
        await setGames(const <String>[]);
      } catch (_) {
        // Continue closing the process; it also sends an empty game list on exit.
      }

      try {
        process.stdin.writeln(jsonEncode({'command': 'exit'}));
        await process.stdin.flush();
        await process.stdin.close();
        await process.exitCode.timeout(const Duration(seconds: 6));
      } catch (_) {
        process.kill();
      }
    } finally {
      await _stdoutSubscription?.cancel();
      await _stderrSubscription?.cancel();
      _stdoutSubscription = null;
      _stderrSubscription = null;
      if (identical(_process, process)) _process = null;
      _readyCompleter = null;
      _expectedShutdown = false;
    }
  }

  /// Attempts to clear the active AppID list, then shuts down the helper.
  /// If the helper does not exit cleanly, its process is force-killed.
  /// Returns whether the helper acknowledged sending the empty list; Steam
  /// itself does not provide confirmation that the displayed status cleared.
  Future<EmergencyStopResult> emergencyStop() async {
    if (Platform.isAndroid) {
      _androidHealthTimer?.cancel();
      _androidHealthTimer = null;
      final result = await _androidSteamChannel.invokeMethod<String>('emergencyStop');
      _androidConnected = false;
      return result == 'clear_submitted'
          ? EmergencyStopResult.clearNotConfirmed
          : EmergencyStopResult.noProcess;
    }

    final process = _process;
    if (process == null) return EmergencyStopResult.noProcess;

    _expectedShutdown = true;
    var clearAccepted = false;
    final requestId = ++_nextRequestId;
    final completer = Completer<void>();
    _pendingRequests[requestId] = completer;

    try {
      try {
        process.stdin.writeln(jsonEncode({
          'requestId': requestId,
          'appIds': <int>[],
        }));
        await process.stdin.flush();
        await completer.future.timeout(const Duration(seconds: 3));
        clearAccepted = true;
      } catch (_) {
        // Continue with process shutdown even when the clear request times out.
      } finally {
        _pendingRequests.remove(requestId);
      }

      try {
        if (identical(_process, process)) {
          process.stdin.writeln(jsonEncode({'command': 'exit'}));
          await process.stdin.flush();
          await process.stdin.close();
        }
        await process.exitCode.timeout(const Duration(seconds: 4));
      } catch (_) {
        // Last resort: do not leave a stuck helper process running.
        process.kill();
        try {
          await process.exitCode.timeout(const Duration(seconds: 2));
        } catch (_) {
          // The OS may still be completing process teardown.
        }
      }

      await _stdoutSubscription?.cancel();
      await _stderrSubscription?.cancel();
      _stdoutSubscription = null;
      _stderrSubscription = null;
      _process = null;
      _readyCompleter = null;
      _failPending(StateError('Steam presence helper was stopped by emergency stop.'));

      return clearAccepted
          ? EmergencyStopResult.clearAccepted
          : EmergencyStopResult.clearNotConfirmed;
    } finally {
      _expectedShutdown = false;
    }
  }

}
