import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:code_assistant/composer_controls.dart';
import 'package:code_assistant/dialogs.dart';
import 'package:code_assistant/gateway.dart';
import 'package:code_assistant/sketch_ink.dart';
import 'package:code_assistant/sketch_protocol.dart';
import 'package:code_assistant/sketch_source.dart';
import 'package:code_assistant/transport.dart';
import 'package:code_assistant/workbench.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'control_fixture.dart';
import 'fixture.dart';

const sketchId = 'aaaaaaaa-aaaa-5aaa-8aaa-aaaaaaaaaaaa';

class _DrawingFixture extends ControlFixture {
  bool sketch = true,
      offer = true,
      lost = false,
      wrongHash = false,
      wrongForm = false;
  bool staleAfterUpload = false, deniedAfterUpload = false;
  final List<String> pushes = [], checks = [];
  Json accepted = {};
  int deadline = DateTime.now().millisecondsSinceEpoch ~/ 1000 + 1500;
  Json get proof => {
    'id': 'async:1:ask',
    'version': version,
    'scope': version,
    if (offer) ...{
      'sketchRequest': true,
      'imageMessage': true,
      'directImageResult': false,
      'sketch': sketchId,
      'expires': deadline,
      'baseImage': '',
    },
  };
  Json get card => {
    'id': 'async:1:ask',
    'supported': true,
    'method': asyncQuestionMethod,
    'sketchProof': {'grant': sketchId, 'expires': deadline},
    'params': {
      'questions': [
        {
          'question': '请标注需要保留的区域。',
          'id': 'where',
          'allowCustom': true,
          'options': [
            for (final name in [
              '绘制回答（草图 v1）',
              '文字说明',
              wrongForm ? '其他' : '暂不提供',
            ])
              {'label': name},
          ],
        },
      ],
    },
  };
  @override
  Future<Json> request(String path, [Json? body]) async {
    if (path.startsWith('/api/sketch-upload?')) {
      checks.add(path);
      if (body != null) throw StateError('status must be read only');
      return wrongHash ? {...accepted, 'sha256': 'bad'} : accepted;
    }
    final reply = await super.request(path, body);
    if (sketch && reply['meta'] != null) {
      final meta = obj(reply['meta']);
      meta['requests'] = [card];
      meta['approvalVersions'] = [proof];
      if (deniedAfterUpload && pushes.isNotEmpty) {
        obj(meta['access'])['canApprove'] = false;
      }
    }
    return reply;
  }

