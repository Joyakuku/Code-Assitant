import 'dart:async';
import 'package:code_assistant/composer.dart';
import 'package:code_assistant/gateway.dart';
import 'package:code_assistant/main.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'control_fixture.dart';
import 'fixture.dart';

void main() {
  late ControlFixture io;
  late Workbench w;
  setUp(() async {
    io = ControlFixture();
    w = Workbench(io);
    await w.connect(machine);
    expect(w.view, isNotNull);
  });
  tearDown(() async {
    w.dispose();
    await io.events.close();
  });
  test(
    'skills paginate, search, persist in the original draft and revalidate at send',
    () async {
      for (final entry in w.api.entries.take(2)) {
        await w.choose(entry);
        final s = w.view!, t = w.generation;
        final page = await w.skills(s, t, []);
        expect(page.items, hasLength(20));
        final next = await w.skills(s, t, [page.items.first.id], offset: 20);
        expect(next.items, hasLength(3));
        expect(next.selected.single.name, '代码审查');
        final search = await w.skills(s, t, [], query: '测试用例');
        expect(search.items.single.name, '测试用例');
        final selected = [page.items.first, next.items.last];
        await w.configure(s, t, Composition(mode: 'plan', selected: selected));
        await w.edit('检查改动');
        await w.open(w.chats[1]);
        expect(w.composition.skills, isEmpty);
        await w.open(w.chats.first);
        await w.reconnect();
        expect(w.composition.skills, hasLength(2));
        await w.act(w.view!, 'send');
        expect(io.bodies.last['skills'], selected.map((e) => e.id).toList());
        expect(io.bodies.last['workMode'], 'plan');
        expect(w.composition.skills, isEmpty);
        await w.reconnect();
        expect(w.composition.skills, isEmpty);
      }
    },
  );
  test(
    'cache, removed skills and plan revocation cannot silently alter delivery',
    () async {
      final s = w.view!;
      await w.configure(
        s,
        w.generation,
        Composition(mode: 'plan', selected: [Skill.parse(io.catalog.first)]),
      );
      await w.edit('hello');
      io.cached = true;
      await w.act(s, 'send');
      io.cached = false;
      io.stale = true;
      await w.act(s, 'send');
      io.stale = false;
      io.planEnabled = false;
      await w.act(s, 'send');
      expect(io.writes, isEmpty);
      expect(w.canSubmit, isFalse);
      expect(w.draft, 'hello');
    },
  );
  test(
    'duplicate / excess skills and malformed catalog pages fail closed',
    () async {
      final first = Skill.parse(io.catalog.first);
      expect(() => Composition(selected: [first, first]), throwsStateError);
      expect(
        () => Composition(selected: io.catalog.take(9).map(Skill.parse)),
        throwsStateError,
      );
      await expectLater(
        w.skills(w.view!, w.generation, [], offset: 1),
        throwsStateError,
      );
      io.catalog[1] = io.catalog.first;
      await expectLater(w.skills(w.view!, w.generation, []), throwsStateError);
    },
  );
  test('catalog responses from an earlier chat are discarded', () async {
    io.catalogBarrier = Completer<void>();
    final f = w.skills(w.view!, w.generation, []);
    await Future<void>.delayed(Duration.zero);
    await w.open(w.chats[1]);
    io.catalogBarrier!.complete();
    await expectLater(f, throwsStateError);
  });
  test(
    'Linux permission requires live runtime, available preset and explicit confirmation',
    () async {
      final s = w.view!;
      expect(
        (await w.permissions(s, w.generation)).allows('auto-review'),
        isTrue,
      );
      io.denied = true;
      await w.act(s, 'permissions', {'preset': 'auto-review'});
      await w.act(s, 'permissions', {'preset': 'full-access'});
      await w.act(s, 'permissions', {'preset': 'ask'});
      expect(io.writes, isEmpty);
      await w.act(s, 'permissions', {
        'preset': 'full-access',
        'confirmed': true,
      });
      expect(io.bodies.single, {
        'preset': 'full-access',
        'confirmed': true,
        'expectedRuntime': 'desktop',
      });
      expect(w.pending, isEmpty);
      io.runtime = 'cli';
      await w.act(w.view!, 'permissions', {'preset': 'ask'});
      expect(io.writes, hasLength(1));
    },
  );
  test(
    'verified local CLI permissions track policy, runtime and withdrawal',
    () async {
      io.linuxChecks = false;
      io.cliChecks = true;
      await w.refresh();
      expect(w.view!.canPermissions, isFalse);
      io.runtime = 'cli';
      await w.open(w.chats.first);
      final original = w.view!;
      expect(original.canPermissions, isTrue);
      io.denied = true;
      await w.act(original, 'permissions', {'preset': 'auto-review'});
      await w.act(original, 'permissions', {'preset': 'full-access'});
      expect(io.writes, isEmpty);
      io.cliChecks = false;
      await w.act(original, 'permissions', {
        'preset': 'full-access',
        'confirmed': true,
      });
      expect(io.writes, isEmpty);
      await w.refresh();
      expect(w.view!.canPermissions, isFalse);
      io.cliChecks = true;
      await w.refresh();
      final live = w.view!;
      expect(live.canPermissions, isTrue);
      await w.act(live, 'permissions', {
        'preset': 'full-access',
        'confirmed': true,
      });
      expect(io.bodies.single, {
        'preset': 'full-access',
        'confirmed': true,
        'expectedRuntime': 'cli',
      });
    },
  );
  test('permission unconfirmed receipt retains lock across restart', () async {
    io.wrong = true;
    await w.act(w.view!, 'permissions', {'preset': 'auto-review'});
    await w.reconnect();
    expect(w.pending, isNotEmpty);
    await w.act(w.view!, 'permissions', {'preset': 'ask'});
    expect(io.writes, hasLength(1));
  });
  test(
    'goal lifecycle and compact respect composer version and account',
    () async {
      await w.edit('原草稿');
      for (final action in [
        'create',
        'pause',
        'edit',
        'resume',
        'cancel',
        'compact',
      ]) {
        final s = w.view!;
        expect(s.commands, contains(action));
        await w.act(s, 'composer-action', {
          'action': action,
          if (['create', 'edit'].contains(action)) 'objective': '目标 $action',
        });
        expect(io.bodies.last['action'], action);
        expect(io.bodies.last['version'], io.commandVersion);
        expect(io.bodies.last['account'], io.account);
        expect(w.pending, isEmpty);
      }
      expect(w.draft, '原草稿');
      expect(io.writes, hasLength(6));
      io.commandVersion = 'b' * 24;
      await w.act(w.view!, 'composer-action', {'action': 'compact'});
      expect(io.writes, hasLength(6));
    },
  );
  test(
    'goal state gates, invalid input and lost receipt never replay',
    () async {
      for (final op in [
        'cancel',
        'pause',
        'edit',
        'resume',
        'create',
        'unknown',
      ]) {
        await w.act(w.view!, 'composer-action', {'action': op});
      }
      expect(io.writes, isEmpty);
      io.wrong = true;
      await w.act(w.view!, 'composer-action', {'action': 'compact'});
      await w.reconnect();
      await w.act(w.view!, 'composer-action', {'action': 'compact'});
      expect(w.pending, isNotEmpty);
      expect(io.writes, hasLength(1));
    },
  );
  test('remote and DeepSeek cannot select local-only settings', () async {
    for (final entry in w.api.entries.skip(1)) {
      await w.choose(entry);
      final s = w.view!;
      expect(s.canPermissions, isFalse);
      expect(s.commands, isEmpty);
      await w.act(s, 'permissions', {'preset': 'auto-review'});
      await w.act(s, 'composer-action', {'action': 'compact'});
      if (s.deep) expect(s.supportsSkills || s.supportsPlan, isFalse);
    }
    expect(io.writes, isEmpty);
  });
  test(
    'proposal revision and explicit implementation are versioned and distinct',
    () async {
      io.proposal = '修复竞态';
      io.mode = 'plan';
      await w.refresh();
      final s = w.view!, card = s.cards.single;
      expect(card['method'], planMethod);
      Future<void> reply(Map<String, dynamic> value) => w.act(s, 'respond', {
        'version': card['version'],
        'requestId': card['id'],
        'response': value,
      });
      await reply({'decision': 'accept'});
      await reply({'action': 'revise', 'text': '  '});
      expect(io.writes, isEmpty);
      await reply({'action': 'revise', 'text': '补充验证步骤'});
      expect(io.bodies.single['response']['text'], '补充验证步骤');
      io.proposal = '另一计划';
      await reply({'action': 'implement'});
      expect(io.writes, hasLength(1));
      expect(
        validPlanResponse({'action': 'implement', 'planContent': '调整后的计划'}),
        isTrue,
      );
    },
  );

  testWidgets('select skills and plan from the mobile composer', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 780);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final store = ProviderContainer(
      overrides: [transportProvider.overrideWithValue(io)],
    );
    addTearDown(store.dispose);
    final app = store.read(workbenchProvider);
    await app.connect(machine);
    await tester.pumpWidget(
      UncontrolledProviderScope(container: store, child: const AssistantApp()),
    );
    await tester.pumpAndSettle();
    Future<void> tap(Finder f) async {
      await tester.tap(f);
      await tester.pumpAndSettle();
    }

    final tools = find.byTooltip('对话工具');
    for (final control in [
      tools,
      find.byTooltip('发送'),
      find.byTooltip('搜索对话内容'),
    ]) {
      // IconButton's padded hit target surrounds the painted tooltip child.
      final button = find.ancestor(
        of: control,
        matching: find.byType(IconButton),
      );
      expect(
        tester.getSize(button).shortestSide,
        greaterThanOrEqualTo(48),
        reason: control.toString(),
      );
    }
    expect(find.byTooltip('添加附件'), findsNothing);
    expect(tester.widget<Icon>(find.byIcon(Icons.add_rounded)).size, 22);
    io.permission = 'full-access';
    await app.refresh();
    await tester.pumpAndSettle();
    expect(find.text('完全访问'), findsOneWidget);
    await tap(find.text('完全访问'));
    expect(find.text('对话权限'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    io.permission = 'ask';
    await app.refresh();
    await tester.pumpAndSettle();
    expect(find.text('完全访问'), findsNothing);
    await tap(tools);
    await tap(find.text('工作模式 · 默认'));
    await tap(find.text('计划模式'));
    expect(app.composition.plan(app.view!), isTrue);
    await tap(find.byTooltip('对话工具'));
    await tap(find.text('选择技能'));
    await tap(find.text('代码审查'));
    await tap(find.text('完成'));
    expect(find.widgetWithText(InputChip, '代码审查'), findsOneWidget);
    await tester.enterText(find.byType(TextField).last, '生成测试');
    await tester.pumpAndSettle();
    await tap(find.byTooltip('发送'));
    expect(io.bodies.last['skills'], [io.catalog.first['id']]);
    expect(io.bodies.last['workMode'], 'plan');
    expect(tester.takeException(), isNull);
    await app.disconnect();
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
