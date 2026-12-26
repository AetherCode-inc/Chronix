import 'dart:io';

import 'package:url_launcher/url_launcher.dart';

class GameLauncher {
  static const String _cs2AppId = '730';
  static Future<Set<String>>? _steamLibrariesCache;

  static Future<void> launchLocal(String appId) async {
    _validateAppId(appId);
    if (!Platform.isWindows) {
      throw UnsupportedError('Chronix currently supports game launch on Windows only.');
    }

    final uri = Uri.parse('steam://run/$appId');
    final launched = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!launched) {
      throw Exception(
        'Не удалось передать команду запуска клиенту Steam. Установи Steam и запусти его перед повторной попыткой.',
      );
    }
  }

  /// Checks whether an AppID's game process is currently running.
  /// Uses the appmanifest install directory, plus a CS2-specific fallback.
  static Future<bool> isRunningLocal(String appId) async {
    _validateAppId(appId);
    if (!Platform.isWindows) return false;

    final gameDirectory = await _findGameDirectory(appId);
    final result = await _runPowerShell(_processQueryScript(appId, gameDirectory));
    if (result.exitCode != 0) {
      throw Exception('Не удалось проверить состояние процесса игры через Windows.');
    }
    return result.stdout.toString().contains('RUNNING');
  }

  /// Stops only processes under the game's install directory. Steam itself
  /// remains open. CS2 (AppID 730) has a process-name fallback if its
  /// appmanifest cannot be found by the library resolver.
  static Future<bool> stopLocal(String appId) async {
    _validateAppId(appId);
    if (!Platform.isWindows) {
      throw UnsupportedError('Chronix currently supports stopping games on Windows only.');
    }

    final gameDirectory = await _findGameDirectory(appId);
    if (gameDirectory == null && appId != _cs2AppId) {
      throw Exception(
        'Не удалось определить папку игры в библиотеках Steam. Проверь установку игры и путь к библиотеке Steam.',
      );
    }

    final result = await _runPowerShell(
      _stopProcessScript(appId, gameDirectory),
      timeout: const Duration(seconds: 30),
    );
    final output = result.stdout.toString();
    if (result.exitCode != 0 || output.contains('STOP_FAILED')) {
      throw Exception('Не удалось закрыть процесс игры через Windows. Возможно, нужны права администратора.');
    }
    if (output.contains('NOT_RUNNING')) return false;
    return output.contains('STOPPED');
  }

  static Future<ProcessResult> _runPowerShell(
    String command, {
    Duration timeout = const Duration(seconds: 12),
  }) {
    return Process.run(
      'powershell.exe',
      <String>[
        '-NoProfile',
        '-NonInteractive',
        '-ExecutionPolicy',
        'Bypass',
        '-Command',
        command,
      ],
    ).timeout(timeout);
  }

  static String _processQueryScript(String appId, String? gameDirectory) {
    final root = gameDirectory == null ? '' : _escapePowerShell(gameDirectory);
    return '''
\$appId = '$appId'
\$root = '$root'
\$found = @()
if (-not [string]::IsNullOrWhiteSpace(\$root)) {
  \$fullRoot = [System.IO.Path]::GetFullPath(\$root).TrimEnd([System.IO.Path]::DirectorySeparatorChar)
  \$prefix = \$fullRoot + [System.IO.Path]::DirectorySeparatorChar
  \$found = @(Get-CimInstance Win32_Process -ErrorAction SilentlyContinue | Where-Object {
    \$_.ExecutablePath -and \$_.ExecutablePath.StartsWith(\$prefix, [System.StringComparison]::OrdinalIgnoreCase)
  })
}
if (\$found.Count -eq 0 -and \$appId -eq '$_cs2AppId') {
  \$names = @('cs2.exe', 'csgo.exe')
  \$found = @(Get-CimInstance Win32_Process -ErrorAction SilentlyContinue | Where-Object { \$names -contains \$_.Name })
}
if (\$found.Count -gt 0) { Write-Output 'RUNNING' } else { Write-Output 'NOT_RUNNING' }
''';
  }

  static String _stopProcessScript(String appId, String? gameDirectory) {
    final root = gameDirectory == null ? '' : _escapePowerShell(gameDirectory);
    return '''
\$appId = '$appId'
\$root = '$root'
\$targets = @()
if (-not [string]::IsNullOrWhiteSpace(\$root)) {
  \$fullRoot = [System.IO.Path]::GetFullPath(\$root).TrimEnd([System.IO.Path]::DirectorySeparatorChar)
  \$prefix = \$fullRoot + [System.IO.Path]::DirectorySeparatorChar
  \$targets = @(Get-CimInstance Win32_Process -ErrorAction SilentlyContinue | Where-Object {
    \$_.ExecutablePath -and \$_.ExecutablePath.StartsWith(\$prefix, [System.StringComparison]::OrdinalIgnoreCase)
  })
}
if (\$targets.Count -eq 0 -and \$appId -eq '$_cs2AppId') {
  \$names = @('cs2.exe', 'csgo.exe')
  \$targets = @(Get-CimInstance Win32_Process -ErrorAction SilentlyContinue | Where-Object { \$names -contains \$_.Name })
}
if (\$targets.Count -eq 0) { Write-Output 'NOT_RUNNING'; exit 0 }
foreach (\$target in \$targets) {
  \$gameProcess = Get-Process -Id \$target.ProcessId -ErrorAction SilentlyContinue
  if (\$gameProcess) { [void]\$gameProcess.CloseMainWindow() }
}
Start-Sleep -Seconds 3
\$remaining = @()
if (-not [string]::IsNullOrWhiteSpace(\$root)) {
  \$remaining = @(Get-CimInstance Win32_Process -ErrorAction SilentlyContinue | Where-Object {
    \$_.ExecutablePath -and \$_.ExecutablePath.StartsWith(\$prefix, [System.StringComparison]::OrdinalIgnoreCase)
  })
}
if (\$remaining.Count -eq 0 -and \$appId -eq '$_cs2AppId') {
  \$names = @('cs2.exe', 'csgo.exe')
  \$remaining = @(Get-CimInstance Win32_Process -ErrorAction SilentlyContinue | Where-Object { \$names -contains \$_.Name })
}
foreach (\$target in \$remaining) {
  Stop-Process -Id \$target.ProcessId -Force -ErrorAction SilentlyContinue
}
Start-Sleep -Milliseconds 500
\$stillRunning = @()
if (-not [string]::IsNullOrWhiteSpace(\$root)) {
  \$stillRunning = @(Get-CimInstance Win32_Process -ErrorAction SilentlyContinue | Where-Object {
    \$_.ExecutablePath -and \$_.ExecutablePath.StartsWith(\$prefix, [System.StringComparison]::OrdinalIgnoreCase)
  })
}
if (\$stillRunning.Count -eq 0 -and \$appId -eq '$_cs2AppId') {
  \$names = @('cs2.exe', 'csgo.exe')
  \$stillRunning = @(Get-CimInstance Win32_Process -ErrorAction SilentlyContinue | Where-Object { \$names -contains \$_.Name })
}
if (\$stillRunning.Count -gt 0) { Write-Output 'STOP_FAILED'; exit 2 }
Write-Output 'STOPPED'
''';
  }

  static String _escapePowerShell(String value) => value.replaceAll("'", "''");

  static void _validateAppId(String appId) {
    if (!RegExp(r'^\d{1,12}$').hasMatch(appId)) {
      throw ArgumentError.value(appId, 'appId', 'Invalid Steam AppID');
    }
  }

  static Future<String?> _findGameDirectory(String appId) async {
    final libraries = await _findSteamLibraries();
    for (final library in libraries) {
      final manifest = File('$library\\steamapps\\appmanifest_$appId.acf');
      if (!await manifest.exists()) continue;

      final contents = await manifest.readAsString();
      final installMatch = RegExp(r'"installdir"\s+"([^"]+)"', caseSensitive: false)
          .firstMatch(contents);
      if (installMatch == null) continue;

      final installDirectory = installMatch.group(1)!;
      final gameDirectory = Directory('$library\\steamapps\\common\\$installDirectory');
      if (await gameDirectory.exists()) return gameDirectory.absolute.path;
    }
    return null;
  }

  static Future<Set<String>> _findSteamLibraries() async {
    final libraries = await (_steamLibrariesCache ??= _discoverSteamLibraries());
    if (libraries.isEmpty) _steamLibrariesCache = null;
    return libraries;
  }

  static Future<Set<String>> _discoverSteamLibraries() async {
    final roots = <String>{};
    final programFilesX86 = Platform.environment['ProgramFiles(x86)'];
    final programFiles = Platform.environment['ProgramFiles'];
    if (programFilesX86 != null) roots.add('$programFilesX86\\Steam');
    if (programFiles != null) roots.add('$programFiles\\Steam');

    const registryKeys = <String>[
      r'HKCU\Software\Valve\Steam',
      r'HKLM\Software\Valve\Steam',
      r'HKLM\Software\WOW6432Node\Valve\Steam',
    ];
    for (final key in registryKeys) {
      for (final valueName in <String>['SteamPath', 'InstallPath']) {
        try {
          final registry = await Process.run('reg.exe', <String>['query', key, '/v', valueName])
              .timeout(const Duration(seconds: 4));
          if (registry.exitCode != 0) continue;
          final match = RegExp(
            '$valueName\\s+REG_\\w+\\s+(.+)',
            caseSensitive: false,
          ).firstMatch(registry.stdout.toString());
          if (match != null) roots.add(match.group(1)!.trim());
        } catch (_) {
          // Try the next registry key/value and standard installation path.
        }
      }
    }

    final libraries = <String>{};
    final pending = <String>[...roots];
    while (pending.isNotEmpty) {
      var candidate = pending.removeLast().trim().replaceAll('/', Platform.pathSeparator);
      if (candidate.isEmpty) continue;
      candidate = candidate.replaceAll('\\\\', '\\');
      final directory = Directory(candidate);
      if (!await directory.exists()) continue;
      final canonical = directory.absolute.path;
      if (!libraries.add(canonical)) continue;

      final libraryFolders = File('$canonical\\steamapps\\libraryfolders.vdf');
      if (!await libraryFolders.exists()) continue;
      final contents = await libraryFolders.readAsString();
      for (final match in RegExp(r'"path"\s+"([^"]+)"', caseSensitive: false).allMatches(contents)) {
        final rawPath = match.group(1)!.replaceAll('\\\\', '\\');
        if (rawPath.isNotEmpty) pending.add(rawPath);
      }
    }
    return libraries;
  }
}
