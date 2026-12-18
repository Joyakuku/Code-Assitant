import 'package:code_assistant/main.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'fixture.dart';

void main() {
  testWidgets('large type, phone drawer, background and foreground', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 780);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final io = Fixture();
    final store = ProviderContainer(
      overrides: [transportProvider.overrideWithValue(io)],
    );
    addTearDown(store.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(container: store, child: const AssistantApp()),
    );
    final w = store.read(workbenchProvider);
    await w.connect(machine);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await w.edit('保留输入');
    await tester.pumpAndSettle();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pumpAndSettle();
    expect(w.connected, isFalse);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(w.connected, isTrue);
    expect(w.draft, '保留输入');
    tester.view.physicalSize = const Size(844, 390);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byTooltip('对话列表'), findsOneWidget);
    expect(w.draft, '保留输入');
    await w.disconnect();
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
