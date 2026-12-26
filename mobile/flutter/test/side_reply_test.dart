import 'dart:async';
import 'dart:convert';
import 'package:code_assistant/reading.dart';
import 'package:code_assistant/reply_files.dart';
import 'package:code_assistant/side_chat.dart';
import 'package:code_assistant/transport.dart';
import 'package:code_assistant/reference_inline.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/material.dart';
import 'package:code_assistant/side_page.dart';
import 'side_reply_fixture.dart';
import 'side_fixture.dart';
import 'fixture.dart';

void main() {
  late SideReplyFixture io;
  late Workbench w;
  late SideSpace space;
  late SideReader reader;
  Future<SideReader> open(String id) async {
    final next = SideReader(space, (await space.directory()).find(id)!);
    await next.refresh();
    return next;
  }

  setUp(() async {
    io = SideReplyFixture();
    w = Workbench(io);
    await w.connect(machine);
    await w.edit('主聊原文');
    space = SideSpace(w);
    reader = await open(SideFixture.saved);
  });
  tearDown(() async {
    w.dispose();
    await io.events.close();
    await io.ledger.events.close();
  });
  ReplySource source() {
    final row = reader.messages.last;
    return ReplySource(
      Reading.side(reader, row),
      reader.replyFiles.files(row).single,
    );
  }

  Future<(Reading, List<Json>)> readPieces() async {
    io.paged = true;
    await reader.refresh();
    final row = reader.messages.last;
    final reading = Reading.side(reader, row);
    final first = await reading.body(row, 0, null);
    final last = await reading.body(row, first['next'], first['bodyLength']);
    return (reading, [first, last]);
  }

  for (final id in [SideFixture.saved, SideFixture.temporary]) {
    testWidgets('legacy side reply shows the final attachment inline $id', (
      tester,
    ) async {
      io.paged = true;
      final side = await tester.runAsync(() => open(id));
      await tester.pumpWidget(MaterialApp(home: SideConversation(side!)));
      await tester.pumpAndSettle();
      expect(find.text('展开正文'), findsNothing);
      expect(find.textContaining('继续加载正文'), findsNothing);
      expect(find.textContaining('也能控制内存占用', findRichText: true), findsWidgets);
      expect(find.byType(InlineDocumentIcon), findsOneWidget);
      expect(find.textContaining('缓存策略', findRichText: true), findsWidgets);
      expect(find.text('cache.md'), findsNothing);
      expect(w.draft, '主聊原文');
      await tester.pumpWidget(const SizedBox());
    });
    test(
      'complete reply and selection only use the original draft $id',
      () async {
        reader = await open(id);
        await reader.edit('开头');
        final answer = reader.answers.values.single;
        final text = await answer.resolve(w, w.generation, side: reader);
        expect(text, io.firstPart + io.lastPart);
        await reader.quote(text, answer: answer);
        await expectLater(reader.quote('选区', answer: answer), throwsStateError);
        await reader.quote(
          '建议',
          answer: answer,
          selection: const TextSelection(baseOffset: 2, extentOffset: 0),
        );
        expect(reader.draft, '开头');
        expect(reader.messageText, startsWith('> 建议'));
        expect(reader.messageText, endsWith('> 建议\n\n开头'));
        expect(w.draft, '主聊原文');
        expect((await open(id)).messageText, reader.messageText);
        if (id == SideFixture.temporary) {
          expect(io.vault.values.any((s) => s.contains('建议')), isFalse);
        }
        expect(io.writes, isEmpty);
      },
    );
    test(
      'authorized side file access uses only $id and rechecks before exporting',
      () async {
        reader = await open(id);
        final file = source(), info = await file.info();
        expect(utf8.decode(await file.preview(info)), contains('存储位置'));
        expect(
          io.calls
              .where((p) => p.contains('/files/'))
              .every((p) => p.contains('/$id/')),
          isTrue,
        );
        expect(io.calls.where((p) => p.contains('/workspace/')), isEmpty);
        io.children.remove(id);
        await expectLater(
          file.read(info, (_) => fail('exported closed side')),
          throwsStateError,
        );
      },
    );
    test(
      'long side reply uses Unicode offset and binds its second body page $id',
      () async {
        reader = await open(id);
        final (reading, pieces) = await readPieces();
        final answer = reader.answers.values.single;
        expect(
          await answer.resolve(w, w.generation, side: reader),
          io.firstPart + io.lastPart,
        );
        expect(reader.replyFiles.files(reader.messages.last), isEmpty);
        final entry = bodyFiles(reading, pieces).entries.single;
        expect(entry.value['offset'], io.firstPart.runes.length);
        final file = ReplySource(reading, entry.key, body: entry.value);
        final info = await file.info();
        expect(await file.preview(info), io.content);
        io.changedPiece = true;
        await expectLater(file.info(), throwsStateError);
        io.changedPiece = false;
        io.substitute = true;
        await expectLater(file.info(), throwsStateError);
      },
    );
  }
  test('incomplete or code-only pages do not authorize a file', () async {
    io.firstPart = '~~~md\n';
    io.lastPart = '[代码示例](${SideReplyFixture.path})\n~~~';
    final (reading, pieces) = await readPieces();
    expect(bodyFiles(reading, pieces), isEmpty);
    expect(bodyFiles(reading, pieces.skip(1).toList()), isEmpty);
    expect(bodyFiles(reading, pieces.reversed.toList()), isEmpty);
  });
  test(
    'changed child owner or parent link revokes the exact file range',
    () async {
      final file = source();
      for (final change in <Json>[
        {'owner': 'new'},
        {
          'attachedParent': {'id': second, 'host': 'local', 'available': true},
        },
        {'temporary': true},
        {'draftAccountIdentity': '7' * 64},
      ]) {
        io.rangeChanges = change;
        await expectLater(file.info(), throwsStateError);
      }
      expect(io.calls.where((p) => p.contains('/files/')), isEmpty);
    },
  );
  test(
    'host paths and relabelled file ids do not grant any workspace access',
    () async {
      final existing = source();
      io.substitute = true;
      await expectLater(existing.info(), throwsStateError);
      io.descriptor.addAll({
        'scope': 'host',
        'id': 'host-${'f' * 64}',
        'path': SideReplyFixture.path,
      });
      await reader.refresh();
      expect(reader.replyFiles.files(reader.messages.last), isEmpty);
      expect(existing.current, isFalse);
    },
  );
  test(
    'late selection cannot overwrite edits while rechecking the side',
    () async {
      final a = reader.answers.values.single;
      io.barrier = Completer();
      final pending = reader.quote(io.firstPart + io.lastPart, answer: a);
      await Future<void>.delayed(Duration.zero);
      await reader.edit('新草稿');
      io.barrier!.complete();
      await expectLater(pending, throwsStateError);
      expect(reader.draft, '新草稿');
      expect(w.draft, '主聊原文');
    },
  );
  test(
    'stale answer, unresolved send and read-only state all refuse quotes',
    () async {
      final a = reader.answers.values.single;
      await io.save('pending:${reader.key}', 'unknown');
      await expectLater(
        reader.quote(io.firstPart + io.lastPart, answer: a),
        throwsStateError,
      );
      await io.save('pending:${reader.key}', null);
      io.metaChanges = {'readOnly': true};
      await expectLater(
        reader.quote(io.firstPart + io.lastPart, answer: a),
        throwsStateError,
      );
      io.metaChanges = {};
      io.live = true;
      await reader.refresh();
      expect(reader.answers, isEmpty);
      await expectLater(
        a.resolve(w, w.generation, side: reader),
        throwsStateError,
      );
      expect(reader.draft, isEmpty);
    },
  );
  test('oversized quotes do not touch the previous draft', () {
    expect(() => reader.quotes.add('x' * 100001, 'source'), throwsStateError);
  });
}
