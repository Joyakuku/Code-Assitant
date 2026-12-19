import 'dart:convert';
import 'package:code_assistant/transport.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter_test/flutter_test.dart';
import 'fixture.dart';
import 'startup_fixture.dart';

// Fixed RTT, no private network, no wall-clock assertions. Count only the
// requests and uncompressed UTF-8 payloads up to the first verified view.
class ResumeFixture extends StartupFixture {
  bool fast = false, measure = false;
  int bytes = 0;
  final routes = <String>[];
  Json? resumeBody;
  Duration latency = Duration.zero;
  ResumeFixture() {
    messages
      ..clear()
      ..addAll([
        for (var i = 1; i <= 32; i++)
          {
            'key': '${'a' * 24}-$i',
            'version': 'b' * 24,
            'role': 'user',
            'turnId': 'turn-$i',
            'order': i,
            'kind': 'userMessage',
            'text': '阅读连续性检查 $i ${'段落' * 100}',
          },
      ]);
  }

  Future<Json> respond(String path, Json? body) async {
    if (path == '/api/session/resume') {
      resumeBody = body!;
      final row = obj(
        (await super.request(
          '/api/sessions?scope=host&host=local',
        ))['sessions'][0],
      );
      final wire = await super.request(
        '/api/sessions/$first/sync?host=local&mode=recent&limit=50',
      );
      final known = body['known'] as List;
      final same = [
        for (final r in messages)
          if (known.contains("${r['key']}:${r['version']}")) r['key'],
      ];
      return {
        'status': 'ready',
        'entry': 'codex',
        'host': 'local',
        'member': row,
        'page': {
          ...wire,
          'index': [
            for (final r in messages) {...r}..remove('text'),
          ],
          'unchanged': same,
          'rows': [
            for (final r in messages)
              if (!same.contains(r['key'])) r,
          ],
        },
      };
    }
    final data = await super.request(path, body);
    if (path == '/api/auth' && fast) data['sessionResume'] = 1;
    return data;
  }

  @override
  Future<Json> request(String path, [Json? body]) async {
    final counted = measure;
    if (counted) {
      routes.add(Uri.parse(path).path);
      if (latency != Duration.zero) await Future<void>.delayed(latency);
    }
    final data = await respond(path, body);
    if (counted) {
      bytes += utf8
          .encode(
            path + (body == null ? '' : jsonEncode(body)) + jsonEncode(data),
          )
          .length;
    }
    return data;
  }
}

void main() {
  for (final fast in [false, true]) {
    test('isolated resume RTT comparison fast=$fast', () async {
      final io = ResumeFixture()..fast = fast;
      final w = Workbench(io);
      addTearDown(() async {
        w.dispose();
        await io.events.close();
      });
      await w.connect(machine);
      expect(w.view, isNotNull);
      final values = <int>[], sizes = <int>[];
      for (var i = 0; i < 30; i++) {
        await w.disconnect(pause: true);
        expect(w.launchReading, isA<WarmReading>());
        io.routes.clear();
        io.bytes = 0;
        io.latency = const Duration(milliseconds: 20);
        io.measure = true;
        final watch = Stopwatch()..start();
        void online() {
          if (w.view != null && io.measure) {
            io.measure = false;
            watch.stop();
          }
        }

        w.addListener(online);
        await w.resumeSession();
        w.removeListener(online);
        expect(w.view, isNotNull, reason: w.error);
        expect(w.messages, hasLength(32));
        expect(io.routes, hasLength(fast ? 2 : 4));
        values.add(watch.elapsedMicroseconds);
        sizes.add(io.bytes);
        await Future<void>.delayed(Duration.zero);
      }
      values.sort();
      sizes.sort();
      // ignore: avoid_print
      print(
        'fast=$fast n=30 RTT=20ms P50=${values[14] / 1000}ms P95=${values[28] / 1000}ms requests=${io.routes.length} payload=${sizes[14]}B',
      );
    });
  }
}
