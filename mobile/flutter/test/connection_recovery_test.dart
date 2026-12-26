import 'dart:async';

import 'package:code_assistant/main.dart';
import 'package:code_assistant/conversation.dart';
import 'package:code_assistant/follow_physics.dart';
import 'package:code_assistant/transport.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'fixture.dart';
import 'root_feed_fixture.dart';

class _StreamingFixture extends RootFeedFixture {
  final receiptResponse = Completer<void>();
  bool checking = false;
  @override
  Future<Json> request(String path, [Json? body]) async {
    final wire = await super.request(path, body);
    final uri = Uri.parse(path);
    if (uri.pathSegments.last == 'delivery' && body == null) {
      checking = true;
      await receiptResponse.future;
      wire['status'] = 'accepted';
    }
    if (uri.queryParameters['mode'] == 'recent' && wire['meta'] != null) {
      wire['rows'] = <Json>[
        {
          ...rows(wire['rows']).single,
          'turnId': 't',
          'turnStatus': 'inProgress',
        },
      ];
    }
    return wire;
  }
}

class _ParkedService extends RootFeedFixture implements SuspendableTransport {
  int parks = 0, closes = 0;
  @override
  Future<void> park() async {
    parks++;
  }

  @override
  Future<void> close() async {
    closes++;
  }
}

class _FlappingRoute extends _RouteFixture {
  int changes = 0;
  @override
  Stream<void> updates(List<Json> specs) {
    if (changes > 0) {
      changes--;
      return Stream.error(const PrivateRouteChanged());
    }
    return super.updates(specs);
  }
}

class _RouteFixture extends RootFeedFixture {
  int connections = 0;
  bool routeChanged = false;
  Completer<void>? restore;
  @override
  Future<void> connect(String host, void Function(String) report) async {
    connections++;
    await restore?.future;
    return super.connect(host, report);
  }

  @override
  Future<Json> request(String path, [Json? body]) async {
    if (routeChanged && path == '/api/auth') {
      routeChanged = false;
      throw const PrivateRouteChanged();
    }
    return super.request(path, body);
  }
}

