import 'dart:async';
import 'dart:convert';
import 'package:code_assistant/draft_usage.dart';
import 'package:code_assistant/offline.dart';
import 'package:code_assistant/offline_capture.dart';
import 'package:code_assistant/settings_page.dart';
import 'package:code_assistant/workbench.dart';
import 'package:code_assistant/transport.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'archive_fixture.dart';
import 'fixture.dart';

class _Usage extends ArchiveFixture implements DraftUsagePort {
  String fail = '', change = '';
  int auth = 0, summaries = 0, lookups = 0, lists = 0;
  final ops = <String>[];
  DraftUsage usage = const DraftUsage(3, 1);
  Completer<void>? local, network, verify;
  @override
  Future<DraftUsage> draftUsage(String scope) async {
    lookups++;
    final snapshot = usage, gate = local;
    local = null;
    await gate?.future;
    if (fail == 'drafts') throw StateError('private detail');
    return snapshot;
  }

  @override
  Future<Object?> archiveRequest(Json request) async {
    ops.add(request['op']);
    if (request['op'] == 'list') {
      lists++;
      if (fail == 'archive') throw StateError('private detail');
      final entries = await super.archiveRequest(request) as List;
      if (fail == 'duplicate') return [...entries, ...entries];
      if (fail == 'overflow') {
        return [
          {...entries.single as Map, 'bytes': 9007199254740992},
        ];
      }
      return entries;
    }
    return super.archiveRequest(request);
  }

  @override
  Future<Json> request(String path, [Json? body]) async {
    final data = await super.request(path, body);
    if (path == '/api/auth') {
      auth++;
      final gate = verify;
      verify = null;
      await gate?.future;
      if (auth == 2 && change == 'account') {
        obj(data['sessionSync'])['identity'] = 'other';
      }
    }
    if (path == '/api/session-transfers/summary') {
      final n = ++summaries, gate = network;
      network = null;
      await gate?.future;
      if (change == 'denied') throw GatewayHttpFailure(403);
      if (fail == 'gateway') throw TimeoutException('private detail');
      data['totalBytes'] = n * 1024;
    }
    return data;
  }
}

