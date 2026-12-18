import 'dart:async';
import 'package:code_assistant/offline.dart';
import 'package:code_assistant/offline_capture.dart';
import 'package:code_assistant/offline_page.dart';
import 'package:code_assistant/transport.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'archive_fixture.dart';
import 'fixture.dart';

class _IO extends ArchiveFixture {
  int? reject;
  String step = 'auth';
  String identity = 'i';
  bool invalid = false, dropMarker = false;
  String? delayed;
  final entered = Completer<void>(), release = Completer<void>();
  final ops = <String>[];
  Future<void> waitFor(String op) async {
    if (delayed == op && !entered.isCompleted) {
      entered.complete();
      await release.future;
    }
  }

  @override
  Future<Json> request(String path, [Json? body]) async {
    final reply = await super.request(path, body);
    final uri = Uri.parse(path);
    final action = uri.queryParameters['mode'] ?? uri.pathSegments.last;
    if (reject != null && action == step) throw GatewayHttpFailure(reject!);
    if (path == '/api/auth') {
      obj(reply['sessionSync'])['identity'] = identity;
      if (invalid) reply['authenticated'] = false;
    }
    return reply;
  }

  @override
  Future<Object?> archiveRequest(Json request) async {
    final op = request['op'] as String;
    ops.add(op);
    final data = await super.archiveRequest(request);
    await waitFor(op);
    return data;
  }

  @override
  Future<String?> read(String name) async {
    final value = await super.read(name);
    if (name.startsWith('offline-owner:')) await waitFor('owner');
    if (name.startsWith('draft:')) await waitFor('draft');
    return value;
  }

  @override
  Future<void> save(String name, String? value) async {
    if (name.startsWith('offline-owner:') &&
        value == 'rejected-v1' &&
        dropMarker) {
      return;
    }
    await super.save(name, value);
  }
}

