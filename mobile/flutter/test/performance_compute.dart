// Explicit Linux microbenchmark. No device, file access or real image data.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:code_assistant/image_digest.dart';
import 'package:code_assistant/reply_files.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

Future<void> sample(
  String task,
  bool background,
  int iteration,
  int inputSize,
  Future<void> Function() job,
) async {
  final start = ProcessInfo.currentRss;
  final timer = Stopwatch()..start();
  final tick = Future.delayed(Duration.zero, () => timer.elapsedMicroseconds);
  await job();
  final elapsed = timer.elapsedMicroseconds;
  final first = await tick;
  if (iteration >= 0) {
    // ignore: avoid_print
    print(
      jsonEncode({
        'task': task,
        'iteration': iteration,
        'background': background,
        'inputSize': inputSize,
        'elapsedUs': elapsed,
        'firstTickUs': first,
        'rssDelta': ProcessInfo.currentRss - start,
      }),
    );
  }
}

void main() {
  test(
    'synthetic large preview work and event loop latency',
    () async {
      final image = Uint8List(20 * 1024 * 1024);
      final expected = sha256.convert(image).toString();
      final index = FileIndex({
        'files': [
          {
            'id': 'b' * 64,
            'name': 'doc.md',
            'image': false,
            'reference': 'doc.md',
          },
        ],
      }, '/work');
      const paragraph = '## 段落\n\n查看 [文档](doc.md) 和 `inline`。\n\n';
      final body = (paragraph * (240000 ~/ paragraph.length + 1)).substring(
        0,
        240000,
      );
      for (int i = -2; i < 20; i++) {
        for (final background in [i.isEven, i.isOdd]) {
          await sample('digest', background, i, image.length, () async {
            final digest = background
                ? await imageDigest(image)
                : sha256.convert(image).toString();
            expect(digest, expected);
          });
          final row = <String, dynamic>{
            'role': 'assistant',
            'key': 'a',
            'version': 'a' * 24,
            'text': body,
            'turnId': 'turn',
          };
          await sample('references', background, i, body.length, () async {
            if (background) await prepareReferences(row, body, grants: true);
            final paths = displayPathsFor(row, body);
            expect(paths, contains('doc.md'));
            expect(index.bind(row), contains('doc.md'));
          });
        }
      }
    },
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
