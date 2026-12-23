import 'dart:async';
import 'dart:convert';
import 'package:code_assistant/task_alerts.dart';
import 'package:code_assistant/transport.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter_test/flutter_test.dart';
import 'alert_fixture.dart';
import 'fixture.dart';

class FakeAlerts implements AlertPort {
  bool granted = true;
  final posted = <Json>[];
  final cleared = <String>[];
  @override
  Future<bool> available({bool request = false}) async => granted;
  @override
  Future<bool> post(Json route, String title, String body) async {
    posted.add(route);
    return granted;
  }

  @override
  Future<void> clear(String host) async => cleared.add(host);
  @override
  Future<Json?> take() async => null;
  @override
  void listen(void Function()? callback) {}
}

void main() {
  late AlertFixture io;
  late Workbench w;
  late FakeAlerts port;
  late AlertFeed feed;
  late String status;
  setUp(() async {
    io = AlertFixture();
    port = FakeAlerts();
    w = Workbench(io, alertPort: port);
    await w.init();
    await w.connect(machine);
    status = '';
    feed = AlertFeed(
      w.api,
      port,
      w.host,
      w.scope,
      () => w.visibleEntries,
      (s) => status = s,
      timing: w.timing,
    );
  });
  tearDown(() async {
    feed.close();
    w.dispose();
    await io.events.close();
  });
  int cursor() => jsonDecode(io.vault[feed.key]!)['cursor'];
  Future<void> enable() async {
    await w.toggleAlerts(w.connection, true);
    await Future<void>.delayed(Duration.zero);
    expect(cursor(), 1);
  }

  Future<Json> delivered() async {
    await enable();
    io.inbox.add(io.alert(++io.cursor));
    await feed.refresh();
    return port.posted.single;
  }

  test(
    'body, tools, retry and ordinary errors stay quiet, distinct choices survive',
    () async {
      await feed.refresh();
      for (final kind in [
        ...List.filled(30, 'body'),
        'tool',
        'retry',
        'attention',
        'request',
        'request',
        'completion',
      ]) {
        io.inbox.add({
          ...io.alert(++io.cursor),
          'kind': kind,
          'trace': kind == 'completion'
              ? '0123456789abcdef'
              : 'not-a-safe-identifier',
        });
      }
      await feed.refresh();
      await feed.refresh();
      expect(port.posted.map((e) => e['sequence']), [35, 36, 37]);
      expect(cursor(), 37);
      final journal = w.timing.alertEvents.join(' ');
      expect(journal, contains('0123456789abcdef'));
      expect(journal, isNot(contains('not-a-safe-identifier')));
      expect(journal, isNot(contains(second)));
      expect(journal, isNot(contains('离线草稿')));
      w.timing.clear();
      expect(w.timing.alertEvents, isEmpty);
    },
  );
  test(
    'unknown enabled entry retries discovery on the next alert signal',
    () async {
      await enable();
      w.api.entries = [w.api.entries.first];
      io.inbox.addAll([io.alert(2, host: cli), io.alert(3)]);
      io.cursor = 3;
      io.failClients = true;
      io.events.add(null);
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(cursor(), 1);
      expect(port.posted, isEmpty);
      io.failClients = false;
      io.events.add(null);
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(port.posted.map((e) => e['entry']), [cli, 'codex']);
      expect(cursor(), 3);
    },
  );
  test(
    'refused post preserves the event for the next verified consumer',
    () async {
      await feed.refresh();
      io.inbox.add(io.alert(++io.cursor));
      port.granted = false;
      await feed.refresh();
      expect(cursor(), 1);
      expect(port.posted.single['sequence'], 2);
      port.granted = true;
      final passive = AlertFeed(
        w.api,
        port,
        w.host,
        w.scope,
        () => w.visibleEntries,
        (_) {},
        backgroundGeneration: 17,
      );
      await Future.wait([passive.refresh(), feed.refresh()]);
      expect(cursor(), 2);
      expect(port.posted, hasLength(2));
      expect(port.posted.last['backgroundGeneration'], 17);
      passive.close();
    },
  );
  test('partial discovery must not consume an unseen CLI alert', () async {
    await feed.refresh();
    final known = w.api.entries;
    w.api.entries = [known.first];
    io.inbox.addAll([io.alert(2, host: cli), io.alert(3)]);
    io.cursor = 3;
    await feed.refresh();
    expect(cursor(), 1);
    expect(port.posted, isEmpty);
    w.api.entries = known;
    await feed.refresh();
    expect(port.posted.map((e) => e['entry']), [cli, 'codex']);
    expect(cursor(), 3);
  });
  test('disabled by default and refusal never starts a subscription', () async {
    expect(io.reads, 0);
    port.granted = false;
    await expectLater(w.toggleAlerts(w.connection, true), throwsStateError);
    expect(w.preferences.alerts, isFalse);
    expect(io.reads, 0);
  });
  test(
    'baseline, duplicate reads and changed streams never replay old events',
    () async {
      io.inbox.add(io.alert(1));
      await feed.refresh();
      expect(port.posted, isEmpty);
      io.inbox.add(io.alert(++io.cursor));
      await feed.refresh();
      await feed.refresh();
      expect(port.posted, hasLength(1));
      io.stream = 'different';
      io.inbox.add(io.alert(++io.cursor));
      await feed.refresh();
      expect(cursor(), 3);
      expect(port.posted, hasLength(1));
      expect(io.writes, isEmpty);
    },
  );
  test(
    'strictly validate the whole batch before dispatching any alert',
    () async {
      await feed.refresh();
      io.inbox.addAll([io.alert(2), io.alert(2)]);
      io.cursor = 3;
      await feed.refresh();
      expect(status, contains('无法'));
      expect(port.posted, isEmpty);
      expect(cursor(), 1);
      io.cursor = 0;
      await feed.refresh();
      expect(cursor(), 1);
    },
  );
  test(
    'routes distinguish desktop, CLI and DeepSeek and skip unsupported events',
    () async {
      await feed.refresh();
      io.inbox.addAll([
        io.alert(2),
        io.alert(3, host: cli),
        io.alert(4, host: 'desktop:deepseek', thread: 'a/b?c'),
        io.alert(5, host: 'desktop:claude'),
        io.alert(6, thread: 'invalid'),
        {...io.alert(7), 'unread': false},
        {...io.alert(8), 'clientId': 'deepseek'},
        {...io.alert(9), 'kind': 'appUpdate'},
      ]);
      io.cursor = 9;
      await feed.refresh();
      expect(port.posted.map((e) => e['entry']), ['codex', cli, 'deepseek']);
      expect(port.posted.last['id'], 'a/b?c');
      expect(cursor(), 9);
    },
  );
  test(
    'gesture opens only a verified exact target with no gateway writes',
    () async {
      final route = await delivered();
      expect(await w.openAlert(route), isTrue);
      expect(w.selected?.id, second);
      expect(io.writes, isEmpty);
      expect(io.calls.where((p) => p.contains('reconnect')), isEmpty);
    },
  );
  test('cold start respects a saved alert instead of recent session', () async {
    final route = await delivered();
    w.dispose();
    w = Workbench(io, alertPort: port);
    await w.init();
    io.calls.clear();
    expect(await w.openAlert(route), isTrue);
    expect(w.selected?.id, second);
    expect(io.calls.where((p) => p.contains('/$first/')), isEmpty);
  });
  test(
    'invalid computer, identity, stream and missing members never fall back',
    () async {
      final route = await delivered();
      for (final changes in [
        {'host': 'other.demo.ts.net'},
        {'scope': 'other'},
        {'stream': 'stale'},
        {'entry': 'unknown'},
        {'id': '44444444-4444-4444-8444-444444444444'},
      ]) {
        expect(await w.openAlert({...route, ...changes}), isFalse);
        expect(w.selected?.id, first);
      }
      io.stream = 'replaced';
      expect(await w.openAlert(route), isFalse);
      expect(w.selected?.id, first);
    },
  );
  test(
    'disabling clears issued routes and re-enabling skips disabled interval',
    () async {
      final route = await delivered();
      await w.toggleAlerts(w.connection, false);
      expect(port.cleared, [w.host]);
      expect(io.vault[feed.key], isNull);
      expect(await w.openAlert(route), isFalse);
      io.inbox.add(io.alert(++io.cursor));
      await w.toggleAlerts(w.connection, true);
      await Future<void>.delayed(Duration.zero);
      expect(port.posted, hasLength(1));
      expect(cursor(), 3);
    },
  );
  test(
    'notification authentication rejection withdraws the active session',
    () async {
      await enable();
      io.otherIdentity = true;
      io.addAlert();
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(w.connected, isFalse);
      expect(w.view, isNull);
      expect(port.posted, isEmpty);
    },
  );
  test('identity changed during receive prevents disclosure', () async {
    await feed.refresh();
    io.inbox.add(io.alert(++io.cursor));
    io.paused = Completer();
    final pending = feed.refresh();
    await Future<void>.delayed(Duration.zero);
    io.otherIdentity = true;
    io.paused!.complete();
    await pending;
    expect(port.posted, isEmpty);
    expect(cursor(), 1);
  });
  test(
    'late event after disconnect is discarded and recovered on resume',
    () async {
      await enable();
      io.paused = Completer();
      io.addAlert();
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(io.reads, 2);
      await w.disconnect(pause: true);
      io.paused!.complete();
      await Future<void>.delayed(Duration.zero);
      expect(port.posted, isEmpty);
      w.suspended = false;
      await w.connect(machine, resuming: true);
      await Future<void>.delayed(Duration.zero);
      expect(port.posted.single['id'], second);
    },
  );
  for (final paused in [true, false]) {
    for (final action in [
      'accept',
      'decline',
      'revoked',
      'foreground',
      'manual',
      'no callback',
    ]) {
      test('another saved computer $action, suspended=$paused', () async {
        final route = await delivered();
        final target = w.host;
        await w.disconnect();
        await w.connect('https://other.demo.ts.net');
        final previous = w.host;
        await w.edit('保留主聊草稿');
        final key = w.draftKey;
        if (paused) await w.disconnect(pause: true);
        final serial = w.connection;
        var count = 0, visible = true;
        io.calls.clear();
        final ok = await w.openAlert(
          route,
          foreground: () => visible,
          confirmSwitch: action == 'no callback'
              ? null
              : (host) async {
                  expect(host, target);
                  expect(w.host, previous);
                  expect(w.connection, serial);
                  count++;
                  if (action == 'revoked') {
                    io.vault.remove('alerts:${route['scope']}');
                  }
                  if (action == 'foreground') visible = false;
                  if (action == 'manual') await w.disconnect();
                  return action != 'decline';
                },
        );
        expect(count, action == 'no callback' ? 0 : 1);
        expect(ok, action == 'accept');
        expect(w.host, ok ? target : previous);
        expect(io.vault['draft:$key'], '保留主聊草稿');
        if (ok) {
          expect(w.selected?.id, second);
          expect(io.calls.where((p) => p.contains('/$first/')), isEmpty);
        } else if (action != 'manual') {
          expect(w.connection, serial);
          expect(w.suspended, paused);
          expect(io.calls, isEmpty);
        }
        expect(io.writes, isEmpty);
      });
    }
  }
  for (final bad in [-1, 9007199254740992, '0', 2.5, null]) {
    test(
      'malformed local cursor $bad cannot prompt or change connections',
      () async {
        final route = await delivered();
        await w.disconnect();
        await w.connect('https://other.demo.ts.net');
        final serial = w.connection;
        io.vault['alerts:${route['scope']}'] = jsonEncode({
          'streamId': io.stream,
          'cursor': bad,
        });
        io.calls.clear();
        expect(
          await w.openAlert(
            route,
            confirmSwitch: (_) async => fail('invalid destination'),
          ),
          isFalse,
        );
        expect(io.calls, isEmpty);
        expect(w.connection, serial);
      },
    );
  }
  test('a tap cannot override a later manual selection', () async {
    final route = await delivered();
    io.paused = Completer();
    final opening = w.openAlert(route);
    await Future<void>.delayed(Duration.zero);
    await w.open(w.chats.last);
    io.paused!.complete();
    expect(await opening, isFalse);
    expect(w.selected?.id, w.chats.last.id);
  });
  test(
    'burst changes are coalesced and disabled server advances without posting',
    () async {
      await enable();
      io.enabled = false;
      io.inbox.add(io.alert(++io.cursor));
      for (var i = 0; i < 100; i++) {
        io.events.add(null);
      }
      await Future<void>.delayed(const Duration(milliseconds: 400));
      expect(io.reads, 2);
      expect(cursor(), 2);
      expect(w.alertStatus, contains('尚未开启'));
      expect(port.posted, isEmpty);
    },
  );
}
