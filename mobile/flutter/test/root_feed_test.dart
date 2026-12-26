import 'dart:async';
import 'package:code_assistant/main.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'fixture.dart';
import 'root_feed_fixture.dart';
import 'package:code_assistant/transport.dart';

class _Indexed extends RootFeedFixture implements FrameTransport {
  Set<int> indices = {1};
  Set<int> missingSources = {};
  bool routeLost = false;
  @override
  Future<Json> request(String path, [Json? body]) {
    if (routeLost && Uri.parse(path).path == '/api/sessions') {
      routeLost = false;
      throw const PrivateRouteChanged();
    }
    return super.request(path, body);
  }

  @override
  Stream<Set<int>> observedUpdates(
    List<Json> specs,
    void Function() observed, {
    void Function(Set<int>)? unavailable,
  }) => updates(specs).map((_) {
    observed();
    if (missingSources.isNotEmpty) unavailable?.call(missingSources);
    return indices;
  });
}

void main() {
  late RootFeedFixture io;
  late Workbench w;
  const wait = Duration(milliseconds: 300);
  const slow = Duration(seconds: 10);
  Future<void> step(WidgetTester t, [Duration delay = wait]) async {
    await t.pump();
    await t.pump(delay);
    await t.pump();
  }

  testWidgets(
    'source outage rechecks only the affected scope once, without redial',
    (t) async {
      final source = _Indexed()..indices = {};
      final model = Workbench(source);
      try {
        await model.connect(machine);
        await model.edit('保留输入');
        final auths = source.auths, reads = source.reads;
        final directory = source.directoryReads;
        source.missingSources = {0};
        source.signal(30);
        await step(t, const Duration(milliseconds: 520));
        expect(source.directoryReads, directory + 1);
        expect(source.reads, reads);
        expect(source.auths, auths);
        expect(model.canSubmit, isTrue);
        source.missingSources = {1};
        source.signal(40);
        await t.pump();
        expect(model.canSubmit, isFalse);
        await step(t);
        expect(model.canSubmit, isTrue);
        expect(source.auths, auths + 1);
        expect(source.reads, reads + 1);
        source.signal(15);
        await step(t);
        expect(source.auths, auths + 1);
        source.missingSources = {};
        source.indices = {1};
        source.signal();
        await step(t);
        source.missingSources = {1};
        source.indices = {};
        source.signal();
        await step(t);
        expect(source.auths, auths + 2);
        expect(source.feeds, hasLength(1));
        expect(model.showRecoveryNotice, isFalse);
        expect(model.draft, '保留输入');
        expect(source.writes, isEmpty);
      } finally {
        model.dispose();
        await source.shutdown();
      }
    },
  );

  testWidgets('directory route loss repairs the private node once', (t) async {
    final source = _Indexed()..indices = {0};
    final model = Workbench(source);
    try {
      await model.connect(machine);
      await model.edit('仍在原页');
      final connection = model.connection;
      source.routeLost = true;
      source.signal(9);
      await step(t, const Duration(milliseconds: 540));
      expect(model.connection, greaterThan(connection));
      expect(model.connected, isTrue);
      expect(model.draft, '仍在原页');
      expect(model.canSubmit, isTrue);
      expect(source.feeds, hasLength(2));
      expect(source.writes, isEmpty);
    } finally {
      model.dispose();
      await source.shutdown();
    }
  });

  void check(
    String label,
    WidgetTesterCallback body, {
    List<String>? capabilities,
  }) {
    testWidgets(label, (t) async {
      io = RootFeedFixture();
      if (capabilities != null) io.topics = capabilities;
      w = Workbench(io);
      try {
        await w.connect(machine);
        await w.edit('不要重发');
        await body(t);
        expect(io.writes, isEmpty);
        expect(io.calls.where((p) => p.contains('activate')), isEmpty);
      } finally {
        w.dispose();
        expect(io.feeds.any((f) => f.hasListener), false);
        await io.shutdown();
      }
    });
  }

  testWidgets('indexed bursts refresh only invalidated sources', (t) async {
    final gateway = _Indexed();
    final work = Workbench(gateway);
    try {
      await work.connect(machine);
      final before = (gateway.reads, gateway.directoryReads);
      gateway.signal(100);
      await step(t, const Duration(seconds: 1));
      await step(t, const Duration(seconds: 1));
      expect(
        (gateway.reads, gateway.directoryReads),
        (before.$1 + 1, before.$2),
      );
      gateway.indices = {0};
      gateway.signal();
      await step(t, const Duration(seconds: 1));
      expect(
        (gateway.reads, gateway.directoryReads),
        (before.$1 + 1, before.$2 + 1),
      );
      gateway.indices = {1};
      gateway.signal();
      await t.pump();
      gateway.indices = {0};
      gateway.signal();
      await step(t, const Duration(seconds: 1));
      expect(
        (gateway.reads, gateway.directoryReads),
        (before.$1 + 2, before.$2 + 2),
      );
    } finally {
      work.dispose();
      await gateway.shutdown();
    }
  });

  for (final index in [0, 1, 2]) {
    check('root topic scope and coalescing entry $index', (t) async {
      if (index != 0) await w.choose(w.api.entries[index]);
      final entry = w.entry!;
      final reads = io.reads;
      expect(io.specs.last, [
        {'kind': 'list', ...entry.spec},
        {'kind': 'session', ...entry.spec, 'host': entry.host, 'id': first},
      ]);
      io.text = '合并变化';
      io.signal(60);
      await step(t, const Duration(milliseconds: 139));
      expect(io.reads, reads);
      await step(t, const Duration(milliseconds: 1));
      expect(io.reads, reads + 1);
      expect(w.messages.single['text'], io.text);
      expect(io.feeds.where((f) => f.hasListener), hasLength(1));
      await step(t, const Duration(seconds: 20));
      expect(io.reads, reads + 2);
    });
  }
  for (final topics in <List<String>>[
    [],
    ['list'],
    ['session'],
    ['activity'],
  ]) {
    check(
      'partial scope $topics keeps bounded reads and restores full feed',
      (t) async {
        final supported = topics.contains('list') || topics.contains('session');
        expect(io.feeds, hasLength(supported ? 1 : 0));
        if (supported) expect(io.specs.single.single['kind'], topics.single);
        io.active = true;
        await step(t, const Duration(seconds: 9));
        expect(io.reads, 1);
        await step(t, const Duration(seconds: 1));
        expect(io.reads, 2);
        expect(io.feeds, hasLength(supported ? 1 : 0));
        io.topics = ['list', 'session'];
        await step(t, const Duration(seconds: 2));
        expect(io.reads, 3);
        expect(io.specs.last, hasLength(2));
        expect(io.feeds.where((f) => f.hasListener), hasLength(1));
        await step(t, slow);
        expect(io.reads, 3);
        expect(w.draft, '不要重发');
      },
      capabilities: topics,
    );
  }
  check(
    'healthy periodic check drops revoked topics without replacing the chat',
    (t) async {
      io.topics = ['list'];
      await step(t, const Duration(seconds: 20));
      expect(io.feeds.first.hasListener, false);
      expect(io.specs.last.single['kind'], 'list');
      await step(t, slow);
      expect(io.specs, hasLength(2));
      expect(w.draft, '不要重发');
      io.topics = [];
      await w.refreshOnline();
      expect(io.feeds.last.hasListener, false);
      expect(w.view, isNotNull);
    },
  );
  check('manual refresh checks current identity even on live connection', (
    t,
  ) async {
    io.changed = true;
    await w.refreshOnline();
    expect(w.connected, false);
    expect(w.view, isNull);
    expect(io.reads, 1);
  });
  for (final status in [404, 426]) {
    check('auth $status requires manual upgrade without fallback', (t) async {
      await w.disconnect();
      final preview = 'launch-reading:v1:${w.host}';
      io.vault[preview] = 'original';
      io.calls.clear();
      io.rejectStep = 'auth';
      io.rejectStatus = status;
      await w.connect(machine);
      expect(w.connected, isFalse);
      expect(w.error, contains('版本不匹配'));
      expect(w.canSubmit, isFalse);
      await step(t, const Duration(minutes: 2));
      expect(io.calls, ['/api/auth']);
      expect(io.vault[preview], 'original');
    });
  }
  check('only concurrent passive identity checks join', (t) async {
    final before = io.auths;
    final gate = io.authGate = Completer<void>();
    final first = w.api.authenticate(passive: true);
    final other = w.api.authenticate(passive: true);
    await t.pump();
    expect(io.auths, before + 1);
    await w.api.authenticate();
    expect(io.auths, before + 2);
    gate.complete();
    expect(await first, await other);
    await w.api.authenticate(passive: true);
    expect(io.auths, before + 3);
  });
  check('new selection never joins previous passive authentication', (t) async {
    final before = io.auths;
    final gate = io.authGate = Completer<void>();
    final original = w.api.authenticate(passive: true);
    await t.pump();
    await w.open(w.chats.first);
    await w.api.authenticate(passive: true);
    expect(io.auths, before + 2);
    gate.complete();
    await expectLater(original, throwsStateError);
    expect(w.connected, isTrue);
  });
  check('pending client snapshots never select a target', (t) async {
    io.pendingClients = 8;
    final failed = expectLater(w.api.clients(['codex']), throwsStateError);
    await step(t, const Duration(seconds: 1));
    await failed;
    expect(io.pendingClients, 4);
    io.pendingClients = 1;
    final reading = w.api.clients(['codex']);
    await step(t);
    expect((await reading).single.id, 'codex');
  });
  check('failed first directory can recover with subscription', (t) async {
    io.rejectStep = 'directory';
    io.rejectStatus = 503;
    await w.showDirectory(w.entry!);
    expect(w.error, contains('读取对话失败'));
    expect(io.feeds.single.hasListener, false);
    io.rejectStep = null;
    await w.refreshOnline();
    expect(w.error, isEmpty);
    expect(io.specs.last.single['kind'], 'list');
    expect(io.feeds.last.hasListener, true);
  });
  check('directory only has no stale target', (t) async {
    await w.showDirectory(w.entry!);
    expect(io.specs.last.single['kind'], 'list');
    io.signal(20);
    await step(t);
    expect(w.view, isNull);
    expect(io.reads, 1);
  });
  check('slow list never blocks a subsequent live body update', (t) async {
    final delay = io.directoryGate = Completer<void>();
    final initial = io.directoryReads;
    io.signal();
    await step(t);
    await step(t, const Duration(milliseconds: 500));
    expect(io.directoryReads, initial + 1);
    io.text = '第二条进展';
    io.signal(50);
    await step(t);
    expect(w.messages.single['text'], '第二条进展');
    expect(io.directoryReads, initial + 1);
    delay.complete();
    await step(t, const Duration(milliseconds: 500));
    expect(io.directoryReads, initial + 2);
  });
  check('active chat starts promptly and bounds continuous signals', (t) async {
    io.active = true;
    await w.refresh(directory: false);
    final reads = io.reads;
    io.signal(60);
    await step(t, const Duration(milliseconds: 32));
    expect(io.reads, reads + 1);
    io.signal(60);
    await step(t, const Duration(milliseconds: 139));
    expect(io.reads, reads + 1);
    io.text = '最新进度';
    io.signal(60);
    await step(t, const Duration(milliseconds: 1));
    expect(io.reads, reads + 2);
    expect(w.messages.single['text'], io.text);
    await step(t);
    io.signal();
    await step(t, const Duration(milliseconds: 32));
    expect(io.reads, reads + 3);
    expect(io.maxReads, 1);
  });
  check('slow sync leaves one dirty read for a burst', (t) async {
    final gate = io.readGate = Completer<void>();
    io.signal();
    await step(t);
    io.text = '完成';
    io.signal(50);
    await step(t);
    io.signal(50);
    await step(t);
    expect(io.reads, 2);
    gate.complete();
    await t.pump();
    expect(io.reads, 3);
    expect(io.maxReads, 1);
    expect(w.messages.single['text'], io.text);
  });
  for (final status in [401, 403]) {
    for (final source in ['stream', 'directory', 'recent', 'older', 'auth']) {
      check(
        '$status rejection via $source clears display but keeps local records',
        (t) async {
          final key = w.draftKey;
          await io.save('pending:$key', 'locked');
          io.rejectStatus = status;
          io.rejectStep = source;
          if (source == 'stream') {
            final gate = io.readGate = Completer<void>();
            io.text = '禁止显示';
            io.signal();
            await step(t);
            io.reject(status);
            await t.pump();
            expect(w.view, isNull);
            gate.complete();
          } else if (source == 'older') {
            await w.older();
          } else if (source == 'auth') {
            await io.feeds.last.close();
          } else {
            await w.refresh();
          }
          await step(t);
          expect(w.connected, false);
          expect(w.view, isNull);
          expect(w.chats, isEmpty);
          expect(w.messages, isEmpty);
          expect(w.draft, isEmpty);
          expect(w.accessRevision, 1);
          expect(w.error, contains('访问已失效'));
          expect(io.vault['draft:$key'], '不要重发');
          expect(io.vault['pending:$key'], 'locked');
          final count = io.calls.length;
          await step(t, const Duration(seconds: 42));
          expect(io.calls, hasLength(count));
          io.rejectStep = null;
          await w.connect(machine);
          expect(w.pending, 'locked');
          expect(w.draft, '不要重发');
        },
      );
    }
  }
  for (final reason in [
    'identity',
    'disabled',
    'account',
    'directory',
    'missing',
  ]) {
    check('before retry revalidate $reason and never resubscribe to original', (
      t,
    ) async {
      io.changed = reason == 'identity';
      io.disabled = reason == 'disabled';
      io.moved = reason == 'directory';
      io.missing = reason == 'missing';
      if (reason == 'account') io.account = '7' * 64;
      await io.feeds.single.close();
      await step(t);
      expect(w.view, isNull);
      expect(w.selected, isNull);
      expect(
        io.specs.skip(1).expand((e) => e).where((e) => e['kind'] == 'session'),
        isEmpty,
      );
      expect(w.connected, !['identity', 'disabled'].contains(reason));
    });
  }
  for (final status in [400, 404, 405, 410, 422, 429, 501]) {
    check('$status rejects immediate redial but permits manual recovery', (
      t,
    ) async {
      io.reject(status);
      await step(t);
      expect(io.reads, 1);
      await step(t, slow);
      expect(io.reads, 2);
      expect(io.feeds, hasLength(1));
      await w.refreshOnline();
      expect(io.feeds, hasLength(2));
      expect(w.draft, '不要重发');
    });
  }
  check('one first frame per stream never creates an infinite redial loop', (
    t,
  ) async {
    for (int i = 0; i < 2; i++) {
      io.signal();
      await io.feeds.last.close();
      await step(t);
    }
    expect(io.feeds, hasLength(2));
    await step(t, slow);
    expect(io.feeds, hasLength(2));
    expect(io.feeds.last.hasListener, false);
    await w.refreshOnline();
    expect(io.feeds, hasLength(3));
  });
  for (final capacity in [false, true]) {
    check('healthy poll restores push after backoff, 429=$capacity', (t) async {
      if (capacity) {
        io.reject(429);
      } else {
        await io.feeds.single.close();
        await step(t);
        await io.feeds.last.close();
      }
      final before = io.feeds.length;
      await step(t, slow);
      expect(io.feeds, hasLength(before));
      final reads = io.reads, auths = io.auths;
      await step(t, slow);
      expect(io.feeds, hasLength(before + 1));
      expect(io.feeds.where((feed) => feed.hasListener), hasLength(1));
      expect(io.reads, reads + 1);
      expect(io.auths, auths + 1);
      io.text = '推送已恢复';
      io.signal();
      await step(t);
      expect(w.messages.single['text'], '推送已恢复');
      expect(w.draft, '不要重发');
    });
  }
  check('exhausted capacity retries need cooldown and healthy reads', (
    t,
  ) async {
    for (final seconds in [20, 20, 30, 50]) {
      final before = io.feeds.length;
      io.reject(429);
      await step(t, Duration(seconds: seconds));
      expect(io.feeds, hasLength(before + 1));
    }
    io.reject(429);
    final reads = io.reads;
    await step(t, const Duration(seconds: 80));
    expect(io.reads, greaterThan(reads));
    expect(io.feeds, hasLength(5));
    io.temporaryFailure = true;
    await step(t, const Duration(seconds: 20));
    expect(io.feeds, hasLength(5));
    io.temporaryFailure = false;
    await step(t, slow);
    expect(io.feeds, hasLength(6));
    io.reject(429);
    await step(t, const Duration(seconds: 80));
    expect(io.feeds, hasLength(6));
    await step(t, const Duration(seconds: 20));
    expect(io.feeds, hasLength(7));
    expect(io.feeds.where((feed) => feed.hasListener), hasLength(1));
  });
  check('backoff cannot outlive a manual refresh or revocation', (t) async {
    io.reject(429);
    await step(t);
    await w.refreshOnline();
    expect(io.feeds, hasLength(2));
    io.reject(429);
    io.rejectStep = 'auth';
    await step(t, slow);
    expect(w.connected, isFalse);
    final calls = io.calls.length;
    await step(t, const Duration(minutes: 2));
    expect(io.calls, hasLength(calls));
    expect(io.feeds, hasLength(2));
  });
  check('second event renews one retry allowance', (t) async {
    await io.feeds.last.close();
    await step(t);
    io.signal(2);
    await step(t);
    await io.feeds.last.close();
    await step(t);
    expect(io.feeds, hasLength(3));
  });
  check('transient route error keeps draft and recovers without disconnect', (
    t,
  ) async {
    io.temporaryFailure = true;
    await io.feeds.last.close();
    await step(t);
    expect(w.error, contains('更新失败'));
    expect(w.draft, '不要重发');
    io.temporaryFailure = false;
    await step(t, slow);
    expect(w.error, isEmpty);
    expect(io.feeds, hasLength(2));
  });
  check('auth delayed past same-chat reselection cannot invalidate new feed', (
    t,
  ) async {
    final gate = io.authGate = Completer<void>();
    io.rejectStep = 'auth';
    await io.feeds.single.close();
    await step(t);
    io.rejectStep = null;
    await w.open(w.chats.first);
    gate.complete();
    await t.pump();
    expect(w.connected, true);
    expect(w.accessRevision, 0);
    expect(io.feeds, hasLength(2));
    expect(io.feeds.last.hasListener, true);
  });
  check('pre-picker delayed sync cannot override post-picker page', (t) async {
    final gate = io.readGate = Completer<void>();
    io.text = '选择前旧值';
    final pending = w.refresh(directory: false);
    await t.pump();
    w.picking = true;
    w.pausePicker();
    io.text = '文件选择后';
    await w.resumePicker();
    w.picking = false;
    await w.refresh();
    gate.complete();
    await pending;
    expect(w.messages.single['text'], '文件选择后');
    expect(io.feeds, hasLength(2));
  });
  check('disconnected feed cannot redial or retain deferred event', (t) async {
    io.signal();
    await io.feeds.single.close();
    await w.disconnect(pause: true);
    final count = io.calls.length;
    await step(t, const Duration(seconds: 50));
    expect(io.calls, hasLength(count));
    expect(io.feeds, hasLength(1));
  });
  testWidgets(
    'denied access closes search, clears editor and returns to computer list',
    (t) async {
      io = RootFeedFixture();
      final store = ProviderContainer(
        overrides: [transportProvider.overrideWithValue(io)],
      );
      w = store.read(workbenchProvider);
      try {
        await w.connect(machine);
        await w.edit('私有输入');
        await t.pumpWidget(
          UncontrolledProviderScope(
            container: store,
            child: const AssistantApp(),
          ),
        );
        await t.pumpAndSettle();
        await t.tap(find.byTooltip('搜索对话内容'));
        await t.pumpAndSettle();
        io.reject(403);
        await t.pumpAndSettle();
        expect(find.textContaining('访问已失效'), findsOneWidget);
        expect(find.text('主会话原文'), findsNothing);
        expect(find.text('私有输入'), findsNothing);
        expect(find.text('选择电脑'), findsOneWidget);
      } finally {
        await t.pumpWidget(const SizedBox());
        store.dispose();
        await io.shutdown();
      }
    },
  );
}
