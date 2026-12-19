import 'dart:convert';
import 'dart:io';
import 'package:code_assistant/background.dart';
import 'package:code_assistant/preferences.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('platform and task state share the background contract', () {
    final fixture = jsonDecode(
      File('../../tests/fixtures/background-session.json').readAsStringSync(),
    );
    for (final row in fixture['cases']) {
      final status = TaskSnapshot.parse({
        ...Map<String, dynamic>.from(row),
        'streamId': 'a' * 32,
        'revision': 1,
      });
      expect(
        status
            .decide(
              row['mode'],
              granted: row['granted'],
              stopped: row['stopped'],
            )
            .name,
        row['expected'],
        reason: '$row',
      );
    }
  });
  test('new and legacy settings default to smart without changing alerts', () {
    final legacy = jsonDecode(const DisplayPreferences(alerts: true).encoded)
      ..remove('background');
    expect(DisplayPreferences.decode(null).background, 'smart');
    final upgraded = DisplayPreferences.decode(jsonEncode(legacy));
    expect(upgraded.background, 'smart');
    for (final mode in backgroundModes.keys) {
      final saved = DisplayPreferences.decode(
        upgraded.change(background: mode).encoded,
      );
      expect(saved.background, mode);
      expect(saved.alerts, isTrue);
    }
    expect(
      () => DisplayPreferences.decode(
        jsonEncode({...legacy, 'background': 'bad'}),
      ),
      throwsFormatException,
    );
    expect(DisplayPreferences.fallback.background, 'off');
  });
}
