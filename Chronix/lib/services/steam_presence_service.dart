import 'dart:async';
import 'dart:convert';
import 'dart:io';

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
  final Map<int, Completer<void>> _pendingRequests = <int, Completer<void>>{};
  int _nextRequestId = 0;

  bool get isConnected => _process != null;

  Future<void> start() async {
    if (_process != null) return;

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
        final error = StateError('Steam presence connection ended (exit code $code).');
        if (!ready.isCompleted) ready.completeError(error);
        _failPending(error);
        _process = null;
        _readyCompleter = null;
      }
    });

    try {
      await ready.future.timeout(const Duration(seconds: 45));
    } catch (_) {
      if (identical(_process, process)) {
        process.kill();
        _process = null;
      }
      rethrow;
    }
  }

  Future<void> setGames(Iterable<String> appIds) async {
    final parsed = appIds.map(int.tryParse).toList();
    if (parsed.length > 64 || parsed.any((id) => id == null || id <= 0 || id > 0xFFFFFFFF)) {
      throw ArgumentError('Steam AppID list may contain up to 64 valid positive IDs; an empty list clears all games.');
    }
    final ids = parsed.cast<int>().toSet().toList()..sort();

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
      onDisconnected?.call(message);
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

  Future<void> close() async {
    final process = _process;
    if (process == null) return;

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

    await _stdoutSubscription?.cancel();
    await _stderrSubscription?.cancel();
    _stdoutSubscription = null;
    _stderrSubscription = null;
    _process = null;
    _readyCompleter = null;
  }

  /// Attempts to clear the active AppID list, then shuts down the helper.
  /// If the helper does not exit cleanly, its process is force-killed.
  /// Returns whether the helper acknowledged sending the empty list; Steam
  /// itself does not provide confirmation that the displayed status cleared.
  Future<EmergencyStopResult> emergencyStop() async {
    final process = _process;
    if (process == null) return EmergencyStopResult.noProcess;

    var clearAccepted = false;
    final requestId = ++_nextRequestId;
    final completer = Completer<void>();
    _pendingRequests[requestId] = completer;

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
  }

}
