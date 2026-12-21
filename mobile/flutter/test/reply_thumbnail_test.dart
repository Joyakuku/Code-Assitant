import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:code_assistant/answer_controls.dart';
import 'package:code_assistant/conversation.dart';
import 'package:code_assistant/history_image.dart';
import 'package:code_assistant/passive_scope.dart';
import 'package:code_assistant/project.dart';
import 'package:code_assistant/reading.dart';
import 'package:code_assistant/reply_files.dart';
import 'package:code_assistant/reply_thumbnail.dart';
import 'package:code_assistant/side_chat.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'fixture.dart';
import 'project_fixture.dart';
import 'side_fixture.dart';
import 'side_reply_fixture.dart';
import 'thumbnail_fixture.dart';

void main() {
  late ThumbnailFixture io;
  late Workbench w;
  final slot = find.byType(ReplyThumbnail);
  final visibleImage = find.descendant(
    of: slot,
    matching: find.byType(RawImage),
  );
  setUp(() async {
    io = ThumbnailFixture();
    w = Workbench(io);
    await w.connect(machine);
    await w.edit('未发送的内容');
    io.calls.clear();
  });
  tearDown(() async {
    expect(io.writes, isEmpty);
    w.dispose();
    await io.events.close();
  });
  Future<void> mount(
    WidgetTester t, {
    double top = 0,
    double width = 360,
    double height = 670,
    double scale = 1,
    ScrollController? scroll,
    WindowReader? window,
  }) async {
    t.view.physicalSize = Size(width, height);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: MediaQuery(
            data: MediaQueryData(
              size: Size(width, height),
              textScaler: TextScaler.linear(scale),
            ),
            child: SingleChildScrollView(
              controller: scroll,
              child: Column(
                children: [
                  SizedBox(height: top),
                  ListenableBuilder(
                    listenable: w,
                    builder: (_, _) => w.view == null
                        ? const SizedBox()
                        : Message(
                            w,
                            (window?.messages ?? w.messages).last,
                            window: window,
                          ),
                  ),
                  const SizedBox(height: 800),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
  }

  Future<void> paint(WidgetTester t) async {
    for (var i = 0; i < 30 && visibleImage.evaluate().isEmpty; i++) {
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await t.pump();
    }
    expect(visibleImage, findsOneWidget);
  }

  Future<void> openPicture(WidgetTester t) async {
    await t.tap(slot);
    await t.pump();
    for (
      var i = 0;
      // Native decoding and digest isolates share CPU with parallel suites.
      i < 300 && find.byType(InteractiveViewer).evaluate().isEmpty;
      i++
    ) {
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await t.pump(const Duration(milliseconds: 50));
    }
    expect(find.byType(InteractiveViewer), findsOneWidget);
    await t.pumpAndSettle();
    expect(find.byType(ReplyFilePage), findsOneWidget);
  }

  test(
    'automatic thumbnails stop at 5 MiB and explicit opens at 20 MiB',
    () async {
      final row = w.messages.last;
      final source = ReplySource(
        Reading(w, row),
        w.replyFiles.files(row).single,
      );
      const mib = 1 << 20;
      io.content = Uint8List(5 * mib - 1);
      expect((await source.thumbnail(() => true)).length, 5 * mib - 1);
      final exact = ReplySource(Reading(w, row), source.file);
      io.content = Uint8List(5 * mib);
      expect((await exact.thumbnail(() => true)).length, 5 * mib);
      io.content = Uint8List(5 * mib + 1);
      await expectLater(source.thumbnail(() => true), throwsStateError);
      expect(io.reads, hasLength(2));
      final below = ReplySource(Reading(w, row), source.file);
      io.content = Uint8List(20 * mib - 1);
      expect((await below.preview(await below.info())).length, 20 * mib - 1);
      final open = ReplySource(Reading(w, row), source.file);
      io.content = Uint8List(20 * mib);
      expect((await open.preview(await open.info())).length, 20 * mib);
      io.advertised = 20 * mib + 1;
      await expectLater(open.preview(await open.info()), throwsStateError);
      expect(io.reads, hasLength(4));
    },
  );

  test(
    'unrelated new activity preserves a verified image but not a replaced grant',
    () async {
      final row = w.messages.last;
      final source = ReplySource(
        Reading(w, row),
        w.replyFiles.files(row).single,
      );
      final info = await source.info();
      io.version = '7' * 24;
      await w.refresh();
      expect(source.current, isTrue);
      expect(await source.preview(info), io.content);
      io.changed = true;
      await expectLater(source.preview(info), throwsStateError);
      expect(io.reads, hasLength(1));
    },
  );

  test(
    'project image uses a verified binary preview above the JSON ceiling',
    () async {
      final reader = ProjectReader(w);
      const query = ProjectQuery(ProjectTool.preview, path: 'assets/图.png');
      io.content = Uint8List(2 * 1024 * 1024);
      final image = await reader.read(query);
      expect(image.image?.length, io.content.length);
      final route = Uri.parse(io.calls.last);
      expect(route.path, endsWith('/workspace/download'));
      expect(route.queryParameters['path'], query.path);
      expect(route.queryParameters['preview'], '1');
      expect(route.queryParameters.containsKey('scope'), isFalse);
      io.badDigest = true;
      await expectLater(reader.read(query), throwsStateError);
    },
  );

  testWidgets('large image keeps a tappable slot without fetching pixels', (
    t,
  ) async {
    // Insert an ancillary PNG chunk before IEND. Both requests see the
    // same valid image and length, including during native decoding.
    const size = 5 << 20;
    final original = io.content, start = original.length - 12;
    final padded = Uint8List(original.length + size + 12)
      ..setRange(0, start, original)
      ..setAll(start + 4, 'paDd'.codeUnits)
      ..setRange(
        start + size + 12,
        original.length + size + 12,
        original,
        start,
      );
    ByteData.sublistView(padded)
      ..setUint32(start, size)
      ..setUint32(
        start + size + 8,
        0xee566faa,
      ); // CRC32 of paDd and 5 MiB of zeros.
    io.content = padded;
    await mount(t);
    expect(find.text('图片超过 5 MiB，点按查看原图'), findsOneWidget);
    expect(io.reads, isEmpty);
    await openPicture(t);
    expect(io.reads, hasLength(1));
  });

  test(
    'thumbnail decoding limits the longest edge and preserves aspect',
    () async {
      final decoded = await decodePreview(io.content, longestEdge: 110);
      expect(decoded.width, 110);
      expect(decoded.height, 70);
      decoded.dispose();
      final full = await decodePreview(io.content);
      expect(full.width, 220);
      full.dispose();
    },
  );
  for (final (name, value) in <String, String>{
    'remote': '![a](https://example.test/p.png)',
    'authority': '![a](//example.test/p.png)',
    'file uri': '![a](file:///demo/Atlas/atlas.png)',
    'data uri': '![a](data:image/png;base64,AAAA)',
    'escaped scheme': '![a](https%3A%2F%2Fexample.test/p.png)',
    'bad utf8': '![a](%ff)',
    'text link': '[a](${ThumbnailFixture.path})',
    'unknown path': '![a](/other/atlas.png)',
    'inline code': '\u0060${ThumbnailFixture.image}\u0060',
    'fence':
        '\u0060\u0060\u0060md\n${ThumbnailFixture.image}\n\u0060\u0060\u0060',
    'html': '<img src="${ThumbnailFixture.path}">',
  }.entries.map((e) => (e.key, e.value))) {
    testWidgets('no speculative request for $name', (t) async {
      io.messages.last['text'] = value;
      await w.refresh();
      io.calls.clear();
      await mount(t);
      expect(slot, findsNothing);
      expect(io.reads, isEmpty);
      expect(io.calls, isEmpty);
    });
  }
  for (final cause in [
    'ambiguous',
    'not image',
    'bad id',
    'host',
    'user',
    'response',
    'version',
  ]) {
    testWidgets('refuses $cause before fetching', (t) async {
      switch (cause) {
        case 'ambiguous':
          io.duplicate = true;
        case 'not image':
          io.descriptor['image'] = false;
        case 'bad id':
          io.descriptor['id'] = 'bad';
        case 'host':
          io.descriptor['scope'] = 'host';
        case 'user':
          io.messages.last['role'] = 'user';
        case 'response':
          io.messages.last['interaction'] = 'response';
        case 'version':
          io.messages.last['version'] = 'bad';
      }
      await w.refresh();
      io.calls.clear();
      await mount(t);
      expect(slot, findsNothing);
      expect(io.calls, isEmpty);
    });
  }
  for (final fault in [
    'manifest',
    'revoked',
    'source',
    'account',
    'scope',
    'wrong info',
    'oversize',
    'wrong hash',
    'forbidden',
  ]) {
    testWidgets('$fault fails without retry or automatic write', (t) async {
      switch (fault) {
        case 'manifest':
          io.changed = true;
        case 'revoked':
          io.revoked = true;
        case 'source':
          io.expired = true;
        case 'account':
          io.account = 'f' * 64;
        case 'scope':
          io.missing = true;
        case 'wrong info':
          io.wrongInfo = true;
        case 'oversize':
          io.advertised = 20 * 1024 * 1024 + 1;
        case 'wrong hash':
          io.tagOverride = '"sha256-${'c' * 64}"';
        case 'forbidden':
          io.statusOverride = 403;
      }
      await mount(t, scale: 2, width: 320);
      for (
        var i = 0;
        i < 10 && find.text('未能载入缩略图，点按查看').evaluate().isEmpty;
        i++
      ) {
        await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await t.pump();
      }
      expect(find.text('未能载入缩略图，点按查看'), findsOneWidget);
      expect(visibleImage, findsNothing);
      final count = io.calls.length;
      await t.pump(const Duration(seconds: 2));
      expect(io.calls, hasLength(count));
      expect(
        io.reads,
        hasLength(['wrong hash', 'forbidden'].contains(fault) ? 1 : 0),
      );
      expect(w.draft, '未发送的内容');
    });
  }
  testWidgets('offscreen row never fetches until visible and cancels on exit', (
    t,
  ) async {
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    io.gate = Completer();
    await mount(t, scroll: scroll, top: 900);
    expect(io.calls, isEmpty);
    expect(slot, findsOneWidget);
    scroll.jumpTo(890);
    await t.pumpAndSettle();
    expect(io.reads, hasLength(1));
    scroll.jumpTo(0);
    await t.pumpAndSettle();
    io.gate!.complete();
    await t.pumpAndSettle();
    expect(visibleImage, findsNothing);
    expect(w.draft, '未发送的内容');
  });
  testWidgets('route hides and restores only with online revalidation', (
    t,
  ) async {
    await mount(t);
    await paint(t);
    expect(io.statuses, [200]);
    await openPicture(t);
    expect(io.statuses, [200, 304]);
    await t.pageBack();
    await t.pumpAndSettle();
    await paint(t);
    expect(io.statuses, [200, 304, 304]);
    expect(w.draft, '未发送的内容');
  });
  testWidgets('decode retains body position and accessible target', (t) async {
    io.gate = Completer();
    await mount(t, width: 890, height: 850);
    final original = t.getRect(slot);
    expect(original.width, 384);
    expect(original.height, 240);
    expect(find.bySemanticsLabel('预览图片 分支切换前后'), findsOneWidget);
    io.gate!.complete();
    await paint(t);
    expect(t.getRect(slot), original);
    expect(
      io.reads.single.$1,
      '/api/sessions/$first/files/${'d' * 64}?host=local',
    );
    expect(io.rangesRead, 2); // Before transfer and after digest validation.
  });
  testWidgets('refresh with same markdown drops old grant', (t) async {
    await mount(t);
    await paint(t);
    io.descriptor['image'] = false;
    await w.refresh();
    await t.pumpAndSettle();
    expect(slot, findsNothing);
    expect(io.reads, hasLength(1));
    io.descriptor['image'] = true;
    await w.refresh();
    await t.pumpAndSettle();
    await paint(t);
    expect(io.statuses, [200, 304]);
  });
  testWidgets('account or chat switch discards late response', (t) async {
    io.gate = Completer();
    await mount(t);
    expect(io.reads, hasLength(1));
    io.messages.last['text'] = '第二个会话';
    await w.open(w.chats[1]);
    await t.pumpAndSettle();
    io.gate!.complete();
    await t.pumpAndSettle();
    expect(visibleImage, findsNothing);
    expect(w.draft, isEmpty);
    await w.disconnect();
  });
  testWidgets('paused lifecycle discards image and rechecks on resume', (
    t,
  ) async {
    await mount(t);
    await paint(t);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await t.pump();
    expect(visibleImage, findsNothing);
    io.revoked = true;
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pumpAndSettle();
    expect(visibleImage, findsNothing);
    expect(find.text('未能载入缩略图，点按查看'), findsOneWidget);
    expect(io.statuses, [200]);
  });
  testWidgets('window with same message key uses the window session only', (
    t,
  ) async {
    final reader = WindowReader(w, w.chats[1]);
    await reader.load();
    await mount(t, window: reader);
    await paint(t);
    expect(io.reads.single.$1, contains('/$second/files/'));
    expect(w.selected?.id, first);
    expect(w.draft, '未发送的内容');
    reader.cancelled = true;
  });
  testWidgets('later body page grants image only after complete reassembly', (
    t,
  ) async {
    io.paginate();
    await w.refresh();
    await mount(t);
    await paint(t);
    expect(
      io.calls
          .where(
            (u) =>
                u.contains('mode=body') &&
                u.contains('offset=${ThumbnailFixture.title.runes.length}'),
          )
          .length,
      greaterThan(1),
    );
    expect(w.messages.last['text'], ThumbnailFixture.title);
    expect(io.reads, hasLength(1));
  });
  testWidgets('invalid encoded bytes give a manual fallback', (t) async {
    io.content = Uint8List.fromList([1, 2, 3]);
    await mount(t);
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await t.pumpAndSettle();
    expect(find.text('未能载入缩略图，点按查看'), findsOneWidget);
  });
  for (final id in [SideFixture.saved, SideFixture.temporary]) {
    test('side image on $id never uses root preview or disk', () async {
      final child = SideReplyFixture()
        ..lastPart = '![效果](${SideReplyFixture.path})';
      child.descriptor['image'] = true;
      child.content = base64Decode(samplePng);
      final root = Workbench(child);
      addTearDown(() async {
        root.dispose();
        await child.events.close();
        await child.ledger.events.close();
      });
      await root.connect(machine);
      final space = SideSpace(root);
      final r = SideReader(space, (await space.directory()).find(id)!);
      await r.refresh();
      final row = r.messages.last, reading = Reading.side(r, row);
      final file = r.replyFiles.files(row).single;
      final source = ReplySource(reading, file);
      expect(reading.previewStore, isNull);
      expect(await source.preview(await source.info()), child.content);
      expect(
        child.calls
            .where((url) => url.contains('/files/'))
            .every((url) => url.contains('/$id/')),
        isTrue,
      );
      expect(child.writes, isEmpty);
    });
  }

  testWidgets(
    'two readers may verify concurrently and hidden waiters never download',
    (t) async {
      io.gate = Completer();
      io.messages.last['text'] = List.filled(
        5,
        ThumbnailFixture.image,
      ).join('\n\n');
      await w.refresh();
      io.calls.clear();
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      await mount(t, height: 1600, scroll: scroll, top: 1650);
      expect(slot, findsNWidgets(5));
      expect(io.calls, isEmpty);
      scroll.jumpTo(1650);
      await t.pumpAndSettle();
      expect(io.calls.where((p) => p.contains('&info=1')), hasLength(2));
      expect(io.reads, hasLength(1));
      scroll.jumpTo(0);
      await t.pumpAndSettle();
      io.gate!.complete();
      await t.pumpAndSettle();
      expect(io.calls.where((p) => p.contains('&info=1')), hasLength(2));
      expect(visibleImage, findsNothing);
    },
  );
  testWidgets(
    'background while waiting prevents late decode and foreground verifies again',
    (t) async {
      io.gate = Completer();
      await mount(t);
      expect(io.reads, hasLength(1));
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await t.pump();
      io.gate!.complete();
      await t.pumpAndSettle();
      expect(visibleImage, findsNothing);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await t.pumpAndSettle();
      await paint(t);
      expect(io.statuses, [200, 200]);
    },
  );
  testWidgets('file permission changed during bytes blocks publication', (
    t,
  ) async {
    io.gate = Completer();
    await mount(t);
    expect(io.reads, hasLength(1));
    io.revoked = true;
    io.gate!.complete();
    await t.pumpAndSettle();
    expect(visibleImage, findsNothing);
    expect(find.text('未能载入缩略图，点按查看'), findsOneWidget);
  });
  testWidgets(
    'remount on identical source does not redownload per draft keystroke',
    (t) async {
      await mount(t);
      await paint(t);
      for (var i = 0; i < 5; i++) {
        await w.edit('草稿 $i');
        await t.pumpAndSettle();
      }
      expect(io.reads, hasLength(1));
      expect(visibleImage, findsOneWidget);
    },
  );
  testWidgets(
    'missing descriptors on later body pages do not upgrade a preview',
    (t) async {
      io.paginate();
      io.revoked = true;
      await w.refresh();
      await mount(t);
      expect(slot, findsNothing);
      expect(io.reads, isEmpty);
      expect(io.calls.any((p) => p.contains('mode=body')), isTrue);
    },
  );

  testWidgets(
    'switching to a new source while hidden does not reuse stale data',
    (t) async {
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      await mount(t, scroll: scroll, top: 720);
      scroll.jumpTo(700);
      await t.pumpAndSettle();
      await paint(t);
      scroll.jumpTo(0);
      await t.pumpAndSettle();
      expect(visibleImage, findsNothing);
      io.revoked = true;
      scroll.jumpTo(700);
      await t.pumpAndSettle();
      expect(io.reads, hasLength(1));
      expect(visibleImage, findsNothing);
      expect(find.text('未能载入缩略图，点按查看'), findsOneWidget);
    },
  );
  testWidgets('no requests while covered by another route before mount', (
    t,
  ) async {
    final navigator = GlobalKey<NavigatorState>();
    await t.pumpWidget(
      MaterialApp(navigatorKey: navigator, home: const SizedBox()),
    );
    navigator.currentState!.push(
      MaterialPageRoute<void>(builder: (_) => const Scaffold(body: Text('覆盖'))),
    );
    await t.pumpAndSettle();
    await t.pumpWidget(
      MaterialApp(
        navigatorKey: navigator,
        home: Scaffold(body: Message(w, w.messages.last)),
      ),
    );
    await t.pumpAndSettle();
    expect(io.reads, isEmpty);
    expect(io.calls, isEmpty);
    navigator.currentState!.pop();
    await t.pumpAndSettle();
    await paint(t);
    expect(io.statuses, [200]);
  });
}
