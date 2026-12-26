// Synthetic gateway only. Run in a separate application ID on Android.
import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:code_assistant/main.dart';
import 'package:code_assistant/settings_page.dart';
import 'package:code_assistant/transport.dart';
import 'package:code_assistant/ui_timing.dart';
import 'package:code_assistant/workbench.dart';
import 'fixture.dart';
import 'flow_fixture.dart';
import 'package:flutter/rendering.dart';
import 'dart:ui' as ui;

class _Synthetic extends PrivateTransport {
  Completer<void>? block;
  final fixture = FlowFixture();
  @override
  Future<void> connect(
    String host,
    void Function(String) report, {
    bool restoreOnly = false,
    void Function(bool timedOut)? onRebuild,
    void Function()? onProbe,
  }) async {
    await block?.future;
    await fixture.connect(host, report);
  }

  @override
  Future<void> close() async {}
  @override
  Future<void> park() async {}
  @override
  Future<void> forget(String host) async {}
  @override
  Future<Json> request(String path, [Json? body]) async {
    final data = await fixture.request(path, body);
    if (Uri.parse(path).path == '/api/sessions' && data['sessions'] is List) {
      final rows = List<Json>.of((data['sessions'] as List).cast<Json>());

      for (int i = 0; i < 95; i++) {
        rows.add({
          ...rows.first,
          'title': '性能样本 $i',
          'id': 'aaaaaaaa-aaaa-4aaa-8aaa-${i.toString().padLeft(12, '0')}',
        });
      }
      return {...data, 'sessions': rows};
    }
    return data;
  }

