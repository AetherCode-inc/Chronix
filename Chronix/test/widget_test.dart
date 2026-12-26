import 'package:flutter_test/flutter_test.dart';
import 'package:chronix/main.dart';

void main() {
  test('Chronix root widget is available', () {
    expect(const ChronixApp(), isA<ChronixApp>());
  });
}