void main() {
  late Workbench w;
  late _Usage io;
  late OfflineShelf shelf;
  Future<void> start() async {
    io = _Usage();
    w = Workbench(io);
    await w.connect(machine);
    await w.edit('保留的草稿');
    shelf = (await w.library.shelf(w.host, scope: w.scope))!;
    await OfflineCapture(w).capture(history: false, progress: (_) {});
    io.calls.clear();
    io.ops.clear();
    io.auth = io.lists = 0;
  }

  Future<void> finish() async {
    expect(io.writes, isEmpty);
    w.dispose();
    await io.events.close();
  }

  group('usage summaries', () {
    setUp(start);
    tearDown(finish);
    test(
      'count authenticated headers only without bodies, drafts or network',
      () async {
        final before = Map.of(io.vault);
        final u = await shelf.usage(w.scope);
        expect((u.history, u.damaged), (1, 0));
        expect(u.bytes, greaterThan(0));
        expect(io.ops, ['list']);
        expect(io.vault, before);
        expect(io.calls, isEmpty);
      },
    );
    test(
      'damaged bytes are counted without claiming a readable history',
      () async {
        io.disk.values.single['header'] = 'bad';
        final u = await shelf.usage(w.scope);
        expect((u.history, u.damaged), (0, 1));
        expect(u.bytes, greaterThan(0));
      },
    );
    for (final invalid in [
      'scope',
      'binding',
      'owner',
      'duplicate',
      'overflow',
    ]) {
      test('reject invalid archive $invalid', () async {
        final row = io.disk.values.single;
        if (invalid == 'owner') {
          io.vault['offline-owner:${w.host}'] = 'f' * 64;
        } else if (invalid == 'binding' || invalid == 'scope') {
          final data = obj(jsonDecode(row['header']));
          row['header'] = jsonEncode({...data, invalid: 'other'});
        } else {
          io.fail = invalid;
        }
        await expectLater(shelf.usage(w.scope), throwsStateError);
        expect(io.ops, isNot(contains('get')));
      });
    }
    for (final client in [0, 1, 2]) {
      test(
        'fields have one identity per editor and no cleartext $client',
        () async {
          await w.choose(w.api.entries[client]);
          final masks = [
            for (final kind in DraftUsage.fields)
              DraftUsage.field('$kind:${w.draftKey}')!,
          ];
          expect(masks.map((m) => m['bit']), [1, 2, 4, 8, 16]);
          expect(masks.map((m) => m['session']).toSet(), hasLength(1));
          expect(masks.map((m) => m['owner']).toSet(), {
            DraftUsage.owner(w.scope),
          });
          expect(jsonEncode(masks), isNot(contains(w.host)));
          expect(jsonEncode(masks), isNot(contains(w.selected!.id)));
        },
      );
    }
    test('side keys respect escaped quotes, separators and temporary flag', () {
      final root = jsonEncode([
        w.scope,
        jsonEncode(['a]:[b', '"', '名字']),
      ]);
      final saved = 'draft:side:$root:${jsonEncode(['id', false, 'account'])}';
      final other = saved.replaceAll('account', 'other');
      expect(DraftUsage.field(saved)!['owner'], DraftUsage.owner(w.scope));
      expect(
        DraftUsage.field(saved)!['session'],
        isNot(DraftUsage.field(other)!['session']),
      );
      expect(DraftUsage.field(saved.replaceAll('false', 'true')), isNull);
      expect(DraftUsage.field('draft:side:$root'), isNull);
    });
    for (final name in [
      'pending',
      'cursor',
      'reading',
      'preferences',
      'session-action',
      'queue-editor',
      'cookie',
    ]) {
      test('ignored non-composer $name', () {
        expect(DraftUsage.field('$name:${w.draftKey}'), isNull);
      });
    }
    test('reject broken keys and invalid counts', () {
      for (final key in [
        'draft:[]',
        'draft:[',
        'draft:[null,null]',
        'files:other',
        'quotes:side:[not json',
        'outbox:side:[]:[]',
      ]) {
        expect(DraftUsage.field(key), isNull);
      }
      for (final data in [
        null,
        {},
        {'active': 2, 'pending': 3},
        {'active': 0, 'pending': -1},
        {'active': '2', 'pending': 1},
        {'active': 9007199254740992, 'pending': 1},
      ]) {
        expect(() => DraftUsage.decode(data), throwsStateError);
      }
      expect(DraftUsage.decode({'active': 7, 'pending': 4}).pending, 4);
    });
  });

  Future<void> tap(WidgetTester t, Finder f) async {
    await t.ensureVisible(f);
    await t.pumpAndSettle();
    await t.tap(f);
    await t.pump();
    await t.pump(const Duration(milliseconds: 450));
    await t.pump();
  }

  Future<void> settings(WidgetTester t, {double scale = 1}) async {
    t.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    t.view.physicalSize = const Size(360, 820);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(MaterialApp(home: SettingsPage(w, w.connection)));
    await t.pumpAndSettle();
    await tap(t, find.text('数据与存储'));
  }

  Future<void> done(WidgetTester t) async {
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
    await finish();
  }

  for (final fault in ['drafts', 'archive', 'gateway', 'none']) {
    testWidgets('independent statistics $fault', (t) async {
      await start();
      io.fail = fault;
      await settings(t);
      expect(
        find.textContaining('已保存 1 个会话'),
        fault == 'archive' ? findsNothing : findsOneWidget,
      );
      expect(
        find.textContaining('3 个会话有草稿'),
        fault == 'drafts' ? findsNothing : findsOneWidget,
      );
      expect(
        find.text('1.0 KiB'),
        fault == 'gateway' ? findsNothing : findsOneWidget,
      );
      expect(find.textContaining('private detail'), findsNothing);
      io.fail = '';
      await tap(t, find.text('刷新统计'));
      expect(find.text('2.0 KiB'), findsOneWidget);
      expect((io.summaries, io.lookups, io.lists), (2, 2, 2));
      expect(w.draft, '保留的草稿');
      await done(t);
    });
  }
  for (final fault in ['account', 'denied']) {
    testWidgets('access rejection withdraws local and remote results $fault', (
      t,
    ) async {
      await start();
      io.change = fault;
      await settings(t);
      expect(w.connected, isFalse);
      expect(find.textContaining('3 个会话有草稿'), findsNothing);
      expect(find.textContaining('连接已变化'), findsOneWidget);
      await done(t);
    });
  }
  testWidgets(
    'draft counters open the bound local section and cleanup never deletes on entry',
    (t) async {
      await start();
      await settings(t);
      await tap(t, find.text('草稿与本机待发'));
      expect(find.text('输入框草稿'), findsOneWidget);
      await tap(t, find.text('输入框草稿'));
      expect(find.text('保留的草稿'), findsOneWidget);
      await t.pageBack();
      await t.pumpAndSettle();
      await tap(t, find.text('清理本机数据'));
      expect(find.text('清除图片缓存'), findsOneWidget);
      expect(find.text('清除未完成的下载'), findsOneWidget);
      expect(find.text('清除此账号的离线内容'), findsOneWidget);
      await tap(t, find.text('按保存时间清理'));
      expect(find.text('清理 30 天前的副本'), findsOneWidget);
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      await t.pageBack();
      await t.pumpAndSettle();
      expect((await shelf.list()).isNotEmpty, isTrue);
      expect(w.draft, '保留的草稿');
      await done(t);
    },
  );

  testWidgets('return from management refreshes counts and keeps draft', (
    t,
  ) async {
    await start();
    await settings(t);
    await tap(t, find.text('管理离线记录'));
    await shelf.remove(await shelf.list());
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(find.textContaining('已保存 0 个会话'), findsOneWidget);
    expect(io.summaries, 2);
    expect(w.draft, '保留的草稿');
    await done(t);
  });
  testWidgets('large type with independent local failure', (t) async {
    await start();
    io.fail = 'drafts';
    await settings(t, scale: 2);
    expect(find.text('暂时无法统计草稿和待发内容'), findsOneWidget);
    await done(t);
  });
  testWidgets('close before authentication prevents the summary request', (
    t,
  ) async {
    await start();
    final gate = io.verify = Completer<void>();
    await settings(t);
    await t.binding.handlePopRoute();
    gate.complete();
    await t.pumpAndSettle();
    expect(io.summaries, 0);
    await done(t);
  });
  testWidgets('old draft and transfer results cannot replace a newer visit', (
    t,
  ) async {
    await start();
    final local = io.local = Completer<void>(),
        network = io.network = Completer<void>();
    await settings(t);
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    io.usage = const DraftUsage(9, 2);
    await tap(t, find.text('数据与存储'));
    local.complete();
    network.complete();
    await t.pumpAndSettle();
    expect(find.textContaining('9 个会话有草稿'), findsOneWidget);
    expect(find.text('2.0 KiB'), findsOneWidget);
    expect(io.auth, 3);
    await done(t);
  });
}