  @override
  Stream<Set<int>> observedUpdates(
    List<Json> specs,
    void Function() observed, {
    void Function(Set<int>)? unavailable,
  }) => fixture.events.stream.map((_) => specs.asMap().keys.toSet());
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  const id = String.fromEnvironment('PERF_LABEL');
  if (!id.startsWith('Lab-')) throw StateError('Test build required');
  final result = File('${Directory.systemTemp.path}/lab-$id.txt');
  await result.writeAsString('starting $pid\n');
  void report(String text) =>
      result.writeAsStringSync('$text\n', mode: FileMode.append);
  try {
    final io = _Synthetic();
    io.fixture.messages.insertAll(
      0,
      List.generate(
        120,
        (i) => {
          'key': 'msg-$i',
          'role': i.isEven ? 'user' : 'assistant',
          'text': '样本 $i · 这是合成的 **项目记录**。',
        },
      ),
    );
    final container = ProviderContainer(
      overrides: [transportProvider.overrideWithValue(io)],
    );
    final w = container.read(workbenchProvider);
    await w.initialized;
    await w.connect(machine);
    if (w.view == null || w.chats.length < 2) {
      throw StateError('fixture unavailable ${w.error}');
    }
    for (final chat in w.chats.take(2)) {
      await w.open(chat);
      await w.edit('本机草稿 · 合成测试');
    }
    runApp(
      UncontrolledProviderScope(
        container: container,
        child: const AssistantApp(),
      ),
    );
    Future<void> wait(int ms) =>
        Future<void>.delayed(Duration(milliseconds: ms));
    await wait(1200);
    ScaffoldState? home;
    void visit(Element e) {
      if (e is StatefulElement && e.state is ScaffoldState) {
        home ??= e.state as ScaffoldState;
      } else {
        e.visitChildren(visit);
      }
    }

    visit(WidgetsBinding.instance.rootElement!);
    final scaffold = home!;
    final nav = Navigator.of(scaffold.context);
    final log = w.timing.ui..enable(true);
    report('LAB $id start chats=${w.chats.length} rows=${w.messages.length}');
    for (int i = 0; i < 21; i++) {
      await w.open(w.chats[i % 2]);
      if (w.draft != '本机草稿 · 合成测试' || w.view == null) {
        throw StateError('draft mismatch');
      }
      await wait(260);
    }
    for (int i = 0; i < 8; i++) {
      log.start(Surface.drawer);
      scaffold.openDrawer();
      await wait(460);
      scaffold.closeDrawer();
      await wait(360);
      settings(scaffold.context, w);
      await wait(490);
      nav.pop();
      await wait(420);
    }
    await wait(1200);
    for (final line in log.summary()) {
      report('LAB $id ${line.replaceAll('\n', ' ')}');
    }
    log.enable(false);
    await w.edit('');
    final capture = GlobalKey();
    runApp(
      RepaintBoundary(
        key: capture,
        child: UncontrolledProviderScope(
          container: container,
          child: const AssistantApp(),
        ),
      ),
    );
    Future<void> shot(String name) async {
      await wait(850);
      final boundary =
          capture.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final image = await boundary.toImage(pixelRatio: 2);
      final png = await image.toByteData(format: ui.ImageByteFormat.png);
      await File(
        '${Directory.systemTemp.path}/$name.png',
      ).writeAsBytes(png!.buffer.asUint8List());
      image.dispose();
    }

    io.fixture.stage(count: 0);
    await w.refresh(directory: false);
    await wait(700);
    final flow = UiTiming()..enable(true);
    for (int i = 0; i < 21; i++) {
      io.fixture.phase = ['thinking', 'tool', 'running', 'output'][i % 4];
      io.fixture.stage(count: 8 + i);
      flow.start(Surface.chat);
      await w.refresh(directory: false);
      await wait(340);
    }
    await wait(1150);
    for (final line in flow.summary()) {
      report(
        'LAB $id ${line.replaceAll('切换会话', '过程更新').replaceAll('\n', ' ')}',
      );
    }
    flow.enable(false);
    await shot('running');
    io.fixture.stage(done: true, failure: true);
    await w.refresh(directory: false);
    await shot('completed');
    if (io.fixture.writes.isNotEmpty ||
        w.answers.values.single.parts.length != 2) {
      throw StateError('flow failed');
    }
    ScaffoldState? base;
    void findHome(Element e) {
      if (e is StatefulElement && e.state is ScaffoldState) {
        base ??= e.state as ScaffoldState;
      } else {
        e.visitChildren(findHome);
      }
    }

    findHome(WidgetsBinding.instance.rootElement!);
    base!.openDrawer();
    await shot('drawer');
    void filter(Element e) {
      if (e.widget case IconButton(tooltip: '筛选对话', :final onPressed)) {
        onPressed?.call();
        return;
      }
      e.visitChildren(filter);
    }

    filter(WidgetsBinding.instance.rootElement!);
    await shot('filters');
    final navigator = Navigator.of(base!.context);
    navigator.popUntil((r) => r.isFirst && !r.willHandlePopInternally);
    await wait(550);
    settings(base!.context, w);
    await shot('settings');
    navigator.pop();
    await wait(550);
    int publishes = 0;
    void count() => publishes++;
    w.addListener(count);
    for (int i = 0; i < 60; i++) {
      await w.refresh(directory: false);
    }
    w.removeListener(count);
    report('LAB idle x60 published=$publishes');
    w.saveScreen();
    await w.screenSaved;
    final times = <int>[];
    for (int i = 0; i < 12; i++) {
      final clock = Stopwatch()..start();
      await w.disconnect(pause: true);
      if (w.launchReading == null) throw StateError('no local copy');
      await WidgetsBinding.instance.endOfFrame;
      times.add(clock.elapsedMilliseconds);
      if (i == 0) await shot('resume');
      w.suspended = false;
      await w.connect(machine, resuming: true);
      if (w.view == null) throw StateError('resume failed');
      await wait(120);
    }
    report('LAB resume ms=$times');
    await w.disconnect();
    final launches = <int>[];
    for (int i = 0; i < 10; i++) {
      final next = ProviderContainer(
        overrides: [transportProvider.overrideWithValue(io)],
      );
      io.block = Completer();
      final clock = Stopwatch()..start();
      runApp(
        RepaintBoundary(
          key: capture,
          child: UncontrolledProviderScope(
            container: next,
            child: AssistantApp(key: ValueKey(i)),
          ),
        ),
      );
      final model = next.read(workbenchProvider);
      while (model.launchReading == null && clock.elapsedMilliseconds < 2000) {
        await wait(4);
      }
      if (model.launchReading == null) throw StateError('local launch failed');
      await WidgetsBinding.instance.endOfFrame;
      launches.add(clock.elapsedMilliseconds);
      if (i == 0) await shot('launch');
      io.block!.complete();
      await wait(400);
      if (model.view == null) throw StateError('online failed');
      await model.disconnect();
      await wait(60);
      next.dispose();
    }
    report('LAB reinit ms=$launches');
    report('LAB $id done');
  } catch (e, stack) {
    report('failed $e $stack');
    rethrow;
  }
}
