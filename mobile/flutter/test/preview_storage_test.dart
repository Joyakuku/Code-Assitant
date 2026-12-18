import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:code_assistant/history_image.dart';
import 'package:code_assistant/offline.dart';
import 'package:code_assistant/reading.dart';
import 'package:code_assistant/reply_files.dart';
import 'package:code_assistant/transport.dart';
import 'package:code_assistant/workbench.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:code_assistant/offline_page.dart';
import 'fixture.dart';
import 'preview_fixture.dart';

class DiskFixture extends PreviewFixture {
  final images = <String, Json>{};
  final ops = <String>[];
  int uid = 0, generation = 0;
  String? owner, grantedAccount, lease;
  String failure = '';
  Completer<void>? diskRead;
  void reset() {
    images.clear();
    grantedAccount = lease = null;
  }

  @override
  Future<Object?> archiveRequest(Json r) async {
    final String op = r['op'];
    if (op == 'forget') reset();
    if (!op.startsWith('preview')) return super.archiveRequest(r);
    ops.add(op);
    if (op == failure) throw StateError('disk error');
    final key = str(r['id']);
    final revision = sha256
        .convert(utf8.encode(images.values.map((e) => e['uid']).join(',')))
        .toString();
    switch (op) {
      case 'previewBind':
        if (owner != r['owner']) reset();
        owner = r['owner'];
        return true;
      case 'previewGrant':
        if (grantedAccount != r['account']) {
          reset();
          grantedAccount = r['account'];
          lease = (++generation).toRadixString(16).padLeft(64, '0');
        }
        return lease;
      case 'previewForget':
        reset();
        return true;
      case 'previewStorage':
        return {
          'bytes': images.values.fold<int>(
            0,
            (n, e) => n + (e['body'] as Uint8List).length,
          ),
          'count': images.length,
          'revision': revision,
        };
      case 'previewClear':
        if (revision != r['revision']) throw StateError('changed');
        images.clear();
        return true;
    }
    if (lease == null || r['lease'] != lease) throw StateError('revoked');
    switch (op) {
      case 'previewPut':
        images[key] = {
          'uid': ++uid,
          'body': Uint8List.fromList(r['body']),
          'header': r['header'],
        };
        return true;
      case 'previewGet':
        await diskRead?.future;
        return images[key];
      case 'previewTouch':
        return true;
      case 'previewDrop':
        images.remove(key);
        return true;
    }
    throw StateError('invalid operation');
  }
}

