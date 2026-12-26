import 'dart:async';
import 'package:code_assistant/workbench.dart';
import 'package:code_assistant/offline.dart';
import 'package:code_assistant/offline_capture.dart';
import 'package:code_assistant/offline_batch_page.dart';
import 'package:code_assistant/main.dart';
import 'package:code_assistant/transport.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'archive_fixture.dart';
import 'fixture.dart';

class ManagedFixture extends ArchiveFixture {
  bool loseName = false;
  Completer<String?>? nextAlias;
  @override
  Future<String?> read(String name) {
    final waiting = nextAlias;
    if (name.startsWith('computer-name:') && waiting != null) {
      nextAlias = null;
      return waiting.future;
    }
    return super.read(name);
  }

  void Function(Json)? change;
  @override
  Future<void> save(String name, String? value) async {
    if (loseName && name.startsWith('computer-name:')) return;
    await super.save(name, value);
  }

  @override
  Future<Json> request(String path, [Json? body]) async {
    final result = await super.request(path, body);
    if (path.contains('mode=recent')) change?.call(result);
    return result;
  }
}

void main() {
  late Workbench w;
  late ManagedFixture io;
  late ProviderContainer store;
  late OfflineShelf shelf;
  late String host;
  setUp(() async {
    io = ManagedFixture();
    store = ProviderContainer(
      overrides: [transportProvider.overrideWithValue(io)],
    );
    w = store.read(workbenchProvider);
    await w.connect(machine);
    host = w.host;
    shelf = (await w.library.shelf(w.host, scope: w.scope))!;
    io.calls.clear();
  });
  tearDown(() async {
    store.dispose();
    await io.events.close();
  });

  test('delayed aliases do not block startup or overwrite a rename', () async {
    final pending = io.nextAlias = Completer<String?>();
    final restored = Workbench(io);
    await restored.initialized;
    expect(restored.computers, contains(host));
    expect(io.nextAlias, isNull);
    await restored.renameComputer(host, '新的名称', restored.connection);
    pending.complete('旧的名称');
    await Future<void>.delayed(Duration.zero);
    expect(restored.alias(host), '新的名称');
    restored.dispose();
  });

  test('local name survives restart, never changes target or draft', () async {
    final key = w.draftKey;
    await w.renameComputer(host, '  家里 🧑‍💻 ', w.connection);
    expect(w.computerLabel(host), '家里 🧑‍💻');
    expect(w.host, host);
    expect(w.draftKey, key);
    expect(io.calls, isEmpty);
    final restored = Workbench(io);
    await restored.init();
    expect(restored.computerLabel(host), w.computerLabel(host));
    await restored.renameComputer(host, ' ', restored.connection);
    expect(restored.computerLabel(host), 'studio');
    restored.dispose();
  });
  test('rejects unknown, stale, oversized and misleading aliases', () async {
    for (final value in ['a' * 81, 'x\u202eabc', 'a\nb']) {
      await expectLater(
        w.renameComputer(host, value, w.connection),
        throwsStateError,
      );
    }
    await expectLater(
      w.renameComputer('other.demo.ts.net', 'y', w.connection),
      throwsStateError,
    );
    await expectLater(
      w.renameComputer(host, 'y', w.connection - 1),
      throwsStateError,
    );
    expect(w.alias(host), isEmpty);
  });
  test('failed alias write keeps previous label and unlocks', () async {
    await w.renameComputer(host, '原名', w.connection);
    io.loseName = true;
    await expectLater(
      w.renameComputer(host, '新名', w.connection),
      throwsStateError,
    );
    expect(w.alias(host), '原名');
    expect(w.namingComputer, isFalse);
  });
  test('forget removes encrypted alias only for that address', () async {
    await w.disconnect();
    await w.renameComputer(host, '原名', w.connection);
    await w.remove(host);
    expect(w.alias(host), isEmpty);
    expect(io.vault['computer-name:$host'], isNull);
  });
  test('saved connection page edits a name and retains real address', () async {
    await w.disconnect();
    io.vault['computers'] = '["invalid","$host","$host"]';
    final restored = Workbench(io);
    await restored.init();
    expect(restored.computers, [host]);
    restored.dispose();
  });

  Future<OfflineBatch> save({int index = 1}) async {
    final job = OfflineBatch(w);
    await job.run({w.chats[index].key}, () {});
    return job;
  }

  test(
    'batch reads non-current history with no change to editor or subscriptions',
    () async {
      await w.edit('不要改动');
      final key = w.draftKey,
          last = io.vault['last:${w.scope}'],
          subscriptions = io.subscriptions;
      final job = await save();
      expect(job.saved, {w.chats[1].key});
      final saved = await shelf.read((await shelf.list()).single);
      expect(saved.messages.first['key'], 'older');
      expect(saved.entry.title, w.chats[1].title);
      expect(io.writes, isEmpty);
      expect(io.subscriptions, subscriptions);
      expect(w.draft, '不要改动');
      expect(w.draftKey, key);
      expect(io.vault['last:${w.scope}'], last);
      expect(
        io.calls
            .where((p) => p.contains('sync'))
            .every((p) => p.contains(second)),
        isTrue,
      );
    },
  );
  for (final family in ['deepseek', cli]) {
    test('passive history uses original entry $family', () async {
      await w.choose(w.api.entries.firstWhere((e) => e.id == family));
      final job = await save();
      expect(job.saved, {w.chats[1].key});
      expect((await shelf.list()).single.application, w.entry!.name);
      expect(io.writes, isEmpty);
    });
  }
  test(
    'skip already saved entry without reading older messages or replacing files',
    () async {
      await save();
      final previous = (await shelf.list()).single.header;
      io.calls.clear();
      final job = await save();
      expect(job.skipped, {w.chats[1].key});
      expect(io.calls.where((p) => p.contains('mode=older')), isEmpty);
      expect((await shelf.list()).single.header, previous);
    },
  );
  test('manual save wins before insert-only commit', () async {
    await save(index: 0);
    final old = (await shelf.list()).single;
    await expectLater(
      shelf.store(
        w.view!,
        w.messages,
        scope: w.scope,
        earlier: true,
        current: () => true,
        insertOnly: true,
      ),
      throwsStateError,
    );
    expect((await shelf.list()).single.header, old.header);
  });
  test(
    'invalid directory selection is rejected before doing any reads',
    () async {
      final job = OfflineBatch(w);
      await expectLater(job.run({'foreign'}, () {}), throwsStateError);
      expect(io.calls, isEmpty);
    },
  );
  test(
    'cancel while first request outstanding stops the entire batch',
    () async {
      final job = OfflineBatch(w);
      final gate = io.hold = Completer<void>();
      final running = job.run({w.chats[0].key, w.chats[1].key}, () {});
      while (io.hold != null) {
        await Future<void>.delayed(Duration.zero);
      }
      job.cancelled = true;
      gate.complete();
      await running;
      expect(io.disk, isEmpty);
      expect(io.calls.any((p) => p.contains(second)), isFalse);
    },
  );
  test('navigation after paging interrupts batch', () async {
    final job = OfflineBatch(w);
    await job.run({w.chats[1].key}, () {
      if (job.count > 0) w.generation++;
    });
    expect(io.disk, isEmpty);
    expect(job.current, isFalse);
  });
  for (final field in [
    'draftAccountIdentity',
    'owner',
    'provider',
    'auth',
    'cwd',
    'readable',
    'gaps',
    'before',
  ]) {
    test('changed $field at final read prevents storage', () async {
      int n = 0;
      io.change = (wire) {
        if (++n != 2) return;
        if (field == 'gaps') {
          wire[field] = true;
        } else if (field == 'before') {
          wire[field] = 'new-boundary';
        } else {
          wire['meta'][field] = field == 'readable' ? false : 'c' * 64;
        }
      };
      final job = await save();
      expect(job.failed, {w.chats[1].key});
      expect(io.disk, isEmpty);
    });
  }
  test('failure isolated to one target and no writes', () async {
    io.change = (wire) {
      if (wire['meta']['id'] == first) wire['meta']['temporary'] = true;
    };
    final job = OfflineBatch(w);
    await job.run({w.chats[0].key, w.chats[1].key}, () {});
    expect(job.saved, {w.chats[1].key});
    expect(job.failed, {w.chats[0].key});
    expect(io.writes, isEmpty);
  });
  testWidgets('rename from connection screen and reset with empty field', (
    t,
  ) async {
    await w.disconnect();
    await t.pumpWidget(
      UncontrolledProviderScope(container: store, child: const AssistantApp()),
    );
    await t.pumpAndSettle();
    for (final value in ['书房', '']) {
      await t.tap(find.byTooltip('电脑操作').first);
      await t.pumpAndSettle();
      await t.tap(find.text('重命名电脑'));
      await t.pumpAndSettle();
      await t.enterText(find.byType(TextFormField), value);
      await t.tap(find.text('保存'));
      await t.pumpAndSettle();
      expect(w.alias(host), value);
      expect(find.text(host), findsOneWidget);
    }
    expect(io.calls, isEmpty);
  });
  testWidgets('filter to project, select and save at 180 percent font size', (
    t,
  ) async {
    await t.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(1.8)),
          child: OfflineBatchPage(OfflineBatch(w)),
        ),
      ),
    );
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField), 'atlas');
    await t.pumpAndSettle();
    await t.tap(find.text('全选本页'));
    await t.pumpAndSettle();
    await t.tap(find.text('保存所选对话（2）'));
    await t.pumpAndSettle();
    expect(await shelf.list(), hasLength(2));
    expect(t.takeException(), isNull);
    await w.disconnect();
  });
}
