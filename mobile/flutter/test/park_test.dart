import 'dart:async';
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
        phases.addAll(['dialing', 'ready:56789']);
        await io.connect(host, reports.add);
        expect(calls, ['wake', 'status', 'status', 'read']);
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
        await io.connect(host, reports.add);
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
