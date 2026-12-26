import 'dart:async';
import 'package:code_assistant/application_status.dart';
import 'package:code_assistant/sidebar.dart';
import 'package:code_assistant/settings_page.dart';
import 'package:code_assistant/transport.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'fixture.dart';

class AppFixture extends Fixture {
  Json? replacement;
  bool changed = false;
  Completer<void>? holdApps;
  @override
  Future<Json> request(String path, [Json? body]) async {
    final data = await super.request(path, body);
    if (path == '/api/clients') {
      await holdApps?.future;
      return replacement ?? data;
    }
    if (path == '/api/auth' && changed) {
      obj(data['sessionSync'])['identity'] = 'changed';
    }
    return data;
  }
}

void main() {
  test('only local desktop shows vetted Windows setup steps', () {
    String detail(Json fields) => ApplicationStatus.parse({
      'clients': [
        {
          'id': 'codex',
          'enabled': true,
          'connected': true,
          'entries': [
            {
              'id': 'desktop',
              'enabled': true,
              'connected': false,
              'setupStatus': 'needs-initialization',
              ...fields,
            },
          ],
        },
      ],
    }).single.detail;
    for (final fields in [
      {'setupIssue': 'windows-native-bundle'},
      {'reason': '请使用已编译的网关 App 初始化 Windows 原生连接'},
    ]) {
      expect(detail(fields), contains('Windows 原生包'));
    }
    expect(detail({'reason': 'secret path'}), isNot(contains('secret')));
    expect(
      detail({'connected': true, 'setupIssue': 'windows-native-bundle'}),
      '已连接',
    );
    expect(
      detail({
        'connectionState': 'connecting',
        'setupIssue': 'windows-native-bundle',
      }),
      '连接中',
    );
  });

  Json base = {'id': 'deepseek', 'name': 'DeepSeek', 'enabled': true};
  test(
    'failed desktop DSH setup provides local guidance without exposing gateway reasons',
    () {
      final data = ApplicationStatus.parse({
        'clients': [
          {
            ...base,
            'enabled': false,
            'setupStatus': 'failed',
            'reason': 'private',
          },
        ],
      });
      expect(data.single.detail, contains('连接 DSH'));
      expect(data.single.detail, isNot(contains('private')));
    },
  );
  for (final (fields, label) in <(Json, String)>[
    ({'enabled': false, 'pipeReady': true}, '未启用'),
    ({'setupStatus': 'recovery-required', 'connected': true}, '需要恢复连接'),
    ({'setupStatus': 'history-only', 'connected': true}, '仅可读取本机历史'),
    ({'pipeReady': true}, '已连接'),
    ({'setupStatus': 'session-access'}, '已连接'),
    ({'connectionState': 'starting'}, '连接中'),
    ({'connectionState': 'error'}, '连接失败'),
    ({'setupStatus': 'failed'}, '连接失败'),
    ({'connectionState': 'timeout'}, '连接超时'),
    ({'setupStatus': 'needs-initialization'}, '需要初始化连接'),
    ({'setupStatus': 'needs-permission'}, '等待授权'),
    ({'connected': false}, '已启用，尚未连接'),
    ({}, '连接状态待核对'),
  ]) {
    test('status $fields', () {
      expect(
        ApplicationStatus.parse({
          'clients': [
            {...base, ...fields},
          ],
        }).single.detail,
        label,
      );
    });
  }
  for (final (key, data) in <String, Json>{
    'pending': {
      'pending': true,
      'clients': [base],
    },
    'incomplete': {
      'instanceError': 'private',
      'clients': [base],
    },
    'stale': {
      'refreshError': 'failed',
      'clients': [base],
    },
    'missing': {},
    'duplicate': {
      'clients': [base, base],
    },
    'oversized': {'clients': List.filled(129, base)},
    'malformed': {
      'clients': [null],
    },
    'wrong status': {
      'clients': [
        {...base, 'enabled': 1},
      ],
    },
    'unexpected child': {
      'clients': [
        {
          'id': 'codex',
          'entries': [base],
        },
      ],
    },
    'same instance twice': {
      'clients': [
        {
          'id': 'codex',
          'entries': [
            {...base, 'id': cli},
          ],
        },
        {...base, 'id': cli},
      ],
    },
  }.entries.map((e) => (e.key, e.value))) {
    test(
      'refuse $key',
      () => expect(() => ApplicationStatus.parse(data), throwsStateError),
    );
  }
  test(
    'nested desktop, named entries, redacted labels and ignored families',
    () {
      final data = ApplicationStatus.parse({
        'clients': [
          {
            'id': 'codex',
            'entries': [
              {'id': 'desktop', 'enabled': true, 'name': '不安全\n名称'},
              {'id': cli, 'enabled': false, 'name': 'CLI', 'reason': '敏感内容'},
              {'id': 'wsl:${'1' * 32}', 'kind': 'wsl-cli', 'enabled': true},
            ],
          },
          {'id': 'claude', 'enabled': true},
          {...base, 'id': 'deepseek:${'a' * 32}'},
        ],
      });
      expect(data.map((r) => r.name), [
        'Codex',
        'CLI',
        'WSL Codex · 11111111',
        'DeepSeek',
      ]);
      expect(data[1].detail, '未启用');
      expect(data[3].deep, isTrue);
    },
  );
  group('live projection', () {
    late Workbench w;
    late AppFixture io;
    setUp(() async {
      io = AppFixture();
      w = Workbench(io);
      await w.connect(machine);
      await w.edit('原草稿');
      io.calls.clear();
    });
    tearDown(() async {
      w.dispose();
      await io.events.close();
    });
    testWidgets(
      'switching through sidebar buttons keeps drafts with their original application',
      (t) async {
        t.view.physicalSize = const Size(360, 780);
        t.view.devicePixelRatio = 1;
        addTearDown(t.view.reset);
        await t.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ListenableBuilder(
                listenable: w,
                builder: (_, _) => Sidebar(w, false, key: ValueKey(w.entry)),
              ),
            ),
          ),
        );
        await t.pumpAndSettle();
        for (final name in ['DeepSeek', 'Codex']) {
          expect(find.text('切换应用'), findsNothing);
          final button = find.byKey(
            ValueKey('application-${name.toLowerCase()}'),
          );
          await t.ensureVisible(button);
          await t.pumpAndSettle();
          await t.tap(button);
          await t.pumpAndSettle();
          expect(w.entry?.deep, name == 'DeepSeek');
          expect(w.draft, name == 'Codex' ? '原草稿' : '');
          expect(io.writes, isEmpty);
        }
        await t.pumpWidget(const SizedBox());
        await w.disconnect();
      },
    );
    test(
      'manual refresh discovers newly enabled DSH without replacing the editor',
      () async {
        final active = w.entry, chat = w.selected;
        w.api.entries = [active!];
        await w.requestDirectory(refreshApps: true);
        expect(w.visibleEntries.map((e) => e.id), contains('deepseek'));
        expect(w.entry, same(active));
        expect(w.selected, same(chat));
        expect(w.draft, '原草稿');
        expect(io.writes, isEmpty);
      },
    );
    testWidgets(
      'a single application still exposes management and the inactive DSH reason',
      (t) async {
        t.view.physicalSize = const Size(360, 780);
        t.view.devicePixelRatio = 1;
        addTearDown(t.view.reset);
        w.api.entries = [w.entry!];
        io.replacement = {
          'clients': [
            {'id': 'codex', 'enabled': true, 'connected': true},
            {...base, 'name': 'DSH', 'enabled': false, 'setupStatus': 'failed'},
          ],
        };
        await t.pumpWidget(
          MaterialApp(home: Scaffold(body: Sidebar(w, false))),
        );
        await t.pumpAndSettle();
        await t.tap(find.byTooltip('设置'));
        await t.pumpAndSettle();
        await t.tap(find.text('应用管理'));
        await t.pumpAndSettle();
        expect(find.textContaining('连接 DSH'), findsOneWidget);
        expect(w.visibleEntries.map((e) => e.id), ['codex']);
        expect(w.draft, '原草稿');
        expect(io.writes, isEmpty);
        await t.pumpWidget(const SizedBox());
      },
    );
    test(
      'refresh checks the account twice and keeps actual navigation',
      () async {
        final entries = w.api.entries, selected = w.selected, view = w.view;
        final result = await ApplicationStatus.read(
          w,
          w.connection,
          () => true,
        );
        expect(io.calls, ['/api/auth', '/api/clients', '/api/auth']);
        expect(io.writes, isEmpty);
        expect(result.map((r) => r.detail), ['已连接', '连接中', '仅可读取本机历史']);
        expect(w.api.entries, same(entries));
        expect(w.selected, same(selected));
        expect(w.view, same(view));
        expect(w.draft, '原草稿');
      },
    );
    for (final why in ['hidden', 'identity', 'disconnect', 'pause']) {
      test('drop late reply on $why', () async {
        io.holdApps = Completer<void>();
        bool visible = true;
        final task = ApplicationStatus.read(w, w.connection, () => visible);
        await Future<void>.delayed(Duration.zero);
        expect(io.calls.last, '/api/clients');
        switch (why) {
          case 'hidden':
            visible = false;
          case 'identity':
            io.changed = true;
          case 'disconnect':
            await w.disconnect();
          case 'pause':
            await w.disconnect(pause: true);
        }
        io.holdApps!.complete();
        await expectLater(task, throwsStateError);
        expect(io.writes, isEmpty);
      });
    }
    testWidgets(
      'large phone text, retry and hidden instance without changing current chat',
      (t) async {
        t.view.physicalSize = const Size(360, 780);
        t.view.devicePixelRatio = 1;
        addTearDown(t.view.reset);
        t.platformDispatcher.textScaleFactorTestValue = 2;
        addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
        await t.pumpWidget(MaterialApp(home: SettingsPage(w, w.connection)));
        await t.pumpAndSettle();
        Future<void> tap(Finder f) async {
          await t.ensureVisible(f);
          await t.pumpAndSettle();
          await t.tap(f);
          await t.pumpAndSettle();
        }

        io.replacement = {'instanceError': 'private'};
        await tap(find.text('应用管理'));
        expect(find.text('应用列表不完整，请刷新'), findsOneWidget);
        io.replacement = null;
        await tap(find.text('刷新接入状态'));
        expect(find.text('正在使用 · 已连接'), findsOneWidget);
        await tap(find.widgetWithText(SwitchListTile, 'Codex CLI'));
        expect(w.preferences.hidden, contains(cli));
        expect(w.selected?.id, first);
        expect(w.draft, '原草稿');
        expect(io.writes, isEmpty);
        expect(t.takeException(), isNull);
      },
    );
  });
}
