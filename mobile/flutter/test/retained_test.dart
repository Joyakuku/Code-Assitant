import 'dart:async';
import 'dart:convert';
import 'package:code_assistant/offline.dart';
import 'package:code_assistant/offline_capture.dart';
import 'package:code_assistant/retained_page.dart';
import 'package:code_assistant/transport.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'archive_fixture.dart';
import 'fixture.dart';

const index = 'retained-records-v1';

class _IO extends ArchiveFixture implements DeviceVerification {
  bool authorized = true;
  String drop = '';
  final reads = <String>[];
  int checks = 0;
  Completer<bool>? prompt;
  Completer<void>? delayed, started;
  @override
  Future<bool> verifyDevice() async {
    checks++;
    return prompt == null ? authorized : await prompt!.future;
  }

  @override
  Future<String?> read(String name) {
    reads.add(name);
    return super.read(name);
  }

  @override
  Future<void> save(String name, String? value) async {
    if (drop == name) return;
    await super.save(name, value);
  }

  @override
  Future<Object?> archiveRequest(Json request) async {
    final result = await super.archiveRequest(request);
    if (request['op'] == 'get' && delayed != null) {
      started!.complete();
      await delayed!.future;
    }
    return result;
  }
}

void main() {
  late _IO io;
  late Workbench w;
  late String host, key, scope, title;
  late OfflineShelf old;
  Future<void> setup() async {
    io = _IO();
    w = Workbench(io);
    await w.connect(machine);
    host = w.host;
    scope = w.scope;
    key = w.draftKey;
    title = w.view!.chat.title;
    await w.edit('未发送的内容');
    await OfflineCapture(w).capture(history: false, progress: (_) {});
    old = (await w.library.shelf(host))!;
    await w.disconnect();
    io.calls.clear();
  }

  Future<void> detach() => w.remove(host, retain: true);
  Future<RetainedAccess> unlock() async =>
      (await w.library.unlockRetained(() => true))!;
  Future<void> finish() async {
    expect(io.writes, isEmpty);
    w.dispose();
    await io.events.close();
  }

  group('retained records', () {
    setUp(setup);
    tearDown(finish);
    test('detached shelf is never a normal background reader', () async {
      await detach();
      expect(w.computers, isEmpty);
      expect(await w.library.shelf(host), isNull);
      expect(await OfflineLibrary(io).shelf(host, scope: scope), isNull);
      await expectLater(old.list(), throwsStateError);
      expect(io.disk, hasLength(1));
      expect(io.calls, isEmpty);
    });
    test('credential failure never queries the index', () async {
      await detach();
      io.reads.clear();
      io.authorized = false;
      expect(await w.library.unlockRetained(() => true), isNull);
      expect(io.reads, isEmpty);
      expect(io.checks, 1);
    });
    test(
      'cancelled verification cannot leak a title after navigation',
      () async {
        await detach();
        io.reads.clear();
        var visible = true;
        io.prompt = Completer<bool>();
        final first = w.library.unlockRetained(() => visible);
        expect(await w.library.unlockRetained(() => true), isNull);
        visible = false;
        io.prompt!.complete(true);
        expect(await first, isNull);
        expect(io.reads, isEmpty);
        expect(io.checks, 1);
      },
    );
    test('unsupported or hidden route cannot start authentication', () async {
      expect(await w.library.unlockRetained(() => false), isNull);
      expect(io.checks, 0);
      final other = ArchiveFixture();
      expect(await OfflineLibrary(other).unlockRetained(() => true), isNull);
      await other.events.close();
    });
    test(
      'one visit reads a copy and edits the original draft without network',
      () async {
        await detach();
        final grant = await unlock();
        expect(grant.hosts, [host]);
        final shelf = await grant.open(host);
        final entry = (await shelf.directory()).entries.single;
        final d = await shelf.draft(entry);
        expect(d.text, '未发送的内容');
        expect((await shelf.read(entry)).messages, isNotEmpty);
        await shelf.saveDraft(d, '本机修改', disconnected: () => true);
        expect(io.vault['draft:$key'], '本机修改');
        expect(io.calls, isEmpty);
        grant.close();
        expect(grant.hosts, isEmpty);
        await expectLater(shelf.read(entry), throwsStateError);
        await expectLater(grant.open(host), throwsStateError);
      },
    );
    test('pending receipt remains locked and cannot be overwritten', () async {
      await detach();
      io.vault['pending:$key'] = 'unknown';
      final shelf = await (await unlock()).open(host);
      final draft = await shelf.draft((await shelf.list()).single);
      expect(draft.locked, true);
      await expectLater(
        shelf.saveDraft(draft, 'changed', disconnected: () => true),
        throwsStateError,
      );
      expect(io.vault['pending:$key'], 'unknown');
    });
    test('credential renewal retires previous readers', () async {
      await detach();
      final first = await unlock();
      final shelf = await first.open(host);
      final second = await unlock();
      expect(first.active, false);
      expect(second.active, true);
      await expectLater(shelf.list(), throwsStateError);
    });
    test(
      'revoked account cannot substitute local verification for login',
      () async {
        await w.library.reject(host);
        await detach();
        expect((await unlock()).hosts, isEmpty);
        await expectLater(
          OfflineLibrary(io).shelf(host),
          throwsA(isA<OfflineAccessDenied>()),
        );
        expect(io.disk, isNotEmpty);
        await w.connect(machine);
        expect(w.draft, '未发送的内容');
        expect(await (await w.library.shelf(host))!.list(), hasLength(1));
      },
    );
    test('revocation invalidates an existing grant immediately', () async {
      await detach();
      final grant = await unlock();
      final shelf = await grant.open(host);
      final reject = w.library.reject(host);
      expect(grant.active, false);
      await reject;
      await expectLater(shelf.list(), throwsStateError);
      expect((await unlock()).hosts, isEmpty);
    });
    test('subsequent binding cannot inherit an unrelated owner', () async {
      await detach();
      final grant = await unlock();
      await w.library.bind(host, 'other');
      expect(grant.active, false);
      expect(io.vault[index], isNull);
      expect(await (await w.library.shelf(host))!.list(), isEmpty);
      await w.library.bind(host, scope);
      expect(await (await w.library.shelf(host))!.list(), hasLength(1));
    });

    test(
      'normal shelf never opens a previous login, even after restart',
      () async {
        await w.library.bind(host, 'second');
        final fresh = OfflineLibrary(io);
        expect(await (await fresh.shelf(host))!.list(), isEmpty);
        final grant = (await fresh.unlockRetained(() => true))!;
        final previous = await grant.open(host);
        expect((await previous.list()).single.title, title);
        expect(grant.accounts.single.label, contains('先前登录'));
        expect(io.calls, isEmpty);
      },
    );

    test('same address requires explicit selection and one grant', () async {
      await w.library.bind(host, 'second');
      await w.library.bind(host, 'third');
      await detach();
      final grant = await unlock();
      expect(grant.accounts, hasLength(3));
      expect(grant.accounts.map((a) => a.label).toSet(), hasLength(3));
      await expectLater(grant.open(host), throwsStateError);
      expect(
        await (await grant.openAccount(grant.accounts.first)).list(),
        isEmpty,
      );
      final original = grant.accounts.last;
      expect(
        (await (await grant.openAccount(original)).list()).single.title,
        title,
      );
      final other = await unlock();
      await expectLater(other.openAccount(original), throwsStateError);
      expect(grant.accounts, isEmpty);
    });

    test('repeated switches do not duplicate or mix accounts', () async {
      for (var n = 0; n < 4; n++) {
        await w.library.bind(host, 'second');
        final previous = await (await unlock()).open(host);
        final data = await previous.draft((await previous.list()).single);
        await previous.saveDraft(data, '修改 $n', disconnected: () => true);
        await w.library.bind(host, scope);
        expect(await (await (await unlock()).open(host)).list(), isEmpty);
        expect(io.vault['draft:$key'], '修改 $n');
        await expectLater(previous.list(), throwsStateError);
      }
    });
    test(
      'former accounts require a live route and unchanged per-host data',
      () async {
        await w.library.bind(host, 'other');
        final previous = await (await unlock()).open(host);
        final row = (await previous.list()).single;
        final data = await previous.draft(row);
        io.vault.remove('offline-accounts:$host');
        await expectLater(previous.read(row), throwsStateError);
        await expectLater(
          previous.saveDraft(data, '不能修改', disconnected: () => true),
          throwsStateError,
        );
        expect(io.vault['draft:$key'], '未发送的内容');
        expect((await unlock()).accounts, isEmpty);
      },
    );
    test(
      'detached v1 account carries its edit across a different login',
      () async {
        await detach();
        final kept = await (await unlock()).open(host);
        final row = (await kept.list()).single;
        final editor = await kept.beginEdit(row, disconnected: () => true);
        expect(
          await editor.stage(
            const TextEditingValue(text: '中断'),
            disconnected: () => true,
          ),
          true,
        );
        await w.library.bind(host, 'other');
        final previous = await (await unlock()).open(host);
        expect(
          (await previous.beginEdit(
            row,
            disconnected: () => true,
          )).restored!.text,
          '中断',
        );
        expect(io.vault['draft:$key'], '未发送的内容');
      },
    );
    test(
      'missing v1 index cannot mint a new account during migration',
      () async {
        await detach();
        io.vault.remove(index);
        await w.library.bind(host, 'other');
        expect((await unlock()).accounts, isEmpty);
      },
    );
    test(
      'rejected owner stays absent when a different account succeeds',
      () async {
        await w.library.bind(host, 'other');
        await w.library.bind(host, scope);
        await w.library.reject(host);
        expect((await unlock()).accounts, isEmpty);
        final fresh = OfflineLibrary(io);
        await fresh.bind(host, 'third');
        final granted = (await fresh.unlockRetained(() => true))!;
        expect(await (await granted.open(host)).list(), isEmpty);
        expect(io.vault['draft:$key'], '未发送的内容');
      },
    );
    test(
      'previous login cannot be reopened using a modified discovery list',
      () async {
        await w.library.bind(host, 'other');
        const other = 'else.demo.ts.net';
        io.vault['offline-previous-hosts-v1'] = jsonEncode([other]);
        io.vault['offline-owner:$other'] = io.vault['offline-owner:$host']!;
        io.vault['offline-accounts:$other'] =
            io.vault['offline-accounts:$host']!;
        await expectLater(unlock(), throwsStateError);
      },
    );
    for (final broken in [
      '[]',
      '{',
      '[1,"else.demo.ts.net",[]]',
      '[1,"studio.demo.ts.net",["bogus"]]',
    ]) {
      test('untrusted previous data $broken', () async {
        await w.library.bind(host, 'other');
        io.vault['offline-accounts:$host'] = broken;
        await expectLater(unlock(), throwsA(anything));
        expect(io.disk, isNotEmpty);
      });
    }
    for (final field in ['offline-accounts', 'offline-previous-hosts-v1']) {
      test(
        'switch interruption at $field never grants prior owner access',
        () async {
          io.drop = field == 'offline-accounts' ? '$field:$host' : field;
          await expectLater(w.library.bind(host, 'second'), throwsStateError);
          final fresh = OfflineLibrary(io);
          expect(await fresh.shelf(host), isNull);
          expect((await fresh.unlockRetained(() => true))!.accounts, isEmpty);
          expect(io.disk, isNotEmpty);
          io.drop = '';
          await fresh.bind(host, scope);
          expect(await (await fresh.shelf(host))!.list(), hasLength(1));
        },
      );
    }
    test(
      'forget clears previous and detached accounts for the chosen host only',
      () async {
        const other = 'else.demo.ts.net';
        await w.library.bind(other, 'first');
        await w.library.bind(other, 'second');
        await w.library.bind(host, 'second');
        await detach();
        final grant = await unlock();
        await w.library.forget(host);
        expect(grant.active, false);
        expect((await unlock()).hosts, [other]);
        expect(io.vault['offline-accounts:$host'], isNull);
        expect(io.vault['draft:$key'], '未发送的内容');
        expect(io.disk, isEmpty);
      },
    );
    test('late body is rejected after leaving the reader', () async {
      await detach();
      final grant = await unlock();
      final shelf = await grant.open(host);
      final row = (await shelf.list()).single;
      io.started = Completer<void>();
      io.delayed = Completer<void>();
      final result = shelf.read(row);
      await io.started!.future;
      grant.close();
      io.delayed!.complete();
      await expectLater(result, throwsStateError);
    });
    test('stale grant rejected across process and repeated removal', () async {
      await detach();
      final grant = await unlock();
      final first = await grant.open(host);
      final other = OfflineLibrary(io);
      await other.bind(host, scope);
      await other.detach(host);
      await expectLater(first.list(), throwsStateError);
      await expectLater(grant.open(host), throwsStateError);
    });
    test('one computer cannot be opened through a different marker', () async {
      await detach();
      const other = 'else.demo.ts.net';
      final marker = jsonDecode(io.vault[index]!)[host];
      io.vault[index] = jsonEncode({other: marker});
      expect((await unlock()).hosts, isEmpty);
    });
    for (final bad in [
      '{',
      '[]',
      '{"not_a_host":"bad"}',
      '{"studio.demo.ts.net":"invalid"}',
    ]) {
      test('corrupt index never opens records $bad', () async {
        await detach();
        io.vault[index] = bad;
        await expectLater(unlock(), throwsA(anything));
        expect(io.vault[index], bad);
        expect(await OfflineLibrary(io).shelf(host), isNull);
        expect(io.disk, isNotEmpty);
      });
    }
    for (final field in ['index', 'owner', 'computers']) {
      test('unconfirmed $field changes preserve the copy for retry', () async {
        io.drop = switch (field) {
          'owner' => 'offline-owner:$host',
          'index' => index,
          _ => 'computers',
        };
        await expectLater(detach(), throwsStateError);
        expect(w.computers, contains(host));
        expect(io.disk, isNotEmpty);
        expect(w.removingComputer, false);
        io.drop = '';
        await detach();
        expect((await unlock()).hosts, [host]);
      });
    }
    test('delete option removes the copy and preserves pending text', () async {
      await w.remove(host, retain: false);
      expect(io.disk, isEmpty);
      expect((await unlock()).hosts, isEmpty);
      expect(io.vault['draft:$key'], '未发送的内容');
    });
    test(
      'confirmed removal and fresh login yield no duplicate or replay',
      () async {
        await detach();
        final grant = await unlock();
        await w.connect(machine);
        expect(grant.active, false);
        expect(w.draft, '未发送的内容');
        expect(io.vault[index], isNull);
        expect(w.computers, [host]);
        expect(await (await w.library.shelf(host))!.list(), hasLength(1));
      },
    );
  });
  Future<void> tap(WidgetTester t, Finder target) async {
    await t.ensureVisible(target);
    await t.pumpAndSettle();
    await t.tap(target);
    await t.pumpAndSettle();
  }

  for (final scale in [1.0, 2.0]) {
    testWidgets(
      'keep by default and destructive removal explicitly selected $scale',
      (t) async {
        await t.runAsync(setup);
        addTearDown(finish);
        bool? answer;
        await t.pumpWidget(
          MaterialApp(
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: TextScaler.linear(scale)),
              child: child!,
            ),
            home: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () async {
                    answer = await removeComputerDialog(context, w, host);
                  },
                  child: const Text('选择'),
                ),
              ),
            ),
          ),
        );
        await tap(t, find.text('选择'));
        expect(
          t.widget<CheckboxListTile>(find.byType(CheckboxListTile)).value,
          true,
        );
        await tap(t, find.text('取消'));
        expect(answer, isNull);
        await tap(t, find.text('选择'));
        await tap(t, find.text('移除电脑'));
        expect(answer, true);
        await tap(t, find.text('选择'));
        await tap(t, find.text('保留离线副本'));
        await tap(t, find.text('移除并删除副本'));
        expect(answer, false);
        expect(t.takeException(), isNull);
      },
    );
  }
  testWidgets('large type previous login is chosen by its account row', (
    t,
  ) async {
    await t.runAsync(() async {
      await setup();
      await w.library.bind(host, 'second');
      await detach();
    });
    addTearDown(finish);
    await t.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(2)),
          child: child!,
        ),
        home: RetainedPage(w, w.connection),
      ),
    );
    expect(find.textContaining('先前登录 · 账号'), findsNothing);
    expect(find.text(host), findsNothing);
    await tap(t, find.text('验证屏幕锁'));
    expect(find.text(host), findsNWidgets(2));
    await tap(t, find.textContaining('先前登录'));
    expect(find.text(title), findsOneWidget);
    expect(t.takeException(), isNull);
    expect(io.calls, isEmpty);
  });
  for (final step in ['directory', 'search', 'dirty draft']) {
    testWidgets('background relocks the entire $step stack', (t) async {
      await t.runAsync(() async {
        await setup();
        await detach();
      });
      addTearDown(finish);
      await t.pumpWidget(MaterialApp(home: RetainedPage(w, w.connection)));
      expect(find.text(host), findsNothing);
      await tap(t, find.text('验证屏幕锁'));
      await tap(t, find.text(host));
      if (step != 'directory') {
        await tap(t, find.text(title));
        await tap(t, find.byTooltip(step == 'search' ? '查找离线内容' : '本机草稿'));
        if (step == 'dirty draft') {
          await t.enterText(find.byType(TextField), '未保存');
          await t.pumpAndSettle();
        }
      }
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await t.pumpAndSettle();
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await t.pumpAndSettle();
      expect(find.text('验证屏幕锁'), findsOneWidget);
      expect(find.text(host), findsNothing);
      expect(find.text(title), findsNothing);
      expect(find.text('未保存'), findsNothing);
      expect(io.vault['draft:$key'], '未发送的内容');
      expect(io.calls, isEmpty);
      expect(t.takeException(), isNull);
    });
  }
}
