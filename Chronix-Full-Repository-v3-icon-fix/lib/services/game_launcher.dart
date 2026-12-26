import 'dart:io';

import 'package:url_launcher/url_launcher.dart';

class GameLauncher {
  static Future<void> launchLocal(String appId) async {
    if (!RegExp(r'^\d{1,12}$').hasMatch(appId)) {
      throw ArgumentError.value(appId, 'appId', 'Invalid Steam AppID');
    }
    if (!Platform.isWindows) {
      throw UnsupportedError('Chronix сейчас поддерживает запуск игр только в Windows.');
    }

    final uri = Uri.parse('steam://run/$appId');
    final launched = await launchUrl(
      uri,
      mode: LaunchMode.externalApplication,
    );
    if (!launched) {
      throw Exception(
        'Не удалось передать AppID $appId клиенту Steam. Установи Steam и запусти его перед повторной попыткой.',
      );
    }
  }
}
