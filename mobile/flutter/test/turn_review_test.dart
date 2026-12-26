import 'dart:convert';
import 'package:code_assistant/main.dart';
import 'package:code_assistant/reading.dart';
import 'package:code_assistant/transport.dart';
import 'package:code_assistant/turn_review.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'turn_fixture.dart';
import 'fixture.dart';

void main() {
  late Workbench w;
  late TurnFixture io;
  late ProviderContainer store;
  late TurnChanges changes;
  late TurnReview review;
  late TurnPatch patch;
  setUp(() async {
    io = TurnFixture();
    store = ProviderContainer(
      overrides: [transportProvider.overrideWithValue(io)],
    );
    w = store.read(workbenchProvider);
    await w.connect(machine);
    changes = TurnChanges.parse(io.event)!;
    review = TurnReview(Reading(w, io.event));
    patch = TurnPatch(changes, 0);
  });
  tearDown(() async {
    store.dispose();
    await io.events.close();
  });
  test('recorded and net totals retain basis and whole answer', () {
    expect(changes.added, 5);
    expect(changes.removed, 1);
    expect(changes.basis, '累计修改');
    expect(w.answers.containsKey('answer'), isTrue);
    io.event['fileSummary']['basis'] = 'net';
    expect(TurnChanges.parse(io.event)?.basis, '净变更');
  });
  for (final field in ['count', 'added', 'removed', 'basis', 'files']) {
    test('reject malformed change field $field', () {
      io.event['fileSummary'][field] = 99;
      expect(TurnChanges.parse(io.event), isNull);
    });
  }
  test('only most recent turn and unambiguous change event', () {
    expect(review.current, isTrue);
    w.messages.add({...io.event, 'key': 'duplicate'});
    expect(review.current, isFalse);
    w.messages.removeLast();
    w.messages.add({'turnId': 'other', 'key': 'new'});
    expect(review.current, isFalse);
  });
  test(
    'file pages omit wide, never read workspace and retain line numbers',
    () async {
      await review.load(patch);
      expect(patch.lines.last.text, '+  final id = ++revision;');
      await review.load(patch);
      expect(patch.next, isNull);
      expect(patch.lines[2].before, 16);
      expect(patch.lines[3].after, 16);
      expect(patch.lines[4].text, '+  final next = await load();');
      expect(patch.lines.last.after, 19);
      expect(io.calls.where((p) => p.contains('fileIndex=0')), hasLength(2));
      expect(
        io.calls.any((p) => p.contains('workspace') || p.contains('wide=')),
        isFalse,
      );
      expect(io.writes, isEmpty);
    },
  );
  test('account changed between body and final verification', () async {
    io.afterRead = () => io.account = 'b' * 64;
    await expectLater(review.load(patch), throwsStateError);
    expect(patch.lines, isEmpty);
  });
  test('version replaced in place is rejected', () async {
    io.afterRead = () => io.event['version'] = 'c' * 24;
    await expectLater(review.load(patch), throwsStateError);
    expect(patch.lines, isEmpty);
  });
  Json piece(String text, int offset, int? next) => {
    'text': text,
    'key': io.event['key'],
    'version': io.version,
    'fileIndex': 0,
    'available': text.isNotEmpty,
    'offset': offset,
    'next': next,
  };
  test('split hunk header, Unicode offsets and CRLF boundaries', () {
    final pieces = ['@@ -4,2 +', '8,2 @@\r', '\n 旧行\n-🌍', '一\r', '\n+二'];
    var offset = 0;
    for (final chunk in pieces) {
      final end = offset + chunk.runes.length;
      patch.accept(piece(chunk, offset, chunk == pieces.last ? null : end));
      offset = end;
    }
    expect(patch.lines[2].text, '-🌍一');
    expect(patch.lines[2].before, 5);
    expect(patch.lines.last.after, 9);
    expect(patch.next, isNull);
  });
  for (final field in [
    'key',
    'version',
    'offset',
    'fileIndex',
    'next',
    'available',
  ]) {
    test('reject changed patch $field', () {
      expect(
        () => patch.accept(piece('+a', 0, null)..[field] = 7),
        throwsStateError,
      );
      expect(patch.lines, isEmpty);
      expect(patch.next, 0);
    });
  }
  test('empty patch and invalid file index', () {
    patch.accept(piece('', 0, null));
    expect(patch.next, isNull);
    expect(() => TurnPatch(changes, 2), throwsRangeError);
  });
  test('only native plan tasks outside fenced code', () {
    final row = io.messages[1];
    row['text'] = '~~~\n- [x] 假任务\n~~~\n- [ ] 待办\n- [x] 完成';
    expect(planSteps(row).map((e) => e.text), ['待办', '完成']);
    expect(planSteps({...row, 'kind': 'commentary'}), isEmpty);
    expect(planSteps({...row, 'truncated': true}), isEmpty);
  });
  test('tool input only with Unicode boundary and no partial result', () {
    final input = jsonEncode({
      'plan': [
        {'step': '验证🌍', 'status': 'inProgress'},
      ],
    });
    final n = input.runes.length;
    final row = <String, dynamic>{
      'role': 'activity',
      'toolName': 'update_plan',
      'turnId': 't',
      'key': 'task',
      'version': io.version,
      'activityInputLength': n,
      'activityOutputOffset': n + 2,
      'truncated': true,
    };
    final body = <String, dynamic>{
      ...row,
      'offset': 0,
      'bodyLength': n + 4,
      'text': '$input\n\n{}',
      'next': null,
    };
    expect(planSteps(row, body: body).single.status, 'in_progress');
    expect(planSteps(row, body: {...body, 'activityOutputOffset': 0}), isEmpty);
    expect(planSteps(row, body: {...body, 'next': 3}), isEmpty);
    expect(planSteps({...row, 'toolName': 'shell'}, body: body), isEmpty);
  });
  testWidgets('turn list, patch, pagination and back navigation', (t) async {
    await t.pumpWidget(
      UncontrolledProviderScope(container: store, child: const AssistantApp()),
    );
    await t.pumpAndSettle();
    Future<void> tap(String label) async {
      final f = find.text(label);
      await t.ensureVisible(f);
      await t.tap(f);
      await t.pumpAndSettle();
    }

    expect(find.text('已编辑 2 个文件'), findsOneWidget);
    expect(find.text('projects.dart'), findsOneWidget);
    expect(find.text('projects_test.dart'), findsOneWidget);
    expect(find.text('+5 -1'), findsOneWidget);
    expect(find.text('撤销'), findsNothing);
    await tap('查看变更');
    await tap('lib/projects.dart');
    await tap('继续读取变更');
    expect(find.text('+  final next = await load();'), findsOneWidget);
    await t.pageBack();
    await t.pumpAndSettle();
    await tap('test/projects_test.dart');
    expect(find.text('+  await completeOlderRequest();'), findsOneWidget);
    expect(t.takeException(), isNull);
    await w.disconnect();
  });
}
