import 'package:flutter_test/flutter_test.dart';
import 'package:chronix/models/game_entry.dart';

void main() {
  test('GameEntry serializes and restores an AppID', () {
    const game = GameEntry(appId: '730');
    final restored = GameEntry.fromJson(game.toJson());
    expect(restored.appId, '730');
  });
}
