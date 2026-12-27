import 'package:flutter_test/flutter_test.dart';
import 'package:chronix/models/game_entry.dart';

void main() {
  test('GameEntry serializes and restores an AppID', () {
    const game = GameEntry(appId: '730');
    final restored = GameEntry.fromJson(game.toJson());
    expect(restored.appId, '730');
    expect(restored.customName, isNull);
  });

  test('GameEntry persists a custom display name', () {
    const game = GameEntry(appId: '730', customName: 'CS2 Main');
    final restored = GameEntry.fromJson(game.toJson());
    expect(restored.appId, '730');
    expect(restored.customName, 'CS2 Main');
    expect(restored.displayName, 'CS2 Main');
  });

  test('GameEntry falls back to AppID when custom name is blank', () {
    const game = GameEntry(appId: '730', customName: '  ');
    expect(game.displayName, 'Steam AppID 730');
  });
}
