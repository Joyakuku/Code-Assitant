import 'dart:convert';
import 'dart:io';
import 'package:code_assistant/conversation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('read-only plan title, options and descriptions remain visible', (
    tester,
  ) async {
    final sample = jsonDecode(
      File('../../tests/fixtures/plan-question.json').readAsStringSync(),
    );
    final text = "${sample['intro']}\n\n${sample['body']}";
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ChatBody(
            row: const {
              'role': 'assistant',
              'kind': 'agentMessage',
              'key': 'card',
              'turnId': 'turn',
              'turnStatus': 'completed',
              'interaction': 'question',
              'phase': null,
              'forkable': false,
            },
            text: text,
            follow: false,
            arrival: false,
            fontSize: 16,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final visible = tester
        .widgetList<EditableText>(find.byType(EditableText))
        .map((w) => w.controller.text)
        .join('\n');
    for (final label in [
      sample['intro'],
      sample['questions'][0]['title'],
      ...sample['questions'][0]['options'],
      '先验证单窗口。',
      '提供两个采集端。',
      '同时验收。',
    ]) {
      expect(
        label.toString().allMatches(visible),
        hasLength(1),
        reason: "$label in $visible",
      );
    }
    expect(find.byType(ElevatedButton), findsNothing);
  });
}
