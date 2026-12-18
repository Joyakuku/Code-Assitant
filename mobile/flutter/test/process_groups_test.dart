import 'package:code_assistant/conversation.dart';
import 'package:code_assistant/process_groups.dart';
import 'package:code_assistant/transport.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Json command(String key, [Json extra = const {}]) => {
    'key': key,
    'role': 'activity',
    'kind': 'commandExecution',
    'turnId': 't',
    'text': 'cat a.txt',
    ...extra,
  };
  test('only adjacent records of same turn and category group together', () {
    final items = [
      command('a'),
      command('b'),
      command('c', {'role': 'reasoning'}),
      command('d', {'kind': 'sleep'}),
      command('e', {'role': 'reasoning'}),
      command('f'),
      command('g', {'turnId': 'u'}),
    ];
    final groups = groupSteps(items);
    expect(groups.map((g) => g.items.length), [2, 3, 1, 1]);
    expect(groups.expand((e) => e.items), items);
    expect(groups.first.title, '2 条命令');
    expect(groups[1].title, '思考与等待 · 3 条');
  });
  test('counts use typed command actions with no shell text inference', () {
    final groups = groupSteps([
      command('a', {
        'commandActions': [
          {'type': 'read'},
          {'type': 'listFiles'},
        ],
      }),
      command('b', {'kind': 'webSearch'}),
      command('c', {'activityType': 'web-read'}),
      command('d', {
        'commandActions': [
          {'type': 'read'},
          {},
        ],
      }),
      command('e'),
    ]);
    expect(groups.map((g) => g.title), [
      '读取文件 1 次，浏览目录 1 次，搜索 1 次，查看网页 1 次',
      '2 条命令',
    ]);
  });
  test(
    'approval, unsafe, running, change, attached and response records stay visible',
    () {
      for (final extra in <Json>[
        {'status': 'pendingApproval'},
        {'status': 'failed'},
        {'status': 'started'},
        {'turnStatus': 'inProgress'},
        {'turnError': 'x'},
        {'processAlert': 'failed'},
        {'requestId': 'r'},
        {'turnCompletionKnown': false},
        {'interaction': 'response'},
        {
          'attachments': [{}],
        },
        {
          'changes': [{}],
        },
        {
          'activityFiles': ['a'],
        },
        {'fileSummary': {}},
        {'role': 'error'},
      ]) {
        expect(
          groupSteps([command('a'), command('b', extra), command('c')]),
          hasLength(3),
          reason: '$extra',
        );
      }
    },
  );
  testWidgets('wrapping affects layout without changing code', (t) async {
    final source = 'x' * 120;
    for (final wrap in [false, true, false]) {
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: CodeLayout(
              wrap: wrap,
              child: SizedBox(width: 240, child: CodeBlock('dart', source)),
            ),
          ),
        ),
      );
      final scroller = find.descendant(
        of: find.byType(CodeBlock),
        matching: find.byWidgetPredicate(
          (w) =>
              w is SingleChildScrollView &&
              w.scrollDirection == Axis.horizontal,
        ),
      );
      expect(scroller, wrap ? findsNothing : findsOneWidget);
      expect(
        t
            .widget<SelectableText>(find.byType(SelectableText))
            .textSpan!
            .toPlainText(),
        source,
      );
      expect(
        t.getSize(find.byType(SelectableText)).height,
        wrap ? greaterThan(60) : lessThan(40),
      );
    }
  });
}
