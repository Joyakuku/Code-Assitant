import 'dart:async';
import 'package:code_assistant/dialogs.dart';
import 'package:code_assistant/gateway.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'fixture.dart';
import 'creation_fixture.dart';

void main() {
  late Workbench w;
  late CreationFixture io;
  late Entry e;
  setUp(() async {
    io = CreationFixture();
    w = Workbench(io);
    await w.connect(machine);
    e = w.entry!;
    await w.edit('之前的草稿');
  });
  tearDown(() async {
    await w.disconnect();
    w.dispose();
    await io.events.close();
  });
  Future<void> send() => w.create(e, 'local|independent', '新标题');
  test(
    'reserves opaque key before creation and opens exactly the confirmed target',
    () async {
      await send();
      expect(io.orders, ['reserve', 'post', 'clear']);
      expect(w.selected?.id, second);
      expect(await w.creationReceipt(e), isEmpty);
      expect(io.bodies.single['kind'], 'desktop');
      expect(w.draft, isEmpty);
      await w.choose(e);
      expect(w.draft, '之前的草稿');
    },
  );
  test(
    'unknown creation survives reconstruction, unlock does not replay',
    () async {
      io.lose = true;
      await send();
      final id = await w.creationReceipt(e);
      expect(io.vault[io.marker], io.bodies.single['id']);
      expect(id, isNot(contains('新标题')));
      await w.disconnect();
      w.dispose();
      w = Workbench(io);
      io.lose = false;
      await w.connect(machine);
      e = w.entry!;
      expect(await w.creationReceipt(e), id);
      await send();
      expect(io.writes, hasLength(1));
      await w.acknowledgeCreation(e, id, () => true);
      expect(await w.creationReceipt(e), isEmpty);
      expect(io.writes, hasLength(1));
      expect(w.draft, '之前的草稿');
    },
  );
  for (final mode in ['old', 'changed', 'invalid', 'disabled']) {
    test('keeps marker during stale unlock $mode', () async {
      io.lose = true;
      await send();
      final id = await w.creationReceipt(e);
      if (mode == 'changed') io.identity = 'other';
      if (mode == 'disabled') io.deny = true;
      if (mode == 'invalid') io.vault[io.marker] = 'unrecognized';
      await expectLater(
        w.acknowledgeCreation(e, mode == 'old' ? first : id, () => true),
        throwsStateError,
      );
      expect(io.vault[io.marker], mode == 'invalid' ? 'unrecognized' : id);
      expect(io.orders, ['reserve', 'post']);
    });
  }
  for (final mode in [
    'write',
    'identity',
    'access',
    'projects',
    'too long',
    'trust',
    'cwd',
    'name',
    'workspaceId',
    'environment',
    'hostIdentity',
    'surface',
    'provider',
    'disabled',
    'duplicate',
  ]) {
    test('fails closed before creation for $mode', () async {
      final key = w.draftKey;
      final p = io.projects.first;
      final expected = {...p};
      switch (mode) {
        case 'write':
          io.failSave = true;
        case 'identity':
          io.identity = 'new';
        case 'access':
          io.deny = true;
        case 'projects':
          io.failRead = true;
        case 'trust':
          io.denyTrust = true;
        case 'disabled':
          p['disabled'] = true;
        case 'duplicate':
          io.projects.add({...p});
        case 'too long':
          break;
        default:
          p[mode] = 'changed';
      }
      await w.create(
        e,
        'proj-a',
        mode == 'too long' ? '🚀' * 121 : 'Atlas',
        expected: expected,
      );
      expect(io.writes, isEmpty);
      expect(io.vault.keys.where((k) => k.startsWith('creation:')), isEmpty);
      expect(io.vault['draft:$key'], '之前的草稿');
      if (mode == 'identity' || mode == 'access') {
        expect(w.connected, isFalse);
        expect(w.view, isNull);
        expect(w.draft, isEmpty);
        io.identity = 'i';
        io.deny = false;
        await w.connect(machine);
        expect(w.draftKey, key);
        expect(io.writes, isEmpty);
      }
      expect(w.draft, '之前的草稿');
    });
  }
  test('concurrent taps and lost reply do not create twice', () async {
    io.receipt = Completer<void>();
    final firstPost = send();
    await Future<void>.delayed(Duration.zero);
    await send();
    expect(io.writes, hasLength(1));
    io.lose = true;
    io.receipt!.complete();
    await firstPost;
    expect(await w.creationReceipt(e), isNotEmpty);
  });
  test(
    'switch entry during dispatch keeps original marker and ignores late reply',
    () async {
      io.receipt = Completer<void>();
      final pending = send();
      await Future<void>.delayed(Duration.zero);
      final other = w.api.entries.firstWhere((v) => v.id == cli);
      await w.choose(other);
      io.receipt!.complete();
      await pending;
      expect(w.entry, other);
      expect(await w.creationReceipt(other), isEmpty);
      await w.choose(e);
      expect(await w.creationReceipt(e), io.bodies.single['id']);
    },
  );
  for (final result in [
    {'id': 'invalid', 'host': 'local'},
    {'id': second, 'host': 'other'},
    <String, String>{},
  ]) {
    test('does not accept incorrect Codex reply $result', () async {
      io.reply = result;
      await send();
      expect(io.orders, ['reserve', 'post']);
      expect(w.selected?.id, first);
      expect(w.draft, '之前的草稿');
    });
  }
  test('only authorized distinct projects for current host and kind', () async {
    io.projects.addAll([
      {'key': 'remote', 'host': cli, 'type': 'cli', 'name': 'CLI'},
      {'key': 'other', 'host': cli, 'name': 'other'},
      {'key': 'wrong', 'host': 'local', 'type': 'cli', 'name': 'CLI'},
      {'key': 'bad-name', 'host': 'local', 'name': '  '},
      {'key': 'untrusted', 'host': 'local', 'name': 'a', 'trusted': false},
      {'key': 'local|independent', 'host': 'local', 'name': 'spoof'},
    ]);
    expect((await w.api.projects(e)).map((p) => p['name']), [
      '独立对话',
      'Atlas',
      'Atlas',
      'Compass',
    ]);
    expect(
      (await w.api.projects(
        w.api.entries.firstWhere((v) => v.id == cli),
      )).map((p) => p['name']),
      ['独立对话', 'CLI'],
    );
  });
  test(
    'DeepSeek uses native projectKey, no synthetic independent project',
    () async {
      e = w.api.entries.firstWhere((v) => v.deep);
      await w.choose(e);
      io.nativeReply = true;
      io.projects
        ..clear()
        ..add({'name': 'Atlas', 'cwd': '/docs/Atlas', 'key': '/docs/Atlas'});
      final p = (await w.api.projects(e)).single;
      await w.create(e, p['key'], 'Atlas', expected: p);
      expect(io.orders, ['reserve', 'post', 'clear']);
      expect(io.bodies.single['projectKey'], p['key']);
      expect(io.bodies.single.containsKey('kind'), isFalse);
      expect(w.selected, isNull);
    },
  );
  void creationWidget(String description, WidgetTesterCallback callback) {
    testWidgets(description, (t) async {
      try {
        await callback(t);
      } finally {
        await t.pumpWidget(const SizedBox());
        await w.disconnect();
      }
    });
  }

  Future<void> open(WidgetTester t, {bool large = false}) async {
    t.view.physicalSize = const Size(360, 740);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    if (large) {
      t.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    }
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (ctx) => TextButton(
              onPressed: () => newChat(ctx, w),
              child: const Text('打开'),
            ),
          ),
        ),
      ),
    );
    await t.tap(find.text('打开'));
    await t.pumpAndSettle();
  }

  Future<void> tap(WidgetTester t, Finder f) async {
    await t.ensureVisible(f);
    await t.pumpAndSettle();
    await t.tap(f);
    await t.pumpAndSettle();
  }

  creationWidget(
    'choose by path, filter, clear invisible selection and submit',
    (t) async {
      await open(t);
      expect(find.text('Atlas'), findsNWidgets(2));
      expect(
        t.widget<TextButton>(find.widgetWithText(TextButton, '创建')).onPressed,
        isNull,
      );
      await tap(t, find.text('/work/Atlas'));
      await t.enterText(find.byType(TextFormField).last, 'DOCS');
      await t.pumpAndSettle();
      expect(find.text('/work/Atlas'), findsNothing);
      expect(
        t.widget<TextButton>(find.widgetWithText(TextButton, '创建')).onPressed,
        isNull,
      );
      await tap(t, find.text('/docs/Atlas'));
      await t.enterText(find.byType(TextFormField).first, '  Atlas  ');
      await tap(t, find.text('创建'));
      expect(io.bodies.single['project'], 'proj-b');
      expect(io.bodies.single['title'], 'Atlas');
      expect(io.expectTrust, {'key': 'proj-b', 'confirmed': false});
      expect(w.selected?.id, second);
    },
  );
  creationWidget('refresh after read failure keeps title at 200 percent', (
    t,
  ) async {
    io.failRead = true;
    await open(t, large: true);
    await t.enterText(find.byType(TextFormField).first, '保留标题');
    io.failRead = false;
    await tap(t, find.byTooltip('刷新项目'));
    expect(find.text('保留标题'), findsOneWidget);
    await tap(t, find.text('独立对话'));
    await tap(t, find.text('创建'));
    expect(io.bodies.single['title'], '保留标题');
    expect(t.takeException(), isNull);
  });
  creationWidget('cancel during read ignores delayed result', (t) async {
    io.pauseProjects = Completer<void>();
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (ctx) => TextButton(
              onPressed: () => newChat(ctx, w),
              child: const Text('打开'),
            ),
          ),
        ),
      ),
    );
    await t.tap(find.text('打开'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 500));
    await t.pageBack();
    await t.pumpAndSettle();
    io.pauseProjects!.complete();
    await t.pumpAndSettle();
    expect(find.text('打开'), findsOneWidget);
    expect(io.writes, isEmpty);
  });
  creationWidget(
    'cancel confirmation keeps marker, acknowledge clears without replay',
    (t) async {
      io.lose = true;
      await send();
      await open(t);
      expect(find.text('创建'), findsNothing);
      await tap(t, find.text('已核对会话列表'));
      await tap(t, find.text('取消'));
      expect(await w.creationReceipt(e), isNotEmpty);
      await tap(t, find.text('已核对会话列表'));
      await tap(t, find.text('已核对'));
      expect(await w.creationReceipt(e), isEmpty);
      expect(io.writes, hasLength(1));
    },
  );
}
