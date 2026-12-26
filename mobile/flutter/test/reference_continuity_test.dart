import 'dart:async';
import 'dart:convert';
import 'package:code_assistant/reference_inline.dart';
import 'package:code_assistant/body_reader.dart';
import 'package:code_assistant/draft_usage.dart';
import 'package:code_assistant/main.dart';
import 'package:code_assistant/reading.dart';
import 'package:code_assistant/reply_badge.dart';
import 'package:code_assistant/reply_files.dart';
import 'package:code_assistant/reply_layout.dart';
import 'package:code_assistant/reply_thumbnail.dart';
import 'package:code_assistant/side_chat.dart';
import 'package:code_assistant/side_page.dart';
import 'package:code_assistant/timing.dart';
import 'package:code_assistant/transport.dart';
import 'package:code_assistant/turn_page.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'archive_fixture.dart';
import 'body_fixture.dart';
import 'fixture.dart';
import 'thumbnail_fixture.dart';
import 'turn_fixture.dart';

class _Side extends SideBodyFixture implements ArchivePort {
  final archive = ArchiveFixture();
  @override
  Future<Object?> archiveRequest(Json request) =>
      archive.archiveRequest(request);
}

class _Delayed extends ThumbnailFixture {
  Completer<void>? dial, page;
  final extra = <Json>[];
  int failures = 0;
  final offsets = <int>[];
  @override
  Future<void> connect(String host, void Function(String) report) async {
    await dial?.future;
    await super.connect(host, report);
  }

  @override
  Future<Json> request(String url, [Json? body]) async {
    final q = Uri.parse(url).queryParameters;
    if (q['mode'] == 'body') {
      offsets.add(int.parse(q['offset']!));
      await page?.future;
      if (failures > 0) {
        failures--;
        throw TimeoutException('page');
      }
    }
    final data = await super.request(url, body);
    if (data['meta'] != null && data['files'] is List) {
      data['files'] = [...rows(data['files']), ...extra];
    }
    return data;
  }
}

