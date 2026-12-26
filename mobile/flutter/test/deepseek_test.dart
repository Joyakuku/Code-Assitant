import 'dart:convert';
import 'dart:typed_data';
import 'package:code_assistant/attachments.dart';
import 'package:code_assistant/composer.dart';
import 'package:code_assistant/gateway.dart';
import 'package:code_assistant/history_image.dart';
import 'package:code_assistant/main.dart';
import 'package:code_assistant/message_queue.dart';
import 'package:code_assistant/reading.dart';
import 'package:code_assistant/transport.dart';
import 'package:code_assistant/tasks.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'deep_fixture.dart';
import 'file_fixture.dart';
import 'fixture.dart';
import 'project_fixture.dart';

void main() {
  late DeepFixture io;
  late Workbench w;
  late ProviderContainer store;
  TestDocument image() => TestDocument('图 + #.png', base64Decode(samplePng));
  setUp(() async {
    io = DeepFixture()..deepSample();
    store = ProviderContainer(
      overrides: [transportProvider.overrideWithValue(io)],
    );
    w = store.read(workbenchProvider);
    await w.connect(machine);
    await w.choose(w.api.entries.last);
    expect(w.view!.deep, isTrue);
  });
  tearDown(() async {
    store.dispose();
    await io.events.close();
  });
  test(
    'manual DSH uses the session grant and honors optional version locks',
    () {
      final current = w.view!;
      Snapshot sample(Json session, {bool locked = false}) =>
          Snapshot(current.chat, {
            ...current.wire,
            'session': {...obj(current.wire['session']), ...session},
            'capabilities': {...current.caps, 'optimisticLock': locked},
          });
      expect(sample({}).writable, isTrue);
      expect(sample({'connectionState': 'unknown'}).writable, isFalse);
      expect(sample({'connected': false}).writable, isFalse);
      expect(sample({'draftAccountIdentity': 'b' * 64}).writable, isFalse);
      expect(sample({}, locked: true).writable, isFalse);
      expect(sample({'web': {}}).writable, isFalse);
      final locked = sample({
        'web': {'version': 'd' * 24, 'live': true},
      }, locked: true);
      expect(locked.writable, isTrue);
      expect(locked.proof, isNot(current.proof));
    },
  );

  test(
    'desktop image signatures match the gateway and reject extension spoofing',
    () async {
      for (final e in {
        'GIF89a': 'image/gif',
        'GIF87a': 'image/gif',
        'RIFF----WEBP': 'image/webp',
        '\xff\xd8\xff': 'image/jpeg',
        'RIFF': null,
        'webp': null,
      }.entries) {
        expect(imageType(latin1.encode(e.key)), e.value);
      }
      await expectLater(
        w.uploadAttachment(w.view!, TestDocument('fake.png', Uint8List(20))),
        throwsStateError,
      );
      expect(io.posted, isEmpty);
      await expectLater(
        w.attachReference(w.view!, 'lib', true),
        throwsStateError,
      );
    },
  );
  test(
    'only-image delivery binds original session and omits Codex fields',
    () async {
      await w.uploadAttachment(w.view!, image());
      final id = w.files.single.id, uri = Uri.parse(io.posted.single);
      expect(uri.path, '/api/desktop-sessions/deepseek/uploads');
      expect(uri.queryParameters, {
        'name': '图 + #.png',
        'sessionId': first,
        'id': id,
      });
      expect(io.uploads[id]!.containsKey('sha256'), isFalse);
      await w.open(w.chats[1]);
      expect(w.files, isEmpty);
      await w.open(w.chats.first);
      expect(w.canSubmit, isTrue);
      expect(await w.act(w.view!, 'send'), isTrue);
      expect(io.bodies.single['attachments'], [id]);
      expect(io.bodies.single['text'], '');
      expect(io.bodies.single.keys, isNot(contains('references')));
      expect(io.bodies.single.keys, isNot(contains('uiLocale')));
      expect(w.files, isEmpty);
    },
  );
  test('profile and special session component survive all image routes', () {
    final entry = Entry('deepseek:${'b' * 32}', '工作', true);
    final chat = Chat(entry, {'id': 'one + &#'});
    final s = Snapshot(chat, {
      ...w.view!.wire,
      'session': {...w.view!.meta, 'id': chat.id},
    });
    final file = DraftAttachment.pending(
      '1.png',
      image().bytes,
      expectedImage: 'image/png',
    );
    for (final post in [true, false]) {
      final uri = Uri.parse(file.route(s, post: post));
      expect(uri.queryParameters['entry'], entry.id);
      expect(uri.queryParameters['sessionId'], chat.id);
      expect(uri.hasFragment, isFalse);
      if (!post) expect(uri.path, endsWith('/uploads/${file.id}/preview'));
    }
  });
  test(
    'lost upload uses only original GET with digest verification and no POST replay',
    () async {
      io.lostUpload = true;
      await expectLater(w.uploadAttachment(w.view!, image()), throwsStateError);
      await w.reconnect();
      final pending = w.files.single;
      expect(w.canSubmit, isFalse);
      io.badDigest = true;
      await expectLater(w.checkAttachment(pending), throwsStateError);
      io.badDigest = false;
      await w.checkAttachment(pending);
      expect(w.canSubmit, isTrue);
      expect(
        io.calls.where(
          (p) => p.contains(
            '/uploads/${pending.id}/preview?sessionId=$first&download=1',
          ),
        ),
        hasLength(2),
      );
      expect(io.posted, hasLength(1));
      expect(io.writes, isEmpty);
    },
  );
  test(
    'mismatched type and forged matching ETag never release a draft',
    () async {
      io.badReceipt = true;
      await expectLater(w.uploadAttachment(w.view!, image()), throwsStateError);
      final file = w.files.single;
      final wrong = BinaryResponse(
        200,
        file.size,
        '"${file.row['sha256']}"',
        '',
        Stream.value(Uint8List(file.size)),
      );
      await expectLater(file.reconcile(wrong, () => true), throwsStateError);
      expect(w.canSubmit, isFalse);
    },
  );
  test(
    'revocation and different account block upload and image delivery',
    () async {
      await w.uploadAttachment(w.view!, image());
      io.attachments = false;
      expect(await w.act(w.view!, 'send'), isFalse);
      await w.refresh();
      expect(w.canSubmit, isFalse);
      expect(canUpload(w.view!), isFalse);
      io.attachments = true;
      io.account = 'd' * 64;
      await w.reconnect();
      expect(w.files, isEmpty);
      expect(io.writes, isEmpty);
    },
  );
  test('history reads the bound native ID and checks watch version', () async {
    final item = w.messages.first;
    final source = HistoryImage(Reading(w, item), 0);
    expect(
      source.path,
      '/api/desktop-sessions/deepseek/images/${DeepFixture.imageId}?sessionId=$first&download=1',
    );
    expect(await source.load(), image().bytes);
    io.watchVersion = 'c' * 24;
    await expectLater(source.load(), throwsStateError);
    final attachment = rows(item['attachments']).first;
    attachment['uploadId'] = second;
    expect(source.current, isFalse);
    expect(io.writes, isEmpty);
  });
  test(
    'only invocable skills enter native plugins and survive reconnect',
    () async {
      final page = await w.skills(w.view!, w.generation, [], query: '回归');
      expect(page.items.single.name, 'review');
      await w.configure(
        w.view!,
        w.generation,
        Composition(mode: 'plan', selected: page.items),
      );
      await w.edit('核对列表');
      await w.reconnect();
      io.changeSkill = true;
      expect(await w.act(w.view!, 'send'), isFalse);
      io.changeSkill = false;
      io.disabled = true;
      expect(await w.act(w.view!, 'send'), isFalse);
      io.disabled = false;
      expect(await w.act(w.view!, 'send'), isTrue);
      expect(io.bodies.single['plugins'], ['review']);
      expect(io.bodies.single['workMode'], 'plan');
      expect(io.bodies.single.containsKey('skills'), isFalse);
    },
  );
  test('native access requires the same confirmed option and label', () async {
    final catalog = await w.permissions(w.view!, w.generation);
    expect(catalog.label('audit'), '仅供审阅');
    final args = {
      'preset': 'audit',
      'label': catalog.label('audit'),
      'confirmed': true,
    };
    for (final flag in <Json>[
      {'disabled': true},
      {'available': false},
      {'available': 'unknown'},
      {'disabled': 0},
    ]) {
      io.accessFlags = flag;
      expect(await w.act(w.view!, 'permissions', args), isFalse);
    }
    expect(io.writes, isEmpty);
    io.accessFlags = {};
    io.accessLabel = '变化';
    expect(await w.act(w.view!, 'permissions', args), isFalse);
    io.accessLabel = '仅供审阅';
    expect(
      await w.act(w.view!, 'permissions', {...args, 'confirmed': false}),
      isFalse,
    );
    expect(await w.act(w.view!, 'permissions', args), isTrue);
    expect(io.writes.single, endsWith('/deepseek/access'));
    expect(io.bodies.single.keys, unorderedEquals(['mode', 'sessionId', 'id']));
    expect(io.permission, 'audit');
  });
  test(
    'native goal operations preserve draft and compare ID and revision',
    () async {
      await w.edit('先保留这份草稿');
      Future<bool> command(String op, [String text = '']) =>
          w.act(w.view!, 'composer-action', {'action': op, 'objective': text});
      expect(await command('create', '测试'), isTrue);
      expect(io.bodies.last['workMode'], 'goal');
      expect(io.writes.last, endsWith('/deepseek/send'));
      io.goalStatus = 'active';
      await w.refresh();
      io.goalRevision++;
      expect(await command('pause'), isFalse);
      await w.refresh();
      expect(await command('pause'), isTrue);
      expect(io.bodies.last['expected'], {'goalId': 'original', 'revision': 4});
      io.goalStatus = 'paused';
      await w.refresh();
      for (final op in ['edit', 'resume', 'cancel']) {
        expect(await command(op, op == 'edit' ? '修改' : ''), isTrue);
        expect(io.bodies.last['operation'], op == 'cancel' ? 'clear' : op);
      }
      expect(await command('compact'), isTrue);
      expect(io.bodies.last.keys, unorderedEquals(['sessionId', 'id']));
      expect(w.draft, '先保留这份草稿');
    },
  );
  for (final mode in ['queue', 'steer']) {
    test(
      'native $mode rechecks active turn and accepts native receipt without id',
      () async {
        io.active = true;
        await w.refresh();
        await w.edit('补充');
        expect(w.view!.liveModes(w.composition), contains(mode));
        io.turn = 'replacement';
        expect(await w.act(w.view!, mode), isFalse);
        await w.refresh();
        expect(await w.act(w.view!, mode), isTrue);
        expect(io.writes.single, endsWith('/deepseek/send'));
        expect(io.bodies.single['sessionId'], first);
        expect(io.bodies.single.containsKey('workMode'), isFalse);
        expect(w.draft, isEmpty);
      },
    );
  }
  test('no Codex receipt endpoint after uncertain native steer', () async {
    io.active = true;
    io.lose = true;
    await w.refresh();
    await w.edit('保留');
    expect(await w.act(w.view!, 'steer'), isFalse);
    await w.reconnect();
    expect(w.canCheckMessage, isFalse);
    expect(w.pending, startsWith('steer:'));
    await expectLater(w.checkMessage(), throwsStateError);
    expect(io.writes, hasLength(1));
    expect(w.draft, '保留');
  });
  test(
    'stopping one task revalidates label and membership, never cancels the parent',
    () async {
      final reader = TaskReader(w), items = (await reader.list()).items;
      expect(items.last.stoppable, isFalse);
      Future<bool> stop() => w.act(w.view!, 'stop-task', {'task': items.first});
      io.jobTitle = '另一个任务';
      expect(await stop(), isFalse);
      io.jobTitle = items.first.title;
      io.runningJob = false;
      expect(await stop(), isFalse);
      io.runningJob = true;
      expect(await stop(), isTrue);
      expect(io.bodies.single['taskId'], 'job:build');
      expect(
        io.bodies.single.keys,
        unorderedEquals(['taskId', 'id', 'sessionId']),
      );
      expect(io.writes.single, endsWith('/deepseek/stop-task'));
      expect((await reader.list()).items.first.stoppable, isFalse);
    },
  );
  test(
    'uncertain stop retains durable marker and refuses any second stop',
    () async {
      final row = (await TaskReader(w).list()).items.first;
      io.wrong = true;
      expect(await w.act(w.view!, 'stop-task', {'task': row}), isFalse);
      await w.reconnect();
      expect(w.pending, isNotEmpty);
      expect(await w.act(w.view!, 'stop-task', {'task': row}), isFalse);
      expect(io.writes, hasLength(1));
    },
  );
  testWidgets(
    'native image picker hides files and permission dialog can cancel',
    (t) async {
      await t.pumpWidget(
        UncontrolledProviderScope(
          container: store,
          child: const AssistantApp(),
        ),
      );
      await t.pumpAndSettle();
      Future<void> tap(Finder f) async {
        await t.ensureVisible(f);
        await t.pumpAndSettle();
        await t.tap(f);
        await t.pumpAndSettle();
      }

      expect(find.byTooltip('添加附件'), findsNothing);
      await tap(find.byTooltip('对话工具'));
      expect(find.text('选择图片'), findsOneWidget);
      expect(find.text('选择文件'), findsNothing);
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      await tap(find.byTooltip('对话工具'));
      await tap(find.text('对话权限'));
      await tap(find.text('仅供审阅'));
      expect(find.textContaining('审批要求'), findsOneWidget);
      await tap(find.text('取消'));
      expect(io.writes, isEmpty);
    },
  );
}
