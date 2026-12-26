import 'package:code_assistant/agent_capsule.dart';
import 'package:code_assistant/agent_notice.dart';
import 'package:code_assistant/tasks.dart';
import 'package:code_assistant/task_page.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'control_fixture.dart';
import 'fixture.dart';

void main() {
  late ValueNotifier<List<AgentNotice>> source;
  final chip = find.byKey(const ValueKey('agent-capsule'));
  const first = AgentNotice('1', '安装检查', 'a', 'completed');
  const second = AgentNotice('2', '回归验证', 'b', 'errored');
  const third = AgentNotice('3', '兼容性复查', 'c', 'completed');
  final taps = <String?>[];
  late int jump, body;
  setUp(() {
    jump = body = 0;
    taps.clear();
    source = ValueNotifier(const []);
  });

  Widget screen({
    bool reduced = false,
    int key = 0,
    double scale = 1,
    bool shortcut = true,
    bool enabled = true,
  }) => MaterialApp(
    home: Scaffold(
      body: MediaQuery(
        data: MediaQueryData(
          disableAnimations: reduced,
          textScaler: TextScaler.linear(scale),
        ),
        child: Column(
          children: [
            Expanded(
              child: Stack(
                children: [
                  Positioned.fill(
                    child: GestureDetector(
                      onTap: () => body++,
                      behavior: HitTestBehavior.opaque,
                      child: const Center(child: Text('原文')),
                    ),
                  ),
                  Positioned(
                    left: 8,
                    right: 14,
                    bottom: 5,
                    child: AgentDock(
                      key: ValueKey(key),
                      events: source,
                      canPresent: () => enabled,
                      open: taps.add,
                      shortcut: shortcut
                          ? IconButton(
                              tooltip: '回底',
                              onPressed: () => jump++,
                              icon: const Icon(Icons.arrow_downward),
                            )
                          : null,
                    ),
                  ),
                ],
              ),
            ),
            const TextField(),
          ],
        ),
      ),
    ),
  );
  testWidgets(
    'full dwell starts after entrance and the dock preserves editor, body and hit tests',
    (t) async {
      source.value = const [first];
      await t.pumpWidget(screen());
      expect(chip, findsNothing);
      await t.tap(find.byType(TextField));
      await t.pump();
      final original = t.getTopLeft(find.text('原文'));
      final editor = t.getTopLeft(find.byType(TextField));
      final back = t.getCenter(find.byTooltip('回底'));
      source.value = [first];
      await t.pump();
      await t.pump(const Duration(milliseconds: 241));
      expect(chip, findsOneWidget);
      expect(t.getTopLeft(find.text('原文')), original);
      expect(t.getTopLeft(find.byType(TextField)), editor);
      expect(t.testTextInput.isVisible, isTrue);
      expect(t.getCenter(find.byTooltip('回底')).dx, lessThan(back.dx));
      await t.tapAt(Offset(16, t.getCenter(chip).dy));
      expect(body, 1);
      await t.tap(find.byTooltip('回底'));
      expect(jump, 1);
      await t.pump(const Duration(milliseconds: 1999));
      expect(chip, findsOneWidget);
      await t.pump(const Duration(milliseconds: 1));
      await t.pump(const Duration(milliseconds: 179));
      expect(chip, findsOneWidget);
      await t.pump(const Duration(milliseconds: 2));
      await t.pump();
      expect(chip, findsNothing);
      expect(t.getCenter(find.byTooltip('回底')), back);
    },
  );
  testWidgets('second batch coalesces without stale timers or duplicate taps', (
    t,
  ) async {
    await t.pumpWidget(screen(reduced: true));
    source.value = [first];
    await t.pump(const Duration(milliseconds: 1300));
    source.value = [first, second];
    await t.pump();
    expect(find.bySemanticsLabel('1 个完成，1 个失败'), findsOneWidget);
    await t.pump(const Duration(milliseconds: 1999));
    expect(chip, findsOneWidget);
    source.value = [first, second];
    await t.pump(const Duration(milliseconds: 1));
    expect(chip, findsNothing);
    source.value = [third];
    await t.pump();
    await t.tap(chip);
    await t.pump();
    expect(taps, ['3']);
    expect(chip, findsNothing);
    source.value = [first, second];
    await t.pump();
    await t.tap(chip);
    await t.pump();
    expect(taps, ['3', null]);
    expect(body, 0);
  });
  testWidgets(
    'owner change, background, stale proof and empty batch retire all timers',
    (t) async {
      await t.pumpWidget(screen());
      source.value = [first];
      await t.pump();
      await t.pumpWidget(screen(key: 1));
      expect(chip, findsNothing);
      source.value = [second];
      await t.pump();
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await t.pump();
      expect(chip, findsNothing);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await t.pump();
      expect(chip, findsNothing);
      source.value = [first];
      await t.pump();
      source.value = const [];
      await t.pump();
      expect(chip, findsNothing);
      source.value = [third];
      await t.pump();
      await t.pumpWidget(screen(key: 1, enabled: false));
      expect(chip, findsNothing);
      await t.pumpWidget(const SizedBox.shrink());
      await t.pump(const Duration(seconds: 3));
      expect(taps, isEmpty);
      expect(t.takeException(), isNull);
    },
  );
  testWidgets(
    '320dp and large text keep both targets in screen during rapid replacement and exit',
    (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(320, 560);
      addTearDown(t.view.reset);
      await t.pumpWidget(screen(scale: 2));
      source.value = [first];
      await t.pump();
      await t.pump(const Duration(milliseconds: 90));
      source.value = [second];
      await t.pump();
      await t.pump(const Duration(milliseconds: 241));
      expect(
        t.getRect(chip).overlaps(t.getRect(find.byTooltip('回底'))),
        isFalse,
      );
      await t.pump(const Duration(milliseconds: 2001));
      await t.pump(const Duration(milliseconds: 80));
      source.value = [third];
      await t.pump();
      await t.pump(const Duration(milliseconds: 241));
      await t.tap(chip);
      await t.pump();
      expect(taps, ['3']);
      expect(t.takeException(), isNull);
    },
  );
  for (final id in [ControlFixture.child, 'lost', '']) {
    testWidgets(
      'notice selects only a verified member [$id] and performs no writes',
      (t) async {
        final io = ControlFixture(), w = Workbench(io);
        await w.connect(machine);
        await t.pumpWidget(
          MaterialApp(home: TaskPage(TaskReader(w), agentId: id)),
        );
        await t.pumpAndSettle();
        if (id == ControlFixture.child) {
          expect(find.text('任务输入'), findsOneWidget);
          expect(Uri.parse(io.calls.last).queryParameters['id'], id);
        } else {
          expect(find.text('任务输入'), findsNothing);
          expect(io.calls.any((path) => path.contains('&id=')), isFalse);
        }
        expect(io.writes, isEmpty);
        await t.pumpWidget(const SizedBox.shrink());
        w.dispose();
        await io.events.close();
      },
    );
  }
}
