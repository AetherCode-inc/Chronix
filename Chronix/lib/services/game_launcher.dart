import 'dart:io';

import 'package:url_launcher/url_launcher.dart';

class GameLauncher {
  static Future<void> launchLocal(String appId) async {
    _validateAppId(appId);
    if (!Platform.isWindows) {
      throw UnsupportedError('Chronix currently supports game launch on Windows only.');
    }

    final uri = Uri.parse('steam://run/$appId');
    final launched = await launchUrl(
      uri,
      mode: LaunchMode.externalApplication,
    );
    if (!launched) {
      throw Exception(
        'Не удалось передать команду запуска клиенту Steam. Установи Steam и запусти его перед повторной попыткой.',
      );
    }
  }

  /// Stops processes whose executable path is inside the Steam install folder
  /// for this AppID. Steam itself is not terminated.
  /// Returns false when no matching game process is currently running.
  static Future<bool> stopLocal(String appId) async {
    _validateAppId(appId);
    if (!Platform.isWindows) {
      throw UnsupportedError('Chronix currently supports stopping games on Windows only.');
    }

    final gameDirectory = await _findGameDirectory(appId);
    if (gameDirectory == null) {
      throw Exception('Не удалось найти установленную игру в библиотеках Steam.');
    }

    final escapedPath = gameDirectory.replaceAll("'", "''");
    final command = """
\$root = [System.IO.Path]::GetFullPath('$escapedPath')
\$rootPrefix = \$root.TrimEnd([System.IO.Path]::DirectorySeparatorChar) + [System.IO.Path]::DirectorySeparatorChar
\$targets = @(Get-CimInstance Win32_Process -ErrorAction SilentlyContinue | Where-Object {
  \$_.ExecutablePath -and \$_.ExecutablePath.StartsWith(\$rootPrefix, [System.StringComparison]::OrdinalIgnoreCase)
})
if (\$targets.Count -eq 0) {
  Write-Output 'NOT_RUNNING'
  exit 0
}
foreach (\$target in \$targets) {
  \$gameProcess = Get-Process -Id \$target.ProcessId -ErrorAction SilentlyContinue
  if (\$gameProcess) { [void]\$gameProcess.CloseMainWindow() }
}
Start-Sleep -Seconds 3
\$remaining = @(Get-CimInstance Win32_Process -ErrorAction SilentlyContinue | Where-Object {
  \$_.ExecutablePath -and \$_.ExecutablePath.StartsWith(\$rootPrefix, [System.StringComparison]::OrdinalIgnoreCase)
})
foreach (\$target in \$remaining) {
  Stop-Process -Id \$target.ProcessId -Force -ErrorAction SilentlyContinue
}
Start-Sleep -Milliseconds 600
\$stillRunning = @(Get-CimInstance Win32_Process -ErrorAction SilentlyContinue | Where-Object {
  \$_.ExecutablePath -and \$_.ExecutablePath.StartsWith(\$rootPrefix, [System.StringComparison]::OrdinalIgnoreCase)
})
if (\$stillRunning.Count -gt 0) {
  Write-Output 'STOP_FAILED'
  exit 2
}
Write-Output 'STOPPED'
""";

    final result = await Process.run(
      'powershell.exe',
      [
        '-NoProfile',
        '-NonInteractive',
        '-ExecutionPolicy',
        'Bypass',
        '-Command',
        command,
      ],
    ).timeout(const Duration(seconds: 25));

    if (result.exitCode != 0 || result.stdout.toString().contains('STOP_FAILED')) {
      throw Exception('Не удалось закрыть процесс игры через Windows.');
    }

    return result.stdout.toString().contains('STOPPED');
  }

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
      final installMatch = RegExp(r'"installdir"\s+"([^"]+)"').firstMatch(contents);
      if (installMatch == null) continue;

      final installDirectory = installMatch.group(1)!;
      final gameDirectory = Directory(
        '$library\\steamapps\\common\\$installDirectory',
      );
      if (await gameDirectory.exists()) return gameDirectory.absolute.path;
    }
    return null;
  }

  static Future<Set<String>> _findSteamLibraries() async {
    final candidates = <String>{};
    final programFilesX86 = Platform.environment['ProgramFiles(x86)'];
    final programFiles = Platform.environment['ProgramFiles'];
    if (programFilesX86 != null) candidates.add('$programFilesX86\\Steam');
    if (programFiles != null) candidates.add('$programFiles\\Steam');

    try {
      final registry = await Process.run(
        'reg.exe',
        ['query', r'HKCU\Software\Valve\Steam', '/v', 'SteamPath'],
      ).timeout(const Duration(seconds: 5));
      if (registry.exitCode == 0) {
        final match = RegExp(r'SteamPath\s+REG_SZ\s+(.+)', caseSensitive: false)
            .firstMatch(registry.stdout.toString());
        if (match != null) candidates.add(match.group(1)!.trim());
      }
    } catch (_) {
      // Continue with the standard Steam install locations.
    }

    final libraries = <String>{};
    for (final candidate in candidates) {
      final normalized = candidate.replaceAll('/', Platform.pathSeparator);
      final steamDirectory = Directory(normalized);
      if (await steamDirectory.exists()) libraries.add(steamDirectory.path);

      final libraryFolders = File('$normalized\\steamapps\\libraryfolders.vdf');
      if (await libraryFolders.exists()) {
        final contents = await libraryFolders.readAsString();
        for (final match in RegExp(r'"path"\s+"([^"]+)"').allMatches(contents)) {
          final path = match.group(1)!.replaceAll('\\\\', '\\');
          if (await Directory(path).exists()) libraries.add(path);
        }
      }
    }

    // Some installations have libraryfolders.vdf in a registered custom path.
    final expandedLibraries = <String>{...libraries};
    for (final library in libraries) {
      final libraryFolders = File('$library\\steamapps\\libraryfolders.vdf');
      if (!await libraryFolders.exists()) continue;
      final contents = await libraryFolders.readAsString();
      for (final match in RegExp(r'"path"\s+"([^"]+)"').allMatches(contents)) {
        final path = match.group(1)!.replaceAll('\\\\', '\\');
        if (await Directory(path).exists()) expandedLibraries.add(path);
      }
    }
    return expandedLibraries;
  }
}
