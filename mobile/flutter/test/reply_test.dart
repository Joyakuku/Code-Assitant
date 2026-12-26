import 'dart:async';
import 'dart:convert';
import 'package:code_assistant/main.dart';
import 'package:code_assistant/answer_controls.dart';
import 'package:code_assistant/document_reader.dart';
import 'package:flutter/material.dart';
import 'package:code_assistant/transport.dart';
import 'package:code_assistant/reading.dart';
import 'package:code_assistant/answers.dart';
import 'package:code_assistant/reply_files.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'fixture.dart';
import 'reply_fixture.dart';

void main() {
  late ReplyFixture io;
  late Workbench w;
  late ProviderContainer store;
  setUp(() async {
    io = ReplyFixture()..sample();
    store = ProviderContainer(
      overrides: [transportProvider.overrideWithValue(io)],
    );
    w = store.read(workbenchProvider);
    await w.connect(machine);
  });
  tearDown(() async {
    store.dispose();
    await io.events.close();
  });
  ReplySource source() {
    final row = w.messages.last;
    return ReplySource(Reading(w, row), w.replyFiles.files(row).single);
  }

  test(
    'main chat body only exposes a file after completing all pages',
    () async {
      io.pagedFile = true;
      io.messages.last.addAll({'truncated': true, 'text': '简述 🌙'});
      await w.refresh();
      final row = w.messages.last, reading = Reading(w, w.messages.last);
      final one = await reading.body(row, 0, null);
      expect(bodyFiles(reading, [one]), isEmpty);
      final two = await reading.body(row, one['next'], one['bodyLength']);
      final file = bodyFiles(reading, [one, two]).entries.single;
      final ref = ReplySource(reading, file.key, body: file.value);
      final info = await ref.info();
      expect(await ref.preview(info), io.content);
      io.changed = true;
      await expectLater(ref.info(), throwsStateError);
      expect(io.writes, isEmpty);
    },
  );

  test(
    'complete answer concatenates only final fragments after commentary and process',
    () async {
      final last = io.messages.last;
      io.messages.insertAll(2, [
        {...last, 'key': 'intro', 'phase': 'commentary', 'text': '处理中'},
        {...last, 'key': 'part', 'text': '第一段'},
        {...last, 'key': 'event', 'role': 'event'},
      ]);
      await w.refresh();
      final text = await w.answers.values.single.resolve(w, w.generation);
      expect(text, '第一段\n\n${last['text']}');
      await w.edit('保留草稿');
      await quoteText(w, w.generation, text);
      expect(w.draft, '保留草稿');
      expect(w.messageText, startsWith('> 第一段\n> \n> 问题'));
      expect(w.messageText, endsWith('保留草稿'));
      expect(io.writes, isEmpty);
    },
  );
  test(
    'incomplete edge, gaps, uncertain completion or response do not imply whole answer',
    () {
      final r = io.messages;
      expect(collectAnswers(r.skip(1).toList()), isEmpty);
      expect(collectAnswers(r, gaps: true), isEmpty);
      expect(
        collectAnswers([
          r.first,
          {...r.last, 'kind': 'reasoning', 'phase': 'final_answer'},
        ]),
        isEmpty,
      );
      expect(collectAnswers(r, newer: true), isEmpty);
      for (final override in [
        {'turnStatus': 'inProgress'},
        {'turnCompletionKnown': false},
        {'turnError': 'bad'},
        {'interaction': 'response'},
        {'originalQuestion': false},
      ]) {
        expect(
          collectAnswers([
            {...r.first, ...override},
            ...r.skip(1),
          ]),
          isEmpty,
        );
      }
      expect(
        collectAnswers([
          r.first,
          r.last,
          {...r.last, 'key': 'other', 'phase': 'commentary'},
          {...r.last, 'key': 'end'},
        ]),
        isEmpty,
      );
      expect(
        collectAnswers([
          r.first,
          {...r.last, 'phase': null, 'forkable': true},
        ]),
        hasLength(1),
      );
    },
  );
  test(
    'same turn follow-up resets prose and a new question closes preceding answer',
    () {
      final r = io.messages;
      final found = collectAnswers([
        r.first,
        r.last,
        {...r.first, 'key': 'u2', 'originalQuestion': false},
        {...r.last, 'key': 'last'},
        {...r.first, 'turnId': 'next', 'key': 'next'},
      ]);
      expect(found.keys, ['last']);
      expect(found.values.single.parts, hasLength(1));
    },
  );
  test('Unicode body pagination and stale answer prevention', () async {
    io.messages.last['truncated'] = true;
    await w.refresh();
    final answer = w.answers.values.single;
    expect(await answer.resolve(w, w.generation), '第🌙二页');
    io.badVersion = true;
    await expectLater(answer.resolve(w, w.generation), throwsStateError);
    await expectLater(
      answer.resolve(w, w.generation, cancelled: () => true),
      throwsStateError,
    );
    await w.open(w.chats[1]);
    await expectLater(answer.resolve(w, w.generation - 1), throwsStateError);
  });
  test(
    'non-unique aliases, external URLs, code samples and visualizations are inert',
    () {
      final r = io.messages.last, d = io.descriptor;
      Iterable<ReplyFile> bind(List<Json> files, String text) => FileIndex({
        'files': files,
      }, '/demo/Atlas').bind({...r, 'text': text}).values;
      expect(bind([d], r['text']), hasLength(1));
      expect(
        bind([
          d,
          {...d, 'id': 'e' * 64},
        ], r['text']),
        isEmpty,
      );
      expect(
        bind([
          {...d, 'visualization': true},
        ], r['text']),
        isEmpty,
      );
      expect(bind([d], '`[x](${ReplyFixture.path})`'), isEmpty);
      expect(
        bind([d], ':codex-file-citation{path="/demo/Atlas/notes.md"}'),
        hasLength(1),
      );
      for (final ref in [
        'https://outside/path',
        '//outside/path',
        'javascript:alert',
        '%2F%2Foutside',
        'file://other/device',
      ]) {
        expect(
          bind([
            {...d, 'reference': ref},
          ], '[x]($ref)'),
          isEmpty,
        );
      }
      expect(io.ranges, isEmpty);
    },
  );
  test(
    'host references only map to exact workspace suffixes and never to files API',
    () async {
      final d = io.descriptor;
      d.addAll({
        'id': 'host-${ReplyFixture.fileId}',
        'scope': 'host',
        'path': ReplyFixture.path,
      });
      await w.refresh();
      final ref = source();
      expect(ref.file.project, 'notes.md');
      expect(() => ref.route, throwsStateError);
      await ref.verify();
      for (final path in [
        '/other/notes.md',
        '/demo/Atlas/../notes.md',
        '/demo/Atlas/.git/notes.md',
        '/demo/Atlas/sub/other.md',
      ]) {
        d['path'] = path;
        await w.refresh();
        expect(w.replyFiles.files(w.messages.last), isEmpty);
      }
      expect(io.calls.where((p) => p.contains('/files/')), isEmpty);
    },
  );
  test(
    'reply preview verifies exact range, identity, host, SHA and copies only after verification',
    () async {
      final ref = source();
      final info = await ref.info();
      expect(utf8.decode(await ref.preview(info)), contains('验证步骤'));
      expect(io.rangesRead, 3);
      expect(
        io.calls
            .where((p) => p.contains('/files/'))
            .every(
              (path) => path.startsWith(
                '/api/sessions/$first/files/${ReplyFixture.fileId}?host=local',
              ),
            ),
        isTrue,
      );
      expect(io.writes, isEmpty);
    },
  );
  test(
    'wrong descriptor, incomplete range, identity or metadata prevent binary access',
    () async {
      final ref = source();
      io.changed = true;
      await expectLater(ref.info(), throwsStateError);
      io.changed = false;
      io.missing = true;
      await expectLater(ref.info(), throwsStateError);
      io.missing = false;
      io.wrongAccountOnRange = true;
      await expectLater(ref.info(), throwsStateError);
      io.wrongAccountOnRange = false;
      io.wrongInfo = true;
      await expectLater(ref.info(), throwsStateError);
      expect(io.ranges, isEmpty);
    },
  );
  test('same-size substitution after preview cannot be exported', () async {
    final ref = source(), info = await ref.info();
    await ref.preview(info);
    io.content[0] ^= 1;
    await expectLater(
      ref.read(info, (file) async => fail('substitution exported')),
      throwsStateError,
    );
  });
  test(
    'equal refresh keeps file open, changed aliases revoke access',
    () async {
      final ref = source();
      io.messages[2] = {...io.messages[2]};
      await w.refresh();
      expect(ref.current, isTrue);
      io.descriptor['id'] = 'f' * 64;
      await w.refresh();
      expect(ref.current, isFalse);
    },
  );
  test('bad reply bytes are never handed to export', () async {
    final ref = source(), info = await ref.info();
    io.badDigest = true;
    await expectLater(
      ref.read(info, (file) async => fail('unverified')),
      throwsStateError,
    );
    io.badDigest = false;
    io.wrongRange = true;
    await expectLater(ref.preview(info), throwsStateError);
  });
  test(
    'switch session during verification discards response and never starts download',
    () async {
      final ref = source(), gate = io.hold = Completer<void>();
      final waiting = ref.info();
      while (io.hold != null) {
        await Future<void>.delayed(Duration.zero);
      }
      await w.open(w.chats[1]);
      gate.complete();
      await expectLater(waiting, throwsStateError);
      expect(io.ranges, isEmpty);
    },
  );
  Future<void> renderReply(WidgetTester t) async {
    for (
      var i = 0;
      i < 100 &&
          (find.text('正在核对答复文件…').evaluate().isNotEmpty ||
              find.byType(ReplyFilePage).evaluate().isEmpty);
      i++
    ) {
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await t.pump(const Duration(milliseconds: 30));
    }
    expect(find.text('正在核对答复文件…'), findsNothing);
  }

  testWidgets(
    'verified file exposes source and filter, stale grant cannot export or follow a replacement',
    (t) async {
      await t.pumpWidget(MaterialApp(home: ReplyFilePage(source())));
      await renderReply(t);
      expect(find.byType(DocumentReader), findsOneWidget);
      expect(find.byTooltip('另存答复文件'), findsOneWidget);
      await t.tap(find.byTooltip('查看源码'));
      await t.pumpAndSettle();
      await t.enterText(find.byType(TextField), '后完成');
      await t.pumpAndSettle();
      expect(find.text('没有匹配的行'), findsOneWidget);
      await t.enterText(find.byType(TextField), '滚动位置');
      await t.pumpAndSettle();
      expect(find.text('1 行'), findsOneWidget);
      await t.tap(find.byTooltip('清除行筛选'));
      await t.pumpAndSettle();
      await t.tap(find.byTooltip('预览文档'));
      await t.pumpAndSettle();
      io.descriptor['id'] = '2' * 64;
      await w.refresh();
      await t.pumpAndSettle();
      expect(find.text('答复已更新，请返回重新打开'), findsOneWidget);
      expect(find.byTooltip('另存答复文件'), findsNothing);
      final count = io.rangesRead;
      await t.tap(find.text('重新读取'));
      await t.pump();
      expect(io.rangesRead, count);
      expect(find.byType(DocumentReader), findsNothing);
      expect(io.writes, isEmpty);
    },
  );

  testWidgets(
    'validation failure removes save and explicit retry verifies original grant',
    (t) async {
      io.changed = true;
      await t.pumpWidget(MaterialApp(home: ReplyFilePage(source())));
      await renderReply(t);
      expect(find.text('文件不可用或校验失败，请返回刷新后重试'), findsOneWidget);
      expect(find.byTooltip('另存答复文件'), findsNothing);
      final reads = io.rangesRead;
      io.changed = false;
      await t.tap(find.text('重新读取'));
      await t.pump();
      await renderReply(t);
      expect(io.rangesRead, greaterThan(reads));
      expect(find.byType(DocumentReader), findsOneWidget);
      expect(find.byTooltip('另存答复文件'), findsOneWidget);
      expect(io.writes, isEmpty);
    },
  );
  testWidgets('quote whole answer and open plain selection without writing', (
    t,
  ) async {
    await t.pumpWidget(
      UncontrolledProviderScope(container: store, child: const AssistantApp()),
    );
    await t.pumpAndSettle();
    Future<void> tap(Finder f) async {
      await t.ensureVisible(f);
      await t.tap(f);
      await t.pumpAndSettle();
    }

    await tap(find.byTooltip('更多答复操作'));
    expect(find.text('复制完整答复'), findsOneWidget);
    expect(find.text('答复文件 · notes.md'), findsOneWidget);
    expect(find.text('查看引用路径'), findsNothing);
    expect(find.text(ReplyFixture.path), findsNothing);
    await tap(find.text('选择文字'));
    expect(find.text('引用所选文字'), findsOneWidget);
    await t.pageBack();
    await t.pumpAndSettle();
    await tap(find.byTooltip('更多答复操作'));
    await tap(find.text('引用完整答复'));
    expect(w.draft, isEmpty);
    expect(w.messageText, startsWith('> 问题出在'));
    expect(io.writes, isEmpty);
    expect(t.takeException(), isNull);
  });
}
