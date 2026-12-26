import 'package:code_assistant/gateway.dart';
import 'package:code_assistant/session_action.dart';
import 'package:code_assistant/session_menu.dart';
import 'package:code_assistant/transport.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'fixture.dart';

class _ArchivedFixture extends Fixture {
  final changes = <String, dynamic>{};
  bool wrongReceipt = false, archived = true, more = false, unavailable = false;
  final archivedCalls = <String>[];
  Json item(String id, String title) => {
    'id': id,
    'title': title,
    'host': 'local',
    'archived': 1,
    'cwd': '/demo/Archive',
    'origin': 'desktop',
    'access': {'readOnly': false},
    ...changes,
  };
  @override
  Future<Json> request(String path, [Json? body]) async {
    final uri = Uri.parse(path), query = uri.queryParameters;
    if (uri.path == '/api/sessions' && query['archived'] == 'true') {
      archivedCalls.add(path);
      final offset = int.parse(query['offset']!);
      final sessions = [
        if (archived) item(second, '已归档样例'),
        if (more)
          for (int i = 0; i < 100 && i < offset + 100; i++)
            item(
              'aaaaaaa0-aaaa-4aaa-8aaa-${i.toString().padLeft(12, '0')}',
              '归档 $i',
            ),
      ];
      return {
        'complete': !unavailable,
        'readOnly': readOnly,
        'sessions': [
          for (final item in sessions)
            if (query['member'] == null || item['id'] == query['member']) item,
        ],
      };
    }
    final result = await super.request(path, body);
    if (body != null && uri.path.endsWith('/archive')) {
      if (!wrongReceipt) archived = body['archived'];
      return {...result, 'archived': archived};
    }
    return result;
  }
}

