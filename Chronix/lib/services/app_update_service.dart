import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

/// Metadata for an Android update published in GitHub Releases.
class ChronixUpdate {
  const ChronixUpdate({
    required this.version,
    required this.downloadUrl,
    this.sha256,
    this.releaseNotes = '',
  });

  final String version;
  final String downloadUrl;
  final String? sha256;
  final String releaseNotes;
}

/// Checks GitHub Beta/stable releases and downloads APKs into Android cache.
/// Installation itself is delegated to Android's package installer UI.
class AppUpdateService {
  AppUpdateService({
    http.Client? client,
    MethodChannel? channel,
    String? currentVersion,
  })  : _client = client ?? http.Client(),
        _channel = channel ?? const MethodChannel('com.chronix/updater'),
        currentVersion = currentVersion ??
            const String.fromEnvironment('CHRONIX_VERSION', defaultValue: '0.70');

  static final Uri _releasesUri = Uri.https(
    'api.github.com',
    '/repos/AetherCode-inc/Chronix/releases',
    const {'per_page': '50'},
  );

  final http.Client _client;
  final MethodChannel _channel;
  final String currentVersion;

  Future<ChronixUpdate?> checkForUpdates() async {
    final response = await _client.get(
      _releasesUri,
      headers: const {
        'Accept': 'application/vnd.github+json',
        'User-Agent': 'Chronix-Android-Updater',
        'X-GitHub-Api-Version': '2022-11-28',
      },
    ).timeout(const Duration(seconds: 20));

    if (response.statusCode != HttpStatus.ok) {
      throw HttpException(
        'GitHub вернул HTTP ${response.statusCode} при проверке обновлений.',
        uri: _releasesUri,
      );
    }

    final decoded = jsonDecode(response.body);
    if (decoded is! List) {
      throw const FormatException('GitHub вернул неверный список релизов.');
    }

    final current = _ReleaseVersion.parse(currentVersion);
    if (current == null) {
      throw FormatException('Не удалось определить текущую версию Chronix: $currentVersion');
    }

    final candidates = <({ _ReleaseVersion version, ChronixUpdate update })>[];
    for (final rawRelease in decoded) {
      if (rawRelease is! Map<String, dynamic> || rawRelease['draft'] == true) {
        continue;
      }

      final tag = rawRelease['tag_name'];
      if (tag is! String) continue;
      final version = _ReleaseVersion.parse(tag);
      if (version == null || version.compareTo(current) <= 0) continue;

      final assets = rawRelease['assets'];
      if (assets is! List) continue;
      Map<String, dynamic>? apk;
      for (final rawAsset in assets) {
        if (rawAsset is Map<String, dynamic> &&
            rawAsset['name'] == 'Chronix-Android-universal.apk') {
          apk = rawAsset;
          break;
        }
      }
      if (apk == null) continue;

      final downloadUrl = apk['browser_download_url'];
      if (downloadUrl is! String || !_isTrustedReleaseAsset(downloadUrl)) {
        continue;
      }

      final rawDigest = apk['digest'];
      final digest = rawDigest is String && rawDigest.startsWith('sha256:')
          ? rawDigest.substring('sha256:'.length).toLowerCase()
          : null;
      final body = rawRelease['body'];
      candidates.add((
        version: version,
        update: ChronixUpdate(
          version: version.display,
          downloadUrl: downloadUrl,
          sha256: digest,
          releaseNotes: body is String ? body : '',
        ),
      ));
    }

    if (candidates.isEmpty) return null;
    candidates.sort((a, b) => b.version.compareTo(a.version));
    return candidates.first.update;
  }