void main() {
  late _IO io;
  late Workbench w;
  late OfflineShelf old;
  late String host, scope, key;
  late OfflineEntry entry;
  final locked = throwsA(isA<OfflineAccessDenied>());
  Future<void> start() async {
    io = _IO();
    w = Workbench(io);
    await w.connect(machine);
    host = w.host;
    scope = w.scope;
    key = w.draftKey;
    await w.edit('不应泄露的草稿');
    await OfflineCapture(w).capture(history: false, progress: (_) {});
    old = (await w.library.shelf(host))!;
    entry = (await old.list()).single;
    io.ops.clear();
    io.calls.clear();
  }

  Future<void> finish() async {
    expect(io.writes, isEmpty);
    w.dispose();
    await io.events.close();
  }

  group('offline access after denial', () {
    setUp(start);
    tearDown(finish);
    for (final status in [401, 403]) {
      for (final point in [
        'auth',
        'clients',
        'sessions',
        'recent',
        'summary',
      ]) {
        test(
          '$point $status revokes prior shelf and survives reconstruction',
          () async {
            io.reject = status;
            io.step = point;
            if (point == 'summary') {
              await expectLater(
                w.usage(w.connection),
                throwsA(isA<GatewayHttpFailure>()),
              );
            } else {
              await w.disconnect();
              await w.connect(machine);
            }
            expect(w.connected, isFalse);
            expect(w.error, contains('访问已失效'));
            await expectLater(old.read(entry), locked);
            await expectLater(w.library.shelf(host), locked);
            await expectLater(OfflineLibrary(io).shelf(host), locked);
            expect(io.disk, hasLength(1));
            expect(io.vault['draft:$key'], '不应泄露的草稿');
            io.reject = null;
            await w.connect(machine);
            final current = (await w.library.shelf(host))!;
            expect((await current.read(entry)).messages, isNotEmpty);
            expect(w.draft, '不应泄露的草稿');
            await expectLater(old.list(), locked);
          },
        );
      }
    }
    test(
      'a rejected authentication result locks even without HTTP error',
      () async {
        await w.disconnect();
        io.invalid = true;
        await w.connect(machine);
        await expectLater(w.library.shelf(host), locked);
        expect(w.connected, isFalse);
      },
    );
    for (final point in ['get', 'list', 'owner', 'draft']) {
      test(
        'revoking access during $point discards the outstanding result',
        () async {
          io.delayed = point;
          final pending = switch (point) {
            'list' => old.list(),
            'owner' => w.library.shelf(host),
            'draft' => old.draft(entry),
            _ => old.read(entry),
          };
          await io.entered.future;
          final revoke = w.library.reject(host);
          io.release.complete();
          await expectLater(pending, locked);
          await revoke;
          await expectLater(OfflineLibrary(io).shelf(host), locked);
          expect(io.calls, isEmpty);
        },
      );
    }
    test(
      'rejection wins over a queued bind and protects old reader after reconnect',
      () async {
        io.delayed = 'owner';
        final pending = w.library.bind(host, scope);
        await io.entered.future;
        final revoked = w.library.reject(host);
        io.release.complete();
        await expectLater(pending, throwsStateError);
        await revoked;
        await expectLater(w.library.shelf(host), locked);
        await w.library.bind(host, scope);
        await expectLater(old.read(entry), locked);
        expect(await (await w.library.shelf(host))!.list(), hasLength(1));
      },
    );
    test(
      'a dropped denial marker removes the old owner instead of retaining access',
      () async {
        io.dropMarker = true;
        await expectLater(w.library.reject(host), throwsStateError);
        await expectLater(w.library.shelf(host), locked);
        expect(await OfflineLibrary(io).shelf(host), isNull);
        expect(io.disk, hasLength(1));
      },
    );
    test('revoked draft cannot be changed, queued or removed', () async {
      final original = await old.draft(entry);
      await w.library.reject(host);
      await expectLater(
        old.changeMail(original, '不能存入', disconnected: () => true),
        locked,
      );
      await expectLater(
        old.saveDraft(original, '覆盖', disconnected: () => true),
        locked,
      );
      await expectLater(old.remove([entry]), locked);
      expect(io.vault['draft:$key'], '不应泄露的草稿');
      expect(io.vault['outbox:$key'], isNull);
      expect(io.disk, hasLength(1));
    });
    test(
      'account switch during recovery never displays the rejected account',
      () async {
        await w.disconnect();
        await w.library.reject(host);
        io.identity = 'other';
        await w.connect(machine);
        expect(w.draft, isEmpty);
        expect(await (await w.library.shelf(host))!.list(), isEmpty);
        await expectLater(
          w.library.shelf(host, scope: scope),
          throwsStateError,
        );
        await w.disconnect();
        io.identity = 'i';
        await w.connect(machine);
        expect(w.draft, '不应泄露的草稿');
        expect(await (await w.library.shelf(host))!.list(), hasLength(1));
      },
    );
    test(
      'access refusal on another computer leaves this one readable',
      () async {
        await w.disconnect();
        io.reject = 401;
        await w.connect('https://other.demo.ts.net');
        await expectLater(w.library.shelf('other.demo.ts.net'), locked);
        expect((await old.draft(entry)).text, '不应泄露的草稿');
      },
    );
    test(
      'ordinary disconnection and timeout still allow reading and editing',
      () async {
        await w.disconnect();
        io.offline = true;
        await w.connect(machine);
        expect(w.connected, isFalse);
        expect(w.accessRevision, 0);
        final shelf = (await w.library.shelf(host))!;
        final value = await shelf.draft(entry);
        await shelf.saveDraft(value, '离线续写', disconnected: () => !w.connected);
        expect(io.vault['draft:$key'], '离线续写');
      },
    );
    test(
      'resetting local authorization cannot bypass a prior refusal',
      () async {
        await w.disconnect();
        await w.library.reject(host);
        await w.resetAuthorization(host, w.connection);
        await expectLater(w.library.shelf(host), locked);
        expect(io.disk, hasLength(1));
      },
    );
    test(
      'removal also clears persistent status without recovering a reader',
      () async {
        await w.disconnect();
        await w.library.reject(host);
        await w.remove(host);
        expect(await OfflineLibrary(io).shelf(host), isNull);
        await expectLater(old.read(entry), locked);
        expect(io.disk, isEmpty);
      },
    );
  });
  for (final scale in [1.0, 2.0]) {
    testWidgets(
      'rejected offline page discloses no labels or cleanup at $scale',
      (t) async {
        await start();
        await w.disconnect();
        await w.library.reject(host);
        t.view.physicalSize = const Size(360, 800);
        t.view.devicePixelRatio = 1;
        addTearDown(t.view.reset);
        await t.pumpWidget(
          MaterialApp(
            home: MediaQuery(
              data: MediaQueryData(textScaler: TextScaler.linear(scale)),
              child: OfflinePage(w, host, null, w.connection),
            ),
          ),
        );
        await t.pumpAndSettle();
        expect(find.textContaining('核验原账号'), findsOneWidget);
        expect(find.text(entry.title), findsNothing);
        expect(find.byType(TextField), findsNothing);
        expect(find.byTooltip('清空本机副本'), findsNothing);
        expect(find.byTooltip('按保存时间清理'), findsNothing);
        expect(find.textContaining('0 份'), findsNothing);
        expect(find.textContaining('离线记录已锁定'), findsOneWidget);
        await t.tap(find.byTooltip('刷新记录'));
        await t.pumpAndSettle();
        expect(find.textContaining('核验原账号'), findsOneWidget);
        expect(io.ops, isEmpty);
        expect(io.calls, isEmpty);
        expect(t.takeException(), isNull);
        await t.pumpWidget(const SizedBox());
        await finish();
      },
    );
  }
}