  @override
  Future<Json> upload(String path, Uint8List data) async {
    if (!path.startsWith('/api/sketch-upload?')) {
      return super.upload(path, data);
    }
    pushes.add(path);
    accepted = {
      'size': data.length,
      'sha256': sha256.convert(data).toString(),
      'image': 'image/png',
    };
    if (staleAfterUpload) version = 'f' * 24;
    if (lost) throw TimeoutException('lost');
    return wrongHash ? {...accepted, 'sha256': 'bad'} : accepted;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _DrawingFixture io;
  late Workbench w;
  late ProviderContainer store;
  setUp(() async {
    io = _DrawingFixture();
    store = ProviderContainer(
      overrides: [transportProvider.overrideWithValue(io)],
    );
    w = store.read(workbenchProvider);
    await w.connect(machine);
    await w.edit('保留主聊原草稿');
  });
  tearDown(() async {
    store.dispose();
    await io.events.close();
  });

  test(
    'matching prose or a forged field without the gateway grant cannot enable drawing',
    () async {
      expect(sketchAvailable(obj(w.view!.cards.single['sketchProof'])), isTrue);
      io.offer = false;
      await w.refresh();
      expect(w.view!.cards.single.containsKey('sketchProof'), isFalse);
      io.offer = true;
      io.wrongForm = true;
      await w.refresh();
      expect(w.view!.cards.single.containsKey('sketchProof'), isFalse);
      expect(io.pushes, isEmpty);
      expect(io.writes, isEmpty);
    },
  );

  test(
    'a fabricated drawing answer or submission cannot bypass the verified preview',
    () async {
      final s = w.view!, card = s.cards.single;
      final response = {
        'answers': {
          'where': ['任意伪造答案'],
        },
        'sketch': sketchId,
        'submission': uuid.v4(),
      };
      expect(
        await w.act(s, 'respond', {
          'requestId': card['id'],
          'version': card['version'],
          'response': response,
        }),
        isFalse,
      );
      expect(io.pushes, isEmpty);
      expect(io.writes, isEmpty);
    },
  );

  test(
    'a single pointer owns each mark and 512 strokes are bounded and reversible',
    () {
      final ink = SketchInk();
      addTearDown(ink.dispose);
      ink.start(1, Offset.zero);
      ink.move(2, const Offset(100, 50));
      ink.end(2, const Offset(100, 50));
      expect(ink.count, 0);
      ink.end(1);
      expect(ink.active, isFalse);
      for (int i = 0; i < 530; i++) {
        ink.tool = DrawingTool.values[i % 4];
        ink.start(i, Offset.zero);
        ink.end(i, const Offset(10, 10));
      }
      expect(ink.count, 512);
      expect(ink.full, isTrue);
      ink.undo();
      expect(ink.full, isFalse);
      ink.redo();
      expect(ink.count, 512);
      ink.clear();
      expect(ink.count, 0);
      ink.redo();
      expect(ink.count, 1);
      ink.clear(replacingBase: true);
      expect(ink.canRedo, isFalse);
    },
  );

  test(
    'canvas exports a real PNG with ink and erases only the transparent layer',
    () async {
      final ink = SketchInk();
      addTearDown(ink.dispose);
      final recorder = ui.PictureRecorder();
      final bg = ui.Canvas(recorder);
      bg.drawColor(Colors.green, ui.BlendMode.src);
      final picture = recorder.endRecording();
      final base = await picture.toImage(768, 690);
      picture.dispose();
      addTearDown(base.dispose);
      Future<List<int>> pixel() async {
        final png = await ink.export(base);
        final decoded = await decodeSketchBase(png, () async => false);
        expect(decoded!.width, 768);
        expect(decoded.height, 690);
        final bytes = await decoded.toByteData();
        decoded.dispose();
        final offset = (75 * 768 + 75) * 4;
        return Uint8List.sublistView(bytes!, offset, offset + 4);
      }

      ink.start(0, const Offset(50, 50));
      ink.end(0, const Offset(100, 100));
      expect(await pixel(), [36, 87, 212, 255]);
      ink.tool = DrawingTool.erase;
      ink.start(1, const Offset(65, 65));
      ink.end(1, const Offset(95, 95));
      expect(await pixel(), [76, 175, 80, 255]);
    },
  );

  Future<void> tap(WidgetTester t, String text) async {
    final button = find.text(text).last;
    await t.ensureVisible(button);
    await t.pumpAndSettle();
    await t.tap(button);
    await t.pumpAndSettle();
  }

  Future<void> open(WidgetTester t, {bool tools = false}) async {
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => tools
                  ? ComposerControls(w).menu(context)
                  : respond(context, w, w.view!, w.view!.cards.single),
              child: const Text('打开'),
            ),
          ),
        ),
      ),
    );
    await tap(t, '打开');
  }

  Future<void> draw(WidgetTester t, {bool draft = false}) async {
    await tap(t, draft ? '草图绘制' : '绘制回答');
    await tap(t, '箭头');
    final surface = find.byKey(const ValueKey('sketch-ink'));
    await t.ensureVisible(surface);
    await t.pumpAndSettle();
    await t.drag(surface, const Offset(80, 90));
    await t.pumpAndSettle();
    await tap(t, '撤销');
    await tap(t, '重做');
    final button = find.text(draft ? '加入草稿' : '完成');
    await t.ensureVisible(button);
    await t.pumpAndSettle();
    await t.runAsync(() async {
      await t.tap(button);
      for (int i = 0; i < 100; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        if (draft
            ? io.posted.isNotEmpty
            : w.questionForms.open(w.view!.cards.single).drawing != null) {
          break;
        }
      }
    });
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
  }

  testWidgets('draft canvas adds one attachment and never sends the message', (
    t,
  ) async {
    io.sketch = false;
    await w.refresh();
    await open(t, tools: true);
    await draw(t, draft: true);
    expect(io.posted, hasLength(1));
    expect(w.files.single.name, '草图.png');
    expect(w.draft, '保留主聊原草稿');
    expect(io.writes, isEmpty);
    expect(io.pushes, isEmpty);
  });

  testWidgets(
    'finished drawing stays a preview until explicitly sent; plain text and defer survive',
    (t) async {
      await open(t);
      await draw(t);
      expect(find.text('继续标注'), findsOneWidget);
      expect(io.pushes, isEmpty);
      await t.enterText(find.byType(TextField), '用户说明');
      await tap(t, '稍后回答');
      expect(io.writes, isEmpty);
      await tap(t, '打开');
      expect(find.text('用户说明'), findsOneWidget);
      await tap(t, '发送回答');
      expect(io.pushes, hasLength(1));
      final args = Uri.parse(io.pushes.single).queryParameters;
      expect(args['grant'], sketchId);
      expect(args['account'], io.account);
      expect(args['sid'], first);
      final reply = obj(io.bodies.single['response']);
      expect(reply['submission'], args['submission']);
      expect(reply['sketch'], sketchId);
      expect(obj(reply['answers'])['where'].single, contains('用户说明'));
      expect(w.files, isEmpty);
      expect(w.draft, '保留主聊原草稿');
    },
  );

  testWidgets(
    'a missing upload receipt requires an explicit GET and a separate send',
    (t) async {
      io.lost = true;
      await open(t);
      await draw(t);
      await tap(t, '发送回答');
      expect(io.pushes, hasLength(1));
      expect(io.writes, isEmpty);
      io.wrongHash = true;
      await tap(t, '核对上传');
      expect(io.writes, isEmpty);
      expect(io.pushes, hasLength(1));
      io.wrongHash = false;
      await tap(t, '核对上传');
      expect(io.checks, [io.pushes.single, io.pushes.single]);
      expect(io.writes, isEmpty);
      await tap(t, '发送回答');
      expect(io.pushes, hasLength(1));
      expect(io.writes, hasLength(1));
    },
  );

  testWidgets(
    'expiry keeps text-only, decline and skip choices without stale bytes',
    (t) async {
      io.deadline = DateTime.now().millisecondsSinceEpoch ~/ 1000 - 1;
      await w.refresh();
      await open(t);
      expect(find.textContaining('草图请求已过期'), findsOneWidget);
      expect(find.text('绘制回答'), findsNothing);
      expect(find.text('跳过此题'), findsOneWidget);
      await t.enterText(find.byType(TextField), '改用文字');
      await tap(t, '发送回答');
      expect(io.pushes, isEmpty);
      expect(obj(io.bodies.single['response']), {
        'answers': {
          'where': ['改用文字'],
        },
      });
    },
  );

  testWidgets(
    'large text at narrow width keeps tools, edits and the original draft on cancel',
    (t) async {
      t.view.physicalSize = const Size(320, 580);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      t.platformDispatcher.textScaleFactorTestValue = 1.9;
      addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
      await open(t);
      await tap(t, '绘制回答');
      await tap(t, '矩形');
      final board = find.byKey(const ValueKey('sketch-ink'));
      await t.ensureVisible(board);
      await t.pumpAndSettle();
      await t.drag(board, const Offset(45, 49));
      await t.pumpAndSettle();
      await t.pageBack();
      await t.pumpAndSettle();
      await tap(t, '取消');
      await tap(t, '底图');
      await tap(t, '更换底图');
      await tap(t, '取消');
      await t.pageBack();
      await t.pumpAndSettle();
      await tap(t, '放弃');
      expect(find.text('发送回答'), findsOneWidget);
      expect(io.pushes, isEmpty);
      expect(io.writes, isEmpty);
      expect(w.draft, '保留主聊原草稿');
      expect(t.takeException(), isNull);
      await tap(t, '稍后回答');
    },
  );

  testWidgets(
    'drawing without original bytes can retry or cancel to a text response',
    (t) async {
      await open(t);
      await t.enterText(find.byType(TextField), '已保存说明');
      await draw(t);
      await tap(t, '移除草图，改用文字');
      await tap(t, '发送回答');
      expect(io.pushes, isEmpty);
      expect(obj(io.bodies.single['response']), {
        'answers': {
          'where': ['已保存说明'],
        },
      });
    },
  );

  test('only a verified primary Web profile accepts a DSH drawing grant', () {
    Snapshot source(String id, {bool live = true, bool enabled = true}) =>
        Snapshot(
          Chat(Entry(id, 'DSH', false), {'id': 'web-session', 'cwd': '/demo'}),
          {
            'rows': <Json>[],
            'session': {
              'id': 'web-session',
              'draftAccountIdentity': io.account,
              'connected': true,
              'cwd': '/demo',
              'capabilities': {'send': true},
              'connectionState': 'ready',
              'status': 'idle',
              'requests': [
                {...io.card, 'method': 'tool/requestUserInput'},
              ],
              'approvalVersions': [io.proof],
              'web': {'live': live, 'version': io.version, 'sketchV1': enabled},
            },
          },
        );
    final verified = source('deepseek');
    expect(sketchAvailable(obj(verified.cards.single['sketchProof'])), isTrue);
    expect(source('deepseek', live: false).cards, isEmpty);
    expect(
      sketchAvailable(
        obj(source('deepseek', enabled: false).cards.single['sketchProof']),
      ),
      isFalse,
    );
    expect(
      sketchAvailable(
        obj(source('deepseek:${'a' * 32}').cards.single['sketchProof']),
      ),
      isFalse,
    );
  });

  for (final change in ['version', 'permission']) {
    testWidgets('a changed $change after binary upload cannot send an answer', (
      t,
    ) async {
      io.staleAfterUpload = change == 'version';
      io.deniedAfterUpload = change == 'permission';
      await open(t);
      await draw(t);
      await tap(t, '发送回答');
      expect(io.pushes, hasLength(1));
      expect(io.writes, isEmpty);
      expect(w.draft, '保留主聊原草稿');
    });
  }
}
