import 'dart:async';
import 'package:flutter/services.dart' show PlatformException;
import 'package:code_assistant/transport.dart';
import 'package:code_assistant/timing.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter_test/flutter_test.dart';
import 'fixture.dart';
import 'park_fixture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  group('isolated private channel', () {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const channel = PrivateTransport.channel;
    final host = Uri.parse(machine).host;
    late PrivateTransport io;
    late List<String> calls, phases, reports;
    late bool wake;
    Completer<bool>? gate;
    setUp(() {
      io = PrivateTransport();
      wake = true;
      gate = null;
      calls = [];
      phases = [];
      reports = [];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        switch (call.method) {
          case 'load':
            return 'closed';
          case 'status':
            return phases.isEmpty ? 'ready:12345' : phases.removeAt(0);
          case 'read':
            return null;
          case 'wake':
            expect(call.arguments['host'], host);
            return gate == null ? wake : await gate!.future;
          case 'stop':
          case 'start':
          case 'login':
          case 'park':
            return true;
          default:
            fail(call.method);
        }
      });
    });
    tearDown(() async {
      WidgetsBindingState.foreground = true;
      await io.close();
      messenger.setMockMethodCallHandler(channel, null);
    });
    test(
      'automatic restoration never opens a browser when login is required',
      () async {
        phases.add('login');
        await expectLater(
          io.connect(host, reports.add, restoreOnly: true),
          throwsA(isA<PrivateFailure>()),
        );
        expect(calls, ['load', 'start', 'status']);
        expect(reports, isNot(contains('请在浏览器中授权后返回')));
      },
    );
    test(
      'a revision notification wakes but never authorizes the proxy',
      () async {
        final gate = Completer<bool>(), waiting = Completer<void>();
        messenger.setMockMethodCallHandler(channel, (call) async {
          calls.add(call.method);
          switch (call.method) {
            case 'load':
              return '1|closed';
            case 'start':
            case 'stop':
              return true;
            case 'status':
              return waiting.isCompleted ? '3|ready:12345' : '2|dialing';
            case 'waitNode':
              expect(call.arguments['revision'], 2);
              expect(call.arguments['millis'], inInclusiveRange(1, 1000));
              waiting.complete();
              return gate.future;
            case 'read':
              return null;
            default:
              fail(call.method);
          }
        });
        final launch = io.connect(host, reports.add);
        await waiting.future;
        expect(calls, isNot(contains('read')));
        gate.complete(true);
        await launch;
        expect(calls, [
          'load',
          'start',
          'status',
          'waitNode',
          'status',
          'read',
        ]);
      },
    );
    for (final code in ['route_offline', 'route_changed', 'private']) {
      test(
        'foreground node startup classifies only route failures: $code',
        () async {
          messenger.setMockMethodCallHandler(channel, (call) async {
            calls.add(call.method);
            if (call.method == 'load') return 'closed';
            if (call.method == 'stop') return true;
            if (call.method == 'start') throw PlatformException(code: code);
            fail(call.method);
          });
          await expectLater(
            io.connect(host, reports.add, restoreOnly: true),
            throwsA(
              predicate<Object>(
                (failure) =>
                    transientReadFailure(failure) == (code != 'private') &&
                    (code == 'private'
                        ? failure is PlatformException
                        : failure is PrivateFailure),
              ),
            ),
          );
          expect(calls, ['load', 'start']);
        },
      );
    }
    test('missing saved node fails without creating an identity', () async {
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        if (call.method == 'load') return 'closed';
        if (call.method == 'start') {
          expect(call.arguments['restoreOnly'], isTrue);
          return false;
        }
        if (call.method == 'stop') return true;
        fail(call.method);
      });
      await expectLater(
        io.connect(host, reports.add, restoreOnly: true),
        throwsA(isA<PrivateFailure>()),
      );
      expect(calls, ['load', 'start']);
    });
    Future<void> paused() async {
      await io.connect(host, reports.add);
      await io.park();
      expect(calls, ['load', 'start', 'status', 'read', 'park']);
      await expectLater(io.request('/api/auth'), throwsStateError);
      calls.clear();
      reports.clear();
    }

    test(
      'probe same host, discard old proxy and read credentials again',
      () async {
        await paused();
        phases.addAll(['parked', 'dialing', 'ready:56789']);
        await io.connect(host, reports.add);
        expect(calls, ['wake', 'status', 'status', 'status', 'read']);
        expect(reports, ['正在复核私网节点', '已复用私网节点', '正在核验电脑']);
        phases.add('ready:12345');
        await expectLater(io.request('/api/auth'), throwsStateError);
      },
    );
    for (final phase in [
      'missing',
      'offline',
      'timeout',
      'changed',
      'closed',
      'route refused',
    ]) {
      test('rebuild only before HTTP on $phase', () async {
        await paused();
        if (phase == 'route refused') {
          wake = false;
        } else {
          phases.add(phase);
        }
        bool? timeout;
        await io.connect(
          host,
          reports.add,
          onRebuild: (value) => timeout = value,
        );
        expect(timeout, phase == 'timeout');
        expect(
          io.probeFailure?.name,
          const ['missing', 'offline', 'timeout', 'changed'].contains(phase)
              ? phase
              : 'unavailable',
        );
        expect(calls, [
          'wake',
          if (wake) 'status',
          'stop',
          'load',
          'start',
          'status',
          'read',
        ]);
        expect(reports, contains('正在重新建立私网'));
      });
    }
    test('brief native pause during restore waits for the same node', () async {
      await paused();
      wake = false;
      phases.addAll(['parked', 'dialing', 'ready:24567']);
      await io.connect(host, reports.add, restoreOnly: true);
      expect(calls, [
        'wake',
        'stop',
        'load',
        'start',
        'status',
        'status',
        'status',
        'read',
      ]);
    });
    test('cancelling a paused start cannot attach a late proxy', () async {
      final seen = Completer<void>();
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        if (call.method == 'load') return 'closed';
        if (call.method == 'start' || call.method == 'stop') return true;
        if (call.method == 'status') {
          seen.complete();
          return 'parked';
        }
        fail(call.method);
      });
      final cancelled = expectLater(
        io.connect(host, reports.add, restoreOnly: true),
        throwsStateError,
      );
      await seen.future;
      await io.close();
      await cancelled;
      expect(calls, ['load', 'start', 'status', 'stop']);
    });
    test('a parked node cannot hold the foreground indefinitely', () async {
      phases.addAll(List.filled(60, 'parked'));
      await expectLater(
        io.connect(host, reports.add, restoreOnly: true),
        throwsA(
          isA<PrivateFailure>().having((e) => e.retryable, 'retryable', isTrue),
        ),
      );
      expect(calls.where((method) => method == 'start'), hasLength(1));
      expect(calls, isNot(contains('read')));
      expect(calls, isNot(contains('login')));
    });
    test('second failure ends attempt', () async {
      await paused();
      phases.addAll(['offline', 'missing']);
      await expectLater(
        io.connect(host, reports.add),
        throwsA(isA<PrivateFailure>()),
      );
      expect(calls.where((s) => s == 'start'), hasLength(1));
      expect(calls, isNot(contains('read')));
    });
    test('deadline bounds a stalled probe', () async {
      await paused();
      phases.addAll(List.filled(50, 'dialing'));
      final watch = Stopwatch()..start();
      final pending = io.connect(host, reports.add);
      while (!calls.contains('stop') && watch.elapsedMilliseconds < 5000) {
        await Future<void>.delayed(const Duration(milliseconds: 40));
      }
      phases.clear();
      await pending;
      expect(watch.elapsedMilliseconds, inInclusiveRange(3500, 6000));
      expect(calls.where((s) => s == 'start'), hasLength(1));
    });
    test('cancel during wake never rebuilds or accepts late result', () async {
      await paused();
      gate = Completer<bool>();
      final pending = io.connect(host, reports.add);
      await Future<void>.delayed(Duration.zero);
      await io.close();
      gate!.complete(false);
      await expectLater(pending, throwsStateError);
      expect(calls, ['wake', 'stop']);
    });
    test('new computer never wakes old identity', () async {
      await paused();
      await io.connect('another.demo.ts.net', reports.add);
      expect(calls, ['stop', 'load', 'start', 'status', 'read']);
    });
    test('active disconnect clears retention', () async {
      await paused();
      await io.close();
      await io.connect(host, reports.add);
      expect(calls, ['stop', 'load', 'start', 'status', 'read']);
    });
    test('browser pause waits without relaunch or business calls', () async {
      phases.addAll(['login', 'parked', 'dialing']);
      await io.connect(host, reports.add);
      expect(calls, [
        'load',
        'start',
        'status',
        'login',
        'status',
        'status',
        'status',
        'read',
      ]);
    });
    for (final cancel in [false, true]) {
      testWidgets('hidden browser sleeps until return or cancel=$cancel', (
        t,
      ) async {
        phases.add('login');
        final pending = io.connect(host, reports.add);
        await t.pump();
        expect(calls.last, 'login');
        expect(io.suspendAuthorization(), isTrue);
        WidgetsBindingState.foreground = false;
        final before = calls.length;
        await t.pump(const Duration(minutes: 1));
        await t.pump(const Duration(seconds: 2));
        expect(calls, hasLength(before));
        if (cancel) {
          final check = expectLater(pending, throwsStateError);
          await io.close();
          await check;
          expect(calls.last, 'stop');
          expect(calls, isNot(contains('read')));
        } else {
          WidgetsBindingState.foreground = true;
          io.resumeAuthorization();
          await t.pump();
          await pending;
          expect(calls.skip(before), ['status', 'read']);
        }
        expect(io.suspendAuthorization(), isFalse);
      });
    }

    test('late native park cannot revive the detached node', () async {
      await io.connect(host, reports.add);
      calls.clear();
      final reply = Completer<bool>(), parking = Completer<void>();
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        if (call.method == 'park') {
          parking.complete();
          return reply.future;
        }
        return switch (call.method) {
          'load' => 'closed',
          'start' || 'stop' => true,
          'status' => 'ready:12345',
          'read' => null,
          _ => fail(call.method),
        };
      });
      final pending = io.park();
      await parking.future;
      await io.close();
      reply.complete(true);
      await pending;
      await io.connect(host, reports.add);
      expect(calls, ['park', 'stop', 'load', 'start', 'status', 'read']);
    });

    test('a detached channel cannot retain a parked handle', () async {
      await paused();
      WidgetsBindingState.foreground = false;
      messenger.setMockMethodCallHandler(channel, null);
      await io.close();
      await io.park();
      WidgetsBindingState.foreground = true;
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        return switch (call.method) {
          'load' => 'closed',
          'start' || 'stop' => true,
          'status' => 'ready:12345',
          'read' => null,
          _ => fail(call.method),
        };
      });
      await io.connect(host, reports.add);
      expect(calls, ['load', 'start', 'status', 'read']);
    });
    test('invalid port fails before cookie access', () async {
      await paused();
      phases.add('ready:443');
      await expectLater(io.connect(host, reports.add), throwsStateError);
      expect(calls, ['wake', 'status']);
    });
    test('no private details in failure text', () {
      for (final phase in [
        'storage',
        'timeout',
        'missing',
        'offline',
        'changed',
        'https://login.tailscale.com/sensitive',
      ]) {
        expect(
          PrivateFailure.fromPhase(phase).reason,
          isNot(contains('https')),
        );
      }
    });
  });
  group('workbench resume', () {
    late ParkFixture io;
    late Workbench w;
    setUp(() async {
      io = ParkFixture();
      w = Workbench(io);
      await w.connect(machine);
      await w.edit('未发送');
      io.calls.clear();
    });
    tearDown(() async {
      w.dispose();
      await io.events.close();
    });
    for (final alreadyHidden in [true, false]) {
      test(
        'detach discards node but keeps the same document hidden=$alreadyHidden',
        () async {
          final stops = io.stops;
          if (alreadyHidden) w.hideWindow();
          final previous = w.launchReading;
          w.hideWindow(detached: true);
          expect(w.suspended, isTrue);
          expect(io.stops, stops + 1);
          expect(w.canSubmit, isFalse);
          expect(w.connected, isFalse);
          if (alreadyHidden) expect(w.launchReading, same(previous));
          expect(w.launchReading?.input, '未发送');
          expect(w.showWindow(), isTrue);
          await w.resumeSession();
          expect(io.wakes, 0);
          expect(w.draft, '未发送');
          expect(w.view?.chat.id, first);
          expect(io.writes, isEmpty);
        },
      );
    }

    test(
      'display text cannot exempt an ordinary dial from suspension',
      () async {
        await w.disconnect();
        w.phase = '浏览器已关闭，正在启动私网';
        w.hideWindow();
        expect(w.phase, isEmpty);
        expect(io.parks, 1);
      },
    );

    test('duplicate pause and fast resume wait for withdrawal', () async {
      io.delay = Completer<void>();
      final pause = w.disconnect(pause: true);
      await w.disconnect(pause: true);
      w.suspended = false;
      final resume = w.connect(machine, resuming: true);
      await Future<void>.delayed(Duration.zero);
      expect(io.calls, isEmpty);
      io.delay!.complete();
      await Future.wait([pause, resume]);
      expect((io.parks, io.wakes, io.stops), (1, 1, 1));
      expect(w.draft, '未发送');
      expect(io.writes, isEmpty);
      expect(io.calls.first, '/api/auth');
      expect(
        w.timing.events.map((e) => e.stage),
        containsAllInOrder([
          Stage.resume,
          Stage.probe,
          Stage.reused,
          Stage.authenticated,
        ]),
      );
    });
    test('cancellation while waiting for park does not restore', () async {
      io.delay = Completer<void>();
      final pause = w.disconnect(pause: true);
      w.suspended = false;
      final resume = w.connect(machine, resuming: true);
      await w.disconnect();
      io.delay!.complete();
      await Future.wait([pause, resume]);
      expect(w.connected, isFalse);
      expect(io.calls, isEmpty);
      expect(io.wakes, 0);
    });
    test('picker verifies original identity again', () async {
      w.picking = true;
      w.pausePicker();
      await w.resumePicker();
      expect((io.parks, io.wakes, io.stops), (1, 1, 1));
      expect(io.calls.first, '/api/auth');
      expect(io.writes, isEmpty);
      expect(w.draft, '未发送');
    });
    test('reauthentication failure does not trigger another connect', () async {
      await w.disconnect(pause: true);
      io.offline = true;
      w.suspended = false;
      await w.connect(machine, resuming: true);
      expect(w.connected, isFalse);
      expect(io.wakes, 1);
      expect(io.calls, ['/api/auth']);
      expect(io.writes, isEmpty);
    });
    test('changed identity cannot inherit editor', () async {
      await w.disconnect(pause: true);
      io.account = 'c' * 64;
      w.suspended = false;
      await w.connect(machine, resuming: true);
      expect(w.draft, isEmpty);
      expect(w.view, isNull);
      expect(w.error, contains('会话身份已变化'));
      await w.open(w.chats.first);
      expect(w.view?.account, io.account);
      expect(w.draft, isEmpty);
      expect(io.writes, isEmpty);
    });
  });
}