void main() {
  late DiskFixture io;
  late Workbench w;
  late OfflineShelf shelf;
  setUp(() async {
    io = DiskFixture()..sampleImage();
    w = Workbench(io);
    await w.connect(machine);
    shelf = (await w.library.shelf(w.host))!;
    expect(w.previewStore, isNotNull);
  });
  tearDown(() async {
    expect(io.writes, isEmpty);
    w.dispose();
    await io.events.close();
  });
  Future<Uint8List> load() =>
      HistoryImage(Reading(w, w.messages.first), 0).load();
  Future<void> cold() async {
    await load();
    w.previews.clear();
    expect(io.images.length, 1);
  }

  test('cold validation after reconnect and no repeated warm writes', () async {
    await cold();
    await w.reconnect();
    await load();
    await load();
    expect(io.statuses, [200, 304, 304]);
    expect(io.ops.where((op) => op == 'previewGet').length, 2);
    expect(io.ops.where((op) => op == 'previewPut').length, 1);
    expect(io.ops.where((op) => op == 'previewTouch').length, 1);
    expect(io.images.keys.single, matches(RegExp(r'^[a-f0-9]{64}$')));
  });
  test(
    'same cold disk fetch joins concurrent readers with private copies',
    () async {
      await cold();
      final copies = await Future.wait(List.generate(10, (_) => load()));
      copies.first[0] ^= 1;
      expect(copies.last, io.content);
      expect(io.statuses, [200, 304]);
      expect(io.ops.where((op) => op == 'previewGet').length, 2);
    },
  );
  test('reply file validator is reconstructed with sha256 prefix', () async {
    io.descriptor['image'] = true;
    await w.refresh();
    final row = w.messages.last;
    final source = ReplySource(Reading(w, row), w.replyFiles.files(row).single);
    final info = await source.info();
    await source.preview(info);
    w.previews.clear();
    expect(await source.preview(info), io.content);
    expect(io.reads.last.$2, startsWith('"sha256-'));
    expect(io.statuses, [200, 304]);
  });
  for (final fault in [
    'missing',
    'truncated',
    'corrupt',
    'header',
    'digest',
    'mime',
    'uid',
    'size',
    'unavailable',
  ]) {
    test('cold $fault entry causes unconditional download', () async {
      await cold();
      final item = io.images.values.single;
      final header = jsonDecode(item['header']) as List;
      switch (fault) {
        case 'missing':
          io.images.clear();
        case 'truncated':
          item['body'] = Uint8List(1);
        case 'corrupt':
          item['body'][0] ^= 1;
        case 'header':
          item['header'] = '{}';
        case 'digest':
          item['header'] = jsonEncode(header..[2] = 'f' * 64);
        case 'mime':
          item['header'] = jsonEncode(header..[1] = 'image/svg+xml');
        case 'uid':
          item['uid'] = -1;
        case 'size':
          item['header'] = jsonEncode(header..[0] = 0);
        case 'unavailable':
          io.failure = 'previewGet';
      }
      expect(await load(), io.content);
      expect(io.reads.last.$2, isNull);
      expect(io.statuses, [200, 200]);
      expect(io.images.length, 1);
    });
  }
  for (final fault in [
    'denied',
    'range',
    'changed',
    'body',
    'no-store',
    'withdrawn',
  ]) {
    test('conditional $fault refuses and discards stale bytes', () async {
      await cold();
      switch (fault) {
        case 'denied':
          io.statusOverride = 403;
        case 'range':
          io.statusOverride = 206;
        case 'changed':
          io.statusOverride = 304;
          io.tagOverride = '"bad"';
        case 'body':
          io.bodyOn304 = true;
        case 'no-store':
          io.cachePolicy = 'private,no-store';
        case 'withdrawn':
          io.watchVersion = 'f' * 24;
      }
      await expectLater(load(), throwsStateError);
      expect(io.images, isEmpty);
      expect(io.ops, isNot(contains('previewTouch')));
    });
  }
  for (final policy in [
    'no-store',
    'public',
    'private, no-store',
    'private, public',
    '',
  ]) {
    test('policy "$policy" prevents persistent copies', () async {
      io.cachePolicy = policy;
      expect(await load(), io.content);
      expect(io.images, isEmpty);
    });
  }
  test('images over eight MiB are not retained', () async {
    io.content = Uint8List(8 * 1024 * 1024 + 1);
    await load();
    expect(io.images, isEmpty);
  });
  test('late response cannot replace explicitly cleared data', () async {
    await cold();
    final usage = await shelf.previewUsage();
    io.gate = Completer();
    final request = expectLater(load(), throwsStateError);
    while (io.reads.length < 2) {
      await Future<void>.delayed(Duration.zero);
    }
    w.previews.clear();
    await shelf.discardPreviews(usage);
    io.gate!.complete();
    await request;
    expect(io.images, isEmpty);
  });
  test(
    'last thumbnail leaves while reading disk, no conditional GET follows',
    () async {
      await cold();
      io.diskRead = Completer();
      io.ops.clear();
      var visible = true;
      final source = HistoryImage(Reading(w, w.messages.first), 0);
      final request = expectLater(
        w.previews.read(
          io,
          'cold',
          source.path,
          current: () => visible,
          store: w.previewStore,
          verify: () async {
            fail('stale reader');
          },
        ),
        throwsStateError,
      );
      while (!io.ops.contains('previewGet')) {
        await Future<void>.delayed(Duration.zero);
      }
      visible = false;
      io.diskRead!.complete();
      await request;
      expect(io.reads, hasLength(1));
      expect(io.images, hasLength(1));
    },
  );
  test('cancelled cold lookup does not start a network transfer', () async {
    await cold();
    io.diskRead = Completer();
    io.ops.clear();
    final request = expectLater(load(), throwsStateError);
    while (!io.ops.contains('previewGet')) {
      await Future<void>.delayed(Duration.zero);
    }
    w.previews.clear();
    io.diskRead!.complete();
    await request;
    expect(io.reads.length, 1);
  });
  test('stale clear cannot remove a replacement of the same size', () async {
    await cold();
    final usage = await shelf.previewUsage();
    io.content[0] ^= 1;
    await load();
    await expectLater(shelf.discardPreviews(usage), throwsStateError);
    expect(io.images.length, 1);
  });
  test(
    'resetting authorization invalidates old handles even on same account',
    () async {
      await cold();
      final old = w.previewStore!;
      final host = w.host;
      await w.disconnect();
      await w.resetAuthorization(host, w.connection);
      expect(io.images, isEmpty);
      await w.connect(machine);
      await old.put('other', () => true, Uint8List(1), 'image/png', '0' * 64);
      expect(io.images, isEmpty);
      await load();
      expect(io.statuses, [200, 200]);
    },
  );
  test('account change discards earlier images on reconnect', () async {
    await cold();
    io.account = 'e' * 64;
    await w.reconnect();
    expect(io.images, isEmpty);
    await load();
    expect(io.reads.last.$2, isNull);
  });
  test('gateway identity changes revoke old storage', () async {
    await cold();
    await w.library.bind(w.host, 'new');
    expect(io.images, isEmpty);
    await expectLater(shelf.previewUsage(), throwsStateError);
  });
  test('disk failure never grants access when the account changes', () async {
    await cold();
    io.failure = 'previewForget';
    io.account = 'b' * 64;
    await w.refresh();
    expect(w.view, isNull);
    expect(w.previewStore, isNull);
  });
  test('storage disabled when grant failed, archive still works', () async {
    io.failure = 'previewGrant';
    await w.reconnect();
    expect(w.previewStore, isNull);
    expect(w.archiveAvailable, isTrue);
    expect(await load(), io.content);
    expect(io.images, isEmpty);
  });
  test('write failure still permits a fresh verified image', () async {
    io.failure = 'previewPut';
    expect(await load(), io.content);
    expect(io.images, isEmpty);
  });
  test('fast-changing source refuses new disk writes', () async {
    io.watchVersion = 'a' * 24;
    await expectLater(load(), throwsStateError);
    expect(io.images, isEmpty);
  });
  test('forgetting the computer removes its images', () async {
    await cold();
    final host = w.host;
    await w.disconnect();
    await w.remove(host);
    expect(io.images, isEmpty);
  });
  testWidgets('large text cleanup shows only usage and is cancelable', (
    t,
  ) async {
    await cold();
    await t.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(2)),
          child: OfflinePage(w, w.host, w.scope, w.connection),
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(find.text('图片预览缓存'), findsOneWidget);
    expect(find.byType(InteractiveViewer), findsNothing);
    await t.tap(find.byTooltip('清除图片缓存'));
    await t.pumpAndSettle();
    await t.tap(find.text('取消'));
    await t.pumpAndSettle();
    expect(io.images.length, 1);
    await t.tap(find.byTooltip('清除图片缓存'));
    await t.pumpAndSettle();
    await t.tap(find.text('清除缓存'));
    await t.pumpAndSettle();
    expect(io.images, isEmpty);
    expect(find.text('图片预览缓存'), findsNothing);
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
  });
}