void main() {
  final badge = find.byType(ReplyBadge);
  final image = find.byType(ThumbnailFrame);
  final decoded = find.descendant(of: image, matching: find.byType(RawImage));
  final field = find.byType(TextField).last;
  Future<void> paint(WidgetTester t) async {
    for (var i = 0; i < 60 && decoded.evaluate().isEmpty; i++) {
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await t.pump();
    }
    expect(decoded, findsOneWidget);
  }

  Future<void> mount(WidgetTester t, Workbench w) async {
    final container = ProviderContainer(
      overrides: [workbenchProvider.overrideWith((_) => w)],
    );
    await t.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const AssistantApp(),
      ),
    );
  }

  group('file projection', () {
    late _Delayed io;
    late Workbench w;
    void start() {
      io = _Delayed()..messages.removeAt(1);
      w = Workbench(io);
    }

    tearDown(() async {
      expect(io.writes, isEmpty);
      w.dispose();
      await io.events.close();
    });
    test(
      'cache uses only excerpt offsets and refuses malformed layout',
      () async {
        start();
        await w.connect(machine);
        final saved = w.saveScreen()!;
        await w.screenSaved;
        final key = 'launch-reading:v1:${w.host}';
        Future<LaunchReading?> read() =>
            LaunchReading.read(io, w.host, DraftUsage.owner(w.scope));
        final raw = obj(jsonDecode(saved.encoded));
        final row = rows(raw['rows']).last;
        final layout = ReplyLayout.decode(row)!;
        expect(layout.buttons.single.name, 'atlas.png');
        expect(layout.images, {ThumbnailFixture.path});
        for (final bad in [
          [
            [
              [true, -2, 1],
            ],
            0,
            [],
          ],
          [
            [
              [true, 999, 5],
            ],
            0,
            [],
          ],
          [
            [
              [
                true,
                0,
                1,
                [1, 1, 1, -1],
              ],
            ],
            0,
            [],
          ],
          [
            [],
            0,
            [0, 0],
          ],
          [
            [],
            0,
            [3],
          ],
          [
            [],
            0,
            [],
            {'grant': 'invalid'},
          ],
        ]) {
          row['references'] = bad;
          io.vault[key] = jsonEncode(raw);
          expect(await read(), isNull);
        }
        row.remove('references');
        io.vault[key] = jsonEncode(raw);
        expect(await read(), isNotNull);
        expect(io.reads, isEmpty);
      },
    );
    test(
      'a full document merges matching aliases, excludes code and denies conflicts',
      () async {
        start();
        await w.connect(machine);
        final row = w.messages.last;
        final file = w.replyFiles.files(row).single;
        final alias = ReplyFile(file.id, file.name, true, '', 'alias.png');
        final other = ReplyFile('e' * 64, 'other.md', false, '', 'other.md');
        const path = ThumbnailFixture.path;
        final links = ReplyLinks(
          w.replyFiles,
          row,
          '[second](other.md) [first]($path) [alias](alias.png)',
          {file: {}, alias: {}, other: {}},
        );
        expect(links.buttons, [other, file]);
        expect(links.missing, isEmpty);
        expect(links.lookup('alias.png'), same(alias));
        final altered = ReplyFile('9' * 64, file.name, true, '', path);
        final denied = ReplyLinks(w.replyFiles, row, io.detail, {altered: {}});
        expect(denied.lookup(path), isNull);
        expect(denied.buttons, isEmpty);
        expect(denied.missing, [path]);
        final fenced = ReplyLinks(
          w.replyFiles,
          row,
          '~~~\n${io.detail}\n~~~',
          {},
        );
        expect(fenced.buttons, isEmpty);
        expect(fenced.missing, isEmpty);
        final parsed = rowPaths(row, io.detail);
        expect(rowPaths(row, io.detail), same(parsed));
        expect(rowPaths(row, '[changed](other.md)'), {'other.md'});
        expect(
          displayReference('文件/报告.md'),
          displayReference(Uri.encodeFull('文件/报告.md')),
        );
        expect(displayReference('文件/%00.md'), isEmpty);
        expect(displayReference('%2f%2fhost/报告.md'), isEmpty);
      },
    );
    test(
      'display entries cannot cross changed authority or message identity',
      () async {
        start();
        io.paginate();
        await w.connect(machine);
        final row = w.messages.last, s = w.view!;
        final body = await BodyRead(Reading(w, row)).load(() => true);
        expect(body.files, isNotEmpty);
        final preview = w.bodies.displayCopy(s, w.replyFiles);
        expect(preview.lookup(s, row), isNull);
        expect(preview.display(s, row)?.text, io.detail);
        for (final changes in <Json>[
          {'turnId': 'other'},
          {'text': 'new'},
          {'version': '9' * 24},
          {'kind': 'processPage'},
          {'phase': 'analysis'},
          {
            'attachments': [
              {'type': 'file', 'name': 'other'},
            ],
          },
        ]) {
          expect(preview.display(s, {...row, ...changes}), isNull);
        }
        await w.disconnect(pause: true);
        io.account = '8' * 64;
        w.suspended = false;
        await w.connect(machine, resuming: true);
        expect(w.launchReading, isNull);
        expect(w.bodies.display(s, row), isNull);
        expect(w.bodies.lookup(s, row), isNull);
        expect(io.reads, isEmpty);
      },
    );

    testWidgets(
      'timeout, second pause and a late grant cannot resurrect a revoked image',
      (t) async {
        start();
        io.paginate();
        t.view.physicalSize = const Size(412, 1040);
        t.view.devicePixelRatio = 1;
        addTearDown(t.view.reset);
        await w.connect(machine);
        await mount(t, w);
        await t.pumpAndSettle();
        await paint(t);
        expect(find.text('展开正文'), findsNothing);
        final bounds = t.getRect(badge), action = t.getRect(field);
        Future<void> resume() async {
          w.suspended = false;
          await w.connect(machine, resuming: true);
          await t.pump();
          await t.pump();
        }

        await w.disconnect(pause: true);
        await t.pump();
        io.offsets.clear();
        io.reads.clear();
        io.failures = 2;
        await resume();
        expect(io.offsets, [0, 0]);
        expect(t.getRect(badge), bounds);
        expect(t.getRect(field), action);
        expect(find.text('正文未读完'), findsNothing);
        final old = io.page = Completer();
        await t.pump(const Duration(milliseconds: 610));
        expect(io.offsets, [0, 0, 0]);
        await w.disconnect(pause: true);
        await t.pump();
        expect(t.getRect(badge), bounds);
        expect(t.widget<ReplyBadge>(badge).onTap, isNull);
        io.page = null;
        io.revoked = true;
        await resume();
        await t.pumpAndSettle();
        old.complete();
        await t.pumpAndSettle();
        expect(badge, findsNothing);
        expect(find.text('查看引用路径'), findsNothing);
        expect(image, findsNothing);
        expect(io.reads, isEmpty);
        expect(w.bodies.lookup(w.view!, w.messages.last)?.files, isEmpty);
        await t.pumpWidget(const SizedBox());
        await w.disconnect();
      },
    );

    testWidgets(
      'rotation remeasures the preview and reduced motion skips the image fade',
      (t) async {
        start();
        t.view.devicePixelRatio = 1;
        t.view.physicalSize = const Size(420, 880);
        t.platformDispatcher.accessibilityFeaturesTestValue =
            const FakeAccessibilityFeatures(disableAnimations: true);
        addTearDown(t.platformDispatcher.clearAccessibilityFeaturesTestValue);
        addTearDown(t.view.reset);
        await w.connect(machine);
        await mount(t, w);
        await t.pumpAndSettle();
        await paint(t);
        await w.disconnect(pause: true);
        await t.pump();
        t.view.physicalSize = const Size(980, 720);
        await t.pumpAndSettle();
        List<Rect> frame() => [
          for (final f in [image, badge, field]) t.getRect(f),
        ];
        final landscape = frame();
        expect(landscape.first.size, const Size(384, 240));
        io.gate = Completer();
        w.suspended = false;
        await w.connect(machine, resuming: true);
        await t.pump();
        expect(frame(), landscape);
        io.gate!.complete();
        await paint(t);
        expect(frame(), landscape);
        final fade = find.descendant(of: image, matching: find.byType(Opacity));
        expect(t.widget<Opacity>(fade).opacity, 1);
        expect(
          w.timing.events.map((e) => e.stage),
          isNot(contains(Stage.referenceShift)),
        );
        await t.pumpWidget(const SizedBox());
        await w.disconnect();
      },
    );
    for (final cold in [false, true]) {
      testWidgets('paged image and blue label hold every frame, cold=$cold', (
        t,
      ) async {
        start();
        t.view.physicalSize = const Size(412, 1060);
        t.view.devicePixelRatio = 1;
        addTearDown(t.view.reset);
        io.paginate();
        await w.connect(machine);
        await mount(t, w);
        await t.pumpAndSettle();
        await paint(t);
        await t.pumpAndSettle();
        expect(find.text('展开正文'), findsNothing);
        final title = find.textContaining('点按图片可以查看原图', findRichText: true);
        List<Rect> frame() => [
          for (final f in [title, image, badge, field]) t.getRect(f),
        ];
        final initial = frame();
        Color? labelColor() =>
            DefaultTextStyle.of(t.element(find.text('atlas.png'))).style.color;
        final blue = labelColor();
        expect(blue, isNotNull);
        final previous = t.widget<ReplyBadge>(badge).onTap!;
        void check({required bool enabled}) {
          expect(frame(), initial);
          expect(labelColor(), blue);
          expect(t.widget<ReplyBadge>(badge).onTap != null, enabled);
          expect(find.text('正在补全正文…'), findsNothing);
          expect(find.text('查看引用路径'), findsNothing);
        }

        check(enabled: true);
        final screen = w.saveScreen()!;
        expect(screen.encoded, isNot(contains(io.descriptor['id'])));
        expect(screen.encoded, isNot(contains('projectPath')));
        expect(screen.encoded, isNot(contains('bodyLength')));
        await w.screenSaved;
        io.offsets.clear();
        io.reads.clear();
        io.dial = Completer();
        io.page = Completer();
        io.gate = Completer();
        await w.disconnect(pause: true);
        await t.pump();
        check(enabled: false);
        expect(decoded, findsNothing);
        previous();
        await t.tap(badge);
        expect(io.reads, isEmpty);
        expect(io.offsets, isEmpty);
        if (cold) {
          await t.pumpWidget(const SizedBox());
          w.dispose();
          w = Workbench(io);
          await mount(t, w);
        } else {
          w.suspended = false;
          unawaited(w.connect(machine, resuming: true));
        }
        await t.pump();
        check(enabled: false);
        for (var i = 0; i < 5; i++) {
          await t.pump(const Duration(milliseconds: 16));
          check(enabled: false);
        }
        expect(io.offsets, isEmpty);
        io.dial!.complete();
        await t.pump();
        await t.pump();
        check(enabled: false);
        expect(w.view, isNotNull);
        expect(w.bodies.lookup(w.view!, w.messages.last), isNull);
        expect(w.bodies.display(w.view!, w.messages.last)?.text, io.detail);
        expect(io.offsets, [0]);
        await t.pump(const Duration(milliseconds: 800));
        check(enabled: false);
        expect(io.reads, isEmpty);
        io.page!.complete();
        await t.pump();
        await t.pump();
        check(enabled: true);
        // Metadata and bytes share a preflight. Revalidate after download.
        final tail = ThumbnailFixture.title.runes.length;
        expect(io.offsets, [0, tail, tail]);
        expect(io.reads, hasLength(1));
        expect(decoded, findsNothing);
        io.gate!.complete();
        await paint(t);
        expect(io.offsets, [0, tail, tail, tail]);
        for (var i = 0; i < 10; i++) {
          await t.pump(const Duration(milliseconds: 16));
          check(enabled: true);
        }
        expect(io.reads, hasLength(1));
        expect(
          w.timing.events.map((e) => e.stage),
          contains(Stage.referenceFrame),
        );
        expect(
          w.timing.events.map((e) => e.stage),
          isNot(contains(Stage.referenceShift)),
        );
        await t.pumpWidget(const SizedBox());
        await w.disconnect();
      });
    }
    for (final dark in [false, true]) {
      testWidgets(
        'ordered aliases, wrapped filenames, attachment and summary, dark=$dark',
        (t) async {
          start();
          t.view.devicePixelRatio = 1;
          t.view.physicalSize = const Size(390, 1540);
          t.platformDispatcher.platformBrightnessTestValue = dark
              ? Brightness.dark
              : Brightness.light;
          t.platformDispatcher.textScaleFactorTestValue = dark ? 1.6 : 1;
          addTearDown(t.view.reset);
          addTearDown(t.platformDispatcher.clearPlatformBrightnessTestValue);
          addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
          const long = '一份很长的文件名需要换行保留第一帧的行高并保持原来的文字颜色.md';
          io.extra.add({
            'id': '9' * 64,
            'name': long,
            'reference': '/repo/$long',
            'references': ['alias.md'],
            'image': false,
          });
          io.messages.last['text'] =
              '[文档](/repo/$long) [别名](alias.md) [截图](${ThumbnailFixture.path}) [说明](missing.md)\n\n:codex-file-citation{path="alias.md"}';
          io.messages.first['attachments'] = [
            {'type': 'image', 'name': 'private-name.png', 'uploadId': second},
          ];
          final turn = TurnFixture();
          io.messages.insert(1, {...turn.event, 'turnId': 'demo', 'order': 1});
          await turn.events.close();
          await w.connect(machine);
          await mount(t, w);
          await t.pumpAndSettle();
          final paths = find.byType(InlineDocumentIcon).first;
          expect(find.text('查看引用路径'), findsNothing);
          expect(find.byType(InlineDocumentIcon), findsNWidgets(5));
          final changes = find.byType(ChangeSummary);
          List<Rect> frame() => [
            for (final f in [badge.at(0), changes, paths, badge.at(1), field])
              t.getRect(f),
          ];
          expect(badge, findsNWidgets(2));
          expect(t.widgetList<ReplyBadge>(badge).map((v) => v.label.name), [
            'private-name.png',
            'atlas.png',
          ]);
          final before = frame();
          final saved = w.saveScreen()!;
          final data = saved.encoded;
          for (final value in [
            'private-name.png',
            second,
            'uploadId',
            'lib/projects.dart',
            'fileSummary',
            '9' * 64,
            'd' * 64,
          ]) {
            expect(data, isNot(contains(value)), reason: value);
          }
          await w.screenSaved;
          await w.disconnect(pause: true);
          await t.pump();
          expect(frame(), before);
          expect(find.text('private-name.png'), findsOneWidget);
          expect(
            t.widgetList<ReplyBadge>(badge).every((v) => v.onTap == null),
            isTrue,
          );
          expect(t.widget<ChangeSummary>(changes).onTap, isNull);
          await t.tap(paths);
          await t.pump();
          expect(io.reads, isEmpty);
          expect(find.byType(BottomSheet), findsNothing);
          await t.pumpWidget(const SizedBox());
          w.dispose();
          w = Workbench(io);
          io.dial = Completer();
          await mount(t, w);
          await t.pump();
          expect(frame(), before);
          expect(find.text('private-name.png'), findsNothing);
          expect(t.widget<ReplyBadge>(badge.first).label.name, isEmpty);
          io.dial!.complete();
          await t.pump();
          await t.pump();
          expect(frame(), before);
          expect(io.reads, isEmpty);
          await t.pumpWidget(const SizedBox());
          await w.disconnect();
        },
      );
    }
  });
  for (final temporary in [true, false]) {
    testWidgets(
      'side chat keeps its own paged reference during recheck, temporary=$temporary',
      (t) async {
        final io = _Side(), w = Workbench(io);
        addTearDown(() async {
          w.dispose();
          await io.events.close();
          await io.ledger.events.close();
          await io.archive.events.close();
        });
        t.view.physicalSize = const Size(480, 1080);
        t.view.devicePixelRatio = 1;
        addTearDown(t.view.reset);
        await w.connect(machine);
        await t.pumpWidget(MaterialApp(home: SidePage(SideSpace(w))));
        await t.pumpAndSettle();
        if (temporary) {
          await t.tap(find.text('临时侧聊'));
          await t.pumpAndSettle();
        }
        await t.tap(find.text(temporary ? '临时验证方案' : '对比两种缓存策略'));
        await t.pumpAndSettle();
        final inline = find.byType(InlineDocumentIcon);
        final original = t.getRect(inline);
        expect(find.textContaining('缓存策略', findRichText: true), findsWidgets);
        expect(badge, findsNothing);
        await w.disconnect(pause: true);
        await t.pump();
        expect(t.getRect(inline), original);
        expect(
          w.timing.events.map((e) => e.stage),
          contains(Stage.referenceFrame),
        );
        await t.tapAt(t.getCenter(inline));
        await t.pump();
        expect(find.byType(BottomSheet), findsNothing);
        w.suspended = false;
        await w.connect(machine, resuming: true);
        await t.pump();
        expect(t.getRect(inline), original);
        await t.pumpAndSettle();
        expect(t.getRect(inline), original);
        expect(inline, findsOneWidget);
        expect(io.calls.where((p) => p.contains('/files/')), isEmpty);
        expect(io.writes, isEmpty);
        await t.pumpWidget(const SizedBox());
        await w.disconnect();
      },
    );
  }
}
