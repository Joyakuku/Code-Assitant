import 'dart:async';
import 'package:code_assistant/activity_copy.dart';
import 'package:code_assistant/activity_sections.dart';
import 'package:code_assistant/passive_scope.dart';
import 'package:code_assistant/reading.dart';
import 'package:code_assistant/transport.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'fixture.dart';
import 'window_fixture.dart';

class ActivityFixture extends WindowFixture {
  Json replace = {};
  int pages = 0;
  bool endless = false;
  Completer<void>? paused;
  @override
  Future<Json> request(String path, [Json? body]) async {
    final result = await super.request(path, body);
    if (!path.contains('mode=body')) return result;
    pages++;
    await paused?.future;
    if (endless) {
      final start = int.parse(Uri.parse(path).queryParameters['offset']!);
      return {
        ...result,
        'text': 'a',
        'offset': start,
        'next': start + 1,
        'bodyLength': 100,
      };
    }
    if (result['offset'] != 0) result.addAll(replace);
    return result;
  }
}

void main() {
  const input = ActivityPart.input,
      output = ActivityPart.output,
      body = ActivityPart.body;
  test(
    'only explicit activity boundaries permit splitting and naming commands',
    () {
      final row = <String, dynamic>{
        'role': 'activity',
        'text': '🤖中文\n\n 🌙\n',
        'title': 'commandExecution',
      };
      expect(ActivityText(row).choices, isEmpty);
      row.addAll({'activityInputLength': 3, 'activityOutputOffset': 5});
      final source = ActivityText(row);
      expect(source.choices, {input: '输入', output: '输出'});
      expect(source.select(row['text'], input), '🤖中文');
      expect(source.select(row['text'], output), ' 🌙\n');
      expect(() => source.select('🤖中文\nX结果', output), throwsStateError);
      expect(() => source.select('🤖中文', input), throwsStateError);
      expect(ActivityText({...row, 'role': 'assistant'}).choices, isEmpty);
      expect(
        ActivityText({...row, 'kind': 'commandExecution'}).choices[input],
        '命令',
      );
      expect(ActivityText({...row, 'activityOutputOffset': 3}).choices, {
        input: '输入',
      });
      expect(
        ActivityText({
          ...row,
          'activityOutputOffset': 0,
          'activityInputLength': 0,
        }).choices,
        {output: '输出'},
      );
      for (final fields in [
        {'activityOutputOffset': 4},
        {'kind': 'reasoning'},
        {'role': 'reasoning'},
      ]) {
        final excluded = ActivityText({...row, ...fields});
        expect(excluded.choices, isEmpty);
        expect(() => excluded.select(row['text'], body), throwsStateError);
      }
      expect(() => source.select(row['text'], body), throwsStateError);
      expect(
        () => ActivityText({'role': 'activity'}).select('x' * 524289, body),
        throwsStateError,
      );
    },
  );
  late ActivityFixture io;
  late ProviderContainer store;
  late Reading reading;
  late Json item;
  late WindowReader reader;
  setUp(() async {
    io = ActivityFixture();
    store = ProviderContainer(
      overrides: [transportProvider.overrideWithValue(io)],
    );
    final w = store.read(workbenchProvider);
    await w.connect(machine);
    reader = WindowReader(w, w.chats[1]);
    await reader.load();
    reading = Reading.window(reader, reader.messages[1]);
    item = rows((await reading.process())['rows']).single;
  });
  tearDown(() async {
    expect(io.writes, isEmpty);
    store.dispose();
    await io.events.close();
  });
  test('every page split preserves Unicode input, output and delimiter', () {
    const text = '甲👋乙\n\n🌙完成';
    final row = <String, dynamic>{
      'role': 'activity',
      'text': text,
      'key': 'a',
      'version': 'v',
      'activityInputLength': 3,
      'activityOutputOffset': 5,
    };
    expect(activityFragments(row), {input: '甲👋乙', output: '🌙完成'});
    for (var i = 1; i < text.runes.length; i++) {
      final parts = <ActivityPart, String>{};
      for (final start in [0, i]) {
        final page = {
          ...row,
          'offset': start,
          'text': String.fromCharCodes(
            start == 0 ? text.runes.take(i) : text.runes.skip(i),
          ),
          'bodyLength': text.runes.length,
        };
        activityFragments(row, page: page)!.forEach(
          (part, fragment) => parts[part] = (parts[part] ?? '') + fragment,
        );
      }
      expect(parts, activityFragments(row));
    }
    expect(activityFragments({...row, 'text': '甲👋乙X\n🌙完成'}), isNull);
    expect(activityFragments({...row, 'text': '甲👋乙', 'truncated': true}), {
      input: '甲👋乙',
    });
  });
  test('body fragments require the same declared ranges and source', () async {
    final page = await reading.body(item, 0, null);
    expect(activityFragments(item, page: page), {input: 'flutter test'});
    for (final key in [
      'version',
      'key',
      'activityInputLength',
      'activityOutputOffset',
      'turnId',
      'bodyLength',
      'offset',
    ]) {
      expect(activityFragments(item, page: {...page, key: -1}), isNull);
    }
    expect(
      activityFragments(
        item,
        page: await reading.body(item, page['next'], page['bodyLength']),
      ),
      {output: '通过 🌙'},
    );
  });
  test('two pages split across delimiter, compare visible body', () async {
    final shown = await reading.body(item, 0, null);
    final source = ActivityText(item, shown: shown);
    expect(await source.read(reading, input, () => true), 'flutter test');
    expect(await source.read(reading, output, () => true), '通过 🌙');
    shown['text'] = '临时替换';
    await expectLater(
      source.read(reading, output, () => true),
      throwsStateError,
    );
  });
  for (final bad in [
    'version',
    'offset',
    'activityInputLength',
    'activityOutputOffset',
    'bodyLength',
    'turnId',
    'next',
    'truncated',
    'readable',
  ]) {
    test('reject second page with changed $bad', () async {
      io.replace = {bad: bad == 'readable' ? false : true};
      await expectLater(
        ActivityText(item).read(reading, output, () => true),
        throwsA(anything),
      );
      expect(io.pages, 2);
    });
  }
  test('refuse 33rd page', () async {
    io.endless = true;
    await expectLater(
      ActivityText(item).read(reading, output, () => true),
      throwsStateError,
    );
    expect(io.pages, 32);
  });
  for (final action in ['cancel', 'timeout', 'close', 'success']) {
    testWidgets('clipboard read $action', (t) async {
      final clipboard = <String>[];
      final messenger = t.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          clipboard.add(call.arguments['text']);
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      await t.pumpWidget(
        MaterialApp(home: Scaffold(body: ActivityCopy(reading, item))),
      );
      final gate = io.paused = Completer<void>();
      await t.tap(find.text('复制输出'));
      await t.pump();
      expect(find.text('取消读取输出'), findsOneWidget);
      if (action == 'cancel') await t.tap(find.text('取消读取输出'));
      if (action == 'timeout') await t.pump(const Duration(seconds: 31));
      if (action == 'close') reader.cancelled = true;
      gate.complete();
      await t.pumpAndSettle();
      expect(clipboard, action == 'success' ? ['通过 🌙'] : isEmpty);
      expect(io.pages, action == 'success' ? 2 : 1);
    });
  }
}