  Future<String> downloadUpdate(
    ChronixUpdate update, {
    void Function(int receivedBytes, int totalBytes)? onProgress,
  }) async {
    if (!_isTrustedReleaseAsset(update.downloadUrl)) {
      throw const FormatException('Ссылка на APK не прошла проверку безопасности.');
    }

    final directoryPath =
        await _channel.invokeMethod<String>('getUpdateDirectory');
    if (directoryPath == null || directoryPath.isEmpty) {
      throw StateError('Android не предоставил папку для загрузки обновления.');
    }

    final directory = Directory(directoryPath);
    await directory.create(recursive: true);
    final safeVersion = update.version.replaceAll(RegExp(r'[^0-9.]'), '_');
    final file = File(
      '${directory.path}${Platform.pathSeparator}Chronix-Android-$safeVersion.apk',
    );
    final temporaryFile = File('${file.path}.download');
    if (await temporaryFile.exists()) await temporaryFile.delete();

    final request = http.Request('GET', Uri.parse(update.downloadUrl))
      ..headers['Accept'] = 'application/octet-stream'
      ..headers['User-Agent'] = 'Chronix-Android-Updater';
    final response = await _client.send(request).timeout(const Duration(seconds: 45));
    if (response.statusCode != HttpStatus.ok) {
      throw HttpException(
        'Не удалось скачать APK: HTTP ${response.statusCode}.',
        uri: Uri.parse(update.downloadUrl),
      );
    }

    final declaredLength = response.contentLength ?? 0;
    final totalBytes = declaredLength > 0 ? declaredLength : 0;
    var receivedBytes = 0;
    final sink = temporaryFile.openWrite();
    var sinkClosed = false;
    try {
      await for (final chunk in response.stream.timeout(const Duration(seconds: 60))) {
        sink.add(chunk);
        receivedBytes += chunk.length;
        onProgress?.call(receivedBytes, totalBytes);
      }
      await sink.flush();
      await sink.close();
      sinkClosed = true;

      if (receivedBytes == 0) {
        throw const FormatException('GitHub вернул пустой APK.');
      }
      if (totalBytes > 0 && receivedBytes != totalBytes) {
        throw const FormatException('Загрузка APK завершилась не полностью.');
      }

      final expectedDigest = update.sha256;
      if (expectedDigest != null && expectedDigest.isNotEmpty) {
        final actualDigest =
            (await sha256.bind(temporaryFile.openRead()).first).toString();
        if (actualDigest.toLowerCase() != expectedDigest.toLowerCase()) {
          throw const FormatException(
            'Контрольная сумма APK не совпала. Файл обновления удалён.',
          );
        }
      }

      if (await file.exists()) await file.delete();
      await temporaryFile.rename(file.path);
      onProgress?.call(receivedBytes, totalBytes == 0 ? receivedBytes : totalBytes);
      return file.path;
    } catch (_) {
      if (!sinkClosed) await sink.close();
      if (await temporaryFile.exists()) await temporaryFile.delete();
      rethrow;
    }
  }

  bool _isTrustedReleaseAsset(String value) {
    final uri = Uri.tryParse(value);
    return uri != null &&
        uri.scheme == 'https' &&
        uri.host == 'github.com' &&
        uri.path.contains('/releases/download/') &&
        uri.userInfo.isEmpty;
  }

  void dispose() => _client.close();
}

class _ReleaseVersion implements Comparable<_ReleaseVersion> {
  const _ReleaseVersion(this.major, this.minor, this.patch, this.display);

  final int major;
  final int minor;
  final int patch;
  final String display;

  static final RegExp _pattern = RegExp(r'^v?(\d+)\.(\d+)(?:\.(\d+))?$');

  static _ReleaseVersion? parse(String value) {
    final match = _pattern.firstMatch(value.trim());
    if (match == null) return null;
    final major = int.tryParse(match.group(1)!);
    final minor = int.tryParse(match.group(2)!);
    final patch = int.tryParse(match.group(3) ?? '0');
    if (major == null || minor == null || patch == null) return null;
    return _ReleaseVersion(
      major,
      minor,
      patch,
      '$major.${minor.toString().padLeft(2, '0')}',
    );
  }

  @override
  int compareTo(_ReleaseVersion other) {
    final majorComparison = major.compareTo(other.major);
    if (majorComparison != 0) return majorComparison;
    final minorComparison = minor.compareTo(other.minor);
    if (minorComparison != 0) return minorComparison;
    return patch.compareTo(other.patch);
  }
}
