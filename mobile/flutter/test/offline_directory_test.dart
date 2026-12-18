import 'dart:typed_data';
import 'package:code_assistant/attachments.dart';
import 'package:code_assistant/draft_quotes.dart';
import 'package:code_assistant/outbox.dart';
import 'dart:async';
import 'dart:convert';
import 'package:code_assistant/draft_usage.dart';
import 'package:code_assistant/offline.dart';
import 'package:code_assistant/retained_page.dart';
import 'package:code_assistant/offline_page.dart';
import 'package:code_assistant/offline_capture.dart';
import 'package:code_assistant/workbench.dart';
import 'package:code_assistant/transport.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'archive_fixture.dart';
import 'fixture.dart';

class _Directory extends ArchiveFixture
    implements DraftDirectoryPort, DeviceVerification {
  bool approved = true;
  @override
  Future<bool> verifyDevice() async => approved;
  int readsOfBody = 0;
  final labels = <String, String>{};
  final reads = <String>[];
  final extra = <dynamic>[];
  bool fail = false;
  bool replaceOnDrop = false;
  int drops = 0;
  @override
  Future<Object?> archiveRequest(Json request) async {
    if (request['op'] == 'get') readsOfBody++;
    if (request['op'] == 'drop') {
      drops++;
      if (replaceOnDrop) disk.values.single['header'] = 'replacement';
    }
    return super.archiveRequest(request);
  }

  Completer<void>? gate;
  String? lookedUp;
  @override
  Future<String?> read(String name) {
    reads.add(name);
    return super.read(name);
  }

  @override
  void describeDraft(String key, String title, String project, String app) {
    labels[key] = jsonEncode([key, title, project, app]);
  }

  Json row(String key, int bits, {int updated = 1000}) => {
    'description': labels[key] ?? jsonEncode([key, 'other', 'demo', 'Codex']),
    'bits': bits,
    'updated': updated,
    'session': DraftUsage.field('draft:$key')?['session'],
  };
  @override
  Future<List<dynamic>> draftDirectory(String owner) async {
    lookedUp = owner;
    await gate?.future;
    if (fail) throw StateError('private label');
    final items = <dynamic>[];
    for (final key in labels.keys) {
      if (DraftUsage.field('draft:$key')?['owner'] != owner) continue;
      int bits = 0;
      for (final type in DraftUsage.fields) {
        if ((vault['$type:$key'] ?? '').isNotEmpty) {
          bits |= 1 << DraftUsage.fields.indexOf(type);
        }
      }
      if (bits > 0) items.add(row(key, bits, updated: 1000 + items.length));
    }
    return [...items, ...extra];
  }
}

