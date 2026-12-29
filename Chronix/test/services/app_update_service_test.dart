import 'dart:convert';

import 'package:chronix/services/app_update_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('selects the highest Android release newer than current version', () async {
    final releases = [
      _release('v0.70', 'https://github.com/AetherCode-inc/Chronix/releases/download/v0.70/Chronix-Android-universal.apk'),
      _release('v0.90', 'https://github.com/AetherCode-inc/Chronix/releases/download/v0.90/Chronix-Android-universal.apk'),
      _release('v1.00', 'https://github.com/AetherCode-inc/Chronix/releases/download/v1.00/Chronix-Android-universal.apk'),
      _release('v1.10', null),
    ];
    final client = MockClient((request) async =>
        http.Response(jsonEncode(releases), 200));
    final service = AppUpdateService(client: client, currentVersion: '0.70');

    final update = await service.checkForUpdates();

    expect(update, isNotNull);
    expect(update!.version, '1.00');
    expect(update.downloadUrl, contains('/v1.00/'));
    service.dispose();
  });

  test('returns null when no newer Android APK exists', () async {
    final client = MockClient((request) async =>
        http.Response(jsonEncode([_release('v0.70',
            'https://github.com/AetherCode-inc/Chronix/releases/download/v0.70/Chronix-Android-universal.apk')]), 200));
    final service = AppUpdateService(client: client, currentVersion: '0.70');

    expect(await service.checkForUpdates(), isNull);
    service.dispose();
  });

  test('does not trust APK URLs outside GitHub Releases', () async {
    final releases = [
      _release('v0.80', 'https://example.com/Chronix-Android-universal.apk'),
    ];
    final client = MockClient((request) async =>
        http.Response(jsonEncode(releases), 200));
    final service = AppUpdateService(client: client, currentVersion: '0.70');

    expect(await service.checkForUpdates(), isNull);
    service.dispose();
  });
}

Map<String, dynamic> _release(String tag, String? url) => {
  'tag_name': tag,
  'draft': false,
  'prerelease': true,
  'body': 'Beta release',
  'assets': url == null ? [] : [
    {
      'name': 'Chronix-Android-universal.apk',
      'browser_download_url': url,
      'digest': null,
    },
  ],
};
