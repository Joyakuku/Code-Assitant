import 'dart:async';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';
import 'package:code_assistant/history_image.dart';
import 'package:code_assistant/preview_cache.dart';
import 'package:code_assistant/reading.dart';
import 'package:code_assistant/reply_files.dart';
import 'package:code_assistant/transport.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter_test/flutter_test.dart';
import 'preview_fixture.dart';
import 'fixture.dart';

void main() {
  late PreviewFixture io;
  late Workbench w;
  late PreviewCache cache;
  int checks = 0;
  setUp(() async {
    io = PreviewFixture()..sampleImage();
    w = Workbench(io);
    await w.connect(machine);
    cache = w.previews;
    checks = 0;
  });
  tearDown(() async {
    expect(io.writes, isEmpty);
    w.dispose();
    await io.events.close();
  });
  Future<Uint8List> read({
    String path = 'image',
    Object scope = 'one',
    bool Function()? valid,
  }) => cache.read(
    io,
    scope,
    path,
    current: valid ?? () => true,
    verify: () async {
      checks++;
    },
  );
  HistoryImage image() => HistoryImage(Reading(w, w.messages.first), 0);
  test(
    'large immutable download shares digest, but a 304 still checks access',
    () async {
      io.content = Uint8List(512 * 1024)..last = 30;
      final hash = sha256.convert(io.content).toString();
      io.tagOverride = '"$hash"';
      var allowed = true;
      Future<({Uint8List bytes, String digest})> load() => cache.verified(
        io,
        'scope',
        'image',
        current: () => true,
        digest: hash,
        verify: () async {
          checks++;
          if (!allowed) throw StateError('revoked');
        },
      );
      final pair = await Future.wait([load(), load()]);
      expect(pair.first.digest, hash);
      expect(pair.last.bytes.last, 30);
      expect(() => pair.first.bytes[0] = 1, throwsUnsupportedError);
      allowed = false;
      await expectLater(load(), throwsStateError);
      expect(checks, 3);
      expect(io.statuses, [200, 304]);
    },
  );

  test(
    'expanded syntax survives preview rebuilds and grants bind per response',
    () async {
      final row = <String, dynamic>{
        'role': 'assistant',
        'key': 'answer',
        'turnId': 't',
        'version': '1' * 24,
        'text': '[preview](a.md)',
      };
      final full = '${row['text']}\n\n${'words ' * 36000} [other](b.md)';
      await prepareReferences(row, full, grants: true);
      final paths = displayPathsFor(row, full);
      expect(paths, {'a.md', 'b.md'});
      expect(displayPathsFor(row, row['text']), {'a.md'});
      expect(identical(displayPathsFor(row, full), paths), isTrue);
      expect(() => paths.add('extra'), throwsUnsupportedError);
      final index = FileIndex({
        'files': [
          {'id': 'a' * 64, 'name': 'a.md', 'image': false, 'reference': 'a.md'},
        ],
      }, '');
      expect(index.bind(row).keys, ['a.md']);
      expect(FileIndex({}, '').bind(row), isEmpty);
      row['version'] = '2' * 24;
      row['text'] = '[changed](other.md)';
      expect(index.bind(row), isEmpty);
      expect(displayPathsFor(row, row['text']), {'other.md'});
    },
  );

  test(
    'ten concurrent independent readers share only the transfer and get isolated bytes',
    () async {
      for (final expected in [200, 304]) {
        final copies = await Future.wait(List.generate(10, (_) => read()));
        expect(io.statuses.last, expected);
        copies.first[0] ^= 1;
        for (final copy in copies.skip(1)) {
          expect(copy, io.content);
        }
      }
      expect(io.statuses, [200, 304]);
      expect(checks, 20);
    },
  );
  test(
    'real history route requests the original inline bytes and rechecks access',
    () async {
      final source = image();
      expect(await source.load(), io.content);
      expect(await image().load(), io.content);
      expect(io.statuses, [200, 304]);
      expect(
        io.reads.first.$1,
        '/api/sessions/$first/uploads/$second/preview?host=local&variant=original',
      );
      expect(io.ranges, isEmpty);
      io.account = 'f' * 64;
      await expectLater(source.load(), throwsStateError);
      expect(io.statuses, [200, 304]);
    },
  );
  test('history version changed after a 304 evicts cached bytes', () async {
    await image().load();
    io.watchVersion = 'c' * 24;
    await expectLater(image().load(), throwsStateError);
    io.watchVersion = null;
    await image().load();
    expect(io.statuses, [200, 304, 200]);
  });
  test('same name and path with changed image uses the new bytes', () async {
    final old = await read();
    io.content = Uint8List.fromList(old)..[0] ^= 1;
    expect(await read(), io.content);
    expect(await read(), isNot(old));
    expect(io.statuses, [200, 200, 304]);
  });
  test(
    'same resource across different host, generation, binding or source cannot share',
    () async {
      for (final key in [
        ('one', 1, 'a', 'v'),
        ('two', 1, 'a', 'v'),
        ('one', 2, 'a', 'v'),
        ('one', 1, 'b', 'v'),
        ('one', 1, 'a', 'w'),
      ]) {
        await read(scope: key);
      }
      expect(io.reads.every((e) => e.$2 == null), isTrue);
    },
  );
  test(
    'clearing during transfer rejects late bytes and the next validation is cold',
    () async {
      io.gate = Completer();
      final pending = expectLater(read(), throwsStateError);
      cache.clear();
      io.gate!.complete();
      await pending;
      await read();
      expect(io.statuses, [200, 200]);
    },
  );
  test(
    'reader cancellation cannot authorize or block a valid sibling',
    () async {
      io.gate = Completer();
      bool valid = true;
      final first = expectLater(read(valid: () => valid), throwsStateError);
      final next = read();
      valid = false;
      io.gate!.complete();
      await first;
      expect(await next, io.content);
      expect(checks, 1);
    },
  );
  for (final cachePolicy in [
    'private, no-store',
    'private, NO-STORE',
    '',
    'public',
    'private, public',
    'max-age=20',
  ]) {
    test('separate downloads and no validators for "$cachePolicy"', () async {
      io.cachePolicy = cachePolicy;
      await Future.wait([read(), read(), read()]);
      await read();
      expect(io.statuses, [200, 200, 200, 200]);
      expect(io.reads.every((r) => r.$2 == null), isTrue);
    });
  }
  test('unrecognized image formats are never retained', () async {
    io.mime = 'application/octet-stream';
    await read();
    await read();
    expect(io.statuses, [200, 200]);
  });
  for (final fault in [
    'wrong tag',
    'unexpected body',
    'no-store',
    'etag missing',
    'weak',
    'denied',
    'range',
    'positive length',
  ]) {
    test(
      'invalid conditional response $fault fails closed and clears old bytes',
      () async {
        await read();
        io.statusOverride = 304;
        switch (fault) {
          case 'wrong tag':
            io.tagOverride = '"${'b' * 64}"';
          case 'unexpected body':
            io.bodyOn304 = true;
          case 'no-store':
            io.cachePolicy = 'private, no-store';
          case 'etag missing':
            io.tagOverride = '';
          case 'weak':
            io.tagOverride = 'W/"${'b' * 64}"';
          case 'denied':
            io.statusOverride = 403;
          case 'range':
            io.statusOverride = 206;
          case 'positive length':
            io.lengthOverride = 32;
        }
        await expectLater(read(), throwsStateError);
        io.statusOverride = null;
        io.lengthOverride = null;
        io.tagOverride = null;
        await read();
        expect(io.reads.last.$2, isNull);
      },
    );
  }
  test('304 without a cached value is rejected', () async {
    io.statusOverride = 304;
    await expectLater(read(), throwsStateError);
  });
  test(
    'reject malformed original bytes, invalid sizes and truncated transfers',
    () async {
      io.tagOverride = '"${'f' * 64}"';
      await expectLater(read(), throwsStateError);
      io.tagOverride = null;
      for (final n in [-1, 0, 1, io.content.length + 1, 20 * 1024 * 1024 + 1]) {
        io.lengthOverride = n;
        await expectLater(read(), throwsStateError);
      }
      expect(checks, 0);
    },
  );
  test('eviction respects 12 entries and recency', () async {
    for (int i = 0; i < 12; i++) {
      await read(path: '$i');
    }
    await read(path: '0');
    await read(path: '12');
    await read(path: '0');
    await read(path: '1');
    expect(io.statuses.skip(12), [304, 200, 304, 200]);
  });
  test('byte budget evicts before entry limit', () async {
    io.content = Uint8List(3 * 1024 * 1024);
    for (final p in ['a', 'b', 'c', 'c', 'a']) {
      await read(path: p);
    }
    expect(io.statuses, [200, 200, 200, 304, 200]);
  });
  test(
    'reply preview verifies manifest both ways and pins subsequent Range export',
    () async {
      io.descriptor['image'] = true;
      await w.refresh();
      final row = w.messages.last;
      final source = ReplySource(
        Reading(w, row),
        w.replyFiles.files(row).single,
      );
      final info = await source.info();
      expect(await source.preview(info), io.content);
      expect(await source.preview(info), io.content);
      expect(io.statuses, [200, 304]);
      expect(io.reads.last.$2, startsWith('"sha256-'));
      expect(io.ranges, isEmpty);
      expect(await source.read(info, (file) => file.readAsBytes()), io.content);
      expect(io.ranges.single, startsWith('bytes='));
      io.content[0] ^= 1;
      await expectLater(
        source.read(info, (_) => fail('changed image exported')),
        throwsStateError,
      );
      io.changed = true;
      await expectLater(source.preview(info), throwsStateError);
      expect(io.statuses, [200, 304]);
    },
  );
  test(
    'transport rejects unrelated paths, ranges and validators synchronously',
    () {
      final io = PrivateTransport();
      final p = '/api/sessions/$first/files/${'a' * 64}?host=local';
      for (final path in [
        '$p&download=1',
        '$p&host=other',
        '$p&info=1',
        'https://example.test$p',
        '/api/auth',
        '$p#x',
      ]) {
        expect(() => io.previewImage(path, null), throwsStateError);
      }
      for (final tag in ['*', '"${'a' * 64}"', 'W/"sha256-${'a' * 64}"']) {
        expect(() => io.previewImage(p, tag), throwsStateError);
      }
    },
  );

  test(
    'detached transfer cannot overwrite replacement for same thumbnail',
    () async {
      final old = io.gate = Completer<void>();
      var valid = true;
      final first = expectLater(read(valid: () => valid), throwsStateError);
      valid = false;
      io.gate = null;
      await read();
      expect(io.reads, hasLength(2));
      old.complete();
      await first;
      await read();
      expect(io.statuses, [200, 200, 304]);
      expect(checks, 2);
    },
  );

  test(
    'scrolling away during revalidation preserves the earlier verified tag',
    () async {
      await read();
      io.gate = Completer();
      var visible = true;
      final pending = expectLater(read(valid: () => visible), throwsStateError);
      visible = false;
      io.gate!.complete();
      await pending;
      await read();
      expect(io.statuses, [200, 304, 304]);
      expect(checks, 2);
    },
  );

  test(
    'closing a concurrent follower leaves the owner and its cached bytes intact',
    () async {
      io.gate = Completer();
      var visible = true;
      final first = read();
      final next = expectLater(read(valid: () => visible), throwsStateError);
      visible = false;
      io.gate!.complete();
      await next;
      expect(await first, io.content);
      await read();
      expect(io.statuses, [200, 304]);
      expect(checks, 2);
    },
  );

  test(
    'offscreen reader stops consuming a chunked stream once nobody needs it',
    () async {
      final data = StreamController<List<int>>();
      final client = _StreamingFixture(data);
      var visible = true;
      final request = expectLater(
        cache.read(
          client,
          'here',
          'image',
          current: () => visible,
          verify: () async {
            fail('unverified body');
          },
        ),
        throwsStateError,
      );
      await Future<void>.delayed(Duration.zero);
      expect(data.hasListener, isTrue);
      data.add([1, 2]);
      await Future<void>.delayed(Duration.zero);
      visible = false;
      data.add([3, 4]);
      await request.timeout(const Duration(seconds: 1));
      expect(data.hasListener, isFalse);
      await data.close();
    },
  );
}

class _StreamingFixture implements PreviewTransport {
  _StreamingFixture(this.data);
  final StreamController<List<int>> data;
  @override
  Future<BinaryResponse> previewImage(String path, String? validator) async =>
      BinaryResponse(
        200,
        100,
        '"${'a' * 64}"',
        '',
        data.stream,
        cacheControl: 'private',
        mime: 'image/png',
      );
}