void main() {
  late RootFeedFixture io;
  late Workbench w;
  void check(String label, WidgetTesterCallback run) {
    testWidgets(label, (t) async {
      io = RootFeedFixture();
      w = Workbench(io);
      try {
        await w.connect(machine);
        await w.edit('本机文字');
        expect(w.canSubmit, isTrue);
        await run(t);
        expect(io.writes, isEmpty);
      } finally {
        w.dispose();
        await io.shutdown();
      }
    });
  }

  for (final (outage, deadline) in [
    (8800, 11000),
    (34500, 37000),
    (90000, 102000),
  ]) {
    check('same route resumes after a ${outage}ms 503 without network events', (
      t,
    ) async {
      const text = '本地草稿，保留光标和选区';
      const selection = TextSelection(baseOffset: 5, extentOffset: 2);
      await w.edit(text, selection: selection);
      // First establish a successful foreground return, as in the AVD run.
      w.hideWindow();
      await t.pump(const Duration(seconds: 1));
      w.showWindow();
      await w.resumeSession();
      expect(w.canSubmit, isTrue);
      w.hideWindow();
      await t.pump(const Duration(seconds: 35));
      final local = w.displayReading;
      io.rejectStep = 'recent';
      io.rejectStatus = 503;
      w.showWindow();
      await w.resumeSession();
      await t.pump(Duration(milliseconds: outage));
      expect(w.displayReading, same(local));
      expect(w.connected, isFalse);
      expect(w.canSubmit, isFalse);
      expect(w.draft, text);
      expect(w.cursor, selection);
      io.rejectStep = null;
      final reads = io.reads, auths = io.auths;
      await t.pump(Duration(milliseconds: deadline - outage));
      expect(w.connected, isTrue);
      expect(w.view?.chat.id, first);
      expect(w.displayReading, isNull);
      expect(w.canSubmit, isTrue);
      expect(w.draft, text);
      expect(w.cursor, selection);
      expect(io.reads, reads + 1);
      expect(io.auths, auths + 1);
      expect(io.feeds.where((feed) => feed.hasListener), hasLength(1));
      expect(io.maxReads, 1);
    });
  }

  testWidgets(
    'same-route 503 withdraws credentials but parks the tested node',
    (t) async {
      final service = _ParkedService();
      final work = Workbench(service);
      try {
        await work.connect(machine);
        await work.edit('只能本地编辑');
        await work.disconnect(pause: true);
        final stops = service.closes;
        service.rejectStep = 'recent';
        service.rejectStatus = 503;
        await work.resumeSession();
        await t.pump(const Duration(seconds: 8));
        expect(service.closes, stops);
        expect(service.parks, 4);
        service.rejectStep = null;
        await t.pump(const Duration(seconds: 3));
        expect(work.canSubmit, isTrue);
        expect(service.closes, stops);
        expect(service.auths, 5);
        expect(service.writes, isEmpty);
        await work.disconnect();
        expect(service.closes, stops + 1);
      } finally {
        work.dispose();
        await service.shutdown();
      }
    },
  );

  testWidgets(
    'a flapping restored stream settles without another background cycle',
    (t) async {
      final route = _FlappingRoute();
      final work = Workbench(route);
      try {
        await work.connect(machine);
        const selection = TextSelection(baseOffset: 3, extentOffset: 1);
        await work.edit('连续切网', selection: selection);
        route.changes = 2;
        route.routeChanged = true;
        await route.feeds.single.close();
        await t.pump(const Duration(milliseconds: 320));
        expect(route.connections, 2);
        expect(work.canSubmit, isFalse);
        await t.pump(const Duration(seconds: 9));
        expect(route.connections, 4);
        expect(work.canSubmit, isTrue);
        expect(work.draft, '连续切网');
        expect(work.cursor, selection);
        await t.pump(const Duration(seconds: 25));
        route.routeChanged = true;
        await route.feeds.last.close();
        await t.pump(const Duration(milliseconds: 320));
        expect(route.connections, 5);
        expect(work.canSubmit, isTrue);
        expect(work.cursor, selection);
        expect(route.writes, isEmpty);
        await work.disconnect();
      } finally {
        work.dispose();
        await route.shutdown();
      }
    },
  );

  testWidgets('repeated native route loss on a fresh stream cannot loop', (
    t,
  ) async {
    final route = _FlappingRoute();
    final work = Workbench(route);
    try {
      await work.connect(machine);
      await work.edit('连续切网');
      route.changes = 14;
      route.routeChanged = true;
      await route.feeds.single.close();
      await t.pump(const Duration(milliseconds: 320));
      expect(route.connections, 2);
      expect(work.canSubmit, isFalse);
      await t.pump(const Duration(minutes: 5));
      expect(route.connections, 11);
      final attempts = route.connections;
      await t.pump(const Duration(minutes: 5));
      expect(route.connections, attempts);
      expect(work.canSubmit, isFalse);
      expect(work.draft, '连续切网');
      expect(route.writes, isEmpty);
      await work.disconnect();
    } finally {
      work.dispose();
      await route.shutdown();
    }
  });

  for (final changed in [false, true]) {
    testWidgets(
      'stable title, reader and editor across route change=$changed',
      (t) async {
        final route = _RouteFixture();
        final store = ProviderContainer(
          overrides: [transportProvider.overrideWithValue(route)],
        );
        final work = store.read(workbenchProvider);
        try {
          await work.connect(machine);
          await work.edit('保留草稿');
          await t.pumpWidget(
            UncontrolledProviderScope(
              container: store,
              child: const AssistantApp(),
            ),
          );
          await t.pumpAndSettle();
          final field = find.byType(TextField).last;
          final editor = t.widget<TextField>(field).controller;
          final rect = t.getRect(field);
          final before = work.draftKey;
          final gate = Completer<void>();
          if (changed) {
            route.routeChanged = true;
            route.restore = gate;
          } else {
            route.authGate = gate;
          }
          await route.feeds.single.close();
          await t.pump(const Duration(milliseconds: 300));
          await t.pump();
          expect(work.canSubmit, isFalse);
          expect(work.displayReading != null, changed);
          expect(route.connections, changed ? 2 : 1);
          expect(t.getRect(field), rect);
          expect(find.text('正在恢复连接'), findsNothing);
          await t.tap(find.byTooltip(changed ? '暂时无法发送' : '发送'));
          await t.pump();
          expect(find.text('正在恢复连接，可继续编辑草稿'), findsOneWidget);
          await t.enterText(field, '继续编辑');
          await t.pump(const Duration(milliseconds: 699));
          expect(find.text('正在恢复连接'), findsNothing);
          await t.pump(const Duration(milliseconds: 1));
          await t.pump();
          expect(find.text('正在恢复连接'), findsOneWidget);
          expect(t.getRect(field), rect);
          expect(t.widget<TextField>(field).controller, same(editor));
          gate.complete();
          await t.pumpAndSettle();
          expect(find.text('正在恢复连接'), findsNothing);
          expect(work.draftKey, before);
          expect(work.canSubmit, isTrue);
          expect(work.draft, '继续编辑');
          expect(route.writes, isEmpty);
        } finally {
          await t.pumpWidget(const SizedBox());
          store.dispose();
          await route.shutdown();
        }
      },
    );
  }
  testWidgets('route changes reconnect even with local preview disabled', (
    t,
  ) async {
    final route = _RouteFixture();
    final work = Workbench(route);
    try {
      await work.connect(machine);
      await work.setLaunchReading(false);
      expect(work.localLaunchEnabled, isFalse);
      await work.edit('保留草稿');
      final gate = route.restore = Completer<void>();
      route.routeChanged = true;
      await route.feeds.single.close();
      await t.pump(const Duration(milliseconds: 320));
      expect(work.displayReading, isNull);
      expect(work.canSubmit, isFalse);
      expect(route.connections, 2);
      gate.complete();
      await t.pump();
      expect(work.connected, isTrue);
      expect(work.draft, '保留草稿');
      expect(work.canSubmit, isTrue);
      expect(route.writes, isEmpty);
    } finally {
      work.dispose();
      await route.shutdown();
    }
  });

  testWidgets('native route change waits for editor commit and restores once', (
    t,
  ) async {
    final route = _RouteFixture();
    final work = Workbench(route);
    try {
      await work.connect(machine);
      const selection = TextSelection(baseOffset: 2, extentOffset: 0);
      await work.edit('草稿', selection: selection);
      final gate = Completer<void>();
      final editor = work.serializeEditor(() => gate.future);
      route.routeChanged = true;
      await route.feeds.single.close();
      await t.pump(const Duration(milliseconds: 300));
      expect(work.canSubmit, isFalse);
      expect(route.connections, 1);
      gate.complete();
      await editor;
      await t.pump();
      expect(work.connected, isTrue);
      expect(route.connections, 2);
      expect(work.draft, '草稿');
      expect(work.cursor, selection);
      expect(route.writes, isEmpty);
    } finally {
      work.dispose();
      await route.shutdown();
    }
  });
  testWidgets(
    'changed route preserves an unresolved receipt without dispatch',
    (t) async {
      final route = _RouteFixture();
      final work = Workbench(route);
      try {
        await work.connect(machine);
        await work.edit('原稿');
        final key = work.draftKey;
        const marker = 'send:$first';
        route.vault['pending:$key'] = marker;
        work.pending = marker;
        route.routeChanged = true;
        await route.feeds.single.close();
        await t.pump(const Duration(milliseconds: 250));
        await t.pump();
        expect(route.connections, 2);
        expect(work.draftKey, key);
        expect(work.pending, marker);
        expect(work.draft, '原稿');
        expect(work.canSubmit, isFalse);
        expect(route.writes, isEmpty);
      } finally {
        work.dispose();
        await route.shutdown();
      }
    },
  );

  testWidgets(
    'disconnect on paragraph three preserves queued layout and the next draft across a late receipt',
    (t) async {
      final feed = _StreamingFixture()..active = true;
      final store = ProviderContainer(
        overrides: [transportProvider.overrideWithValue(feed)],
      );
      final work = store.read(workbenchProvider);
      try {
        await work.connect(machine);
        expect(work.view, isNotNull, reason: work.error);
        await work.edit('上次发送');
        work.pending = 'send:$first';
        feed.vault['pending:${work.draftKey}'] = work.pending;
        await t.pumpWidget(
          UncontrolledProviderScope(
            container: store,
            child: const AssistantApp(),
          ),
        );
        await t.pumpAndSettle();
        final list = find
            .descendant(
              of: find.byType(Conversation),
              matching: find.byType(CustomScrollView),
            )
            .first;
        final scroll =
            t.widget<CustomScrollView>(list).controller!
                as ReadingScrollController;
        final field = find.byType(TextField).last;
        final rect = t.getRect(field);
        final marker = feed.text;
        feed.text = '$marker\n\n第一段\n\n第二段\n\n第三段\n\n第四段\n\n第五段\n\n';
        await work.refresh();
        await t.pump();
        final lookup = work.checkMessage();
        final third = find.text('第三段', findRichText: true);
        for (var i = 0; i < 120 && third.evaluate().isEmpty; i++) {
          await t.pump(const Duration(milliseconds: 16));
        }
        expect(feed.checking, isTrue);
        expect(third, findsOneWidget);
        expect(scroll.playback.presenting, isTrue);
        final cursor = scroll.playback.current!;
        final shown = cursor.shown;
        final before = t.getTopLeft(third);
        final auth = feed.authGate = Completer<void>();
        await feed.feeds.single.close();
        await t.pump();
        expect(work.onlineActionsPaused, isTrue);
        expect(scroll.playback.current, same(cursor));
        expect(cursor.shown, shown);
        expect(t.getTopLeft(third), before);
        expect(t.getRect(field), rect);
        await t.enterText(field, '继续写下一条');
        const selection = TextSelection(baseOffset: 3, extentOffset: 1);
        t.widget<TextField>(field).controller!.selection = selection;
        await t.pump(const Duration(milliseconds: 300));
        expect(work.draft, '上次发送');
        expect(work.canSubmit, isFalse);
        auth.complete();
        await t.pumpAndSettle();
        expect(work.onlineActionsPaused, isFalse);
        expect(work.canSubmit, isFalse);
        expect(find.text('第五段', findRichText: true), findsOneWidget);
        feed.receiptResponse.complete();
        await lookup;
        await t.pumpAndSettle();
        expect(work.pending, isEmpty);
        expect(work.draft, '继续写下一条');
        expect(work.cursor, selection);
        expect(feed.writes, isEmpty);
      } finally {
        await t.pumpWidget(const SizedBox());
        store.dispose();
        await feed.shutdown();
      }
    },
  );

  for (final failedRead in ['auth', 'directory', 'recent']) {
    check('live feed rechecks one transient $failedRead failure promptly', (
      t,
    ) async {
      io.rejectStatus = 503;
      io.rejectStep = failedRead;
      await w.refreshOnline();
      expect(w.onlineActionsPaused, isTrue);
      expect(w.canSubmit, isFalse);
      final before = (io.auths, io.directoryReads, io.reads);
      io.rejectStep = null;
      await t.pump(const Duration(milliseconds: 300));
      expect(w.canSubmit, isTrue);
      expect(w.draft, '本机文字');
      expect(w.showRecoveryNotice, isFalse);
      expect(
        (io.auths, io.directoryReads, io.reads),
        (before.$1 + 1, before.$2 + 1, before.$3 + 1),
      );
      expect(io.feeds.single.hasListener, isTrue);
    });
  }

  check('read loss during an old auth keeps its single quick verification', (
    t,
  ) async {
    final gate = io.authGate = Completer<void>();
    final old = w.refreshOnline();
    await t.pump();
    io.rejectStep = 'recent';
    io.rejectStatus = 503;
    await w.refresh(directory: false);
    await t.pump(const Duration(milliseconds: 300));
    expect(w.canSubmit, isFalse);
    io.rejectStep = null;
    gate.complete();
    await old;
    await t.pump(const Duration(milliseconds: 300));
    expect(w.canSubmit, isTrue);
    expect(io.feeds.single.hasListener, isTrue);
  });

  check('a lost stream waits for the in-flight page before verifying', (
    t,
  ) async {
    final gate = io.readGate = Completer<void>();
    final old = w.refresh(directory: false);
    await t.pump();
    await io.feeds.single.close();
    await t.pump(const Duration(milliseconds: 300));
    expect(w.canSubmit, isFalse);
    final newer = io.readGate = Completer<void>();
    gate.complete();
    await old;
    await t.pump(const Duration(milliseconds: 300));
    expect(w.canSubmit, isFalse);
    newer.complete();
    await t.pump();
    expect(w.canSubmit, isTrue);
    expect(io.maxReads, 1);
    expect(io.feeds, hasLength(2));
    expect(w.showRecoveryNotice, isFalse);
  });

  for (final streamLoss in [true, false]) {
    check('focus return rechecks once after stream loss=$streamLoss', (
      t,
    ) async {
      final before = io.auths;
      WidgetsBindingState.foreground = false;
      try {
        if (streamLoss) {
          await io.feeds.single.close();
        } else {
          io.rejectStep = 'recent';
          io.rejectStatus = 503;
          await w.refresh(directory: false);
        }
        await t.pump(const Duration(seconds: 1));
        expect(w.canSubmit, isFalse);
        expect(io.auths, before);
      } finally {
        WidgetsBindingState.foreground = true;
      }
      io.rejectStep = null;
      w.showWindow();
      await t.pump(const Duration(milliseconds: 300));
      expect(w.canSubmit, isTrue);
      expect(io.auths, before + 1);
      expect(io.feeds.last.hasListener, isTrue);
    });
  }

  for (final status in [429, 503]) {
    check('repeated $status reads cannot trigger a tight retry loop', (
      t,
    ) async {
      final before = io.auths;
      io.rejectStatus = status;
      io.rejectStep = 'recent';
      await w.refreshOnline();
      await t.pump(const Duration(seconds: 3));
      expect(io.auths, before + (status == 429 ? 1 : 2));
      expect(w.canSubmit, isFalse);
      expect(w.showRecoveryNotice, isTrue);
    });
  }

  check('loss immediately blocks writes and fast recovery stays quiet', (
    t,
  ) async {
    final old = w.view!;
    await io.feeds.single.close();
    expect(w.onlineActionsPaused, isTrue);
    expect(w.showRecoveryNotice, isFalse);
    expect(w.canSubmit, isFalse);
    for (final op in ['send', 'respond', 'stop']) {
      expect(await w.act(old, op), isFalse);
    }
    await w.edit('断线时仍可编辑');
    await t.pump(const Duration(milliseconds: 250));
    expect(w.canSubmit, isTrue);
    expect(w.onlineActionsPaused, isFalse);
    expect(w.draft, '断线时仍可编辑');
    await t.pump(const Duration(seconds: 2));
    expect(w.showRecoveryNotice, isFalse);
  });

  check('notice deadline spans failed retries through verified history', (
    t,
  ) async {
    io.temporaryFailure = true;
    await io.feeds.single.close();
    await t.pump(const Duration(milliseconds: 300));
    expect(w.inlineSyncError, isTrue);
    await w.refreshOnline();
    await t.pump(const Duration(milliseconds: 699));
    expect(w.showRecoveryNotice, isFalse);
    io.temporaryFailure = false;
    final read = io.readGate = Completer<void>();
    final retry = w.refreshOnline();
    await t.pump(const Duration(milliseconds: 1));
    expect(w.showRecoveryNotice, isTrue);
    expect(w.canSubmit, isFalse);
    expect(w.messages.single['text'], io.text);
    read.complete();
    await retry;
    expect(w.onlineActionsPaused, isFalse);
    expect(w.showRecoveryNotice, isFalse);
    expect(w.canSubmit, isTrue);
  });

  check('a recheck started before loss cannot re-enable the composer', (
    t,
  ) async {
    final read = io.readGate = Completer<void>();
    final older = w.refreshOnline();
    await t.pump();
    await io.feeds.single.close();
    await t.pump(const Duration(milliseconds: 300));
    read.complete();
    await older;
    expect(w.canSubmit, isFalse);
    await t.pump(const Duration(milliseconds: 250));
    expect(w.canSubmit, isTrue);
  });

  check('permission rejection supersedes the pending notice', (t) async {
    await io.feeds.single.close();
    io.rejectStep = 'auth';
    await t.pump(const Duration(milliseconds: 250));
    expect(w.error, contains('访问已失效'));
    expect(w.view, isNull);
    await t.pump(const Duration(seconds: 2));
    expect(w.showRecoveryNotice, isFalse);
    expect(w.canSubmit, isFalse);
  });

  check('deferred auth and title notices cannot cross chat selection', (
    t,
  ) async {
    final gate = io.authGate = Completer<void>();
    await io.feeds.single.close();
    await t.pump(const Duration(milliseconds: 300));
    await w.open(w.chats.first);
    gate.complete();
    await t.pump(const Duration(seconds: 2));
    expect(w.showRecoveryNotice, isFalse);
    expect(w.onlineActionsPaused, isFalse);
    expect(w.draft, '本机文字');
  });
}
