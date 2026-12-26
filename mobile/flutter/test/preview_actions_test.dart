import 'package:code_assistant/reading_preview.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final diagram in [false, true]) {
    testWidgets(
      'preview $diagram keeps the exact source, isolates retry and closes on background',
      (tester) async {
        final kind = diagram ? 'mermaid' : 'math';
        final text = diagram
            ? 'flowchart LR\n  A[草稿📱] --> B[核对]'
            : '  T_{read} + T_{sync}  ';
        final messenger = tester.binding.defaultBinaryMessenger;
        var creates = 0;
        String? copied;
        messenger.setMockMethodCallHandler(SystemChannels.platform_views, (
          call,
        ) async {
          if (call.method == 'create') {
            expect(call.arguments['viewType'], 'code_assistant/reading');
            return ++creates;
          }
          if (call.method == 'resize') {
            return {
              'width': call.arguments['width'],
              'height': call.arguments['height'],
            };
          }
          return null;
        });
        messenger.setMockMethodCallHandler(SystemChannels.platform, (
          call,
        ) async {
          if (call.method == 'Clipboard.setData') {
            copied = call.arguments['text'];
          }
          return null;
        });
        Future<void> status(int id, String state) async {
          await messenger.handlePlatformMessage(
            'code_assistant/preview/$id',
            const StringCodec().encodeMessage(state),
            null,
          );
          await tester.pump();
        }

        Map<dynamic, dynamic> params() =>
            tester.widget<AndroidView>(find.byType(AndroidView)).creationParams!
                as Map;
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => ReadingPreview(kind, text, 17),
                    ),
                  ),
                  child: const Text('打开'),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('打开'));
        await tester.pumpAndSettle();
        expect(params()['kind'], kind);
        expect(params()['source'], text);
        final first = params()['attempt'] as int;
        expect(creates, 1);
        await tester.tap(find.text('源码'));
        await tester.pumpAndSettle();
        expect(find.byType(AndroidView), findsNothing);
        expect(
          tester.widget<SelectableText>(find.byType(SelectableText)).data,
          text,
        );
        await tester.tap(find.text('复制源码'));
        await tester.pumpAndSettle();
        expect(copied, text);
        await tester.tap(find.text('渲染'));
        await tester.pumpAndSettle();
        expect(creates, 1);
        await status(first, 'failed');
        expect(find.text(diagram ? '无法显示图表' : '无法显示公式'), findsOneWidget);
        await tester.tap(find.text('源码'));
        await tester.pumpAndSettle();
        expect(find.text('重新读取'), findsNothing);
        await tester.tap(find.text('渲染'));
        await tester.pumpAndSettle();
        expect(creates, 1);
        await tester.tap(find.text('重新读取'));
        await tester.pumpAndSettle();
        final second = params()['attempt'] as int;
        expect(second, isNot(first));
        expect(creates, 2);
        await status(first, 'failed');
        await status(second, 'ready');
        expect(find.text('重新读取'), findsNothing);
        expect(params()['source'], text);
        for (final state in [
          AppLifecycleState.inactive,
          AppLifecycleState.hidden,
          AppLifecycleState.paused,
          AppLifecycleState.hidden,
          AppLifecycleState.inactive,
          AppLifecycleState.resumed,
        ]) {
          tester.binding.handleAppLifecycleStateChanged(state);
        }
        await tester.pumpAndSettle();
        expect(find.text('打开'), findsOneWidget);
      },
    );
  }
  testWidgets(
    'invalid source never starts the local platform view and stale source cannot be copied',
    (tester) async {
      final messenger = tester.binding.defaultBinaryMessenger;
      var current = true;
      var copies = 0;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') copies++;
        return null;
      });
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => ReadingPreview(
                      'mermaid',
                      '%%{init: {}}%%\nflowchart LR',
                      17,
                      current: () => current,
                    ),
                  ),
                ),
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('打开'));
      await tester.pumpAndSettle();
      expect(find.text('无法显示图表'), findsOneWidget);
      await tester.tap(find.text('重新读取'));
      await tester.pumpAndSettle();
      expect(find.byType(AndroidView), findsNothing);
      current = false;
      await tester.tap(find.text('复制源码'));
      await tester.pumpAndSettle();
      expect(copies, 0);
      expect(find.text('打开'), findsOneWidget);
    },
  );
}
