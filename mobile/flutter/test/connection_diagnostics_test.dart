import 'package:code_assistant/connection_diagnostics.dart';
import 'package:code_assistant/timing.dart';
import 'package:code_assistant/timing_page.dart' show TimingPage;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'diagnostic uses one bounded operation and never interpolates previous success',
    () {
      final log = TimingLog();
      final earlier = log.start(Stage.resume)
        ..call(Stage.identity)
        ..call(Stage.displayed);
      final current = log.start(Stage.resume)..call(Stage.displayed);
      earlier(Stage.onlineFrame);
      log.start(Stage.older)(Stage.history);
      log.alert({'trace': 'feedfacebadc0ffe', 'kind': 'completion'}, '已提交系统');
      final sample = ConnectionReport(log);
      expect(sample.resumeStatus, '待核对');
      expect(sample.phases['原文可读'], isNotNull);
      expect(sample.phases['身份已确认'], isNull);
      expect(sample.phases['内容已同步'], isNull);
      expect(sample.historyStatus, '已加载');
      expect(sample.summary, isNot(contains('feedfacebadc0ffe')));
      expect(sample.summary, isNot(contains('已提交系统')));
      current(Stage.failed);
      expect(ConnectionReport(log).resumeStatus, '未成功');
      for (var i = 0; i < 97; i++) {
        log.start(Stage.older);
      }
      current(Stage.onlineFrame);
      expect(ConnectionReport(log).resumeStatus, '未记录');
      log.clear();
      earlier(Stage.historyReady);
      expect(ConnectionReport(log).historyStatus, '未记录');
    },
  );

  testWidgets(
    'diagnostics on narrow screen copy only phases, clipboard failure stays readable',
    (t) async {
      t.view.physicalSize = const Size(320, 760);
      t.view.devicePixelRatio = 1;
      t.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(t.view.reset);
      addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
      final log = TimingLog();
      log.start(Stage.resume)
        ..call(Stage.identity)
        ..call(Stage.displayed)
        ..call(Stage.onlineFrame);
      log.start(Stage.older)(Stage.cancelled);
      var denied = false;
      String? copied;
      final messenger = t.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          if (denied) throw PlatformException(code: 'denied');
          copied = (call.arguments as Map)['text'];
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      await t.pumpWidget(
        MaterialApp(home: Scaffold(body: ConnectionDiagnosticTile(log))),
      );
      await t.tap(find.text('连接诊断'));
      await t.pumpAndSettle();
      expect(find.text('上次连接已恢复'), findsOneWidget);
      final copy = find.text('复制脱敏摘要');
      await t.ensureVisible(copy);
      await t.pumpAndSettle();
      await t.tap(copy);
      await t.pumpAndSettle();
      expect(copied, ConnectionReport(log).summary);
      await t.pump(const Duration(seconds: 5));
      await t.pumpAndSettle();
      denied = true;
      await t.tap(copy);
      await t.pumpAndSettle();
      expect(find.byType(SelectableText), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets('alert journal and network details have independent tabs', (
    t,
  ) async {
    final log = TimingLog();
    log.alert({'kind': 'completion'}, '投递未确认');
    await t.pumpWidget(MaterialApp(home: TimingPage(log, details: true)));
    expect(find.textContaining('投递未确认'), findsNothing);
    await t.tap(find.text('任务提醒记录'));
    await t.pumpAndSettle();
    expect(find.textContaining('投递未确认'), findsOneWidget);
    await t.tap(find.text('网络诊断'));
    await t.pumpAndSettle();
    expect(find.textContaining('投递未确认'), findsNothing);
    expect(find.text('详细'), findsOneWidget);
    await t.tap(find.byTooltip('清除耗时'));
    await t.pumpAndSettle();
    await t.tap(find.text('任务提醒记录'));
    await t.pumpAndSettle();
    expect(find.text('暂无任务提醒记录'), findsOneWidget);
  });
}
