import 'package:code_assistant/transport.dart';
import 'package:code_assistant/turn_folding.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final start = DateTime.utc(2024, 2, 29, 11, 22, 33, 250);
  final end = start.add(const Duration(minutes: 19, seconds: 29));
  final a = start.millisecondsSinceEpoch, b = end.millisecondsSinceEpoch;
  Json span(Object? from, Object? to) => {
    'turnStartedAt': from,
    'turnCompletedAt': to,
  };

  test(
    'one clock may be repeated across ISO, Unix seconds and milliseconds',
    () {
      expect(
        elapsedLabel([
          span(a / 1000, b / 1000),
          span(a.toDouble(), b),
          span(start.toIso8601String(), end.toIso8601String()),
          span(
            '2024-02-29T19:22:33.250+08:00',
            '2024-02-29T06:42:02.250-05:00',
          ),
        ]),
        '用时 19 分 29 秒',
      );
      expect(elapsedLabel([span(1800000000, 1800001169)]), '用时 19 分 29 秒');
      expect(
        elapsedLabel([span(1800000000000, 1800001169000)]),
        '用时 19 分 29 秒',
      );
      expect(elapsedLabel([span(1000, 1170000)]), '用时 19 分 29 秒');
      expect(elapsedLabel([span(a, a + 999)]), '用时不到 1 秒');
    },
  );

  test(
    'turn endpoints may be split across rows, never synthesized from message clocks',
    () {
      expect(elapsedLabel([span(a, null), span(null, b)]), '用时 19 分 29 秒');
      expect(
        elapsedLabel([span('2024-02-29T23:59:59Z', '2024-03-01T00:00:01Z')]),
        '用时 2 秒',
      );
      expect(
        elapsedLabel([span('2024-02-29T04:00+02:00', '2024-02-29T02:30Z')]),
        '用时 30 分',
      );
      expect(
        elapsedLabel([
          {'timestamp': a},
          {'timestamp': b},
        ]),
        isEmpty,
      );
      expect(
        elapsedLabel([
          span(a, null),
          {'timestamp': b},
        ]),
        isEmpty,
      );
      expect(elapsedLabel([span(null, b)]), isEmpty);
    },
  );

  test(
    'absolute and relative clocks, conflicts and reverse order are rejected',
    () {
      expect(elapsedLabel([span(1000, b)]), isEmpty);
      expect(elapsedLabel([span(1000, '1970-01-01T00:00:02Z')]), isEmpty);
      expect(elapsedLabel([span(b / 1000, a)]), isEmpty);
      expect(elapsedLabel([span(a, b), span(a + 1, b)]), isEmpty);
      expect(elapsedLabel([span(a, b), span(a, (b - 1) / 1000)]), isEmpty);
      expect(
        elapsedLabel([span('2024-02-29T04:00Z', '2024-02-29T04:01+02:00')]),
        isEmpty,
      );
      expect(
        elapsedLabel([span(a, b), span('2024-02-29T11:22:33.250', b)]),
        isEmpty,
      );
    },
  );

  test(
    'invalid dates, absent zones, ambiguous numeric strings and overflow are not evidence',
    () {
      for (final bad in <Object>[
        '',
        false,
        '1800000000',
        0,
        -1,
        double.nan,
        double.infinity,
        1800000000000000,
        '2023-02-29T11:22:33Z',
        '2024-02-30T11:22:33Z',
        '2024-04-31T11:22:33Z',
        '2024-01-00T11:22:33Z',
        '2024-13-01T11:22:33Z',
        '2024-02-29T11:22:33',
        '2024-02-29T24:00:00Z',
        '2024-02-29T11:60:00Z',
        '2024-02-29T11:22:60Z',
        '2024-02-29T11:22:33+24:00',
        '2024-02-29T11:22:33+08:65',
        '2024-02-29T11:22:33Z\n',
      ]) {
        expect(elapsedLabel([span(bad, bad)]), isEmpty, reason: '$bad');
      }
    },
  );
}