void main() {
  late _ArchivedFixture io;
  late Workbench w;
  setUp(() async {
    io = _ArchivedFixture();
    w = Workbench(io);
    await w.connect(machine);
    await w.edit('未发送的草稿');
  });
  tearDown(() async {
    w.dispose();
    await io.events.close();
  });
  Future<Chat> target() async =>
      (await w.api.directory(w.entry!, archived: true)).chats.single;

  test(
    'SQLite archived integers are parsed only on the Codex directory, never as active rows',
    () async {
      final chat = await target();
      expect(chat.row['archived'], isTrue);
      expect(SessionAction.values.where((a) => a.allowed(chat)), [
        SessionAction.archive,
      ]);
      final listing = {
        'complete': true,
        'sessions': [io.item(second, '示例')],
      };
      expect(w.api.decodeDirectory(w.entry!, listing).chats, isEmpty);
      expect(
        w.api
            .decodeDirectory(
              Entry('deepseek', 'DSH', false),
              listing,
              archived: true,
            )
            .chats,
        isEmpty,
      );
      io.changes['archived'] = true;
      expect((await target()).id, second);
      io.changes['host'] = 'other';
      expect((await w.api.directory(w.entry!, archived: true)).chats, isEmpty);
      io.changes.remove('host');
      io.changes['attachedParent'] = 'parent';
      expect((await w.api.directory(w.entry!, archived: true)).chats, isEmpty);
      expect(io.writes, isEmpty);
    },
  );

  test(
    'a current authorized archive can be restored once without reconnect or changing the editor',
    () async {
      final chat = await target();
      final intent = SessionIntent(w, chat, SessionAction.archive);
      await intent.prepare();
      expect(io.writes, isEmpty);
      await intent.execute();
      expect(io.writes.single, '/api/sessions/$second/archive?host=local');
      expect(io.bodies.single.keys.toSet(), {'id', 'archived'});
      expect(io.bodies.single['archived'], isFalse);
      expect(
        io.archivedCalls.where((e) => e.contains('member=$second')).length,
        2,
      );
      expect(io.calls.where((p) => p.contains('/$second/sync')), isEmpty);
      expect(await intent.pending(), isNull);
      await expectLater(intent.execute(), throwsStateError);
      expect(w.selected?.id, first);
      expect(w.draft, '未发送的草稿');
    },
  );

  test(
    'permissions, ownership, busy tasks and project changes all invalidate an open confirmation',
    () async {
      for (final change in <Json>[
        {'owner': 'other'},
        {'projectId': 'other'},
        {'account': 'other'},
        {'provider': 'other'},
        {'cwd': '/different'},
        {'running': true},
        {'status': 'awaiting'},
        {'notFullyIdle': true},
        {'pending': true},
        {
          'requests': [{}],
        },
        {
          'queued': [{}],
        },
        {'queued': 'unknown'},
        {
          'capabilities': {'unarchive': false},
        },
        {
          'access': {'readOnly': true},
        },
        {'access': {}},
        {'archived': false},
        {'host': 'elsewhere'},
      ]) {
        io.changes.clear();
        final intent = SessionIntent(w, await target(), SessionAction.archive);
        await intent.prepare();
        io.changes.addAll(change);
        await expectLater(
          intent.execute(),
          throwsStateError,
          reason: change.toString(),
        );
        expect(io.writes, isEmpty);
      }
    },
  );

  test(
    'a positive archived receipt is not confirmation of restore and cannot be replayed',
    () async {
      final chat = await target();
      final intent = SessionIntent(w, chat, SessionAction.archive);
      await intent.prepare();
      io.wrongReceipt = true;
      await expectLater(intent.execute(), throwsStateError);
      expect(await intent.pending(), isNotNull);
      await expectLater(
        SessionIntent(w, chat, SessionAction.archive).prepare(),
        throwsStateError,
      );
      expect(io.writes, hasLength(1));
    },
  );

  Future<void> tap(WidgetTester t, String text) async {
    final finder = find.text(text).last;
    await t.ensureVisible(finder);
    await t.pumpAndSettle();
    await t.tap(finder);
    await t.pumpAndSettle();
  }

  Future<void> mount(WidgetTester t) async {
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showArchived(context, w),
              child: const Text('查看'),
            ),
          ),
        ),
      ),
    );
    await tap(t, '查看');
  }

  testWidgets(
    'archive page can cancel, restore, refresh and leave the active draft in place',
    (t) async {
      await mount(t);
      expect(find.text('已归档对话'), findsOneWidget);
      await tap(t, '已归档样例');
      expect(find.text('复制会话信息'), findsOneWidget);
      await tap(t, '恢复对话');
      await tap(t, '取消');
      expect(io.writes, isEmpty);
      await tap(t, '已归档样例');
      await tap(t, '恢复对话');
      await tap(t, '恢复');
      expect(find.text('暂无已归档对话'), findsOneWidget);
      expect(io.writes, hasLength(1));
      expect(w.draft, '未发送的草稿');
      expect(w.selected!.id, first);
    },
  );
  testWidgets(
    'a failed directory is not shown as empty, then read-only rows cannot mutate',
    (t) async {
      io.unavailable = true;
      await mount(t);
      expect(find.text('读取失败，请刷新归档'), findsOneWidget);
      expect(find.text('暂无已归档对话'), findsNothing);
      io.unavailable = false;
      io.readOnly = true;
      await tap(t, '刷新归档');
      expect(find.textContaining('只读'), findsOneWidget);
      expect(
        t.widget<ListTile>(find.widgetWithText(ListTile, '已归档样例')).enabled,
        isFalse,
      );
      expect(io.writes, isEmpty);
    },
  );
  test(
    'Codex pagination replaces its cumulative prefix without duplicate entries',
    () async {
      io.more = true;
      final first = await w.api.directory(w.entry!, archived: true);
      expect(first.chats, hasLength(100));
      expect(first.more, isTrue);
      final next = await w.api.directory(w.entry!, archived: true, offset: 100);
      expect(next.chats, hasLength(101));
      expect(next.chats.map((c) => c.id).toSet(), hasLength(101));
      expect(next.more, isFalse);
      expect(io.writes, isEmpty);
    },
  );
}