void main() {
  late Workbench w;
  late _Directory io;
  late OfflineShelf shelf;
  late String key, title, host, scope;
  Future<void> start() async {
    io = _Directory();
    w = Workbench(io);
    await w.connect(machine);
    host = w.host;
    title = w.view!.chat.title;
    key = w.draftKey;
    scope = w.scope;
    shelf = (await w.library.shelf(host))!;
    await w.edit('正文 🌙');
    io.calls.clear();
    io.reads.clear();
  }

  Future<void> finish() async {
    expect(io.writes, isEmpty);
    w.dispose();
    await io.events.close();
  }

  Future<OfflineEntry> single() async =>
      (await shelf.directory()).entries.single;

  group('locked cleanup', () {
    late String route;
    Future<RetainedAccess> grant([OfflineLibrary? library]) async =>
        (await (library ?? w.library).unlockRetained(() => true))!;
    setUp(() async {
      await start();
      await OfflineCapture(w).capture(history: false, progress: (_) {});
      await w.disconnect();
      await w.library.reject(host);
      route = 'offline-owner:$host';
      io.calls.clear();
      io.readsOfBody = 0;
    });
    tearDown(() async {
      expect(io.calls, isEmpty);
      expect(io.readsOfBody, 0);
      await finish();
    });
    test('only delete, no access before or after', () async {
      final login = await grant();
      expect(login.accounts, isEmpty);
      await expectLater(login.open(host), throwsStateError);
      final item = login.locked.single;
      expect(item.host, host);
      expect(item.label, DraftUsage.owner(scope).substring(0, 8));
      await expectLater(item.erase(), throwsStateError);
      await item.prepare();
      await item.erase();
      expect(login.locked, isEmpty);
      expect(io.disk, isEmpty);
      expect(io.vault['draft:$key'], isNull);
      await expectLater(
        OfflineLibrary(io).shelf(host),
        throwsA(isA<OfflineAccessDenied>()),
      );
      await expectLater(item.erase(), throwsStateError);
    });
    test('denial survives removal, repeated rejection and restart', () async {
      await w.library.reject(host);
      await w.library.detach(host);
      final login = await grant(OfflineLibrary(io));
      expect(login.accounts, isEmpty);
      final item = login.locked.single;
      await item.prepare();
      await item.erase();
      expect(io.disk, isEmpty);
      expect((await grant(OfflineLibrary(io))).locked, isEmpty);
    });
    test('empty locked directory retires only the cleanup entry', () async {
      io.disk.clear();
      io.vault.remove('draft:$key');
      final login = await grant();
      final item = login.locked.single;
      await item.prepare();
      await item.erase();
      expect(login.locked, isEmpty);
      expect(io.drops, 0);
      await expectLater(
        OfflineLibrary(io).shelf(host),
        throwsA(isA<OfflineAccessDenied>()),
      );
    });
    test(
      'a second process repeating a denial replaces the confirmation',
      () async {
        final item = (await grant()).locked.single;
        await item.prepare();
        await OfflineLibrary(io).reject(host);
        await expectLater(item.erase(), throwsStateError);
        expect(io.disk, hasLength(1));
        expect(io.drops, 0);
      },
    );
    test('failed screen lock does not query index', () async {
      io.approved = false;
      io.reads.clear();
      expect(await w.library.unlockRetained(() => true), isNull);
      expect(io.reads, isEmpty);
    });
    for (final change in [
      'close',
      'cancel',
      'renew',
      'rebind',
      'other login',
      'replacement',
      'pending',
      'content',
      'repeat',
    ]) {
      test('$change invalidates approval', () async {
        final login = await grant();
        final item = login.locked.single;
        await item.prepare();
        switch (change) {
          case 'close':
            login.close();
          case 'cancel':
            item.cancel();
          case 'renew':
            await grant();
          case 'rebind':
            await OfflineLibrary(io).bind(host, scope);
          case 'other login':
            await w.library.bind(host, 'other');
          case 'replacement':
            io.vault[route] = 'rejected-v1';
          case 'pending':
            io.vault['pending:$key'] = 'unknown';
          case 'content':
            io.vault['draft:$key'] = '新内容';
          case 'repeat':
            await w.library.reject(host);
        }
        await expectLater(item.erase(), throwsStateError);
        expect(io.disk, hasLength(1));
        expect(io.vault['draft:$key'], isNotNull);
        expect(io.drops, 0);
      });
    }
    for (final value in ['rejected-v1', 'rejected-v2:', 'rejected-v2:broken']) {
      test('$value cannot guess an owner', () async {
        io.vault[route] = value;
        final fresh = OfflineLibrary(io);
        final login = await grant(fresh);
        expect(login.accounts, isEmpty);
        expect(login.locked, isEmpty);
        await expectLater(
          fresh.shelf(host),
          throwsA(isA<OfflineAccessDenied>()),
        );
      });
    }
    test('denial from a different host cannot select local drafts', () async {
      const different = 'other.demo.ts.net';
      io.vault['offline-owner:$different'] = io.vault[route]!;
      io.vault['offline-previous-hosts-v1'] = jsonEncode([different]);
      expect((await grant()).locked, isEmpty);
    });
    test('decline when the previous membership cannot be read', () async {
      io.vault[route] = 'detached-v1:invalid';
      await w.library.reject(host);
      expect(io.vault[route], 'rejected-v1');
      expect((await grant()).locked, isEmpty);
      expect(io.disk, hasLength(1));
    });
    test('two locked accounts do not share an approval', () async {
      const different = 'other.demo.ts.net';
      final otherScope = jsonEncode([
        different,
        (jsonDecode(scope) as List).last,
      ]);
      await w.library.bind(different, otherScope);
      await w.library.reject(different);
      final login = await grant();
      final item = login.locked.singleWhere((e) => e.host == host);
      final other = login.locked.singleWhere((e) => e.host == different);
      await item.prepare();
      await expectLater(other.erase(), throwsStateError);
      expect(io.disk, hasLength(1));
      await item.erase();
      expect(login.locked.single.host, different);
      expect(io.disk, isEmpty);
      await expectLater(
        OfflineLibrary(io).shelf(different),
        throwsA(isA<OfflineAccessDenied>()),
      );
    });
    test('unknown receipt blocks preparation', () async {
      final item = (await grant()).locked.single;
      io.vault['pending:$key'] = 'unknown';
      await expectLater(item.prepare(), throwsA(isA<OfflineCleanupBlocked>()));
      await expectLater(item.erase(), throwsStateError);
      expect(io.vault['pending:$key'], 'unknown');
    });
    test('closing during scan prevents deletion', () async {
      final login = await grant();
      io.gate = Completer<void>();
      final item = login.locked.single;
      final reading = item.prepare();
      await Future<void>.delayed(Duration.zero);
      login.close();
      io.gate!.complete();
      await expectLater(reading, throwsStateError);
      await expectLater(item.erase(), throwsStateError);
      expect(io.disk, hasLength(1));
    });
  });
  for (final scale in [1.0, 2.0]) {
    testWidgets('locked cleanup never renders content at $scale', (t) async {
      await t.runAsync(() async {
        await start();
        await OfflineCapture(w).capture(history: false, progress: (_) {});
        await w.disconnect();
        await w.library.reject(host);
      });
      addTearDown(finish);
      t.view.physicalSize = const Size(375, 780);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await t.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(scale)),
            child: child!,
          ),
          home: RetainedPage(w, w.connection),
        ),
      );
      await t.pumpAndSettle();
      Future<void> tap(Finder f) async {
        await t.ensureVisible(f);
        await t.pumpAndSettle();
        await t.tap(f);
        await t.pumpAndSettle();
        expect(find.textContaining('正文 🌙'), findsNothing);
        expect(find.text(title), findsNothing);
      }

      expect(find.text(host), findsNothing);
      await tap(find.text('验证屏幕锁'));
      expect(find.text(host), findsOneWidget);
      await tap(find.byTooltip('清除锁定账号的离线内容'));
      await tap(find.text('取消'));
      expect(io.disk, hasLength(1));
      await tap(find.byTooltip('清除锁定账号的离线内容'));
      for (final state in [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        t.binding.handleAppLifecycleStateChanged(state);
      }
      await t.pumpAndSettle();
      expect(find.text(host), findsNothing);
      expect(find.text('清除离线内容'), findsNothing);
      expect(io.disk, hasLength(1));
      await tap(find.text('验证屏幕锁'));
      await tap(find.byTooltip('清除锁定账号的离线内容'));
      await tap(find.text('清除离线内容'));
      expect(io.disk, isEmpty);
      expect(find.text(host), findsNothing);
      expect(t.takeException(), isNull);
    });
  }
  group('account cleanup', () {
    late String other;
    bool live() => !w.connected;
    Future<OfflineCleanup> plan() => shelf.prepareCleanup(disconnected: live);
    Future<void> erase(OfflineCleanup value) =>
        shelf.clearAccount(value, disconnected: live);
    setUp(() async {
      await start();
      await OfflineCapture(w).capture(history: false, progress: (_) {});
      await w.storeMessage(w.generation, w.outbox);
      await w.edit('新草稿');
      await w.open(w.chats[1]);
      other = w.draftKey;
      await w.edit('独立草稿');
      await w.disconnect();
      io.calls.clear();
    });
    tearDown(() async {
      expect(io.calls, isEmpty);
      await finish();
    });
    test(
      'compares exact plan and clears only this login, keeping receipt metadata',
      () async {
        final row = (await shelf.list()).single;
        final editor = await shelf.beginEdit(row, disconnected: live);
        expect(
          await editor.stage(
            const TextEditingValue(text: '暂存'),
            disconnected: live,
          ),
          true,
        );
        io.vault['draft:elsewhere'] = '保留';
        io.vault['pending:other'] = '未确认';
        io.vault['draft:side:$key'] = '侧聊';
        io.vault['composition:$key'] = jsonEncode({
          'mode': 'plan',
          'skills': [],
        });
        io.vault['quotes:$other'] = const DraftQuotes.empty()
            .add('文字', 'row')
            .encoded!;
        final op = await plan();
        expect([op.copies, op.drafts, op.messages, op.edits], [1, 2, 1, 1]);
        expect(op.host, host);
        expect(op.account, hasLength(8));
        await erase(op);
        expect(io.disk, isEmpty);
        expect((await shelf.directory()).entries, isEmpty);
        expect(io.vault['offline-edit:$key'], isNull);
        expect(io.vault['draft:elsewhere'], '保留');
        expect(io.vault['pending:other'], '未确认');
        expect(io.vault['draft:side:$key'], '侧聊');
        expect(io.vault['offline-owner:$host'], DraftUsage.owner(scope));
        await expectLater(erase(op), throwsStateError);
      },
    );
    for (final field in [
      'draft',
      'quotes',
      'files',
      'composition',
      'outbox',
      'offline-edit',
      'pending',
      'offline-owner',
    ]) {
      test('stale $field stops before first deletion', () async {
        final op = await plan();
        final changed = field == 'offline-owner'
            ? 'offline-owner:$host'
            : '$field:$other';
        io.vault[changed] = 'changed';
        await expectLater(erase(op), throwsA(anything));
        expect(io.disk, hasLength(1));
        expect(io.vault['draft:$key'], '新草稿');
        expect(io.vault[changed], 'changed');
      });
    }
    for (final fault in ['pending', 'outbox', 'checking', 'upload']) {
      test('keep evidence for $fault', () async {
        switch (fault) {
          case 'pending':
            io.vault['pending:$key'] = 'receipt';
          case 'outbox':
            io.vault['outbox:$key'] = 'bad';
          case 'checking':
            final box = Outbox.restore(io.vault['outbox:$key']);
            io.vault['outbox:$key'] = box.claim(box.items.first).raw!;
          case 'upload':
            io.vault['files:$key'] = jsonEncode([
              DraftAttachment.pending('a.txt', Uint8List(5)).row,
            ]);
        }
        await expectLater(plan(), throwsA(isA<OfflineCleanupBlocked>()));
        expect(io.disk, hasLength(1));
        expect(io.vault['draft:$other'], '独立草稿');
      });
    }
    test('another shelf cannot consume confirmation', () async {
      final op = await plan();
      final second = (await w.library.shelf(host))!;
      await expectLater(
        second.clearAccount(op, disconnected: live),
        throwsStateError,
      );
      expect(io.disk, hasLength(1));
    });
    test('no deletion with incomplete index', () async {
      io.fail = true;
      await expectLater(plan(), throwsStateError);
      expect(io.disk, hasLength(1));
    });
    test('changed header keeps copies and all input', () async {
      final op = await plan();
      final copy = io.disk.values.single;
      copy['header'] = jsonEncode({
        ...jsonDecode(copy['header']),
        'title': '变化',
      });
      await expectLater(erase(op), throwsStateError);
      expect(io.disk, hasLength(1));
      expect(io.vault['draft:$other'], '独立草稿');
    });
    test('new session is never silently included', () async {
      final op = await plan();
      final outer = jsonDecode(other) as List;
      final binding = jsonDecode(outer.last) as List;
      final chat = jsonDecode(binding.first) as List;
      chat[2] = 'new-session';
      binding[0] = jsonEncode(chat);
      final third = jsonEncode([outer.first, jsonEncode(binding)]);
      io.describeDraft(third, '新的对话', 'demo', 'Codex');
      io.vault['draft:$third'] = '额外草稿';
      final fresh = await shelf.directory();
      expect(fresh.incomplete, false);
      expect(fresh.entries, hasLength(3));
      await expectLater(erase(op), throwsStateError);
      expect(io.vault['draft:$third'], '额外草稿');
      expect(io.vault['draft:$key'], '新草稿');
      expect(io.disk, hasLength(1));
    });
    test('duplicate locator cannot be cleared', () async {
      final op = await plan();
      io.extra.add(io.row(other, 1));
      await expectLater(erase(op), throwsStateError);
      expect(io.disk, hasLength(1));
    });
    test('header replaced during removal interrupts without replay', () async {
      final op = await plan();
      io.replaceOnDrop = true;
      await expectLater(erase(op), throwsA(anything));
      expect(io.disk.values.single['header'], 'replacement');
      expect(io.drops, 1);
      await expectLater(erase(op), throwsStateError);
      expect(io.drops, 1);
    });
    test('check disconnection again after confirmation', () async {
      final op = await plan();
      await expectLater(
        shelf.clearAccount(op, disconnected: () => false),
        throwsStateError,
      );
      expect(io.disk, hasLength(1));
    });
    test('revocation beats earlier confirmation', () async {
      final op = await plan();
      await w.library.reject(host);
      await expectLater(erase(op), throwsStateError);
      expect(io.disk, hasLength(1));
    });
    test('directory only clears draft with no history', () async {
      await shelf.remove(await shelf.list());
      final op = await plan();
      expect(op.copies, 0);
      await erase(op);
      expect((await shelf.directory()).entries, isEmpty);
    });
  });
  for (final scale in [1.0, 2.0]) {
    testWidgets('separate account action cancel and confirm $scale', (t) async {
      await t.runAsync(() async {
        await start();
        await w.disconnect();
      });
      addTearDown(finish);
      await t.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(scale)),
            child: child!,
          ),
          home: OfflinePage(w, host, null, w.connection),
        ),
      );
      await t.pumpAndSettle();
      Future<void> tap(Finder f) async {
        await t.ensureVisible(f);
        await t.pumpAndSettle();
        await t.tap(f);
        await t.pumpAndSettle();
      }

      Future<void> show() async {
        await tap(find.byTooltip('按保存时间清理'));
        await tap(find.text('清除此账号的离线内容'));
        expect(find.textContaining('1 份草稿'), findsOneWidget);
      }

      await show();
      await tap(find.text('取消'));
      expect(io.vault['draft:$key'], '正文 🌙');
      await show();
      await tap(find.text('清除离线内容'));
      expect(io.vault['draft:$key'], isNull);
      expect(t.takeException(), isNull);
    });
  }
  group('legacy editor recovery', () {
    Future<void> prepare() async {
      await start();
      await OfflineCapture(w).capture(history: false, progress: (_) {});
      await w.disconnect();
      io.labels.clear();
      io.reads.clear();
      io.calls.clear();
      io.readsOfBody = 0;
    }

    Future<({int scanned, int restored, int skipped})> restore() =>
        shelf.restoreDraftIndex(disconnected: () => !w.connected);
    setUp(prepare);
    tearDown(() async {
      expect(io.calls, isEmpty);
      expect(io.readsOfBody, 0);
      await finish();
    });
    for (final field in DraftUsage.fields) {
      test('recover $field, then safely remove the history copy', () async {
        io.vault.remove('draft:$key');
        io.vault['$field:$key'] = 'original';
        io.vault['pending:$key'] = 'unknown';
        final before = Map.of(io.vault);
        expect((await single()).draftBits, 0);
        expect(await restore(), (scanned: 1, restored: 1, skipped: 0));
        expect(io.vault, before);
        expect(io.reads.where((n) => n.startsWith('pending:')), isEmpty);
        expect(
          (await single()).draftBits,
          1 << DraftUsage.fields.indexOf(field),
        );
        io.reads.clear();
        expect((await restore()).scanned, 0);
        expect(io.reads.every((e) => e.startsWith('offline-owner:')), isTrue);
        await shelf.remove(await shelf.list());
        expect((await single()).draftOnly, isTrue);
        expect(io.vault, before);
      });
    }
    test('an empty editor does not become an entry', () async {
      io.vault.remove('draft:$key');
      expect(await restore(), (scanned: 1, restored: 0, skipped: 0));
      expect((await single()).draftBits, 0);
    });
    for (final field in ['binding', 'scope', 'app', 'title', 'header']) {
      test('skip an invalid $field without looking up any editor', () async {
        final copy = io.disk.values.single;
        final meta = jsonDecode(copy['header']) as Json;
        meta[field] = '';
        copy['header'] = field == 'header' ? 'broken' : jsonEncode(meta);
        expect(await restore(), (scanned: 0, restored: 0, skipped: 1));
        expect(io.labels, isEmpty);
        expect(io.reads.every((e) => e.startsWith('offline-owner:')), isTrue);
      });
    }
    test('stop after backgrounding while reading the directory', () async {
      io.gate = Completer();
      var visible = true;
      final r = shelf.restoreDraftIndex(disconnected: () => visible);
      await Future<void>.delayed(Duration.zero);
      visible = false;
      io.gate!.complete();
      await expectLater(r, throwsStateError);
      expect(io.labels, isEmpty);
    });
    test('reject an unreadable index', () async {
      io.fail = true;
      await expectLater(restore(), throwsStateError);
      expect(io.labels, isEmpty);
    });
    test('revocation blocks previously unlocked editor access', () async {
      await w.library.reject(host);
      await expectLater(restore(), throwsA(isA<OfflineAccessDenied>()));
      expect(io.labels, isEmpty);
    });
    testWidgets('cancel and restore a missing directory entry offline', (
      t,
    ) async {
      await t.pumpWidget(
        MaterialApp(home: OfflinePage(w, host, null, w.connection)),
      );
      await t.pumpAndSettle();
      Future<void> tap(Finder f) async {
        await t.tap(f);
        await t.pumpAndSettle();
      }

      for (final accept in [false, true]) {
        await tap(find.byTooltip('按保存时间清理'));
        await tap(find.text('查找旧版草稿'));
        await tap(find.text(accept ? '开始查找' : '取消'));
        expect(io.labels.isNotEmpty, accept);
      }
      expect(find.textContaining('找回 1 个会话'), findsOneWidget);
      expect(io.vault['draft:$key'], '正文 🌙');
    });
  });
  group('offline draft directory', () {
    setUp(start);
    tearDown(finish);
    test(
      'listing only decrypts local metadata, never source fields or gateway',
      () async {
        final e = await single();
        expect(io.lookedUp, DraftUsage.owner(scope));
        expect(io.reads.every((n) => n.startsWith('offline-owner:')), isTrue);
        expect(e.title, title);
        expect(e.project, 'Atlas');
        expect(e.draftOnly, isTrue);
        expect(e.hasMail, isFalse);
        expect((await shelf.usage(scope)).bytes, 0);
        expect(await shelf.existing(w.view!), isNull);
        expect(await shelf.list(), isEmpty);
        expect(olderThan([e], Duration.zero, DateTime.now()), isEmpty);
        expect(io.calls, isEmpty);
      },
    );
    test(
      'history removal leaves one searchable editor without a fake archive',
      () async {
        await OfflineCapture(w).capture(history: false, progress: (_) {});
        final copy = await single();
        expect(copy.draftOnly, isFalse);
        expect(copy.draftBits, 1);
        expect((await shelf.read(copy)).messages, isNotEmpty);
        await shelf.remove([copy]);
        final note = await single();
        expect(note.draftOnly, isTrue);
        expect((await shelf.draft(note)).text, '正文 🌙');
        await expectLater(shelf.draft(copy), throwsStateError);
      },
    );
    test(
      'rejects mixed history and draft removal before deleting anything',
      () async {
        await OfflineCapture(w).capture(history: false, progress: (_) {});
        await w.open(w.chats[1]);
        await w.edit('new');
        final entries = (await shelf.directory()).entries;
        expect(entries, hasLength(2));
        expect(entries.first.draftOnly, isFalse);
        await expectLater(shelf.remove(entries), throwsStateError);
        expect(await shelf.list(), hasLength(1));
        await expectLater(shelf.read(entries.last), throwsStateError);
      },
    );
    test(
      'no history required for editing, storing, changing and dropping last mail',
      () async {
        await w.disconnect();
        final note = await single();
        var draft = await shelf.draft(note);
        await shelf.saveDraft(draft, '离线编辑', disconnected: () => true);
        draft = await shelf.draft(note);
        draft = await shelf.changeMail(
          draft,
          draft.text,
          disconnected: () => true,
        );
        expect((await single()).hasMail, isTrue);
        expect(draft.box.items.single.text, '离线编辑');
        draft = await shelf.changeMail(
          draft,
          '修改',
          item: draft.box.items.single,
          disconnected: () => true,
        );
        expect(draft.box.items.single.text, '修改');
        draft = await shelf.changeMail(
          draft,
          null,
          item: draft.box.items.single,
          disconnected: () => true,
        );
        expect(draft.occupied, isFalse);
        expect((await shelf.directory()).entries, isEmpty);
        await expectLater(shelf.draft(note), throwsStateError);
        expect(io.calls, isEmpty);
      },
    );
    test(
      'disconnection and compare-and-replace protect against a second editor',
      () async {
        final draft = await shelf.draft(await single());
        await expectLater(
          shelf.saveDraft(draft, 'new', disconnected: () => false),
          throwsStateError,
        );
        final saves = await Future.wait(
          ['first', 'second'].map((s) async {
            try {
              await shelf.saveDraft(draft, s, disconnected: () => true);
              return true;
            } on StateError {
              return false;
            }
          }),
        );
        expect(saves, [true, false]);
        expect(io.vault['draft:$key'], 'first');
      },
    );
    test('draft-only pending receipt stays read-only', () async {
      io.vault['pending:$key'] = 'lost';
      final draft = await shelf.draft(await single());
      expect(draft.locked, isTrue);
      await expectLater(
        shelf.saveDraft(draft, 'new', disconnected: () => true),
        throwsStateError,
      );
      await expectLater(
        shelf.changeMail(draft, 'new', disconnected: () => true),
        throwsStateError,
      );
      expect(io.vault['pending:$key'], 'lost');
    });
    test('no duplicate local mail on two taps', () async {
      final before = await shelf.draft(await single());
      final saved = await shelf.changeMail(
        before,
        'first',
        disconnected: () => true,
      );
      await expectLater(
        shelf.changeMail(before, 'second', disconnected: () => true),
        throwsStateError,
      );
      expect((await shelf.draft(await single())).box.raw, saved.box.raw);
    });
    test(
      'a stale label without source content cannot start an editor',
      () async {
        final note = await single();
        io.extra.add(io.row(key, 1));
        io.vault.remove('draft:$key');
        await expectLater(shelf.draft(note), throwsStateError);
      },
    );
    test(
      'duplicate metadata fails closed independently of other sessions',
      () async {
        io.extra.add(io.row(key, 1));
        await w.open(w.chats[1]);
        await w.edit('other');
        final result = await shelf.directory();
        expect(result.incomplete, isTrue);
        expect(result.entries.single.title, w.view!.chat.title);
      },
    );
    test('old account is rejected after delayed directory response', () async {
      io.gate = Completer<void>();
      final job = shelf.directory();
      while (io.lookedUp == null) {
        await Future<void>.delayed(Duration.zero);
      }
      io.vault['offline-owner:$host'] = DraftUsage.owner('elsewhere');
      io.gate!.complete();
      await expectLater(job, throwsStateError);
    });
    test('computer removal revokes directory and open editor', () async {
      final draft = await shelf.draft(await single());
      await w.library.forget(host);
      await expectLater(shelf.directory(), throwsStateError);
      await expectLater(
        shelf.saveDraft(draft, 'x', disconnected: () => true),
        throwsStateError,
      );
      expect(io.vault['draft:$key'], '正文 🌙');
    });
    test('directory errors leave history readable', () async {
      await OfflineCapture(w).capture(history: false, progress: (_) {});
      io.fail = true;
      final result = await shelf.directory();
      expect(result.incomplete, isTrue);
      expect((await shelf.read(result.entries.single)).messages, isNotEmpty);
    });
    test(
      'plan-only and quote-only drafts are retained but side editors excluded',
      () async {
        io.vault.remove('draft:$key');
        io.vault['draft:side:$key:[]'] = 'private';
        expect((await shelf.directory()).entries, isEmpty);
        io.vault['composition:$key'] = '{"mode":"plan","skills":[]}';
        expect((await shelf.draft(await single())).extras, contains('计划模式'));
        io.vault.remove('composition:$key');
        io.vault['quotes:$key'] =
            '{"version":1,"items":[{"text":"abc","source":"source"}]}';
        expect(
          (await shelf.draft(await single())).quotes.items.single.text,
          'abc',
        );
      },
    );
    for (final (field, value) in <(String, dynamic)>[
      ('updated', -1),
      ('updated', 8640000000000001),
      ('bits', 0),
      ('bits', 32),
      ('bits', '1'),
      ('description', 'bad'),
      ('description', '[]'),
      ('session', 'x'),
    ]) {
      test(
        'reject malformed $field $value without hiding a valid note',
        () async {
          io.extra.add({...io.row(key, 1), field: value});
          final result = await shelf.directory();
          expect(result.incomplete, isTrue);
          expect(result.entries.single.title, title);
        },
      );
    }
    for (final mode in ['account', 'computer', 'binding', 'side', 'runtime']) {
      test(
        'untrusted $mode locator cannot route into another editor',
        () async {
          final parts = jsonDecode(key) as List;
          final binding = jsonDecode(parts[1]) as List;
          if (mode == 'account') {
            parts[0] = jsonEncode([
              host,
              jsonEncode(['g', 'other']),
            ]);
          }
          if (mode == 'computer') {
            parts[0] = jsonEncode([
              'foreign.demo.ts.net',
              jsonDecode(scope)[1],
            ]);
          }
          if (mode == 'binding') parts[1] = '[]';
          if (mode == 'runtime') parts[1] = jsonEncode(binding.sublist(0, 6));
          final other = mode == 'side'
              ? 'side:$key:["x",false,"y"]'
              : jsonEncode(parts);
          io.extra.add(io.row(other, 1));
          final result = await shelf.directory();
          expect(result.incomplete, isTrue);
          expect(result.entries.single.title, title);
          expect(io.reads, isNot(contains('draft:$other')));
        },
      );
    }
  });
  for (final scale in [1.0, 2.0]) {
    testWidgets('draft-only search, save and clean at scale $scale', (t) async {
      await start();
      await w.disconnect();
      await t.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: MediaQueryData(textScaler: TextScaler.linear(scale)),
            child: OfflinePage(w, host, null, w.connection),
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(
        t
            .widget<IconButton>(
              find.widgetWithIcon(IconButton, Icons.delete_sweep_outlined),
            )
            .onPressed,
        isNull,
      );
      await t.enterText(find.byType(TextField), 'unknown');
      await t.pumpAndSettle();
      expect(find.text('没有匹配的记录'), findsOneWidget);
      await t.enterText(find.byType(TextField), 'atlas');
      await t.pumpAndSettle();
      Future<void> tap(String label) async {
        final finder = find.text(label);
        await t.ensureVisible(finder);
        await t.pumpAndSettle();
        await t.tap(finder);
        await t.pumpAndSettle();
      }

      await tap(title);
      await t.enterText(find.byType(TextField), '更新');
      await t.pumpAndSettle();
      await tap('保存草稿');
      expect(io.vault['draft:$key'], '更新');
      await tap(title);
      await tap('存入待发');
      await tap('移除待发');
      await tap('移除');
      expect(find.text(title), findsNothing);
      expect(io.calls, isEmpty);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
      await finish();
    });
  }
}
