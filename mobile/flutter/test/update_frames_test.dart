import 'dart:async';
import 'dart:convert';
import 'package:code_assistant/update_frames.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const one = 'data: {"changed":[0],"unavailable":[]}\n\n';
  const heartbeat = ': heartbeat\n\n';
  const failed = 'data: {"changed":[],"unavailable":[0]}\n\n';
  const combined = 'data: {"changed":[0,2],"unavailable":[1]}\n\n';
  for (final newline in ['\n', '\r\n']) {
    test('every split with newline width ${newline.length}', () {
      final bytes = ascii.encode(
        (one + heartbeat + failed + combined).replaceAll('\n', newline),
      );
      for (var i = 0; i <= bytes.length; i++) {
        final parser = UpdateFrames(3);
        expect(
          [
            ...parser.add(bytes.sublist(0, i)),
            ...parser.add(bytes.sublist(i)),
          ].map((e) => [e.changed, e.unavailable]),
          [
            (changed: {0}, unavailable: <int>{}),
            (changed: <int>{}, unavailable: <int>{}),
            (changed: <int>{}, unavailable: {0}),
            (changed: {0, 2}, unavailable: {1}),
          ].map((e) => [e.changed, e.unavailable]),
        );
        parser.finish();
      }
    });
  }
  test('all sixteen indexes in a single frame, one byte chunks', () async {
    final frame =
        'data: ${jsonEncode({'changed': List.generate(16, (i) => i), 'unavailable': []})}\n\n';
    final bytes = Stream.fromIterable(ascii.encode(frame).map((v) => [v]));
    expect(
      (await UpdateFrames(16).decode(bytes).single).changed,
      List.generate(16, (i) => i).toSet(),
    );
  });
  for (final n in [0, -1, 17]) {
    test(
      'reject subscription count $n',
      () => expect(() => UpdateFrames(n), throwsRangeError),
    );
  }
  final broken = [
    one.replaceFirst('[0]', '[0,0]'),
    one.replaceFirst('[0]', '[1]'),
    one.replaceFirst('[0]', '[01]'),
    one.replaceFirst('[0]', '[-1]'),
    one.replaceFirst('[0]', '[0.0]'),
    one.replaceFirst('[0]', '[0,]'),
    one.replaceFirst('[0]', '[]'),
    one.replaceFirst('[]', '[0]'),
    one.replaceFirst('"changed"', '"changed":[],"changed"'),
    one.replaceFirst('data: ', 'data:'),
    one.replaceFirst('data: ', 'event: '),
    one.replaceFirst('\n', '\r'),
    one.replaceFirst('\n', '\r\r\n'),
    one.replaceFirst('\n\n', '\nother\n'),
    one.replaceFirst('\n\n', '\n'),
    one.trim(),
    '\n',
    ': beat\n\n',
    'x' * 129,
    '\u0000',
    '\u00ff',
    '\r',
    one.replaceAll('0', '999999999999999999999999999'),
  ];
  for (final (i, text) in broken.indexed) {
    test('invalid stream $i permanently rejected', () async {
      final parser = UpdateFrames(1);
      await expectLater(
        parser.decode(Stream.value(text.codeUnits)).toList(),
        throwsFormatException,
      );
      expect(() => parser.add(one.codeUnits).toList(), throwsFormatException);
    });
  }

  for (final late in [true, false]) {
    test('cancel idle response immediately, late headers=$late', () async {
      final input = StreamController<List<int>>();
      final open = Completer<Stream<List<int>>>();
      final listener = watchUpdates(
        UpdateFrames(1),
        () => open.future,
        () => true,
      ).listen((_) => fail('unexpected event'));
      if (late) await listener.cancel();
      open.complete(input.stream);
      await Future<void>.delayed(Duration.zero);
      if (!late) {
        expect(input.hasListener, true);
        await listener.cancel();
      }
      expect(input.hasListener, false);
      await input.close();
    });
  }
  test('heartbeat and unavailable do not trigger reads', () async {
    final data = ascii.encode(heartbeat + failed + one + heartbeat);
    expect(
      await watchUpdates(
        UpdateFrames(1),
        () async => Stream.value(data),
        () => true,
      ).length,
      1,
    );
  });
  test(
    'stable stream counts heartbeats separately from invalidations',
    () async {
      var frames = 0;
      final changes = await watchUpdates(
        UpdateFrames(1),
        () async =>
            Stream.value(ascii.encode(heartbeat + one + failed + heartbeat)),
        () => true,
        observed: () => frames++,
      ).length;
      expect(frames, 4);
      expect(changes, 1);
    },
  );
  test(
    'a failed source is reported separately from changed data and heartbeat',
    () async {
      final missing = <Set<int>>[];
      final changes = await watchUpdates(
        UpdateFrames(1),
        () async => Stream.value(ascii.encode(heartbeat + failed + one)),
        () => true,
        unavailable: missing.add,
      ).toList();
      expect(missing, [
        {0},
      ]);
      expect(changes, [
        {0},
      ]);
    },
  );
  test('late frames cannot cross connection epochs', () async {
    var active = true;
    final input = StreamController<List<int>>();
    final count = watchUpdates(
      UpdateFrames(1),
      () async => input.stream,
      () => active,
    ).length;
    await Future<void>.delayed(Duration.zero);
    active = false;
    input.add(ascii.encode(one));
    await input.close();
    expect(await count, 0);
  });
  test('malformed stream terminates even without an EOF', () async {
    final input = StreamController<List<int>>();
    final result = expectLater(
      watchUpdates(
        UpdateFrames(1),
        () async => input.stream,
        () => true,
      ).length,
      throwsFormatException,
    );
    input.add(ascii.encode('invalid\n\n'));
    await result;
    expect(input.hasListener, false);
    await input.close();
  });
}
