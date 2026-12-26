import '../test/index_preview.dart' show seedLegacy;
import '../test/device_startup_fixture.dart';
import 'package:code_assistant/reference_inline.dart';
import 'package:code_assistant/reading_position.dart';
import 'package:code_assistant/search_mark.dart';
import 'package:code_assistant/retained_page.dart';
import 'package:code_assistant/conversation.dart' show CodeLayout, CodeBlock;
import 'package:code_assistant/network_timing.dart';
import 'package:code_assistant/timing_page.dart';
import '../test/usage_fixture.dart';
import 'package:code_assistant/settings_page.dart';
import 'dart:async';
import '../test/child_feed_fixture.dart';
import '../test/queue_follow_fixture.dart';
import '../test/rail_fixture.dart';
import '../test/root_feed_fixture.dart';
import '../test/side_resume_fixture.dart';
import '../test/park_fixture.dart';
import 'package:code_assistant/timing.dart';
import 'package:xterm/xterm.dart' show TerminalView;
import '../test/document_fixture.dart';
import '../test/tab_fixture.dart';
import 'package:code_assistant/project_page.dart';
import 'package:code_assistant/draft_cursor.dart';
import 'package:code_assistant/document_markdown.dart';
import 'package:code_assistant/offline_file_page.dart';
import 'package:code_assistant/document_reader.dart';
import '../test/picker_fixture.dart';
import 'package:code_assistant/queue_page.dart';
import '../test/control_fixture.dart';
import '../test/creation_fixture.dart';
import 'package:code_assistant/reply_thumbnail.dart';
import '../test/thumbnail_fixture.dart';
import '../test/tail_fixture.dart';
import 'package:code_assistant/side_chat.dart';
import '../test/body_fixture.dart';
import 'package:code_assistant/inline_body.dart';
import 'package:code_assistant/history_image.dart';
import 'package:code_assistant/reading.dart';
import 'package:code_assistant/offline_page.dart';
import 'package:code_assistant/offline_capture.dart';
import '../test/desktop_fixture.dart';
import '../test/preview_fixture.dart';
import '../test/process_fixture.dart';
import '../test/folding_fixture.dart';
import '../test/window_media_fixture.dart';
import '../test/window_fixture.dart';
import 'package:code_assistant/session_window.dart';
import '../test/delta_fixture.dart';
import '../test/turn_fixture.dart';
import '../test/transfer_fixture.dart';
import '../test/alert_fixture.dart';
import 'package:code_assistant/task_alerts.dart';
import '../test/terminal_fixture.dart';
import 'package:code_assistant/side_page.dart';
import '../test/side_reply_fixture.dart';
import "../test/side_fixture.dart";
import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:code_assistant/offline.dart';
import '../test/project_fixture.dart';
import 'package:code_assistant/main.dart';
import 'package:code_assistant/transport.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import '../test/fixture.dart';
import '../test/reply_fixture.dart';
import '../test/deep_fixture.dart';
import '../test/deep_session_fixture.dart';
import '../test/file_fixture.dart';

class NativeMailFixture extends ReplyFixture {
  final native = PrivateTransport();
  final prefix = 'mail-${DateTime.now().microsecondsSinceEpoch}';
  final names = <String>{};
  String scoped(String name) {
    final key = name.replaceFirst(':', ':$prefix:');
    names.add(key);
    return key;
  }

  bool local(String name) => const {
    'pending',
    'draft',
    'quotes',
    'files',
    'composition',
    'outbox',
    'cursor',
  }.contains(name.split(':').first);
  @override
  Future<String?> read(String name) =>
      local(name) ? native.read(scoped(name)) : super.read(name);
  @override
  Future<void> save(String name, String? value) =>
      local(name) ? native.save(scoped(name), value) : super.save(name, value);
  @override
  Future<bool> replaceDraft(
    Map<String, String?> expected,
    Map<String, String?> changes,
  ) => native.replaceDraft(
    expected.map((k, v) => MapEntry(scoped(k), v)),
    changes.map((k, v) => MapEntry(scoped(k), v)),
  );
}

class AndroidReadingFixture extends ReplyFixture {
  final native = PrivateTransport();
  final prefix = 'test-reading-${DateTime.now().microsecondsSinceEpoch}:';
  @override
  Future<String?> read(String name) => name.startsWith('reading:')
      ? native.read('$prefix$name')
      : super.read(name);
  @override
  Future<void> save(String name, String? data) => name.startsWith('reading:')
      ? native.save('$prefix$name', data)
      : super.save(name, data);
}

class AndroidQuoteFixture extends ReplyFixture {
  final native = PrivateTransport();
  final prefix = 'test-quotes-${DateTime.now().microsecondsSinceEpoch}:';
  @override
  Future<String?> read(String name) => name.startsWith('quotes:')
      ? native.read('$prefix$name')
      : super.read(name);
  @override
  Future<void> save(String name, String? data) => name.startsWith('quotes:')
      ? native.save('$prefix$name', data)
      : super.save(name, data);
}

class NativeArchiveFixture extends ReplyFixture {
  final native = PrivateTransport();
  @override
  Future<Object?> archiveRequest(Json request) =>
      native.archiveRequest(request);
}

class AndroidCreationFixture extends CreationFixture {
  final native = PrivateTransport();
  final prefix = 'test-creation-${DateTime.now().microsecondsSinceEpoch}:';
  @override
  Future<String?> read(String name) => name.startsWith('creation:')
      ? native.read('$prefix$name')
      : super.read(name);
  @override
  Future<void> save(String name, String? data) => name.startsWith('creation:')
      ? native.save('$prefix$name', data)
      : super.save(name, data);
}

class AndroidQueueFixture extends ControlFixture {
  final native = PrivateTransport();
  final prefix = 'test-queue-${DateTime.now().microsecondsSinceEpoch}:';
  @override
  Future<String?> read(String name) =>
      (name.startsWith('queue-editor:') || name.startsWith('pending:'))
      ? native.read('$prefix$name')
      : super.read(name);
  @override
  Future<void> save(String name, String? data) =>
      (name.startsWith('queue-editor:') || name.startsWith('pending:'))
      ? native.save('$prefix$name', data)
      : super.save(name, data);
}

Future<void> openSidebar(WidgetTester tester) async {
  final button = find.byTooltip('对话列表');
  if (button.evaluate().isNotEmpty) {
    await tester.tap(button);
    await tester.pumpAndSettle();
  }
}

Future<void> openSettings(WidgetTester tester) async {
  await openSidebar(tester);
  await tester.tap(find.byTooltip('设置'));
  await tester.pumpAndSettle();
}

Future<void> openOfflineLibrary(WidgetTester tester) async {
  await openSettings(tester);
  for (final label in ['数据与存储', '管理离线记录']) {
    final item = find.text(label);
    await tester.ensureVisible(item);
    await tester.pumpAndSettle();
    await tester.tap(item);
    await tester.pumpAndSettle();
  }
}

Future<void> returnToChat(WidgetTester tester) async {
  final search = find.byTooltip('搜索对话内容').hitTestable();
  for (var step = 0; step < 3 && search.evaluate().isEmpty; step++) {
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
  }
  expect(search, findsOneWidget);
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'native editor batch observes pending saves and compare-and-swap',
    (tester) async {
      final io = PrivateTransport();
      final suffix = 'perf-${DateTime.now().microsecondsSinceEpoch}';
      final draft = 'draft:$suffix', pending = 'pending:$suffix';
      addTearDown(() async {
        await io.save(draft, null);
        await io.save(pending, null);
      });
      await io.save(pending, 'unverified');
      final first = io.queueEdit(draft, 'one');
      final next = io.queueEdit(draft, 'two');
      expect(await io.readEditor([draft, pending, 'cursor:$suffix']), {
        draft: 'two',
        pending: 'unverified',
        'cursor:$suffix': null,
      });
      await Future.wait([first, next]);
      expect(await io.replaceDraft({draft: 'one'}, {draft: null}), isFalse);
      expect(await io.replaceDraft({draft: 'two'}, {draft: null}), isTrue);
      expect((await io.readEditor([draft, pending]))[draft], isNull);
    },
  );
  testWidgets('recover legacy Android draft and mail without opening a chat', (
    tester,
  ) async {
    final io = DeviceUsageFixture();
    final w = Workbench(io);
    final host = Uri.parse(io.address).host;
    addTearDown(() async {
      await w.library.forget(host);
      w.dispose();
      await io.cleanup();
    });
    await seedLegacy(io, w);
    final shelf = (await w.library.shelf(host))!;
    expect((await shelf.directory()).entries.single.draftBits, 0);
    await tester.pumpWidget(
      MaterialApp(home: OfflinePage(w, host, null, w.connection)),
    );
    await tester.pumpAndSettle();
    for (final f in [
      find.byTooltip('按保存时间清理'),
      find.text('查找旧版草稿'),
      find.text('开始查找'),
    ]) {
      await tester.tap(f);
      await tester.pumpAndSettle();
    }
    final row = (await shelf.directory()).entries.single;
    expect(row.draftBits, 17);
    expect(row.draftOnly, isFalse);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(
      (await shelf.restoreDraftIndex(
        disconnected: () => !w.connected,
      )).restored,
      0,
    );
    await shelf.remove([row]);
    final remaining = (await shelf.directory()).entries.single;
    expect(remaining.draftOnly, isTrue);
    final draft = await shelf.draft(remaining);
    expect(draft.text, '旧版草稿原文');
    expect(draft.box.items.single.text, '旧版待发内容');
    expect(io.calls, isEmpty);
    expect(io.writes, isEmpty);
  });
  testWidgets(
    'saved computer startup uses Android storage and honors opt-out',
    (tester) async {
      final io = DeviceStartupFixture();
      addTearDown(io.cleanup);
      await io.seed();
      for (final enabled in [true, false, true]) {
        final w = Workbench(io);
        await w.init();
        expect(w.connectOnLaunch, enabled);
        await tester.pumpWidget(
          ProviderScope(
            overrides: [workbenchProvider.overrideWith((_) => w)],
            child: const AssistantApp(),
          ),
        );
        for (var i = 0; enabled && w.draft.isEmpty && i < 120; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
        await tester.pumpAndSettle();
        expect(w.connected, enabled);
        if (enabled) {
          expect(io.attempts.single, Uri.parse(io.address).host);
          expect(w.view!.chat.id, second);
          expect(find.text('核对列表后再提交'), findsOneWidget);
          await w.disconnect();
        } else {
          expect(find.text('添加电脑'), findsOneWidget);
          expect(find.text('连接电脑'), findsNothing);
          expect(io.attempts, isEmpty);
          expect(io.calls, isEmpty);
        }
        await w.setConnectOnLaunch(!enabled);
        expect(w.startupIssue, isEmpty);
        await tester.pumpWidget(const SizedBox.shrink());
        io.attempts.clear();
        io.calls.clear();
        expect(io.writes, isEmpty);
      }
    },
  );
  testWidgets('JNI, Android Keystore and simulated chat', (tester) async {
    final native = PrivateTransport();
    expect(
      await PrivateTransport.channel.invokeMethod<String>('load'),
      isNotNull,
    );
    await native.save('integration', 'isolated');
    expect(await native.read('integration'), 'isolated');
    await native.save('integration', null);
    expect(await native.read('integration'), isNull);
    final io = NativeArchiveFixture();
    final library = OfflineLibrary(io);
    final host = Uri.parse(machine).host;
    await library.forget(host);
    addTearDown(() => library.forget(host));
    io.sample();
    final markdownContent = io.content;
    io.content = base64Decode(samplePng);
    io.messages.last.addAll({
      'turnId': 'demo',
      'attachments': [
        {'type': 'localImage', 'uploadId': second, 'name': 'atlas.png'},
      ],
    });
    await tester.pumpWidget(
      ProviderScope(
        overrides: [transportProvider.overrideWithValue(io)],
        child: const AssistantApp(),
      ),
    );
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), machine);
    await tester.tap(find.text('连接电脑'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('查看图片 · atlas.png'));
    await tester.pumpAndSettle();
    expect(find.byType(InteractiveViewer), findsOneWidget);
    expect(find.byTooltip('另存图片'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    Future<void> tap(Finder f) async {
      await tester.tap(f);
      await tester.pumpAndSettle();
    }

    io.content = markdownContent;
    await tap(find.byType(InlineDocumentIcon).first);
    expect(find.text('验证步骤', findRichText: true), findsOneWidget);
    await tap(find.text('查看源文件', findRichText: true));
    expect(find.text('  runApp(const Atlas());'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tap(find.byTooltip('另存答复文件'));
    await tap(find.text('取消'));
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tap(find.byTooltip('更多答复操作'));
    await tap(find.text('引用完整答复'));
    expect(
      tester.widget<TextField>(find.byType(TextField).last).controller!.text,
      isEmpty,
    );
    final w = ProviderScope.containerOf(
      tester.element(find.byType(AssistantApp)),
      listen: false,
    ).read(workbenchProvider);
    expect(w.messageText, startsWith('> 问题出在'));
    await tap(find.byTooltip('移除引用 1'));
    expect(w.quotes.items, isEmpty);
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    io.content = base64Decode(samplePng);
    await openSettings(tester);
    await tap(find.text('外观'));
    await tap(find.text('主题'));
    await tap(find.text('深色'));
    expect(
      tester.widget<MaterialApp>(find.byType(MaterialApp)).themeMode,
      ThemeMode.dark,
    );
    await returnToChat(tester);
    await tap(find.byTooltip('会话详情与工作区'));
    await tester.ensureVisible(find.text('保存离线记录'));
    await tap(find.text('保存离线记录'));
    await tap(find.text('包含更早消息'));
    expect(find.textContaining('加密保存 4'), findsOneWidget);
    await tap(find.text('完成'));
    final shelf = (await OfflineLibrary(io).shelf(host))!;
    final entry = (await shelf.list()).single;
    expect((await shelf.read(entry)).messages.first['key'], 'older');
    await openOfflineLibrary(tester);
    await tap(find.text('修复分支切换时的闪烁'));
    expect(find.text('本机副本 · 只读'), findsOneWidget);
    final networkCount = io.calls.length;
    await tap(find.byTooltip('查找离线内容'));
    await tester.enterText(find.byType(TextField), '较早的消息');
    await tester.pumpAndSettle();
    await tap(find.text('我').hitTestable());
    expect(find.text('较早的消息').hitTestable(), findsOneWidget);
    expect(
      tester.renderObject<SearchPaint>(find.byType(SearchMark)).highlights,
      isNotEmpty,
    );
    await tap(find.byTooltip('回到副本开头'));
    expect(find.text('本机副本 · 只读'), findsOneWidget);
    expect(io.calls.length, networkCount);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tap(find.byTooltip('清空本机副本'));
    await tap(find.text('删除副本'));
    expect(await shelf.list(), isEmpty);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await returnToChat(tester);
    expect(io.writes, isEmpty);
    await tap(find.byTooltip('搜索对话内容'));
    await tester.enterText(find.byType(TextField).last, '异步请求');
    await tester.pumpAndSettle();
    await tap(find.text('回复'));
    expect(find.byTooltip('回到底部'), findsOneWidget);
    expect(
      tester.renderObject<SearchPaint>(find.byType(SearchMark)).highlights,
      isNotEmpty,
    );
    await tap(find.byTooltip('回到底部'));
    await tap(find.byTooltip('会话详情与工作区'));
    await tap(find.text('子智能体'));
    await tap(find.text('审查助手'));
    expect(find.text('最近记录 · 已完成'), findsOneWidget);
    const output = 'lib/projects.dart · refreshList()';
    expect(find.text(output), findsNothing);
    await tap(find.text('展开 搜索项目'));
    expect(find.text(output), findsOneWidget);
    await tap(find.byTooltip('刷新记录'));
    expect(find.text(output), findsOneWidget);
    await tap(find.byTooltip('复制').at(1));
    expect((await Clipboard.getData(Clipboard.kTextPlain))?.text, output);
    await tap(find.text('收起 搜索项目'));
    expect(find.text(output), findsNothing);
    for (var i = 0; i < 2; i++) {
      await tester.pageBack();
      await tester.pumpAndSettle();
    }
    expect(io.writes, isEmpty);
    await tap(find.byTooltip('对话工具'));
    await tap(find.text('对话权限'));
    await tap(find.text('完全访问'));
    expect(find.text('确认完全访问'), findsOneWidget);
    await tap(find.text('取消'));
    expect(io.writes, isEmpty);
    await tap(find.byTooltip('对话工具'));
    await tap(find.text('工作模式 · 默认'));
    await tap(find.text('计划模式'));
    await tap(find.byTooltip('对话工具'));
    await tap(find.text('选择技能'));
    await tap(find.text('代码审查'));
    await tap(find.text('完成'));
    expect(find.widgetWithText(InputChip, '代码审查'), findsOneWidget);
    await tester.enterText(find.byType(TextField).last, '继续检查');
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('发送'));
    await tester.pumpAndSettle();
    expect(io.writes.length, 1);
    expect(io.bodies.single['workMode'], 'plan');
    expect(io.bodies.single['skills'], [io.catalog.first['id']]);
    expect(find.text('继续检查'), findsOneWidget);
    await tester.tap(find.byTooltip('会话详情与工作区'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('项目文件'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('README.md'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('示例截图'));
    await tester.pumpAndSettle();
    expect(find.byType(InteractiveViewer), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('文件操作 · README.md'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('引用到对话'));
    await tester.pumpAndSettle();
    expect(io.writes, hasLength(1));
    await tester.tap(find.text('lib'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('main.dart'));
    await tester.pumpAndSettle();
    expect(find.text('void main() {'), findsOneWidget);
    for (var i = 0; i < 2; i++) {
      await tester.pageBack();
      await tester.pumpAndSettle();
    }
    await tester.tap(find.text('变更'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('已暂存'));
    await tester.pumpAndSettle();
    expect(find.text('+  runApp(const Atlas());'), findsOneWidget);
    expect(io.writes, hasLength(1));
    await tester.tap(find.byTooltip('取消暂存'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(io.writes, hasLength(1));
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Git 操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('提交到本地分支'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '模拟提交');
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认执行'));
    await tester.pumpAndSettle();
    expect(io.writes, hasLength(2));
    expect(io.bodies.last['action'], 'commit');
    expect(io.bodies.last['message'], '模拟提交');
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.widgetWithText(InputChip, 'README.md'), findsOneWidget);
    await tester.tap(find.byTooltip('发送'));
    await tester.pumpAndSettle();
    expect(io.bodies.last['references'], [
      {'path': 'README.md', 'absolutePath': '/demo/Atlas/README.md'},
    ]);
    expect(find.byType(InputChip), findsNothing);
    io.populate();
    await tap(find.byTooltip('对话工具'));
    await tap(find.text('消息管理'));
    expect(find.text('桌面队列 · 只读'), findsOneWidget);
    await tap(find.text('上移'));
    expect(io.queued.first['text'], '再检查浅色和深色主题');
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('对话列表'));
    await tester.pumpAndSettle();
    await tester.longPress(find.text('检查离线草稿的保存时机'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('重命名'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField), '草稿测试');
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.text('草稿测试'), findsOneWidget);
    expect(io.writes.last, contains('/$second/rename'));
    expect(io.writes, hasLength(5));
    expect(tester.takeException(), isNull);
  });
  testWidgets(
    'DeepSeek history image, plan with skill, image-only draft and background task',
    (tester) async {
      final io = DeepFixture()..deepSample();
      final store = ProviderContainer(
        overrides: [transportProvider.overrideWithValue(io)],
      );
      addTearDown(store.dispose);
      final w = store.read(workbenchProvider);
      await w.connect(machine);
      await w.choose(w.api.entries.last);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: store,
          child: const AssistantApp(),
        ),
      );
      await tester.pumpAndSettle();
      Future<void> tap(Finder f) async {
        await tester.ensureVisible(f);
        await tester.pumpAndSettle();
        await tester.tap(f);
        await tester.pumpAndSettle();
      }

      await tap(find.byTooltip('查看图片 · 界面示意图.png'));
      expect(find.byType(InteractiveViewer), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.byTooltip('添加附件'), findsNothing);
      await tap(find.byTooltip('对话工具'));
      expect(find.text('选择图片'), findsOneWidget);
      expect(find.text('上传本机文件'), findsNothing);
      expect(find.text('选择文件'), findsNothing);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tap(find.byTooltip('对话工具'));
      await tap(find.text('工作模式 · 默认'));
      await tap(find.text('计划模式'));
      await tap(find.byTooltip('对话工具'));
      await tap(find.text('选择技能'));
      await tap(find.text('review'));
      await tap(find.text('完成'));
      await w.uploadAttachment(
        w.view!,
        TestDocument('示例.png', base64Decode(samplePng)),
      );
      await tester.pumpAndSettle();
      expect(find.text('示例.png'), findsOneWidget);
      await tap(find.byTooltip('发送'));
      expect(io.bodies.single['plugins'], ['review']);
      expect(io.bodies.single['workMode'], 'plan');
      expect(io.bodies.single['attachments'], [io.uploads.keys.single]);
      await tap(find.byTooltip('会话详情与工作区'));
      await tap(find.text('后台任务'));
      await tap(find.text('编译调试包'));
      expect(find.text('读取时 · 运行中 · 仅最新部分'), findsOneWidget);
      expect(find.text('Building Atlas…'), findsNothing);
      await tap(find.text('展开 任务详情'));
      expect(find.text('Building Atlas…'), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tap(find.byTooltip('停止后台任务 · 编译调试包'));
      await tap(find.text('停止任务'));
      expect(find.text('已停止'), findsOneWidget);
      expect(io.writes.last, endsWith('/deepseek/stop-task'));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await io.events.close();
    },
  );

  testWidgets('DeepSeek archive, restore and fork from a completed answer', (
    tester,
  ) async {
    final io = DeepSessionFixture()..deepSample();
    final store = ProviderContainer(
      overrides: [transportProvider.overrideWithValue(io)],
    );
    addTearDown(store.dispose);
    final w = store.read(workbenchProvider);
    await w.connect(machine);
    await w.choose(w.api.entries.last);
    await tester.pumpWidget(
      UncontrolledProviderScope(container: store, child: const AssistantApp()),
    );
    await tester.pumpAndSettle();
    Future<void> tap(Finder f) async {
      await tester.ensureVisible(f);
      await tester.pumpAndSettle();
      await tester.tap(f);
      await tester.pumpAndSettle();
    }

    final other = find.text('检查离线草稿的保存时机');
    await tap(find.byTooltip('对话列表'));
    await tester.longPress(other);
    await tester.pumpAndSettle();
    expect(find.text('永久删除'), findsNothing);
    await tap(find.text('归档对话'));
    await tap(find.text('归档'));
    expect(other, findsNothing);
    expect(io.archived, isTrue);
    final archivedTile = find.widgetWithText(ListTile, '已归档对话');
    expect(tester.widget<ListTile>(archivedTile).onTap, isNotNull);
    await tester.tap(archivedTile.hitTestable());
    await tester.pumpAndSettle();
    final refresh = find.widgetWithText(TextButton, '刷新归档');
    expect(refresh, findsOneWidget, reason: io.reads.toString());
    expect(tester.widget<TextButton>(refresh).onPressed, isNotNull);
    await tap(other);
    await tap(find.text('恢复对话'));
    await tap(find.text('恢复'));
    expect(find.text('暂无已归档对话'), findsOneWidget);
    expect(w.selected?.id, first);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tester.longPress(other);
    await tester.pumpAndSettle();
    await tap(find.text('从答复新建分支'));
    await tap(find.textContaining('问题出在 **异步请求的返回顺序**'));
    await tap(find.text('确认'));
    expect(w.selected?.id, DeepSessionFixture.branch);
    expect(io.bodies.last['messageId'], '42');
    expect(io.writes, hasLength(3));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await io.events.close();
  });
  testWidgets(
    'Codex side sessions retain the root, manage queue, send and close a temporary child',
    (tester) async {
      final io = SideReplyFixture()..ledger.populate();
      final store = ProviderContainer(
        overrides: [transportProvider.overrideWithValue(io)],
      );
      addTearDown(store.dispose);
      final w = store.read(workbenchProvider);
      await w.connect(machine);
      await w.edit('保留主聊草稿');
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: store,
          child: const AssistantApp(),
        ),
      );
      await tester.pumpAndSettle();
      Future<void> tap(Finder f) async {
        await tester.ensureVisible(f);
        await tester.pumpAndSettle();
        await tester.tap(f);
        await tester.pumpAndSettle();
      }

      Future<void> back() async {
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
      }

      await tap(find.byTooltip('会话详情与工作区'));
      await tap(find.text('侧聊'));
      await tap(find.text('对比两种缓存策略'));
      await tap(find.byType(InlineDocumentIcon).first);
      await tap(find.byTooltip('复制路径'));
      expect(
        (await Clipboard.getData(Clipboard.kTextPlain))?.text,
        SideReplyFixture.path,
      );
      expect(find.text('存储位置', findRichText: true), findsOneWidget);
      await tap(find.byTooltip('查看源码'));
      expect(find.text('## 存储位置'), findsOneWidget);
      await tap(find.byTooltip('另存答复文件'));
      await tap(find.text('取消'));
      await back();
      await tap(find.byTooltip('更多答复操作'));
      await tap(find.text('引用完整答复'));
      expect(
        tester.widget<TextField>(find.byType(TextField).last).controller!.text,
        isEmpty,
      );
      expect(
        tester
            .widget<SideConversation>(find.byType(SideConversation))
            .reader
            .messageText,
        startsWith('> 建议把'),
      );
      expect(w.draft, '保留主聊草稿');
      await tap(find.byTooltip('移除引用 1'));
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pumpAndSettle();
      await tap(find.text('加载更早的消息'));
      expect(
        find
            .byWidgetPredicate((v) => v is SelectableText && v.data == '更早的问题')
            .hitTestable(),
        findsOneWidget,
      );
      await tap(find.text('侧聊操作'));
      await tap(find.text('搜索侧聊内容'));
      await tester.enterText(find.byType(TextField), '更早');
      await tester.pumpAndSettle();
      await tap(find.text('更早的问题', findRichText: true));
      expect(
        tester.renderObject<SearchPaint>(find.byType(SearchMark)).highlights,
        isNotEmpty,
      );
      expect(w.draft, '保留主聊草稿');
      await tap(find.text('侧聊操作'));
      await tap(find.text('侧聊消息队列'));
      await tap(find.text('上移'));
      expect(io.bodies.single['action'], 'queue-change');
      await back();
      final input = find.byWidgetPredicate(
        (v) => v is TextField && v.decoration?.hintText == '发消息到侧聊',
      );
      await tap(input);
      await tester.enterText(input, '只发到普通侧聊');
      expect(tester.widget<TextField>(input).controller!.text, '只发到普通侧聊');
      await tester.pumpAndSettle();
      final send = find.byWidgetPredicate(
        (v) => v is IconButton && v.tooltip == '发送到侧聊',
      );
      final r = tester
          .widget<SideConversation>(find.byType(SideConversation))
          .reader;
      expect(r.draft, '只发到普通侧聊');
      expect(tester.widget<IconButton>(send).onPressed, isNotNull);
      await tap(send);
      expect(io.writes.last, contains('/${SideFixture.saved}/send'));
      expect(io.bodies.last['text'], '只发到普通侧聊');
      expect(w.draft, '保留主聊草稿');
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pumpAndSettle();
      await back();
      io.paged = true;
      await tap(find.text('临时侧聊'));
      await tap(find.text('新建临时侧聊'));
      await tap(find.text('新建'));
      expect(find.text('临时侧聊 · 结束后清除'), findsOneWidget);
      expect(find.text('展开正文'), findsNothing);
      expect(find.textContaining('继续加载正文'), findsNothing);
      expect(find.textContaining('也能控制内存占用', findRichText: true), findsWidgets);
      await tap(find.byType(InlineDocumentIcon).first);
      expect(find.text('存储位置', findRichText: true), findsOneWidget);
      expect(
        io.calls.where((p) => p.contains('/${SideFixture.created}/files/')),
        isNotEmpty,
      );
      await back();
      await tester.enterText(find.byType(TextField).last, '仅留内存');
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pumpAndSettle();
      expect(io.vault.values, isNot(contains('仅留内存')));
      await w.disconnect(pause: true);
      await tester.pumpAndSettle();
      w.suspended = false;
      await w.connect(machine, resuming: true);
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(find.byType(TextField).last).controller!.text,
        '仅留内存',
      );
      await back();
      await tap(find.byTooltip('结束临时侧聊 · 新建的侧聊'));
      await tap(find.text('结束并清除'));
      expect(find.text('新建的侧聊'), findsNothing);
      expect(w.temporaryDrafts, isEmpty);
      await back();
      expect(w.selected?.id, first);
      expect(w.draft, '保留主聊草稿');
      expect(io.writes, hasLength(4));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await io.events.close();
      await io.ledger.events.close();
    },
  );
  testWidgets('project terminal checks original PTY, input and close', (
    tester,
  ) async {
    final io = TerminalFixture();
    final store = ProviderContainer(
      overrides: [transportProvider.overrideWithValue(io)],
    );
    final w = store.read(workbenchProvider);
    await w.connect(machine);
    await tester.pumpWidget(
      UncontrolledProviderScope(container: store, child: const AssistantApp()),
    );
    await tester.pumpAndSettle();
    Future<void> tap(Finder f) async {
      await tester.tap(f);
      await tester.pumpAndSettle();
    }

    Future<void> open() async {
      await tap(find.byTooltip('会话详情与工作区'));
      await tap(find.text('项目终端'));
    }

    await open();
    expect(io.actions, isEmpty);
    await tap(find.text('打开项目终端'));
    await tester.pump(const Duration(milliseconds: 450));
    expect(io.op('open'), hasLength(1));
    expect(io.op('input'), isEmpty);
    final field = find.widgetWithText(TextField, '编写命令，回车换行');
    await tester.tap(field);
    await tester.enterText(field, 'cd l');
    await tester.pumpAndSettle();
    await tap(find.text('补全路径'));
    expect(find.text('cd lib/'), findsOneWidget);
    await tap(find.byTooltip('发送到终端'));
    expect(io.op('input').single['data'], '\x1b[200~cd lib/\x1b[201~\r');
    await tap(find.byTooltip('切换到直接输入'));
    await tap(find.text('Ctrl+C'));
    await tester.pump(const Duration(milliseconds: 450));
    expect(io.op('input').last['data'], '\x03');
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(io.op('close'), isEmpty);
    await open();
    expect(io.op('open'), hasLength(1));
    expect(io.polls.last.queryParameters['id'], io.id);
    await tap(find.byTooltip('终端操作'));
    await tap(find.text('结束终端'));
    await tap(find.text('取消'));
    expect(io.op('close'), isEmpty);
    await tap(find.byTooltip('终端操作'));
    await tap(find.text('结束终端'));
    await tap(find.text('结束终端'));
    expect(io.op('close'), hasLength(1));
    expect(find.text('打开项目终端'), findsOneWidget);
    expect(w.selected?.id, first);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    store.dispose();
    await io.events.close();
  });

  testWidgets('Android task alerts and revision-checked channel settings', (
    tester,
  ) async {
    final io = AlertFixture(), port = AndroidAlerts();
    final w = Workbench(io, alertPort: port);
    await w.init();
    await w.connect(machine);
    final original = w.host;
    addTearDown(() async {
      await port.clear(original);
      await io.events.close();
    });
    await tester.pumpWidget(
      ProviderScope(
        overrides: [workbenchProvider.overrideWith((_) => w)],
        child: const AssistantApp(),
      ),
    );
    await tester.pumpAndSettle();
    Future<void> tap(Finder f) async {
      await tester.tap(f);
      await tester.pumpAndSettle();
    }

    await openSettings(tester);
    await tap(find.text('通知'));
    expect(io.reads, 0);
    await tap(find.text('任务提醒'));
    await tester.pump(const Duration(milliseconds: 500));
    expect(w.preferences.alerts, isTrue);
    expect(io.reads, 1);
    expect(await port.available(), isTrue);
    io.addAlert();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pumpAndSettle();
    expect(io.reads, 2);
    expect(jsonDecode(io.vault['alerts:${w.scope}']!)['cursor'], 2);
    expect(w.selected?.id, first);
    await tap(find.text('请求处理'));
    expect(io.notificationFlags['requests'], isFalse);
    expect(io.writes.single, '/api/notifications/channels/overview');
    expect(io.bodies.single['revision'], 'a' * 64);
    await tap(find.text('任务提醒'));
    await tester.pump(const Duration(milliseconds: 500));
    expect(w.preferences.alerts, isFalse);
    expect(io.vault['alerts:${w.scope}'], isNull);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('automatic sync appends to encrypted offline history', (
    tester,
  ) async {
    final io = NativeArchiveFixture();
    final store = ProviderContainer(
      overrides: [transportProvider.overrideWithValue(io)],
    );
    final w = store.read(workbenchProvider);
    final host = Uri.parse(machine).host;
    await w.library.forget(host);
    addTearDown(() => w.library.forget(host));
    await w.connect(machine);
    await tester.pumpWidget(
      UncontrolledProviderScope(container: store, child: const AssistantApp()),
    );
    await tester.pumpAndSettle();
    Future<void> tap(Finder f) async {
      await tester.tap(f);
      await tester.pumpAndSettle();
    }

    await tap(find.byTooltip('会话详情与工作区'));
    await tester.ensureVisible(find.text('保存离线记录'));
    await tap(find.text('保存离线记录'));
    await tap(find.text('包含更早消息'));
    await tap(find.text('完成'));
    await openSettings(tester);
    await tap(find.text('数据与存储'));
    await tap(find.text('自动更新已保存的对话'));
    expect(w.preferences.syncSaved, isTrue);
    io.messages.add({'key': 'new-reply', 'role': 'assistant', 'text': '本机更新'});
    await w.refresh();
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    final shelf = (await w.library.shelf(host, scope: w.scope))!;
    final saved = await shelf.read((await shelf.list()).single);
    expect(saved.messages, hasLength(5));
    expect(saved.messages.first['key'], 'older');
    expect(saved.messages.last['text'], '本机更新');
    expect(io.writes, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
    store.dispose();
    await io.events.close();
  });

  testWidgets('native encrypted attachment and disconnected image reader', (
    tester,
  ) async {
    final io = TransferFixture()..device = true;
    final host = Uri.parse(machine).host;
    final library = OfflineLibrary(io);
    await library.forget(host);
    addTearDown(() => library.forget(host));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [transportProvider.overrideWithValue(io)],
        child: const AssistantApp(),
      ),
    );
    Future<void> tap(Finder f) async {
      await tester.ensureVisible(f);
      await tester.tap(f);
      await tester.pumpAndSettle();
    }

    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), machine);
    await tap(find.text('连接电脑'));
    await tap(find.byTooltip('会话详情与工作区'));
    await tester.ensureVisible(find.text('保存离线记录'));
    await tap(find.text('保存离线记录'));
    await tap(find.text('同时保存附件'));
    await tap(find.text('仅已加载内容'));
    expect(find.textContaining('已保存 1 个附件'), findsOneWidget);
    await tap(find.text('完成'));
    await openSidebar(tester);
    await tap(find.text('切换电脑'));
    io.calls.clear();
    io.offline = true;
    await tap(find.byTooltip('电脑操作').first);
    await tap(find.text('离线记录 · studio'));
    await tap(find.text('修复分支切换时的闪烁'));
    await tap(find.text('项目概览.png'));
    expect(find.byType(InteractiveViewer), findsOneWidget);
    expect(find.byTooltip('另存附件'), findsOneWidget);
    final shelf = (await OfflineLibrary(io).shelf(host))!;
    final entry = (await shelf.list()).single;
    final file = rows(
      (await shelf.read(entry)).messages.first['attachments'],
    ).single;
    expect(await shelf.attachment(entry, file), io.content);
    for (int i = 0; i < 2; i++) {
      await tester.pageBack();
      await tester.pumpAndSettle();
    }
    await tap(find.byTooltip('清空本机副本'));
    await tap(find.text('删除副本'));
    expect(await shelf.list(), isEmpty);
    await expectLater(shelf.attachment(entry, file), throwsStateError);
    expect(io.calls, isEmpty);
    expect(io.writes, hasLength(1));
  });

  testWidgets('passive batch, alias and isolated Android staging cleanup', (
    tester,
  ) async {
    final io = TransferFixture()..device = true;
    final store = ProviderContainer(
      overrides: [transportProvider.overrideWithValue(io)],
    );
    final w = store.read(workbenchProvider);
    final host = Uri.parse(machine).host;
    await w.library.forget(host);
    addTearDown(() => w.library.forget(host));
    await w.connect(machine);
    await w.edit('保留输入');
    final key = w.draftKey;
    final shelf = (await w.library.shelf(host, scope: w.scope))!;
    Future<void> stage(String id) async {
      await io.archiveRequest({
        'host': sha256.convert(utf8.encode('host:$host')).toString(),
        'owner': sha256.convert(utf8.encode('scope:${w.scope}')).toString(),
        'id': id,
        'op': 'stage',
        'download': true,
        'version': 'e' * 64,
        'index': 0,
        'data': utf8.encode('test'),
      });
    }

    await stage('d' * 64);
    final old = await shelf.staging();
    expect(old.count, 1);
    await stage('e' * 64);
    await expectLater(
      shelf.discardStaging(old),
      throwsA(isA<PlatformException>()),
    );
    expect((await shelf.staging()).count, 2);
    await tester.pumpWidget(
      UncontrolledProviderScope(container: store, child: const AssistantApp()),
    );
    await tester.pumpAndSettle();
    Future<void> tap(Finder f) async {
      await tester.ensureVisible(f);
      await tester.tap(f);
      await tester.pumpAndSettle();
    }

    await openOfflineLibrary(tester);
    await tap(find.text('批量保存对话'));
    await tester.enterText(find.byType(TextField).last, 'Atlas');
    await tester.pumpAndSettle();
    await tap(find.text('全选本页'));
    await tap(find.text('保存所选对话（2）'));
    expect(find.text('已保存'), findsNWidgets(2));
    await tap(find.text('完成'));
    await tap(find.byTooltip('清除下载进度'));
    await tap(find.text('清除进度'));
    expect((await shelf.staging()).count, 0);
    expect(await shelf.list(), hasLength(2));
    expect(w.draftKey, key);
    expect(w.draft, '保留输入');
    expect(io.writes, isEmpty);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await returnToChat(tester);
    await openSidebar(tester);
    await tap(find.text('切换电脑'));
    await tap(find.byTooltip('电脑操作').first);
    await tap(find.text('重命名电脑'));
    await tester.enterText(find.byType(TextFormField), '书房');
    await tap(find.text('保存'));
    expect(find.text(host), findsOneWidget);
    expect(w.computerLabel(host), '书房');
    await tester.pumpWidget(const SizedBox.shrink());
    store.dispose();
    await io.events.close();
  });

  testWidgets('recent turn changes and continuation keep the original draft', (
    tester,
  ) async {
    final io = TurnFixture();
    final store = ProviderContainer(
      overrides: [transportProvider.overrideWithValue(io)],
    );
    final w = store.read(workbenchProvider);
    await w.connect(machine);
    await w.edit('继续核对');
    await tester.pumpWidget(
      UncontrolledProviderScope(container: store, child: const AssistantApp()),
    );
    await tester.pumpAndSettle();
    Future<void> tap(String label) async {
      final f = label.endsWith('思考与执行')
          ? find.byKey(ValueKey(label))
          : find.text(label);
      await tester.ensureVisible(f);
      await tester.tap(f);
      await tester.pumpAndSettle();
    }

    expect(find.text('计划记录 · 已完成 3/3'), findsNothing);
    expect(find.text('已编辑 2 个文件'), findsOneWidget);
    expect(find.text('projects.dart'), findsOneWidget);
    expect(find.text('projects_test.dart'), findsOneWidget);
    expect(find.text('+5 -1'), findsOneWidget);
    await tap('展开思考与执行');
    expect(find.text('计划记录 · 已完成 3/3'), findsOneWidget);
    await tap('收起思考与执行');
    expect(find.text('计划记录 · 已完成 3/3'), findsNothing);
    await tap('查看变更');
    await tap('lib/projects.dart');
    await tap('继续读取变更');
    expect(find.text('+  final next = await load();'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tap('test/projects_test.dart');
    expect(find.text('+  await completeOlderRequest();'), findsOneWidget);
    expect(w.draft, '继续核对');
    expect(io.writes, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
    store.dispose();
    await io.events.close();
  });

  testWidgets(
    'private reset, conditional refresh and versioned question replies',
    (tester) async {
      final native = PrivateTransport();
      final host = Uri.parse(machine).host;
      await native.save('cookie:$host', 'isolated');
      await native.save('draft:integration-retained', '本机草稿');
      await native.forget(host);
      expect(await native.read('cookie:$host'), isNull);
      expect(await native.read('draft:integration-retained'), '本机草稿');
      await native.save('draft:integration-retained', null);
      final io = DeltaFixture()
        ..asyncQuestions = true
        ..approval = true;
      final store = ProviderContainer(
        overrides: [transportProvider.overrideWithValue(io)],
      );
      final w = store.read(workbenchProvider);
      await w.connect(machine);
      await w.edit('保留输入');
      io.changed = true;
      await w.refresh(directory: false);
      expect(w.view!.wire['unchanged'], hasLength(2));
      expect(w.messages.last['text'], '流式内容更新');
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: store,
          child: const AssistantApp(),
        ),
      );
      await tester.pumpAndSettle();
      Future<void> tap(Finder f) async {
        await tester.ensureVisible(f);
        await tester.pumpAndSettle();
        await tester.tap(f);
        await tester.pumpAndSettle();
      }

      await tester.enterText(find.byType(TextFormField).first, '消息列表');
      await tester.pumpAndSettle();
      await tap(find.text('稍后回答'));
      await w.refresh();
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(io.bodies, isEmpty);
      await tap(find.text('待处理 · 2 项'));
      await tap(find.text('优先验证哪个模块？'));
      expect(find.text('消息列表'), findsOneWidget);
      await tap(find.text('跳过此题').last);
      await tap(find.text('确认跳过'));
      expect(find.text('消息列表'), findsOneWidget);
      expect(io.bodies.single['response'], {
        'action': 'skip',
        'questionId': 'b',
      });
      await tap(find.text('提交回答'));
      expect(io.bodies.last['response'], {
        'answers': {
          'a': ['消息列表'],
        },
      });
      expect(w.draft, '保留输入');
      await tester.pumpWidget(const SizedBox.shrink());
      store.dispose();
      await io.events.close();
    },
  );

  testWidgets('catalog status, read-only window, clipboard and timing', (
    tester,
  ) async {
    final io = WindowFixture();
    final store = ProviderContainer(
      overrides: [transportProvider.overrideWithValue(io)],
    );
    addTearDown(store.dispose);
    final w = store.read(workbenchProvider);
    await w.connect(machine);
    await w.edit('保留输入');
    final sub = io.subscriptions;
    await tester.pumpWidget(
      UncontrolledProviderScope(container: store, child: const AssistantApp()),
    );
    await tester.pumpAndSettle();
    Future<void> tap(Finder f) async {
      await tester.ensureVisible(f);
      await tester.pumpAndSettle();
      await tester.tap(f);
      await tester.pumpAndSettle();
    }

    await tap(find.byTooltip('对话列表'));
    final atlas = find.descendant(
      of: find.byType(Drawer),
      matching: find.text('Atlas'),
    );
    await tap(atlas);
    expect(find.text('1 待回应 · 1 运行中'), findsOneWidget);
    await tap(atlas);
    Future<void> menu() async {
      final tile = find
          .widgetWithText(ListTile, w.chats[1].title)
          .hitTestable();
      expect(tile, findsOneWidget);
      expect(tester.widget<ListTile>(tile).onLongPress, isNotNull);
      await tester.longPress(tile);
      await tester.pumpAndSettle();
      expect(find.text('在只读窗口中打开'), findsOneWidget);
    }

    await menu();
    await tap(find.text('复制会话信息'));
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('在只读窗口中打开'), findsOneWidget);
    expect(find.text('会话链接'), findsNothing);
    await tap(find.text('复制会话信息'));
    await tap(find.text('会话链接'));
    expect(
      (await Clipboard.getData(Clipboard.kTextPlain))?.text,
      'codex://threads/$second',
    );
    await Clipboard.setData(const ClipboardData(text: ''));
    await tester.pumpAndSettle();
    expect(find.text('已复制会话链接'), findsOneWidget);
    await tap(find.byTooltip('会话操作 · ${w.chats[1].title}'));
    await tap(find.text('在只读窗口中打开'));
    await tap(find.byTooltip('搜索窗口内容'));
    await tester.enterText(find.byType(TextField).hitTestable(), '较早');
    await tester.pumpAndSettle();
    expect(find.text('已加载内容中没有匹配项'), findsOneWidget);
    await tap(find.text('加载更早的消息并搜索'));
    await tap(find.text('我').hitTestable());
    expect(find.text('较早的消息'), findsOneWidget);
    expect(
      tester.renderObject<SearchPaint>(find.byType(SearchMark)).highlights,
      isNotEmpty,
    );
    await tap(find.byTooltip('回到最新消息').hitTestable());
    expect(find.byTooltip('回到最新消息'), findsNothing);
    await tap(find.text('检查了草稿存储逻辑'));
    expect(find.text('flutter test'), findsOneWidget);
    await tap(find.text('flutter test'));
    expect(find.text('命令详情'), findsOneWidget);
    await tap(find.textContaining('继续读取步骤'));
    expect(find.text('运行结果'), findsOneWidget);
    expect(find.text('复制输出'), findsNothing);
    final output = find.byWidgetPredicate(
      (widget) => widget is EditableText && widget.controller.text == '通过 🌙',
    );
    await tester.ensureVisible(output);
    await tester.pumpAndSettle();
    await tester.longPress(output);
    await tester.pumpAndSettle();
    final field = tester.state<EditableTextState>(output);
    final copy = MaterialLocalizations.of(
      tester.element(output),
    ).copyButtonLabel;
    field.hideToolbar();
    field.userUpdateTextEditingValue(
      field.textEditingValue.copyWith(
        selection: TextSelection(
          baseOffset: 0,
          extentOffset: field.textEditingValue.text.length,
        ),
      ),
      SelectionChangedCause.longPress,
    );
    await tester.pumpAndSettle();
    field.showToolbar();
    await tester.pumpAndSettle();
    await tester.tap(find.text(copy).hitTestable());
    await tester.pumpAndSettle();
    expect((await Clipboard.getData(Clipboard.kTextPlain))?.text, '通过 🌙');
    await Clipboard.setData(const ClipboardData(text: ''));
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(SessionWindow), findsOneWidget);
    await tap(find.byTooltip('关闭只读窗口'));
    expect(w.selected?.id, first);
    expect(w.draft, '保留输入');
    expect(io.subscriptions, sub);
    await tap(find.byTooltip('设置'));
    await tap(find.text('关于'));
    await tap(find.text('本次运行耗时'));
    expect(find.text('只读会话已核对'), findsOneWidget);
    await tap(find.byTooltip('清除耗时'));
    expect(find.text('暂无运行耗时记录'), findsOneWidget);
    expect(io.writes, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
    await io.events.close();
  });

  testWidgets(
    'window-only document and image previews stay inside the reader',
    (tester) async {
      final io = WindowMediaFixture()..sample();
      final store = ProviderContainer(
        overrides: [transportProvider.overrideWithValue(io)],
      );
      addTearDown(store.dispose);
      final w = store.read(workbenchProvider);
      await w.connect(machine);
      await w.edit('保留输入');
      final draft = w.draft, view = w.view;
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: store,
          child: const AssistantApp(),
        ),
      );
      await tester.pumpAndSettle();
      Future<void> tap(Finder f) async {
        await tester.ensureVisible(f);
        await tester.pumpAndSettle();
        await tester.tap(f);
        await tester.pumpAndSettle();
      }

      await tap(find.byTooltip('对话列表'));
      await tap(find.byTooltip('会话操作 · ${w.chats[1].title}'));
      await tap(find.text('在只读窗口中打开'));
      final window = find.byType(SessionWindow);
      await tap(
        find
            .descendant(of: window, matching: find.byType(InlineDocumentIcon))
            .first,
      );
      await tap(find.byTooltip('复制路径'));
      expect(
        (await Clipboard.getData(Clipboard.kTextPlain))?.text,
        ReplyFixture.path,
      );
      expect(find.byTooltip('另存答复文件'), findsNothing);
      expect(find.byTooltip('查看源码'), findsOneWidget);
      await tap(find.byTooltip('查看源码'));
      expect(find.text('# 修复记录'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      io.content = base64Decode(samplePng);
      await tap(find.text('窗口截图.png'));
      expect(find.byType(InteractiveViewer), findsOneWidget);
      expect(find.byTooltip('另存图片'), findsNothing);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tap(find.byTooltip('关闭只读窗口'));
      expect(w.view, same(view));
      expect(w.draft, draft);
      expect(io.writes, isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
      await io.events.close();
    },
  );

  testWidgets(
    'live progress discloses commands on request and folds on completion',
    (t) async {
      final io = FoldingFixture()..populate(running: true);
      final store = ProviderContainer(
        overrides: [transportProvider.overrideWithValue(io)],
      );
      addTearDown(store.dispose);
      final w = store.read(workbenchProvider);
      await w.connect(machine);
      await w.edit('保留输入');
      await t.pumpWidget(
        UncontrolledProviderScope(
          container: store,
          child: const AssistantApp(),
        ),
      );
      await t.pumpAndSettle();
      expect(
        find.text(io.public, findRichText: true).hitTestable(),
        findsOneWidget,
      );
      expect(find.text('flutter test'), findsNothing);
      await t.tap(find.byTooltip('展开过程预览').hitTestable());
      await t.pumpAndSettle();
      expect(find.text('flutter test').hitTestable(), findsOneWidget);
      io.populate(stamp: '2');
      await w.refresh();
      await t.pumpAndSettle();
      expect(find.text('flutter test'), findsNothing);
      await t.tap(find.byKey(const ValueKey('展开思考与执行')).hitTestable());
      await t.pumpAndSettle();
      expect(find.text('flutter test'), findsNothing);
      await t.tap(find.byTooltip('展开过程预览').hitTestable());
      await t.pumpAndSettle();
      expect(find.text('flutter test').hitTestable(), findsOneWidget);
      expect(find.text('全部通过'), findsNothing);
      await t.tap(find.text('flutter test').hitTestable());
      await t.pumpAndSettle();
      expect(find.text('命令详情'), findsOneWidget);
      expect(find.text('运行结果'), findsOneWidget);
      expect(find.text('全部通过'), findsOneWidget);
      expect(find.text('复制输出'), findsNothing);
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      expect(find.text('全部通过'), findsNothing);
      expect(find.text('flutter test'), findsOneWidget);
      await t.tap(find.byTooltip('收起过程预览').hitTestable());
      await t.pumpAndSettle();
      expect(find.text('flutter test'), findsNothing);
      expect(w.draft, '保留输入');
      expect(io.writes, isEmpty);
      await t.pumpWidget(const SizedBox.shrink());
      await io.events.close();
    },
  );

  testWidgets(
    'tool image, deferred output and encrypted offline process search',
    (t) async {
      final io = ProcessFixture()
        ..device = true
        ..split = false;
      final host = Uri.parse(machine).host;
      final library = OfflineLibrary(io);
      await library.forget(host);
      addTearDown(() => library.forget(host));
      await t.pumpWidget(
        ProviderScope(
          overrides: [transportProvider.overrideWithValue(io)],
          child: const AssistantApp(),
        ),
      );
      Future<void> tap(Finder f) async {
        await t.ensureVisible(f);
        await t.pumpAndSettle();
        await t.tap(f.hitTestable());
        await t.pumpAndSettle();
      }

      Future<void> back() async {
        await t.binding.handlePopRoute();
        await t.pumpAndSettle();
      }

      Future<void> photo() async {
        await tap(find.text('验收结果.png'));
        expect(find.byType(InteractiveViewer), findsOneWidget);
        expect(find.byTooltip('另存图片'), findsOneWidget);
        await back();
      }

      await t.pumpAndSettle();
      await t.enterText(find.byType(TextField), machine);
      await tap(find.text('连接电脑'));
      // Native archive reads can finish between scheduled Flutter frames.
      // Wait for the actual document, then require its process row immediately.
      final workbench = ProviderScope.containerOf(
        t.element(find.byType(AssistantApp)),
        listen: false,
      ).read(workbenchProvider);
      if (workbench.view == null) {
        final published = Completer<void>();
        void observe() {
          if (!published.isCompleted &&
              (workbench.view != null || workbench.error.isNotEmpty)) {
            published.complete();
          }
        }

        workbench.addListener(observe);
        try {
          observe();
          await published.future.timeout(const Duration(seconds: 6));
        } finally {
          workbench.removeListener(observe);
        }
        await t.pumpAndSettle();
      }
      expect(workbench.view, isNotNull, reason: workbench.error);
      expect(find.text('复查构建与截图'), findsOneWidget);
      await tap(find.text('复查构建与截图'));
      await tap(find.text('完整详情'));
      await photo();
      await tap(find.text('查看步骤全文').first);
      await tap(find.textContaining('继续读取步骤'));
      expect(find.text('全部通过 🌙'), findsOneWidget);
      expect(find.text('运行结果'), findsOneWidget);
      expect(find.text('复制输出'), findsNothing);
      await back();
      await back();
      io.revealInBody = true;
      io.onlyPicture = true;
      await tap(find.text('完整详情'));
      expect(find.text('验收结果.png'), findsNothing);
      await tap(find.text('查看步骤全文').last);
      await photo();
      await back();
      await back();
      expect(io.writes, isEmpty);
      await tap(find.byTooltip('会话详情与工作区'));
      await t.ensureVisible(find.text('保存离线记录'));
      await tap(find.text('保存离线记录'));
      await tap(find.text('同时保存执行详情'));
      await tap(find.text('同时保存附件'));
      await tap(find.text('仅已加载内容'));
      expect(find.textContaining('已保存 2 条执行详情'), findsOneWidget);
      expect(find.textContaining('已保存 1 个附件'), findsOneWidget);
      await tap(find.text('完成'));
      await openSidebar(t);
      await tap(find.text('切换电脑'));
      io.calls.clear();
      io.offline = true;
      await tap(find.byTooltip('电脑操作').first);
      await tap(find.text('离线记录 · studio'));
      await tap(find.text('修复分支切换时的闪烁'));
      expect(find.text('展开执行详情'), findsOneWidget);
      expect(find.text('全部通过 🌙'), findsNothing);
      await tap(find.byTooltip('查找离线内容'));
      await t.enterText(find.byType(TextField), '全部通过');
      await t.pumpAndSettle();
      await tap(find.textContaining('全部通过', findRichText: true).last);
      expect(find.text('全部通过 🌙').hitTestable(), findsOneWidget);
      expect(
        t.renderObject<SearchPaint>(find.byType(SearchMark)).highlights,
        isNotEmpty,
      );
      await tap(find.text('验收结果.png'));
      expect(find.byType(InteractiveViewer), findsOneWidget);
      expect(find.byTooltip('另存附件'), findsOneWidget);
      await back();
      await tap(find.byTooltip('回到副本开头'));
      await tap(find.text('收起执行详情'));
      expect(find.text('全部通过 🌙'), findsNothing);
      expect(io.calls, isEmpty);
      expect(io.writes.single, startsWith('/api/history-transfer/manifest'));
      await t.pumpWidget(const SizedBox.shrink());
      await io.events.close();
    },
  );

  testWidgets('right edge workspace, original conversation and Git review', (
    t,
  ) async {
    final io = ProjectFixture();
    final store = ProviderContainer(
      overrides: [transportProvider.overrideWithValue(io)],
    );
    addTearDown(store.dispose);
    final w = store.read(workbenchProvider);
    await w.connect(machine);
    await w.edit('保留输入');
    await t.pumpWidget(
      UncontrolledProviderScope(container: store, child: const AssistantApp()),
    );
    await t.pumpAndSettle();
    io.calls.clear();
    final size = t.getSize(find.byType(Home));
    await t.dragFrom(
      Offset(size.width - 25, size.height / 2),
      Offset(-size.width * .78, 0),
    );
    await t.pumpAndSettle();
    expect(find.text('工作区'), findsOneWidget);
    expect(io.calls, isEmpty);
    await t.ensureVisible(find.text('会话详情'));
    await t.tap(find.text('会话详情'));
    await t.pumpAndSettle();
    final copy = find.byTooltip('复制会话 ID');
    await t.ensureVisible(copy);
    await t.pumpAndSettle();
    await t.tap(copy.hitTestable());
    await t.pumpAndSettle();
    expect((await Clipboard.getData(Clipboard.kTextPlain))?.text, first);
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(find.text('工作区'), findsNothing);
    await t.tap(find.byTooltip('会话详情与工作区'));
    await t.pumpAndSettle();
    expect(io.calls, isEmpty);
    final git = find.text('Git 变更');
    await t.ensureVisible(git);
    await t.pumpAndSettle();
    await t.tap(git.hitTestable());
    await t.pumpAndSettle();
    expect(
      t.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
      1,
    );
    expect(io.calls.any((p) => p.contains('git-status')), isTrue);
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(w.draft, '保留输入');
    expect(w.selected?.id, first);
    expect(find.text('工作区'), findsNothing);
    expect(io.writes, isEmpty);
    await t.pumpWidget(const SizedBox.shrink());
    await w.disconnect();
    await io.events.close();
  });

  testWidgets(
    'selection holds scroll during a growing reply and copies the full source',
    (t) async {
      final io = Fixture()..active = true;
      const prefix = '请保留这里的阅读位置';
      const reply = {
        'key': 'live',
        'role': 'assistant',
        'turnStatus': 'inProgress',
        'turnId': 't',
      };
      io.messages
        ..clear()
        ..add({...reply, 'text': prefix});
      final store = ProviderContainer(
        overrides: [transportProvider.overrideWithValue(io)],
      );
      addTearDown(store.dispose);
      final w = store.read(workbenchProvider);
      await w.connect(machine);
      await w.edit('保留输入');
      await t.pumpWidget(
        UncontrolledProviderScope(
          container: store,
          child: const AssistantApp(),
        ),
      );
      await t.pumpAndSettle();
      await t.longPress(find.text(prefix, findRichText: true).first);
      await t.pumpAndSettle();
      expect(find.byTooltip('回到底部'), findsOneWidget);
      final controller = t
          .widget<CustomScrollView>(find.byType(CustomScrollView).first)
          .controller!;
      final offset = controller.offset;
      final selected = t
          .widgetList<EditableText>(find.byType(EditableText))
          .singleWhere((e) => !e.controller.selection.isCollapsed);
      final before = selected.controller.selection;
      final full = prefix + '。新消息会继续到达，复制时应包含完整的回复和表情 🌙。' * 45;
      io.messages.last = {...reply, 'text': full};
      await w.refresh();
      await t.pumpAndSettle();
      expect(controller.offset, closeTo(offset, 1));
      final after = t
          .widgetList<EditableText>(find.byType(EditableText))
          .singleWhere((e) => !e.controller.selection.isCollapsed);
      expect(after.controller.selection, before);
      expect(after.controller.text, prefix);
      expect(controller.position.extentAfter, greaterThan(100));
      await t.tap(find.byTooltip('回到底部').hitTestable());
      await t.pumpAndSettle();
      expect(controller.position.extentAfter, lessThan(1));
      expect(find.byTooltip('复制完整答复'), findsNothing);
      io.active = false;
      io.messages
        ..clear()
        ..addAll([
          {
            'key': 'start',
            'turnId': 't',
            'role': 'user',
            'originalQuestion': true,
            'turnStatus': 'completed',
            'text': '保留位置',
          },
          {
            ...reply,
            'turnStatus': 'completed',
            'phase': 'final_answer',
            'text': full,
          },
        ]);
      await w.refresh();
      await t.pumpAndSettle();
      await t.tap(find.byTooltip('复制完整答复').hitTestable().last);
      await t.pumpAndSettle();
      expect((await Clipboard.getData(Clipboard.kTextPlain))?.text, full);
      expect(w.draft, '保留输入');
      expect(io.writes, isEmpty);
      await t.pumpWidget(const SizedBox.shrink());
      await w.disconnect();
      await io.events.close();
    },
  );

  testWidgets(
    'reopen private image with validation, refuse changed 304 and recover with a fresh transfer',
    (t) async {
      final io = PreviewFixture()..sampleImage();
      io.messages.removeAt(1);
      io.messages.last['text'] = '检查这张图片。';
      final store = ProviderContainer(
        overrides: [transportProvider.overrideWithValue(io)],
      );
      addTearDown(store.dispose);
      final w = store.read(workbenchProvider);
      await w.connect(machine);
      await w.edit('请继续');
      await t.pumpWidget(
        UncontrolledProviderScope(
          container: store,
          child: const AssistantApp(),
        ),
      );
      await t.pumpAndSettle();
      for (final attempt in [1, 2, 3, 4]) {
        io.tagOverride = attempt == 3 ? '"${'a' * 64}"' : null;
        io.statusOverride = attempt == 3 ? 304 : null;
        final target = find.byTooltip('查看图片 · atlas.png');
        await t.ensureVisible(target);
        await t.pumpAndSettle();
        await t.tap(target.hitTestable());
        await t.pumpAndSettle();
        final save = t.widget<IconButton>(
          find.byWidgetPredicate((w) => w is IconButton && w.tooltip == '另存图片'),
        );
        if (attempt == 3) {
          expect(find.byType(InteractiveViewer), findsNothing);
          expect(find.text('原图获取或校验失败，请检查连接和文件后重试'), findsOneWidget);
          expect(save.onPressed, isNull);
        } else {
          expect(find.byType(InteractiveViewer), findsOneWidget);
          expect(save.onPressed, isNotNull);
        }
        await t.pageBack();
        await t.pumpAndSettle();
      }
      expect(io.statuses, [200, 304, 304, 200]);
      expect(io.reads.last.$2, isNull);
      expect(io.writes, isEmpty);
      expect(w.draft, '请继续');
      await t.pumpWidget(const SizedBox.shrink());
      await w.disconnect();
      await io.events.close();
    },
  );

  testWidgets(
    'desktop history stays passive until confirmed and lost receipt blocks retries',
    (t) async {
      final io = DesktopFixture();
      final store = ProviderContainer(
        overrides: [transportProvider.overrideWithValue(io)],
      );
      addTearDown(store.dispose);
      final w = store.read(workbenchProvider);
      await w.connect(machine);
      await w.edit('原来的问题');
      await t.pumpWidget(
        UncontrolledProviderScope(
          container: store,
          child: const AssistantApp(),
        ),
      );
      await t.pumpAndSettle();
      Future<void> tap(String label) async {
        final target = find.text(label);
        await t.ensureVisible(target);
        await t.pumpAndSettle();
        await t.tap(target.hitTestable());
        await t.pumpAndSettle();
      }

      await tap('连接原桌面会话');
      await tap('取消');
      await w.refresh();
      await t.pumpAndSettle();
      expect(io.writes, isEmpty);
      await tap('连接原桌面会话');
      await tap('连接');
      expect(io.writes, ['/api/sessions/$first/reconnect?host=local']);
      expect(w.draft, '原来的问题');
      expect(w.canSubmit, isTrue);
      expect(find.text('连接原桌面会话'), findsNothing);
      io.attached = false;
      await w.open(w.chats[1]);
      await t.pumpAndSettle();
      io.lose = true;
      await tap('连接原桌面会话');
      await tap('连接');
      expect(w.pending, startsWith('attach:'));
      io.lose = false;
      await w.reconnect();
      await t.pumpAndSettle();
      expect(w.selected!.id, second);
      expect(w.pending, startsWith('attach:'));
      await tap('核对操作');
      await tap('已核对');
      expect(w.pending, isEmpty);
      expect(io.writes, hasLength(2));
      expect(
        io.bodies.every((b) => b.length == 1 && b['activate'] == true),
        isTrue,
      );
      await t.pumpWidget(const SizedBox.shrink());
      await w.disconnect();
      await io.events.close();
    },
  );

  testWidgets(
    'encrypted preview reuse, stale cleanup and independent local copies',
    (t) async {
      final io = DevicePreviewFixture()..sampleImage();
      final w = Workbench(io);
      final host = Uri.parse(machine).host;
      await w.library.forget(host);
      addTearDown(() async {
        await w.library.forget(host);
        w.dispose();
      });
      await w.connect(machine);
      await w.edit('保留我的草稿');
      final shelf = (await w.library.shelf(host))!;
      await OfflineCapture(w).capture(history: false, progress: (_) {});
      final image = HistoryImage(Reading(w, w.messages.first), 0);
      expect(await image.load(), io.content);
      final first = await shelf.previewUsage();
      expect(first.count, 1);
      expect(first.bytes, io.content.length);
      w.previews.clear();
      expect(await image.load(), io.content);
      expect(io.statuses, [200, 304]);
      io.content = Uint8List.fromList(io.content)..[0] ^= 1;
      expect(await image.load(), io.content);
      await expectLater(shelf.discardPreviews(first), throwsA(anything));
      expect((await shelf.previewUsage()).count, 1);
      await t.pumpWidget(
        MaterialApp(home: OfflinePage(w, host, w.scope, w.connection)),
      );
      await t.pumpAndSettle();
      Future<void> tap(Finder f) async {
        await t.tap(f);
        await t.pumpAndSettle();
      }

      expect(find.text('图片预览缓存'), findsOneWidget);
      await tap(find.byTooltip('清除图片缓存'));
      await tap(find.text('取消'));
      expect((await shelf.previewUsage()).count, 1);
      await tap(find.byTooltip('清除图片缓存'));
      await tap(find.text('清除缓存'));
      expect(find.text('图片预览缓存'), findsNothing);
      expect((await shelf.previewUsage()).count, 0);
      expect((await shelf.list()).length, 1);
      expect(w.draft, '保留我的草稿');
      expect(await image.load(), io.content);
      expect(io.reads.last.$2, isNull);
      expect(io.writes, isEmpty);
      await t.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'native preview eviction follows validated reads and both global limits',
    (t) async {
      final io = DevicePreviewFixture()..sampleImage();
      final w = Workbench(io);
      final host = Uri.parse(machine).host;
      await w.library.forget(host);
      addTearDown(() async {
        await w.library.forget(host);
        w.dispose();
      });
      await w.connect(machine);
      final shelf = (await w.library.shelf(host))!;
      final store = w.previewStore!;
      final small = Uint8List.fromList(io.content);
      final smallDigest = sha256.convert(small).toString();
      Future<void> add(int index) => store.put(
        'entry-$index',
        () => true,
        small,
        'image/png',
        smallDigest,
      );
      for (int i = 0; i < 512; i++) {
        await add(i);
      }
      final oldest = await store.read('entry-0', () => true);
      expect(oldest, isNotNull);
      await store.touch('entry-0', () => true, oldest!.uid);
      await add(512);
      final full = await shelf.previewUsage();
      expect(full.count, 512);
      expect(full.bytes, 512 * small.length);
      expect(await store.read('entry-1', () => true), isNull);
      expect((await store.read('entry-0', () => true))!.bytes, small);
      await shelf.discardPreviews(full);
      const size = 8 * 1024 * 1024;
      final large = Uint8List(size)..[size - 1] = 13;
      final digest = sha256.convert(large).toString();
      for (int i = 0; i < 17; i++) {
        await store.put('large-$i', () => true, large, 'image/png', digest);
      }
      final pressure = await shelf.previewUsage();
      expect(pressure.count, 16);
      expect(pressure.bytes, 128 * 1024 * 1024);
      expect(await store.read('large-0', () => true), isNull);
      final latest = await store.read('large-16', () => true);
      expect(latest!.bytes.last, 13);
      expect(latest.digest, digest);
      io.account = 'f' * 64;
      await w.reconnect();
      expect((await shelf.previewUsage()).count, 0);
      await add(513);
      expect((await shelf.previewUsage()).count, 0);
      expect(io.writes, isEmpty);
    },
    timeout: const Timeout(Duration(minutes: 4)),
  );

  testWidgets(
    'visible long answer resumes Unicode chunks, preserves draft and copies the verified text',
    (t) async {
      final io = BodyFixture()..failures = 4;
      final store = ProviderContainer(
        overrides: [transportProvider.overrideWithValue(io)],
      );
      addTearDown(store.dispose);
      final w = store.read(workbenchProvider);
      await w.connect(machine);
      await w.edit('请保留草稿');
      await t.pumpWidget(
        UncontrolledProviderScope(
          container: store,
          child: const AssistantApp(),
        ),
      );
      await t.pumpAndSettle();
      await t.pump(const Duration(milliseconds: 850));
      await t.pumpAndSettle();
      expect(find.byType(InlineBody), findsOneWidget);
      expect(find.text('正文未读完'), findsOneWidget);
      expect(io.offsets, [0, ...List.filled(4, io.chunks.first.runes.length)]);
      await t.tap(find.text('重新读取'));
      await t.pumpAndSettle();
      expect(find.textContaining('最后一段', findRichText: true), findsOneWidget);
      expect(find.text('正文未读完'), findsNothing);
      expect(io.offsets.where((n) => n == 0).length, 1);
      final count = io.offsets.length;
      await t.tap(find.byTooltip('复制完整答复'));
      await t.pumpAndSettle();
      expect((await Clipboard.getData('text/plain'))?.text, io.full);
      expect(io.offsets.length, count);
      expect(w.draft, '请保留草稿');
      expect(w.messages.last['text'], io.preview);
      expect(io.writes, isEmpty);
      await t.pumpWidget(const SizedBox());
      await w.disconnect();
      await io.events.close();
    },
  );

  testWidgets(
    'side body restores the last page and primary draft independently',
    (t) async {
      final io = SideBodyFixture();
      final w = Workbench(io);
      addTearDown(() async {
        w.dispose();
        await io.events.close();
        await io.ledger.events.close();
      });
      await w.connect(machine);
      await w.edit('主聊草稿不变');
      final space = SideSpace(w);
      final r = SideReader(
        space,
        (await space.directory()).find(SideFixture.saved)!,
      );
      await t.pumpWidget(MaterialApp(home: SideConversation(r)));
      await t.pumpAndSettle();
      expect(find.byType(InlineBody), findsOneWidget);
      expect(find.byType(InlineDocumentIcon), findsOneWidget);
      expect(find.text('cache.md'), findsNothing);
      expect(io.offsets, [0, io.firstPart.runes.length]);
      await t.tap(find.byTooltip('复制完整答复'));
      await t.pumpAndSettle();
      expect(
        (await Clipboard.getData('text/plain'))?.text,
        io.firstPart + io.lastPart,
      );
      expect(io.offsets.length, 2);
      expect(w.draft, '主聊草稿不变');
      expect(r.draft, isEmpty);
      expect(io.writes, isEmpty);
      await t.pumpWidget(const SizedBox());
      await w.disconnect();
    },
  );

  testWidgets(
    'verified tail append and mid-answer correction on the same screen',
    (t) async {
      final io = TailFixture();
      final store = ProviderContainer(
        overrides: [transportProvider.overrideWithValue(io)],
      );
      addTearDown(store.dispose);
      final w = store.read(workbenchProvider);
      await w.connect(machine);
      await w.edit('保留我正在编辑的内容');
      await t.pumpWidget(
        UncontrolledProviderScope(
          container: store,
          child: const AssistantApp(),
        ),
      );
      await t.pumpAndSettle();
      expect(io.offsets, [0]);
      final points = io.full.runes.length;
      io.grow();
      await w.refresh(directory: false);
      await t.pumpAndSettle();
      expect(io.offsets, [0, points]);
      expect(find.textContaining('继续检查下一段', findRichText: true), findsWidgets);
      io.chunks[0] = io.chunks[0].replaceFirst('第一段', '修订段');
      io.grow(done: true);
      await w.refresh(directory: false);
      await t.pumpAndSettle();
      expect(io.offsets.skip(2).first, 0);
      final copy = find.byTooltip('复制完整答复');
      await t.ensureVisible(copy);
      await t.pumpAndSettle();
      await t.tap(copy);
      await t.pumpAndSettle();
      expect((await Clipboard.getData('text/plain'))?.text, io.full);
      expect(w.draft, '保留我正在编辑的内容');
      expect(io.writes, isEmpty);
      await t.pumpWidget(const SizedBox());
      await w.disconnect();
      await io.events.close();
    },
  );

  testWidgets('slash commands isolate session confirmation and side model', (
    t,
  ) async {
    final io = SideFixture();
    final store = ProviderContainer(
      overrides: [transportProvider.overrideWithValue(io)],
    );
    addTearDown(store.dispose);
    final w = store.read(workbenchProvider);
    await w.connect(machine);
    await t.pumpWidget(
      UncontrolledProviderScope(container: store, child: const AssistantApp()),
    );
    await t.pumpAndSettle();
    Future<void> tap(Finder button) async {
      await t.ensureVisible(button);
      await t.pumpAndSettle();
      await t.tap(button);
      await t.pumpAndSettle();
    }

    Future<void> type(String value) async {
      final input = find.byType(TextField).hitTestable().last;
      await t.tap(input);
      await t.pumpAndSettle();
      await t.enterText(input, value);
      await t.pumpAndSettle();
      expect(t.widget<TextField>(input).controller!.text, value);
      FocusManager.instance.primaryFocus?.unfocus();
      await t.pumpAndSettle();
    }

    await type('/delete');
    await tap(find.byTooltip('打开指令'));
    await tap(find.text('取消'));
    expect(w.draft, '/delete');
    await type('/side');
    expect(w.draft, '/side');
    expect(find.text('/side · 侧聊'), findsOneWidget);
    await tap(find.byTooltip('打开指令'));
    await tap(find.text('对比两种缓存策略'));
    expect(w.draft, isEmpty);
    await type('/archive');
    expect(find.textContaining('输入已保留'), findsOneWidget);
    expect(find.byTooltip('发送到侧聊'), findsNothing);
    await type('/reasoning');
    await tap(find.byTooltip('打开侧聊指令'));
    await tap(find.text('low'));
    expect(io.writes, isEmpty);
    await tap(find.text('应用'));
    expect(io.effort, 'low');
    expect(io.bodies.single['id'], SideFixture.saved);
    expect(io.bodies.single['action'], 'model-choice');
    expect(w.selected?.id, first);
    expect(
      t.widget<TextField>(find.byType(TextField).last).controller!.text,
      isEmpty,
    );
    await t.pumpWidget(const SizedBox());
    await w.disconnect();
    await io.events.close();
    await io.ledger.events.close();
  });

  testWidgets('application status refresh leaves current conversation intact', (
    t,
  ) async {
    final io = Fixture();
    final store = ProviderContainer(
      overrides: [transportProvider.overrideWithValue(io)],
    );
    addTearDown(store.dispose);
    final w = store.read(workbenchProvider);
    await w.connect(machine);
    await w.edit('尚未发送的草稿');
    await t.pumpWidget(
      UncontrolledProviderScope(container: store, child: const AssistantApp()),
    );
    await t.pumpAndSettle();
    Future<void> tap(Finder button) async {
      await t.ensureVisible(button);
      await t.pumpAndSettle();
      await t.tap(button);
      await t.pumpAndSettle();
    }

    await openSettings(t);
    io.calls.clear();
    await tap(find.text('应用管理'));
    expect(find.text('正在使用 · 已连接'), findsOneWidget);
    await tap(find.text('刷新接入状态'));
    expect(io.calls.where((path) => path == '/api/clients'), hasLength(2));
    await tap(find.widgetWithText(SwitchListTile, 'Codex CLI'));
    expect(w.preferences.hidden, contains(cli));
    expect(w.selected?.id, first);
    expect(w.draft, '尚未发送的草稿');
    expect(io.writes, isEmpty);
    await t.pumpWidget(const SizedBox());
    await w.disconnect();
    await io.events.close();
  });

  testWidgets(
    'reply thumbnail loads verified second page and revalidates after fullscreen',
    (t) async {
      final io = ThumbnailFixture()..paginate();
      final store = ProviderContainer(
        overrides: [transportProvider.overrideWithValue(io)],
      );
      addTearDown(store.dispose);
      final w = store.read(workbenchProvider);
      await w.connect(machine);
      await w.edit('主聊草稿保留');
      await t.pumpWidget(
        UncontrolledProviderScope(
          container: store,
          child: const AssistantApp(),
        ),
      );
      final slot = find.byType(ReplyThumbnail);
      final image = find.descendant(of: slot, matching: find.byType(RawImage));
      Future<void> show(Finder f) async {
        for (int i = 0; i < 70 && f.evaluate().isEmpty; i++) {
          await t.pump(const Duration(milliseconds: 100));
        }
        await t.pumpAndSettle();
        expect(f, findsOneWidget);
      }

      await show(image);
      expect(io.statuses, [200]);
      expect(w.messages.last['text'], ThumbnailFixture.title);
      final rect = t.getRect(slot);
      await t.tap(slot.hitTestable());
      final viewer = find.byType(InteractiveViewer);
      await show(viewer);
      final transform = t
          .widget<InteractiveViewer>(viewer)
          .transformationController!;
      final local = t.getSize(viewer).center(Offset.zero) * 0.7;
      for (final scale in [2, 1]) {
        final target = t.getTopLeft(viewer) + local;
        await t.tapAt(target);
        await t.pump(const Duration(milliseconds: 90));
        await t.tapAt(target);
        await t.pumpAndSettle();
        expect(transform.value.getMaxScaleOnAxis(), scale);
        expect((transform.toScene(local) - local).distance, lessThan(0.01));
      }
      expect(io.statuses, [200, 304]);
      await t.pageBack();
      await show(image);
      expect(io.statuses, [200, 304, 304]);
      expect(t.getRect(slot), rect);
      expect(w.draft, '主聊草稿保留');
      expect(io.writes, isEmpty);
      expect(io.reads.every((e) => e.$1.contains('/$first/files/')), isTrue);
      await t.pumpWidget(const SizedBox());
      await w.disconnect();
      await io.events.close();
    },
  );

  testWidgets(
    'reply thumbnail on temporary side conversation remains local to the child',
    (t) async {
      final io = SideReplyFixture()
        ..lastPart = '![示例图](${SideReplyFixture.path})';
      io.content = base64Decode(samplePng);
      io.descriptor['image'] = true;
      final w = Workbench(io);
      addTearDown(() async {
        w.dispose();
        await io.events.close();
        await io.ledger.events.close();
      });
      await w.connect(machine);
      await w.edit('保留主聊原稿');
      final space = SideSpace(w);
      final reader = SideReader(
        space,
        (await space.directory()).find(SideFixture.temporary)!,
      );
      await t.pumpWidget(MaterialApp(home: SideConversation(reader)));
      final image = find.descendant(
        of: find.byType(ReplyThumbnail),
        matching: find.byType(RawImage),
      );
      for (int i = 0; i < 80 && image.evaluate().isEmpty; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      await t.pumpAndSettle();
      expect(image, findsOneWidget);
      expect(io.ranges, hasLength(1));
      expect(
        io.calls
            .where((u) => u.contains('/files/'))
            .every((p) => p.contains('/${SideFixture.temporary}/')),
        isTrue,
      );
      expect(w.draft, '保留主聊原稿');
      expect(reader.draft, isEmpty);
      expect(io.writes, isEmpty);
      await t.pumpWidget(const SizedBox());
      await w.disconnect();
    },
  );
  testWidgets(
    'creation selects a specific project and locks unknown results on Android',
    (t) async {
      final io = AndroidCreationFixture();
      final store = ProviderContainer(
        overrides: [transportProvider.overrideWithValue(io)],
      );
      addTearDown(store.dispose);
      final w = store.read(workbenchProvider);
      await w.connect(machine);
      await w.edit('原稿保留');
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

      Future<void> openCreation() async {
        await openSidebar(t);
        await tap(find.byTooltip('新建对话'));
      }

      await openCreation();
      expect(find.text('Atlas'), findsNWidgets(2));
      await t.enterText(find.byType(TextFormField).last, 'docs');
      await t.pumpAndSettle();
      await tap(find.text('/docs/Atlas'));
      io.lose = true;
      await tap(find.text('创建'));
      expect(io.bodies.single['project'], 'proj-b');
      final id = await w.creationReceipt(w.entry!);
      expect(id, io.bodies.single['id']);
      await openCreation();
      expect(find.text('创建'), findsNothing);
      await tap(find.text('已核对会话列表'));
      await tap(find.text('取消'));
      expect(await w.creationReceipt(w.entry!), id);
      await tap(find.text('已核对会话列表'));
      await tap(find.text('已核对'));
      expect(await w.creationReceipt(w.entry!), isEmpty);
      expect(w.draft, '原稿保留');
      expect(io.writes, hasLength(1));
      await t.pumpWidget(const SizedBox());
      await w.disconnect();
      await io.events.close();
    },
  );
  testWidgets(
    'queue draft restores after back, edits once and preserves composer',
    (t) async {
      final io = AndroidQueueFixture()
        ..populate()
        ..active = true;
      final w = Workbench(io);
      await w.connect(machine);
      await w.edit('主聊保留');
      final key = 'queue-editor:${w.draftKey}';
      try {
        await t.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (ctx) => TextButton(
                  onPressed: () => Navigator.push(
                    ctx,
                    MaterialPageRoute(
                      builder: (_) => QueuePage(w, w.view!, w.generation),
                    ),
                  ),
                  child: const Text('打开队列'),
                ),
              ),
            ),
          ),
        );
        await t.pumpAndSettle();
        Future<void> tap(Finder f) async {
          await t.ensureVisible(f);
          await t.pumpAndSettle();
          await t.tap(f);
          await t.pumpAndSettle();
        }

        await tap(find.text('打开队列'));
        await tap(find.text('编辑').first);
        await t.enterText(find.byType(TextFormField), '核对图片与原文 🎯');
        await t.pumpAndSettle();
        await t.pageBack();
        await t.pumpAndSettle();
        expect(await io.read(key), contains('核对图片与原文 🎯'));
        expect(io.writes, isEmpty);
        await tap(find.text('打开队列'));
        expect(find.text('核对图片与原文 🎯'), findsOneWidget);
        await tap(find.text('保存到队列'));
        for (
          int i = 0;
          i < 50 && io.queued.first['text'] != '核对图片与原文 🎯';
          i++
        ) {
          await t.pump(const Duration(milliseconds: 100));
        }
        await t.pumpAndSettle();
        expect(io.queued.first['text'], '核对图片与原文 🎯');
        expect(io.writes, hasLength(1));
        expect(await io.read(key), isNull);
        expect(w.draft, '主聊保留');
      } finally {
        await t.pumpWidget(const SizedBox());
        await io.save(key, null);
        await w.disconnect();
        w.dispose();
        await io.events.close();
      }
    },
  );
  testWidgets(
    'desktop queue follows changes without a gateway revision or user refresh',
    (t) async {
      final io = ControlFixture()
        ..active = true
        ..populate();
      final w = Workbench(io);
      try {
        await w.connect(machine);
        await w.edit('保留输入');
        await t.pumpWidget(
          MaterialApp(home: QueuePage(w, w.view!, w.generation)),
        );
        await t.pumpAndSettle();
        expect(find.text('整理发布说明'), findsOneWidget);
        final before = Map.of(io.vault);
        io.desktop.first['text'] = '同步发布说明';
        for (int i = 0; i < 90 && find.text('同步发布说明').evaluate().isEmpty; i++) {
          await t.pump(const Duration(milliseconds: 250));
        }
        expect(find.text('同步发布说明'), findsOneWidget);
        expect(
          io.calls.where((p) => p.contains('message-management')),
          hasLength(2),
        );
        expect(io.writes, isEmpty);
        expect(w.draft, '保留输入');
        expect(io.vault, before);
      } finally {
        await t.pumpWidget(const SizedBox());
        await w.disconnect();
        w.dispose();
        await io.events.close();
      }
    },
  );
  testWidgets('model picker filters refreshes and applies once', (t) async {
    final io = PickerFixture();
    final store = ProviderContainer(
      overrides: [transportProvider.overrideWithValue(io)],
    );
    final w = store.read(workbenchProvider);
    try {
      await w.connect(machine);
      await w.edit('保留这段草稿');
      await t.pumpWidget(
        UncontrolledProviderScope(
          container: store,
          child: const AssistantApp(),
        ),
      );
      await t.pumpAndSettle();
      Future<void> tap(Finder button) async {
        await t.ensureVisible(button);
        await t.pumpAndSettle();
        await t.tap(button);
        await t.pumpAndSettle();
      }

      await tap(find.text('GPT-5 · 高'));
      expect(find.text('1 / 3'), findsOneWidget);
      final search = find.widgetWithText(TextField, '搜索模型名称或编号');
      await tap(search);
      await t.enterText(search, 'review');
      await t.pumpAndSettle();
      await tap(find.text('代码审查'));
      await tap(find.text('极高'));
      io.stamp = 'b' * 24;
      await tap(find.byTooltip('刷新模型目录'));
      expect(io.catalogReads.last.queryParameters['refresh'], 'true');
      expect(
        t.widget<ListTile>(find.widgetWithText(ListTile, '极高')).selected,
        isTrue,
      );
      expect(io.writes, isEmpty);
      await tap(find.text('应用'));
      expect(io.writes, hasLength(1));
      expect(io.bodies.single, {
        'catalog': io.stamp,
        'model': 'sample/review',
        'effort': 'xhigh',
        'account': io.account,
      });
      expect(io.catalogReads, hasLength(3));
      expect(find.text('代码审查 · 极高'), findsOneWidget);
      expect(w.pending, isEmpty);
      expect(w.draft, '保留这段草稿');
    } finally {
      await t.pumpWidget(const SizedBox());
      await w.disconnect();
      store.dispose();
      await io.events.close();
    }
  });
  testWidgets(
    'local receipt keeps draft and verifies twice before removing only local marker',
    (t) async {
      final io = AndroidQueueFixture()
        ..active = true
        ..populate()
        ..lose = true;
      final store = ProviderContainer(
        overrides: [transportProvider.overrideWithValue(io)],
      );
      final w = store.read(workbenchProvider);
      await w.connect(machine);
      final key = 'pending:${w.draftKey}';
      try {
        await w.edit('请核对发布说明');
        await w.act(w.view!, 'steer');
        io.lose = false;
        io.receiptStatus = 'accepted';
        final marker = await io.read(key);
        expect(marker, startsWith('steer:'));
        await t.pumpWidget(
          UncontrolledProviderScope(
            container: store,
            child: const AssistantApp(),
          ),
        );
        await t.pumpAndSettle();
        Future<void> tap(String label) async {
          final f = find.text(label);
          await t.ensureVisible(f);
          await t.pumpAndSettle();
          await t.tap(f);
          await t.pumpAndSettle();
        }

        await tap('查看队列');
        await tap('待核对');
        await tap('核对回执');
        expect(find.text('网关已接收'), findsOneWidget);
        expect(await io.read(key), marker);
        await tap('忽略本机记录');
        await tap('取消');
        expect(await io.read(key), marker);
        await tap('忽略本机记录');
        final confirm = find.descendant(
          of: find.byType(AlertDialog),
          matching: find.widgetWithText(FilledButton, '忽略记录'),
        );
        await t.ensureVisible(confirm);
        await t.pumpAndSettle();
        await t.tap(confirm);
        await t.pumpAndSettle();
        expect(await io.read(key), isNull);
        expect(
          io.calls.where(
            (p) =>
                p.contains('message-management') &&
                Uri.parse(p).queryParameters.containsKey('id'),
          ),
          hasLength(2),
        );
        await t.pageBack();
        await t.pumpAndSettle();
        expect(w.pending, isEmpty);
        expect(w.draft, '请核对发布说明');
        expect(io.writes, hasLength(1));
      } finally {
        await t.pumpWidget(const SizedBox());
        await io.save(key, null);
        await w.disconnect();
        store.dispose();
        await io.events.close();
      }
    },
  );
  testWidgets(
    'encrypted offline document keeps render, source and search positions without network',
    (t) async {
      final io = DocumentFixture()..device = true;
      final host = Uri.parse(machine).host;
      final store = ProviderContainer(
        overrides: [transportProvider.overrideWithValue(io)],
      );
      final w = store.read(workbenchProvider);
      await w.library.forget(host);
      try {
        await w.connect(machine);
        await w.edit('断网后继续保留');
        final draftKey = w.draftKey;
        await OfflineCapture(
          w,
        ).capture(history: false, progress: (_) {}, attachments: true);
        await w.disconnect();
        io.offline = true;
        io.calls.clear();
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

        await tap(find.byTooltip('电脑操作').first);
        await tap(find.text('离线记录 · studio'));
        await tap(find.text('修复分支切换时的闪烁'));
        await tap(find.text(io.filename));
        expect(find.byType(DocumentReader), findsOneWidget);
        await tap(find.text('项目说明', findRichText: true));
        expect(find.text('离线附件不打开链接'), findsOneWidget);
        ScrollPosition position() => t
            .stateList<ScrollableState>(
              find.descendant(
                of: find.byType(DocumentReader),
                matching: find.byType(Scrollable),
              ),
            )
            .firstWhere((s) => s.position.axis == Axis.vertical)
            .position;
        Future<double> move() async {
          await t.drag(find.byType(DocumentReader), const Offset(0, -252));
          await t.pumpAndSettle();
          expect(position().pixels, greaterThan(100));
          return position().pixels;
        }

        final rendered = await move();
        await tap(find.byTooltip('查看源码'));
        final source = await move();
        await t.enterText(find.byType(TextField), '43');
        await t.pumpAndSettle();
        expect(find.text('2 行'), findsOneWidget);
        expect(find.text('181'), findsOneWidget);
        expect(find.text('183'), findsOneWidget);
        FocusManager.instance.primaryFocus?.unfocus();
        await t.pumpAndSettle();
        await tap(find.byTooltip('预览文档'));
        expect(position().pixels, closeTo(rendered, 1));
        await tap(find.byTooltip('查看源码'));
        expect(find.text('43'), findsOneWidget);
        await tap(find.byTooltip('清除行筛选'));
        expect(position().pixels, closeTo(source, 1));
        await tap(find.byTooltip('复制'));
        expect(
          (await Clipboard.getData(Clipboard.kTextPlain))?.text,
          DocumentFixture.sample,
        );
        expect(await io.read('draft:$draftKey'), '断网后继续保留');
        expect(io.calls, isEmpty);
        expect(io.writes, hasLength(1));
      } finally {
        await t.pumpWidget(const SizedBox());
        await w.library.forget(host);
        store.dispose();
        await io.events.close();
      }
    },
  );

  testWidgets(
    'cycle matched messages without changing draft or persisting keywords',
    (t) async {
      final io = NativeArchiveFixture()..sample();
      io.messages.first['text'] = 'Atlas 早期';
      io.messages.last['text'] = '**Atlas** 晚期';
      final store = ProviderContainer(
        overrides: [transportProvider.overrideWithValue(io)],
      );
      final w = store.read(workbenchProvider);
      final host = Uri.parse(machine).host;
      await w.library.forget(host);
      try {
        await w.connect(machine);
        await w.edit('保留本机原稿');
        final key = w.draftKey;
        await OfflineCapture(w).capture(history: false, progress: (_) {});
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

        for (final offline in [false, true]) {
          if (offline) {
            await t.pumpWidget(const SizedBox());
            await w.disconnect();
            io.offline = true;
            io.calls.clear();
            final shelf = (await w.library.shelf(host))!;
            final record = (await shelf.list()).single;
            await t.pumpWidget(
              MaterialApp(home: OfflinePage(w, host, null, w.connection)),
            );
            await t.pumpAndSettle();
            await tap(find.text(record.title));
            await tap(find.byTooltip('查找离线内容'));
          } else {
            await tap(find.byTooltip('搜索对话内容'));
          }
          await t.enterText(find.byType(TextField).last, 'atlas');
          await t.pumpAndSettle();
          await tap(find.text('回复'));
          expect(find.text('1 / 2'), findsOneWidget);
          await tap(find.byTooltip('上一条匹配'));
          expect(find.text('2 / 2'), findsOneWidget);
          expect(
            find.descendant(
              of: find.byType(SearchMark),
              matching: find.text('Atlas 早期'),
            ),
            findsOneWidget,
          );
          await tap(find.byTooltip('下一条匹配'));
          expect(find.text('1 / 2'), findsOneWidget);
          expect(
            t.renderObject<SearchPaint>(find.byType(SearchMark)).highlights,
            isNotEmpty,
          );
          await tap(find.byTooltip('结束查找'));
          expect(find.byType(SearchMark), findsNothing);
          expect(await io.read('draft:$key'), '保留本机原稿');
          expect(await io.read('reading:$key'), isNot(contains('atlas')));
          if (offline) expect(io.calls, isEmpty);
          expect(io.writes, isEmpty);
        }
      } finally {
        await t.pumpWidget(const SizedBox());
        await w.library.forget(host);
        store.dispose();
        await io.events.close();
      }
    },
  );

  testWidgets(
    'encrypted reading bookmark rejects reused keys and restores the nearest verified message',
    (t) async {
      final io = AndroidReadingFixture()..sample();
      io.messages.insertAll(0, [
        for (int i = 0; i < 70; i++)
          {'key': 'p$i', 'role': 'user', 'text': '本机位置复测第 $i 行'},
      ]);
      final store = ProviderContainer(
        overrides: [transportProvider.overrideWithValue(io)],
      );
      final w = store.read(workbenchProvider);
      await w.connect(machine);
      final key = w.draftKey, chat = w.selected!;
      try {
        await w.edit('原草稿');
        await w.remember(ReadingPosition.capture(w.messages, 20, 14));
        final raw = await io.read('reading:$key');
        expect(raw, isNotNull);
        expect(raw, isNot(contains('本机位置复测')));
        final saved = ReadingPosition.parse(raw)!;
        expect(saved.neighbor?.key, 'p21');
        expect(saved.digest, hasLength(64));
        await w.open(chat);
        expect(w.location?.offset, 14);
        io.messages[20]['text'] = '标识被复用';
        await w.open(chat);
        await t.pumpWidget(
          UncontrolledProviderScope(
            container: store,
            child: const AssistantApp(),
          ),
        );
        await t.pumpAndSettle();
        expect(w.location?.key, 'p21');
        expect(w.location?.offset, 0);
        expect(find.text('本机位置复测第 21 行').hitTestable(), findsOneWidget);
        await t.tap(find.byTooltip('回到底部'));
        await t.pumpAndSettle();
        expect(await w.bookmarks.read(key), isNull);
        expect(await io.read('reading:$key'), isNull);
        expect(w.draft, '原草稿');
        expect(io.writes, isEmpty);
      } finally {
        await t.pumpWidget(const SizedBox());
        await io.save('reading:$key', null);
        store.dispose();
        await io.events.close();
      }
    },
  );

  testWidgets(
    'return from a single match restores the main and encrypted offline readers',
    (t) async {
      final io = NativeArchiveFixture()..sample();
      io.messages.first['text'] = '原始问题';
      io.messages.last['text'] =
          '${'前置文字 🌙\n\n' * 24}**搜索目标**\n\n${'末尾内容\n\n' * 24}';
      final store = ProviderContainer(
        overrides: [transportProvider.overrideWithValue(io)],
      );
      final w = store.read(workbenchProvider);
      final host = Uri.parse(machine).host;
      await w.library.forget(host);
      try {
        await w.connect(machine);
        final key = w.draftKey;
        await w.edit('原始草稿');
        await OfflineCapture(w).capture(history: false, progress: (_) {});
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

        for (final offline in [false, true]) {
          if (offline) {
            await t.pumpWidget(const SizedBox());
            await w.disconnect();
            io.offline = true;
            io.calls.clear();
            await t.pumpWidget(
              MaterialApp(home: OfflinePage(w, host, null, w.connection)),
            );
            await t.pumpAndSettle();
            await tap(find.text('修复分支切换时的闪烁'));
            await tap(find.byTooltip('查找离线内容'));
          } else {
            await tap(find.byTooltip('搜索对话内容'));
          }
          await t.enterText(find.byType(TextField).last, '搜索目标');
          await t.pumpAndSettle();
          await tap(find.text('回复'));
          expect(find.text('1 / 1'), findsOneWidget);
          expect(find.byTooltip('下一条匹配'), findsNothing);
          expect(
            find.text('搜索目标', findRichText: true).hitTestable(),
            findsOneWidget,
          );
          await tap(find.byTooltip('返回查找前的位置'));
          expect(find.byType(SearchMark), findsNothing);
          expect(find.byTooltip('结束查找'), findsNothing);
          if (offline) {
            expect(find.text('本机副本 · 只读').hitTestable(), findsOneWidget);
            expect(io.calls, isEmpty);
          } else {
            expect(find.byTooltip('回到底部'), findsNothing);
            expect(w.location, isNull);
          }
          expect(await io.read('draft:$key'), '原始草稿');
          expect(await io.read('reading:$key'), isNull);
          expect(io.writes, isEmpty);
        }
      } finally {
        await t.pumpWidget(const SizedBox());
        await w.library.forget(host);
        store.dispose();
        await io.events.close();
      }
    },
  );

  testWidgets(
    'encrypted long reply reveals the matched line and restores local position',
    (t) async {
      final io = NativeArchiveFixture()..sample();
      io.messages.last['text'] =
          '${'前置说明 🌙\n\n' * 38}**恢复验证**\n\n${'更多上下文\n\n' * 25}';
      final w = Workbench(io);
      final host = Uri.parse(machine).host;
      await w.library.forget(host);
      try {
        await w.connect(machine);
        await w.edit('保留本机原稿');
        final key = w.draftKey;
        await OfflineCapture(w).capture(history: false, progress: (_) {});
        await w.disconnect();
        io.offline = true;
        io.calls.clear();
        final shelf = (await w.library.shelf(host))!;
        final record = (await shelf.list()).single;
        final initial = await io.read('reading:$key');
        await t.pumpWidget(
          MaterialApp(home: OfflinePage(w, host, null, w.connection)),
        );
        await t.pumpAndSettle();
        Future<void> tap(Finder f) async {
          await t.ensureVisible(f);
          await t.pumpAndSettle();
          await t.tap(f);
          await t.pumpAndSettle();
        }

        await tap(find.text(record.title));
        await tap(find.byTooltip('查找离线内容'));
        await t.enterText(find.byType(TextField).last, '恢复验证');
        await t.pumpAndSettle();
        await tap(find.text('回复'));
        final line = find.text('恢复验证', findRichText: true);
        expect(line.hitTestable(), findsOneWidget);
        final paint = t.renderObject<SearchPaint>(find.byType(SearchMark));
        expect(
          paint.highlights.first.top,
          greaterThan(t.getSize(find.byType(CustomScrollView).first).height),
        );
        final start = t.getTopLeft(line).dy;
        await t.dragFrom(t.getCenter(line), const Offset(0, 100));
        await t.pumpAndSettle();
        final y = t.getTopLeft(line).dy;
        expect(y, greaterThan(start + 45));
        await t.binding.handlePopRoute();
        await t.pumpAndSettle();
        await tap(find.text(record.title));
        expect(find.byType(SearchMark), findsNothing);
        expect(t.getTopLeft(line).dy, closeTo(y, 2));
        await tap(find.byTooltip('回到副本开头'));
        expect(find.text('本机副本 · 只读').hitTestable(), findsOneWidget);
        expect(await io.read('draft:$key'), '保留本机原稿');
        expect(await io.read('reading:$key'), initial);
        expect(io.calls, isEmpty);
        expect(io.writes, isEmpty);
      } finally {
        await t.pumpWidget(const SizedBox());
        await w.library.forget(host);
        w.dispose();
        await io.events.close();
      }
    },
  );

  testWidgets(
    'encrypted offline message paths copy locally and reject deleted sources',
    (t) async {
      final io = NativeArchiveFixture()..sample();
      io.messages.first['text'] =
          ':codex-file-citation{path="./example.dart:9"}';
      io.messages.last['text'] =
          '[文档](<测试/原文件.md#L2>)\n\n![图片](assets/test.png)';
      final w = Workbench(io);
      final host = Uri.parse(machine).host;
      await w.library.forget(host);
      try {
        await w.connect(machine);
        await w.edit('保留离线原稿');
        final key = w.draftKey;
        await OfflineCapture(w).capture(history: false, progress: (_) {});
        await w.disconnect();
        io.calls.clear();
        final shelf = (await w.library.shelf(host))!;
        final record = (await shelf.list()).single;
        await t.pumpWidget(
          MaterialApp(home: OfflinePage(w, host, null, w.connection)),
        );
        await t.pumpAndSettle();
        Future<void> tap(Finder f) async {
          await t.ensureVisible(f);
          await t.pumpAndSettle();
          await t.tap(f);
          await t.pumpAndSettle();
        }

        await tap(find.text(record.title));
        expect(find.text('查看引用路径'), findsNothing);
        await tap(find.byType(InlineDocumentIcon).first);
        await tap(find.text('复制路径'));
        expect(
          (await Clipboard.getData(Clipboard.kTextPlain))?.text,
          './example.dart:9',
        );
        await t.binding.handlePopRoute();
        await t.pumpAndSettle();
        await tap(find.byType(InlineDocumentIcon).last);
        await tap(find.text('复制路径'));
        expect(
          (await Clipboard.getData(Clipboard.kTextPlain))?.text,
          '测试/原文件.md#L2',
        );
        await t.binding.handlePopRoute();
        await t.pumpAndSettle();
        await tap(find.text('图片'));
        expect(find.text('assets/test.png'), findsOneWidget);
        await shelf.remove([record]);
        await tap(find.text('复制路径'));
        expect(find.text('原消息已失效，请返回重新查看。'), findsOneWidget);
        expect(
          (await Clipboard.getData(Clipboard.kTextPlain))?.text,
          '测试/原文件.md#L2',
        );
        expect(await io.read('draft:$key'), '保留离线原稿');
        expect(io.calls, isEmpty);
        expect(io.writes, isEmpty);
      } finally {
        await t.pumpWidget(const SizedBox());
        await w.library.forget(host);
        w.dispose();
        await io.events.close();
      }
    },
  );

  testWidgets(
    'message clock, delegated input and copy of verified reply reference',
    (t) async {
      final io = ReplyFixture()..sample();
      final store = ProviderContainer(
        overrides: [transportProvider.overrideWithValue(io)],
      );
      final w = store.read(workbenchProvider);
      io.messages.first.addAll({
        'kind': 'functionCallOutput',
        'timestamp': DateTime(2026, 12, 16, 15, 42).millisecondsSinceEpoch,
      });
      try {
        await w.connect(machine);
        await t.pumpWidget(
          UncontrolledProviderScope(
            container: store,
            child: const AssistantApp(),
          ),
        );
        await t.pumpAndSettle();
        expect(find.text('由 ChatGPT 发来'), findsOneWidget);
        expect(find.textContaining('15:42'), findsOneWidget);
        final file = find.byType(InlineDocumentIcon).first;
        await t.ensureVisible(file);
        await t.pumpAndSettle();
        await t.tap(file);
        await t.pumpAndSettle();
        expect(find.text(ReplyFixture.path), findsOneWidget);
        final before = io.calls.length;
        await t.tap(find.byTooltip('复制路径'));
        await t.pumpAndSettle();
        expect(
          (await Clipboard.getData(Clipboard.kTextPlain))?.text,
          ReplyFixture.path,
        );
        expect(io.calls.length, before);
        expect(io.writes, isEmpty);
        io.descriptor['id'] = 'f' * 64;
        await w.refresh();
        await t.pumpAndSettle();
        expect(find.byTooltip('复制路径'), findsNothing);
        expect(find.text(ReplyFixture.path), findsNothing);
      } finally {
        await t.pumpWidget(const SizedBox());
        store.dispose();
        await io.events.close();
      }
    },
  );

  testWidgets(
    'long encrypted Markdown recycles blocks and copies the entire offline file',
    (t) async {
      final io = DocumentFixture(text: DocumentFixture.manual)..device = true;
      final w = Workbench(io);
      final host = Uri.parse(machine).host;
      await w.library.forget(host);
      try {
        await w.connect(machine);
        await OfflineCapture(
          w,
        ).capture(history: false, progress: (_) {}, attachments: true);
        await w.disconnect();
        io.offline = true;
        io.calls.clear();
        final shelf = (await w.library.shelf(host))!;
        final entry = (await shelf.list()).single;
        final file = rows(
          (await shelf.read(entry)).messages.first['attachments'],
        ).single;
        await t.pumpWidget(
          MaterialApp(
            home: OfflineFilePage(shelf, entry, file, w, w.connection),
          ),
        );
        await t.pumpAndSettle();
        final paragraphs = find.byType(DocumentParagraph);
        final title = find.text('Atlas 项目手册', findRichText: true);
        expect(title, findsOneWidget);
        expect(find.byType(Table), findsOneWidget);
        expect(find.byType(CodeBlock), findsOneWidget);
        expect(paragraphs.evaluate().length, inInclusiveRange(3, 40));
        ScrollPosition position() => t
            .stateList<ScrollableState>(
              find.descendant(
                of: find.byType(DocumentReader),
                matching: find.byType(Scrollable),
              ),
            )
            .firstWhere((s) => s.position.axis == Axis.vertical)
            .position;
        for (var i = 0; i < 5; i++) {
          await t.drag(find.byType(DocumentReader), const Offset(0, -300));
          await t.pumpAndSettle();
        }
        final offset = position().pixels;
        expect(offset, greaterThan(800));
        expect(title, findsNothing);
        expect(find.byType(CodeBlock), findsNothing);
        expect(paragraphs.evaluate().length, inInclusiveRange(3, 40));
        final anchor = t
            .widget<DocumentParagraph>(paragraphs.hitTestable().first)
            .node;
        await t.tap(find.byTooltip('查看源码'));
        await t.pumpAndSettle();
        expect(find.text('4018 行'), findsOneWidget);
        await t.tap(find.byTooltip('复制'));
        await t.pumpAndSettle();
        expect(
          (await Clipboard.getData(Clipboard.kTextPlain))?.text,
          DocumentFixture.manual,
        );
        await t.tap(find.byTooltip('预览文档'));
        await t.pumpAndSettle();
        expect(position().pixels, closeTo(offset, 1));
        expect(
          t.widget<DocumentParagraph>(paragraphs.hitTestable().first).node,
          same(anchor),
        );
        expect(io.calls, isEmpty);
        expect(io.writes, hasLength(1));
      } finally {
        await t.pumpWidget(const SizedBox());
        await w.library.forget(host);
        await io.events.close();
      }
    },
  );

  testWidgets(
    'terminal editing stays local and restores only the verified PTY',
    (t) async {
      final io = TerminalFixture()..completionPatch = {'truncated': true};
      final store = ProviderContainer(
        overrides: [transportProvider.overrideWithValue(io)],
      );
      final w = store.read(workbenchProvider);
      await w.connect(machine);
      try {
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

        Future<void> open() async {
          await tap(find.byTooltip('会话详情与工作区'));
          await tap(find.text('项目终端'));
          await t.pump(const Duration(milliseconds: 450));
        }

        await open();
        await tap(find.text('打开项目终端'));
        await t.pump(const Duration(milliseconds: 450));
        final field = find.widgetWithText(TextField, '编写命令，回车换行');
        TextEditingController controller() =>
            t.widget<TextField>(field).controller!;
        await t.tap(field);
        await t.enterText(field, 'cd l好');
        await t.pumpAndSettle();
        await tap(find.text('←'));
        expect(controller().selection.baseOffset, 4);
        await tap(find.text('→'));
        await tap(find.text('退格'));
        expect(controller().text, 'cd l');
        await tap(find.text('补全路径'));
        expect(find.text('仅显示部分匹配项'), findsOneWidget);
        expect(controller().text, 'cd l');
        await tap(find.text('lib/'));
        expect(controller().text, 'cd lib/');
        await tap(find.byTooltip('终端操作'));
        await tap(find.text('放大字号'));
        await t.pump(const Duration(milliseconds: 400));
        await tap(find.byTooltip('切换到直接输入'));
        await t.pageBack();
        await t.pumpAndSettle();
        await open();
        expect(io.op('open'), hasLength(1));
        expect(
          t.widget<TerminalView>(find.byType(TerminalView)).textStyle.fontSize,
          14,
        );
        await tap(find.byTooltip('切换到编写'));
        expect(controller().text, 'cd lib/');
        await tap(find.text('清空草稿'));
        expect(controller().text, isEmpty);
        expect(io.op('complete'), hasLength(1));
        expect(io.op('input'), isEmpty);
        expect(io.vault.values.join(), isNot(contains('cd lib/')));
        await tap(find.byTooltip('终端操作'));
        await tap(find.text('复制输出'));
        expect(
          (await Clipboard.getData(Clipboard.kTextPlain))?.text,
          contains('Atlas'),
        );
        await tap(find.byTooltip('终端操作'));
        await tap(find.text('清屏'));
        expect(
          t
              .widget<TerminalView>(find.byType(TerminalView))
              .terminal
              .buffer
              .getText()
              .trim(),
          isEmpty,
        );
        expect(io.op('input'), isEmpty);
        io.grant = false;
        await w.refresh();
        await t.pumpAndSettle();
        expect(find.byType(TerminalView), findsNothing);
        expect(find.byTooltip('终端操作'), findsNothing);
        expect(io.op('close'), isEmpty);
        expect(t.takeException(), isNull);
      } finally {
        await t.pumpWidget(const SizedBox());
        store.dispose();
        await io.events.close();
      }
    },
  );

  testWidgets('project directory jump, current folder and composer reference', (
    t,
  ) async {
    final io = FileFixture();
    final store = ProviderContainer(
      overrides: [transportProvider.overrideWithValue(io)],
    );
    final w = store.read(workbenchProvider);
    await w.connect(machine);
    await w.edit('保留主聊文字');
    try {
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
        expect(f.hitTestable(), findsOneWidget);
        await t.tap(f);
        await t.pumpAndSettle();
      }

      Future<void> jump() async {
        await tap(find.byTooltip('前往目录'));
        final path = find.widgetWithText(TextField, '项目内的相对目录');
        await t.enterText(path, '../other');
        await t.pumpAndSettle();
        expect(
          t
              .widget<FilledButton>(find.widgetWithText(FilledButton, '前往'))
              .onPressed,
          isNull,
        );
        await t.enterText(path, 'lib');
        await t.pumpAndSettle();
        await tap(find.text('前往'));
        expect(find.text('main.dart'), findsOneWidget);
      }

      await tap(find.byTooltip('会话详情与工作区'));
      await tap(find.text('项目文件'));
      await t.enterText(find.widgetWithText(TextField, '在此目录搜索'), 'README');
      await tap(find.byTooltip('搜索文件'));
      await jump();
      await tap(find.byTooltip('当前文件夹操作'));
      await tap(find.text('下载当前文件夹 ZIP'));
      expect(find.text('下载文件夹？'), findsOneWidget);
      await tap(find.text('取消'));
      expect(io.ranges, isEmpty);
      await t.pageBack();
      await t.pumpAndSettle();
      expect(find.text('README'), findsOneWidget);
      expect(find.text('README.md'), findsOneWidget);
      await t.pageBack();
      await t.pumpAndSettle();
      await tap(find.byTooltip('对话工具'));
      await tap(find.text('引用项目文件'));
      expect(find.byTooltip('上传到项目'), findsNothing);
      await jump();
      await tap(find.text('引用此文件夹'));
      expect(w.files.single.path, 'lib');
      expect(find.widgetWithText(InputChip, 'lib'), findsOneWidget);
      await tap(find.byTooltip('对话工具'));
      await tap(find.text('引用项目文件'));
      await tap(find.text('lib'));
      await tap(find.text('main.dart'));
      expect(w.files.map((f) => f.path), ['lib', 'lib/main.dart']);
      expect(find.widgetWithText(InputChip, 'main.dart'), findsOneWidget);
      expect(w.draft, '保留主聊文字');
      expect(
        io.calls.where((s) => s.contains('/workspace/info')),
        hasLength(2),
      );
      expect(io.calls.any((s) => s.contains('/workspace/preview')), isFalse);
      expect(io.posted, isEmpty);
      expect(io.writes, isEmpty);
      expect(t.takeException(), isNull);
    } finally {
      await t.pumpWidget(const SizedBox());
      store.dispose();
      await io.events.close();
    }
  });

  testWidgets('multiple quote chips restore and send once from native vault', (
    t,
  ) async {
    final io = AndroidQuoteFixture()..sample();
    final store = ProviderContainer(
      overrides: [transportProvider.overrideWithValue(io)],
    );
    final w = store.read(workbenchProvider);
    await w.connect(machine);
    await w.edit('请检查');
    final key = 'quotes:${w.draftKey}';
    final original = io.messages.last['text'] as String;
    try {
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
        expect(f.hitTestable(), findsOneWidget);
        await t.tap(f);
        await t.pumpAndSettle();
      }

      for (var i = 0; i < 2; i++) {
        await tap(find.byTooltip('更多答复操作'));
        await tap(find.text('引用完整答复'));
      }
      expect(w.draft, '请检查');
      expect(w.quotes.items, hasLength(2));
      expect(jsonDecode((await io.read(key))!)['items'], hasLength(2));
      await w.disconnect(pause: true);
      w.suspended = false;
      await w.connect(machine, resuming: true);
      await t.pumpAndSettle();
      expect(w.quotes.items, hasLength(2));
      await tap(find.byTooltip('查看引用 1'));
      expect(
        find.byWidgetPredicate(
          (v) => v is SelectableText && v.data == original,
        ),
        findsOneWidget,
      );
      await tap(find.byTooltip('收起引用'));
      await tap(find.byTooltip('移除引用 1'));
      expect(w.quotes.items, hasLength(1));
      expect(io.writes, isEmpty);
      await tap(find.byTooltip('发送'));
      expect(
        io.bodies.single['text'],
        '> ${original.replaceAll('\n', '\n> ')}\n\n请检查',
      );
      expect(w.quotes.items, isEmpty);
      expect(w.draft, isEmpty);
      expect(await io.read(key), isNull);
      expect(t.takeException(), isNull);
    } finally {
      await t.pumpWidget(const SizedBox());
      await io.save(key, null);
      store.dispose();
      await io.events.close();
    }
  });

  testWidgets(
    'native atomic outbox, edit second, reconnect and check without retry',
    (t) async {
      final io = NativeMailFixture()..sample();
      final store = ProviderContainer(
        overrides: [transportProvider.overrideWithValue(io)],
      );
      final w = store.read(workbenchProvider);
      await w.connect(machine);
      final key = w.draftKey;
      Future<void> tap(String text) async {
        final f = find.text(text);
        await t.ensureVisible(f);
        await t.pumpAndSettle();
        expect(f.hitTestable(), findsOneWidget);
        await t.tap(f);
        await t.pumpAndSettle();
      }

      try {
        await w.edit('第一条');
        expect(
          await io.replaceDraft(
            {'draft:$key': '旧值', 'outbox:$key': null},
            {'draft:$key': null, 'outbox:$key': 'bad'},
          ),
          isFalse,
        );
        expect(await io.read('draft:$key'), '第一条');
        expect(await io.read('outbox:$key'), isNull);
        await w.storeMessage(w.generation, w.outbox);
        await w.edit('第二条');
        await t.pumpWidget(
          UncontrolledProviderScope(
            container: store,
            child: const AssistantApp(),
          ),
        );
        await t.pumpAndSettle();
        await tap('本机待发 1 条 · 手动处理');
        await tap('将当前草稿存入待发');
        expect(await io.read('draft:$key'), isNull);
        expect(find.text('编辑'), findsNWidgets(2));
        await t.tap(find.text('编辑').last);
        await t.pumpAndSettle();
        await t.enterText(find.byType(TextField), '修改后的第二条 🐾');
        await t.pumpAndSettle();
        await tap('保存修改');
        expect(find.text('修改后的第二条 🐾'), findsOneWidget);
        io.lose = true;
        await tap('手动发送');
        expect(io.writes, hasLength(1));
        expect(find.text('核对回执'), findsOneWidget);
        await t.pageBack();
        await t.pumpAndSettle();
        await w.edit('独立草稿');
        io.lose = false;
        await w.disconnect(pause: true);
        w.suspended = false;
        await w.connect(machine, resuming: true);
        await t.pumpAndSettle();
        await tap('本机待发 2 条 · 手动处理');
        await tap('核对回执');
        expect(w.outbox.items, hasLength(2));
        io.receiptStatus = 'accepted';
        await tap('核对回执');
        expect(w.outbox.items.single.text, '修改后的第二条 🐾');
        expect(io.writes, hasLength(1));
        expect(io.bodies.single['text'], '第一条');
        await tap('移除');
        await t.tap(find.text('移除').last);
        await t.pumpAndSettle();
        expect(await io.read('outbox:$key'), isNull);
        expect(await io.read('draft:$key'), '独立草稿');
        expect(t.takeException(), isNull);
      } finally {
        await t.pumpWidget(const SizedBox());
        for (final name in io.names.toList()) {
          await io.native.save(name, null);
        }
        store.dispose();
        await io.events.close();
      }
    },
  );

  testWidgets(
    'cursor metadata survives Android vault reconnect and is cleared by delivery',
    (t) async {
      final io = NativeMailFixture()..sample();
      final store = ProviderContainer(
        overrides: [transportProvider.overrideWithValue(io)],
      );
      final w = store.read(workbenchProvider);
      await w.connect(machine);
      final key = w.draftKey;
      const text = '请检查🐾这段改动';
      const selection = TextSelection(baseOffset: 7, extentOffset: 3);
      try {
        await w.edit(text);
        await t.pumpWidget(
          UncontrolledProviderScope(
            container: store,
            child: const AssistantApp(),
          ),
        );
        await t.pumpAndSettle();
        TextEditingController editor() =>
            t.widget<TextField>(find.byType(TextField).last).controller!;
        editor().selection = selection;
        await t.pumpAndSettle();
        expect(await w.cursors.read(key, text), selection);
        final raw = await io.read('cursor:$key');
        expect(raw, isNot(contains(text)));
        expect(DraftCursor.parse(text, raw), selection);
        await w.disconnect(pause: true);
        await t.pumpAndSettle();
        w.suspended = false;
        await w.connect(machine, resuming: true);
        await t.pumpAndSettle();
        expect(editor().selection, selection);
        expect(editor().text, text);
        expect(editor().value.composing, TextRange.empty);
        expect(io.writes, isEmpty);
        await t.tap(find.byTooltip('发送'));
        await t.pumpAndSettle();
        expect(io.bodies.single['text'], text);
        expect(await io.read('cursor:$key'), isNull);
        expect(editor().text, isEmpty);
        expect(t.takeException(), isNull);
      } finally {
        await t.pumpWidget(const SizedBox());
        for (final name in io.names.toList()) {
          await io.native.save(name, null);
        }
        store.dispose();
        await io.events.close();
      }
    },
  );
  testWidgets('workspace tab positions survive fresh file and Git reads', (
    t,
  ) async {
    final io = TabFixture()..staged = 224;
    final store = ProviderContainer(
      overrides: [transportProvider.overrideWithValue(io)],
    );
    final w = store.read(workbenchProvider);
    await w.connect(machine);
    await w.edit('保留原文', selection: const TextSelection.collapsed(offset: 1));
    try {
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
        expect(f.hitTestable(), findsOneWidget);
        await t.tap(f);
        await t.pumpAndSettle();
      }

      await tap(find.byTooltip('会话详情与工作区'));
      await tap(find.text('项目文件'));
      final list = find.descendant(
        of: find.byType(ProjectPage),
        matching: find.byType(ListView),
      );
      double offset() => t.widget<ListView>(list).controller!.offset;
      Future<void> tab(String name) => tap(
        find
            .descendant(
              of: find.byType(NavigationBar),
              matching: find.text(name),
            )
            .first,
      );
      final search = find.descendant(
        of: find.byType(ProjectPage),
        matching: find.byType(TextField),
      );
      await t.enterText(search, 'atlas');
      await tap(find.byTooltip('搜索文件'));
      await t.drag(list, const Offset(0, -463));
      await t.pumpAndSettle();
      final files = offset();
      expect(files, greaterThan(200));
      await tab('变更');
      expect(offset(), 0);
      await t.drag(list, const Offset(0, -355));
      await t.pumpAndSettle();
      final changes = offset();
      expect(changes, greaterThan(200));
      await tab('历史');
      await tap(find.text('仅当前分支'));
      await tab('分支');
      await tab('文件');
      expect(offset(), closeTo(files, 1));
      expect(t.widget<TextField>(search).controller!.text, 'atlas');
      io.repository = '9' * 64;
      await tab('变更');
      expect(offset(), closeTo(changes, 1));
      await tab('历史');
      expect(
        t.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
        isTrue,
      );
      await t.pageBack();
      await t.pumpAndSettle();
      expect(w.draft, '保留原文');
      expect(w.cursor?.extentOffset, 1);
      expect(
        io.calls.where((p) => p.contains('/workspace/git-status')),
        hasLength(2),
      );
      await tap(find.byTooltip('会话详情与工作区'));
      await tap(find.text('项目文件'));
      expect(t.widget<TextField>(search).controller!.text, 'atlas');
      expect(offset(), closeTo(files, 1));
      await tap(find.byTooltip('刷新项目内容'));
      expect(offset(), closeTo(files, 1));
      await tab('变更');
      expect(offset(), closeTo(changes, 1));
      await tab('历史');
      expect(
        t.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
        isTrue,
      );
      await t.pageBack();
      await t.pumpAndSettle();
      expect(w.draft, '保留原文');
      expect(io.writes, isEmpty);
      expect(t.takeException(), isNull);
    } finally {
      await t.pumpWidget(const SizedBox());
      store.dispose();
      await io.events.close();
    }
  });

  testWidgets('suspend withdraws transport and rechecks original account', (
    t,
  ) async {
    const channel = PrivateTransport.channel;
    await channel.invokeMethod<String>('load');
    expect(await channel.invokeMethod<bool>('park'), false);
    expect(
      await channel.invokeMethod<bool>('wake', {
        'host': Uri.parse(machine).host,
      }),
      false,
    );
    final io = ParkFixture();
    final store = ProviderContainer(
      overrides: [transportProvider.overrideWithValue(io)],
    );
    try {
      final w = store.read(workbenchProvider);
      await w.connect(machine);
      await w.edit('前台核验后保留');
      await t.pumpWidget(
        UncontrolledProviderScope(
          container: store,
          child: const AssistantApp(),
        ),
      );
      await t.pumpAndSettle();
      for (final changed in [false, true]) {
        io.calls.clear();
        for (final state in [
          AppLifecycleState.inactive,
          AppLifecycleState.hidden,
          AppLifecycleState.paused,
        ]) {
          t.binding.handleAppLifecycleStateChanged(state);
        }
        expect(w.connected, isFalse);
        expect(w.view, isNull);
        if (changed) io.account = 'd' * 64;
        for (final state in [
          AppLifecycleState.hidden,
          AppLifecycleState.inactive,
          AppLifecycleState.resumed,
        ]) {
          t.binding.handleAppLifecycleStateChanged(state);
        }
        await t.pumpAndSettle();
        expect(w.connected, isTrue);
        expect(io.calls.first, '/api/auth');
        expect(w.draft, changed ? '' : '前台核验后保留');
        expect(w.view == null, changed);
        expect(io.writes, isEmpty);
      }
      expect((io.parks, io.wakes, io.stops), (2, 2, 1));
      expect(
        w.timing.events.where((e) => e.stage == Stage.reused),
        hasLength(2),
      );
      expect(w.error, contains('会话身份已变化'));
      expect(t.takeException(), isNull);
    } finally {
      await t.pumpWidget(const SizedBox());
      store.dispose();
      await io.events.close();
    }
  });

  testWidgets(
    'side directory events and visible position survive suspended chat',
    (t) async {
      final io = SideResumeFixture();
      final store = ProviderContainer(
        overrides: [transportProvider.overrideWithValue(io)],
      );
      try {
        final w = store.read(workbenchProvider);
        await w.connect(machine);
        await w.edit('主聊独立草稿');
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
          expect(f.hitTestable(), findsOneWidget);
          await t.tap(f);
          await t.pumpAndSettle();
        }

        await tap(find.byTooltip('会话详情与工作区'));
        await tap(find.text('侧聊'));
        expect(io.streams.single.hasListener, true);
        io.title = '已更新的缓存方案';
        for (int i = 0; i < 15; i++) {
          io.streams.single.add(null);
        }
        await t.pump(const Duration(milliseconds: 350));
        await t.pumpAndSettle();
        expect(io.reads, 2);
        for (final temporary in [false, true]) {
          if (temporary) await tap(find.text('临时侧聊'));
          await tap(find.text(temporary ? '临时验证方案' : io.title));
          expect(io.streams.last.hasListener, false);
          final history = find.descendant(
            of: find.byType(SideConversation),
            matching: find.byType(CustomScrollView),
          );
          await t.drag(history, const Offset(0, 477));
          await t.pumpAndSettle();
          final label = find
              .byWidgetPredicate(
                (v) => v is SelectableText && v.data?.startsWith('第 ') == true,
              )
              .hitTestable()
              .first;
          final before = t.widget<SelectableText>(label).data;
          final offset = t.getTopLeft(label).dy;
          expect(find.byTooltip('回到底部'), findsOneWidget);
          await w.disconnect(pause: true);
          await t.pumpAndSettle();
          io.extra += 4;
          w.suspended = false;
          await w.connect(machine, resuming: true);
          await t.pumpAndSettle();
          expect(t.widget<SelectableText>(label).data, before);
          expect(t.getTopLeft(label).dy, closeTo(offset, 1));
          expect(w.draft, '主聊独立草稿');
          await tap(find.byTooltip('回到底部'));
          expect(
            find.textContaining('第 ${139 + io.extra} 条', findRichText: true),
            findsOneWidget,
          );
          await t.binding.handlePopRoute();
          await t.pumpAndSettle();
          expect(io.streams.last.hasListener, true);
        }
        expect(io.writes, isEmpty);
        expect(t.takeException(), isNull);
      } finally {
        await t.pumpWidget(const SizedBox());
        store.dispose();
        await io.shutdown();
      }
    },
  );

  testWidgets('verified side streams merge bursts and revoke late responses', (
    t,
  ) async {
    for (final (temporary, scoped) in const [
      (false, true),
      (true, true),
      (false, false),
      (true, false),
    ]) {
      final io = ChildFeedFixture();
      final w = Workbench(io);
      try {
        await w.connect(machine);
        await w.edit('主聊独立草稿');
        final space = SideSpace(w);
        final reader = SideReader(
          space,
          (await space.directory()).items.singleWhere(
            (s) => s.temporary == temporary,
          ),
        );
        await t.pumpWidget(MaterialApp(home: SideConversation(reader)));
        await t.pumpAndSettle();
        expect(io.watchSpecs.single['id'], reader.thread.chat.id);
        await t.enterText(find.byType(TextField).last, '侧聊未发送');
        await t.pumpAndSettle();
        io.reply = '来自原侧聊的新答复';
        for (int i = 0; i < 40; i++) {
          io.feeds.single.add(null);
        }
        await t.pump(const Duration(milliseconds: 350));
        await t.pumpAndSettle();
        expect(io.reads, 2);
        expect(reader.messages.single['text'], io.reply);
        expect(
          find.textContaining(io.reply, findRichText: true),
          findsOneWidget,
        );
        expect(reader.draft, '侧聊未发送');
        final gate = io.delay = Completer<void>();
        io.reply = '拒绝显示的迟到内容';
        io.feeds.single.add(null);
        await t.pump(const Duration(milliseconds: 320));
        expect(io.reads, 3);
        io.feeds.single.addError(
          GatewayHttpFailure(403, code: scoped ? 'session_denied' : null),
        );
        await t.pumpAndSettle();
        if (scoped) {
          expect(find.textContaining('侧聊访问已失效'), findsOneWidget);
          expect(w.connected, isTrue);
          expect(w.draft, '主聊独立草稿');
        } else {
          expect(find.textContaining('主聊已变化'), findsOneWidget);
          expect(w.error, contains('访问已失效'));
          expect(w.connected, isFalse);
          expect(w.draft, isEmpty);
          expect(io.vault.values, contains('主聊独立草稿'));
        }
        expect(
          find.textContaining('来自原侧聊的新答复', findRichText: true),
          findsNothing,
        );
        expect(find.textContaining('侧聊未发送'), findsNothing);
        expect(find.byType(TextField), findsNothing);
        gate.complete();
        await t.pumpAndSettle();
        expect(reader.invalid, true);
        expect(reader.messages.single['text'], isNot(io.reply));
        expect(io.feeds.single.hasListener, false);
        expect(w.draft, scoped ? '主聊独立草稿' : '');
        expect(io.writes, isEmpty);
      } finally {
        await t.pumpWidget(const SizedBox());
        w.dispose();
        await io.shutdown();
      }
    }
  });
  testWidgets(
    'return to a gateway-only queue refreshes once and conceals denied data',
    (t) async {
      final io = ObservedQueue()
        ..active = true
        ..populate()
        ..native = 'absent';
      final w = Workbench(io);
      try {
        await w.connect(machine);
        await w.edit('原输入保留');
        await t.pumpWidget(
          MaterialApp(home: QueuePage(w, w.view!, w.generation)),
        );
        await t.pumpAndSettle();
        final before = Map.of(io.vault);
        for (final denied in [false, true]) {
          await t.tap(find.text(io.queued.first['text']));
          await t.pumpAndSettle();
          expect(find.text('消息详情'), findsOneWidget);
          if (denied) {
            io.status = 403;
          } else {
            io.queued.first['text'] = '返回时更新';
          }
          expect(io.reads, denied ? 2 : 1);
          await t.tap(find.text('关闭'));
          await t.pumpAndSettle();
          await t.pump(const Duration(milliseconds: 450));
          await t.pumpAndSettle();
          expect(io.reads, denied ? 3 : 2);
          expect(find.text('返回时更新'), denied ? findsNothing : findsOneWidget);
        }
        expect(find.textContaining('队列权限'), findsOneWidget);
        expect(io.journalReads, 1);
        io.status = null;
        await t.tap(find.byTooltip('刷新队列'));
        await t.pumpAndSettle();
        expect(find.text('返回时更新'), findsOneWidget);
        expect(io.reads, 4);
        expect(io.journalReads, 2);
        expect(w.draft, '原输入保留');
        expect(io.vault, before);
        expect(io.writes, isEmpty);
      } finally {
        await t.pumpWidget(const SizedBox());
        await w.disconnect();
        w.dispose();
        await io.events.close();
      }
    },
  );
  testWidgets(
    'drawer activity changes refresh collapsed counts independently',
    (t) async {
      final io = RailFixture()..sessionRunning = true;
      final store = ProviderContainer(
        overrides: [transportProvider.overrideWithValue(io)],
      );
      final w = store.read(workbenchProvider);
      try {
        await w.connect(machine);
        await w.edit('保留输入');
        final selected = w.selected, subscriptions = io.subscriptions;
        await t.pumpWidget(
          UncontrolledProviderScope(
            container: store,
            child: const AssistantApp(),
          ),
        );
        await t.pumpAndSettle();
        expect(io.streams, isEmpty);
        await t.tap(find.byTooltip('对话列表'));
        await t.pumpAndSettle();
        await t.tap(
          find.descendant(
            of: find.byType(Drawer),
            matching: find.text('Atlas'),
          ),
        );
        await t.pumpAndSettle();
        expect(find.textContaining('运行中'), findsWidgets);
        io.sessionRunning = false;
        io.awaiting = second;
        for (int i = 0; i < 40; i++) {
          io.streams.single.add(null);
        }
        await t.pump(const Duration(milliseconds: 400));
        await t.pumpAndSettle();
        expect(find.text('1 待回应'), findsOneWidget);
        expect(io.batches, hasLength(2));
        io.streams.single.addError(GatewayHttpFailure(403));
        await t.pumpAndSettle();
        expect(find.text('1 待回应'), findsNothing);
        expect(io.streams.single.hasListener, false);
        await t.tap(find.byTooltip('刷新列表'));
        await t.pumpAndSettle();
        expect(io.streams, hasLength(2));
        expect(find.text('1 待回应'), findsOneWidget);
        await t.binding.handlePopRoute();
        await t.pumpAndSettle();
        expect(io.streams.last.hasListener, false);
        expect(io.subscriptions, subscriptions);
        expect(w.selected?.key, selected?.key);
        expect(w.draft, '保留输入');
        expect(io.writes, isEmpty);
      } finally {
        await t.pumpWidget(const SizedBox());
        store.dispose();
        await io.shutdown();
      }
    },
  );
  testWidgets(
    'root stream fallback rechecks identity and hides revoked search',
    (t) async {
      final io = RootFeedFixture();
      final store = ProviderContainer(
        overrides: [transportProvider.overrideWithValue(io)],
      );
      final w = store.read(workbenchProvider);
      try {
        await w.connect(machine);
        await w.edit('保留主聊草稿');
        await t.pumpWidget(
          UncontrolledProviderScope(
            container: store,
            child: const AssistantApp(),
          ),
        );
        await t.pumpAndSettle();
        io.text = '收到变化后更新';
        io.signal(60);
        await t.pump(const Duration(milliseconds: 400));
        await t.pumpAndSettle();
        expect(w.messages.single['text'], io.text);
        expect(io.reads, 2);
        await io.feeds.single.close();
        await t.pump(const Duration(milliseconds: 500));
        await t.pumpAndSettle();
        expect(io.feeds, hasLength(2));
        expect(io.auths, 2);
        await t.tap(find.byTooltip('搜索对话内容'));
        await t.pumpAndSettle();
        final gate = io.readGate = Completer<void>();
        io.text = '迟到的受限内容';
        io.signal();
        await t.pump(const Duration(milliseconds: 400));
        expect(io.openReads, 1);
        io.reject(403);
        await t.pumpAndSettle();
        expect(find.textContaining('访问已失效'), findsOneWidget);
        expect(find.byTooltip('故障排查'), findsOneWidget);
        expect(find.text('选择电脑'), findsOneWidget);
        gate.complete();
        await t.pumpAndSettle();
        expect(w.messages, isEmpty);
        expect(io.feeds.last.hasListener, false);
        await w.connect(machine);
        await t.pumpAndSettle();
        expect(w.draft, '保留主聊草稿');
        expect(io.writes, isEmpty);
      } finally {
        await t.pumpWidget(const SizedBox());
        store.dispose();
        await io.shutdown();
      }
    },
  );

  testWidgets('workspace restores nested files, Git review and safe fallback', (
    t,
  ) async {
    final io = ProjectFixture();
    final store = ProviderContainer(
      overrides: [transportProvider.overrideWithValue(io)],
    );
    final w = store.read(workbenchProvider);
    await w.connect(machine);
    await w.edit('回到原对话');
    try {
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
        expect(f.hitTestable(), findsOneWidget);
        await t.tap(f);
        await t.pumpAndSettle();
      }

      Future<void> tab(String label) => tap(
        find
            .descendant(
              of: find.byType(NavigationBar),
              matching: find.text(label),
            )
            .first,
      );
      Future<void> back() async {
        await t.binding.handlePopRoute();
        await t.pumpAndSettle();
      }

      await tap(find.byTooltip('会话详情与工作区'));
      await tap(find.text('项目文件'));
      await tap(find.text('README.md'));
      await tap(find.text('查看入口', findRichText: true));
      expect(find.text('第 2 行'), findsOneWidget);
      await tab('变更');
      await tap(find.text('未暂存'));
      await tab('历史');
      await tap(find.text('保留分支切换前的阅读位置'));
      await tap(find.text('lib/main.dart'));
      expect(find.text('+  runApp(const Atlas());'), findsOneWidget);
      await tap(find.byTooltip('返回聊天'));
      expect(find.byType(ProjectPage), findsNothing);
      expect(w.draft, '回到原对话');
      io.calls.clear();
      await tap(find.byTooltip('会话详情与工作区'));
      await tap(find.text('项目文件'));
      expect(find.text('第 2 行'), findsOneWidget);
      expect(
        io.calls.where((s) => s.contains('/workspace/preview')),
        hasLength(2),
      );
      await back();
      expect(find.text('查看入口', findRichText: true), findsOneWidget);
      io.repository = '7' * 64;
      await tab('变更');
      expect(find.byTooltip('暂存文件'), findsOneWidget);
      expect(
        Uri.parse(
          io.calls.lastWhere((s) => s.contains('/workspace/git-status')),
        ).queryParameters['version'],
        io.repository,
      );
      await tab('历史');
      expect(find.text('+  runApp(const Atlas());'), findsOneWidget);
      await tab('文件');
      io.revision = '3' * 40;
      io.calls.clear();
      await tab('历史');
      expect(find.textContaining('原位置已变化'), findsOneWidget);
      expect(
        io.calls.where((s) => s.contains('/workspace/git-commit')),
        isEmpty,
      );
      expect(find.byType(DocumentReader), findsNothing);
      await back();
      expect(find.byType(ProjectPage), findsNothing);
      expect(w.draft, '回到原对话');
      expect(io.writes, isEmpty);
      expect(t.takeException(), isNull);
    } finally {
      await t.pumpWidget(const SizedBox());
      store.dispose();
      await io.events.close();
    }
  });
  testWidgets(
    'side shortcuts reopen a verified reader once and preserve the root',
    (t) async {
      final io = SideResumeFixture();
      final store = ProviderContainer(
        overrides: [transportProvider.overrideWithValue(io)],
      );
      try {
        final w = store.read(workbenchProvider);
        await w.connect(machine);
        await w.edit('主聊独立草稿');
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
          expect(f.hitTestable(), findsOneWidget);
          await t.tap(f);
          await t.pumpAndSettle();
        }

        await tap(find.byTooltip('会话详情与工作区'));
        await tap(find.text('侧聊'));
        for (final temporary in [false, true]) {
          if (temporary) await tap(find.text('临时侧聊'));
          await tap(find.text(temporary ? '临时验证方案' : io.title));
          expect(io.streams.last.hasListener, false);
          final history = find.descendant(
            of: find.byType(SideConversation),
            matching: find.byType(CustomScrollView),
          );
          await t.drag(history, const Offset(0, 477));
          await t.pumpAndSettle();
          final label = find
              .byWidgetPredicate(
                (v) => v is SelectableText && v.data?.startsWith('第 ') == true,
              )
              .hitTestable()
              .first;
          final before = t.widget<SelectableText>(label).data;
          final offset = t.getTopLeft(label).dy;
          expect(find.byTooltip('回到底部'), findsOneWidget);
          await tap(find.byTooltip('返回主聊'));
          expect(find.byType(SidePage), findsNothing);
          io.extra += 4;
          await tap(find.byTooltip('会话详情与工作区'));
          await tap(find.text('侧聊'));
          expect(find.byType(SideConversation), findsOneWidget);
          expect(t.widget<SelectableText>(label).data, before);
          expect(t.getTopLeft(label).dy, closeTo(offset, 1));
          expect(w.draft, '主聊独立草稿');
          await tap(find.byTooltip('回到底部'));
          expect(
            find.textContaining('第 ${139 + io.extra} 条', findRichText: true),
            findsOneWidget,
          );
          await t.binding.handlePopRoute();
          await t.pumpAndSettle();
          expect(io.streams.last.hasListener, true);
        }
        expect(io.writes, isEmpty);
        expect(t.takeException(), isNull);
      } finally {
        await t.pumpWidget(const SizedBox());
        store.dispose();
        await io.shutdown();
      }
    },
  );
  testWidgets('task shortcuts restore verified Codex and DeepSeek records', (
    t,
  ) async {
    for (final deep in [false, true]) {
      final io = deep ? DeepFixture() : ControlFixture();
      final store = ProviderContainer(
        overrides: [transportProvider.overrideWithValue(io)],
      );
      try {
        final w = store.read(workbenchProvider);
        await w.connect(machine);
        if (deep) await w.choose(w.api.entries.last);
        await w.edit('任务返回原稿');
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
          expect(f.hitTestable(), findsOneWidget);
          await t.tap(f);
          await t.pumpAndSettle();
        }

        Future<void> tasks() async {
          await tap(find.byTooltip('会话详情与工作区'));
          await tap(find.text(deep ? '后台任务' : '子智能体'));
        }

        final task = deep ? '编译调试包' : '审查助手', label = deep ? '任务详情' : '搜索项目';
        await tasks();
        await tap(find.text(task));
        await tap(find.text('展开 $label'));
        await tap(find.byTooltip('返回主聊'));
        expect(find.text('任务返回原稿'), findsOneWidget);
        await tasks();
        expect(find.text('收起 $label'), findsOneWidget);
        await tap(find.byTooltip('返回主聊'));
        if (io is DeepFixture) {
          io.jobTitle = '替换的任务';
        } else {
          io.agents.clear();
        }
        await tasks();
        expect(find.textContaining('上次的任务已变化'), findsOneWidget);
        expect(find.text(task), findsNothing);
        expect(w.draft, '任务返回原稿');
        expect(io.writes, isEmpty);
        expect(t.takeException(), isNull);
      } finally {
        await t.pumpWidget(const SizedBox());
        store.dispose();
        await io.events.close();
      }
    }
  });
  testWidgets(
    'encrypted usage counts draft transactions and excludes other identities',
    (t) async {
      final io = DeviceUsageFixture();
      final w = Workbench(io);
      await w.connect(io.address);
      final scope = w.scope, key = w.draftKey, host = w.host;
      Future<void> check(int active, int pending) async {
        final usage = await io.draftUsage(scope);
        expect((usage.active, usage.pending), (active, pending));
      }

      Future<void> tap(Finder f) async {
        await t.ensureVisible(f);
        await t.pumpAndSettle();
        await t.tap(f);
        await t.pumpAndSettle();
      }

      try {
        await check(0, 0);
        final legacy = 'draft:${jsonEncode([scope, 'unindexed'])}';
        await PrivateTransport.channel.invokeMethod('save', {
          'name': legacy,
          'value': '旧编辑器',
        });
        io.names.add(legacy);
        await check(0, 0);
        expect(await io.read(legacy), '旧编辑器');
        await check(1, 0);
        await io.save(legacy, null);
        await OfflineCapture(w).capture(history: false, progress: (_) {});
        await w.edit('第一条');
        await w.edit('第一条已修改');
        await check(1, 0);
        await w.storeMessage(w.generation, w.outbox);
        await check(1, 1);
        await w.edit('第二条');
        await w.storeMessage(w.generation, w.outbox);
        await w.edit('保留原稿');
        expect(
          await io.replaceDraft({'draft:$key': '过期内容'}, {'draft:$key': null}),
          false,
        );
        await check(1, 1);
        final other = '${scope}other';
        await io.save('draft:${jsonEncode([other, 'else'])}', '隔离');
        expect((await io.draftUsage(other)).active, 1);
        await check(1, 1);
        final child = 'side:$key:${jsonEncode(['side', false, 'test'])}';
        await io.save(
          'quotes:$child',
          jsonEncode({
            'version': 1,
            'items': [
              {'text': '引用', 'source': 'abc'},
            ],
          }),
        );
        await io.save('files:$child', '[{}]');
        await check(2, 1);
        await io.save('quotes:$child', null);
        await check(2, 1);
        await io.save('files:$child', null);
        await check(1, 1);
        final more = jsonEncode([scope, 'unsaved']);
        await io.save('composition:$more', '{"mode":"default","skills":[]}');
        await check(1, 1);
        await io.save('composition:$more', '{"mode":"plan","skills":[]}');
        await check(2, 1);
        await io.save('composition:$more', '{"mode":"default","skills":[{}]}');
        await check(2, 1);
        await io.save('composition:$more', null);
        await io.save('draft:$more', '未保存离线副本');
        await t.pumpWidget(MaterialApp(home: SettingsPage(w, w.connection)));
        await t.pumpAndSettle();
        await tap(find.text('数据与存储'));
        expect(find.textContaining('已保存 1 个会话'), findsOneWidget);
        expect(find.text('2 个会话有草稿或待发内容，其中 1 个有待发内容'), findsOneWidget);
        await tap(find.text('管理离线记录'));
        await t.binding.handlePopRoute();
        await t.pumpAndSettle();
        expect(find.textContaining('已保存 1 个会话'), findsOneWidget);
        await io.save('draft:$more', '');
        await w.amendMail(w.generation, w.outbox, w.outbox.items.first, null);
        await check(1, 1);
        await w.amendMail(w.generation, w.outbox, w.outbox.items.single, null);
        await check(1, 0);
        expect(await io.read('draft:$key'), '保留原稿');
        await w.edit('');
        await check(0, 0);
        expect(io.writes, isEmpty);
        expect(t.takeException(), isNull);
      } finally {
        await t.pumpWidget(const SizedBox());
        await w.library.forget(host);
        w.dispose();
        await io.cleanup();
      }
    },
  );

  testWidgets(
    'encrypted draft directory survives offline edits without history or replay',
    (t) async {
      final io = DeviceUsageFixture();
      final w = Workbench(io);
      await w.connect(io.address);
      final host = w.host, key = w.draftKey, title = w.view!.chat.title;
      final shelf = (await w.library.shelf(host))!;
      Future<void> tap(Finder target) async {
        await t.ensureVisible(target);
        await t.pumpAndSettle();
        await t.tap(target);
        await t.pumpAndSettle();
      }

      try {
        expect((await shelf.directory()).entries, isEmpty);
        await w.edit('新草稿');
        await OfflineCapture(w).capture(history: false, progress: (_) {});
        expect((await shelf.directory()).entries.single.draftOnly, isFalse);
        await shelf.remove(await shelf.list());
        expect((await shelf.directory()).entries.single.draftOnly, isTrue);
        await w.disconnect();
        io.calls.clear();
        await t.pumpWidget(
          MaterialApp(home: OfflinePage(w, host, null, w.connection)),
        );
        await t.pumpAndSettle();
        expect(find.byTooltip('删除副本 · $title'), findsNothing);
        await tap(find.text(title));
        expect(find.text('新草稿'), findsOneWidget);
        await t.enterText(find.byType(TextField), '离线编辑 🌙');
        await t.pumpAndSettle();
        await tap(find.text('保存草稿'));
        expect(await io.read('draft:$key'), '离线编辑 🌙');
        await tap(find.text(title));
        await tap(find.text('存入待发'));
        await t.binding.handlePopRoute();
        await t.pumpAndSettle();
        expect(find.textContaining('本机待发'), findsOneWidget);
        expect(await io.read('draft:$key'), isNull);
        expect(io.calls, isEmpty);
        await t.pumpWidget(const SizedBox());
        await w.connect(io.address);
        expect(w.outbox.items.single.text, '离线编辑 🌙');
        expect(w.draft, isEmpty);
        expect(io.writes, isEmpty);
        await w.amendMail(w.generation, w.outbox, w.outbox.items.single, null);
        expect((await shelf.directory()).entries, isEmpty);
        expect(t.takeException(), isNull);
      } finally {
        await t.pumpWidget(const SizedBox());
        await w.library.forget(host);
        w.dispose();
        await io.cleanup();
      }
    },
  );

  testWidgets(
    'network diagnostics separate live traffic from completed requests and reset on mode change',
    (t) async {
      var millis = 1000;
      final network = NetworkTiming(milliseconds: () => millis);
      final log = TimingLog(network);
      log.start(Stage.connect);
      await t.pumpWidget(MaterialApp(home: TimingPage(log)));
      await t.pumpAndSettle();
      Future<void> tap(Finder f) async {
        await t.ensureVisible(f);
        await t.pumpAndSettle();
        await t.tap(f);
        await t.pumpAndSettle();
      }

      await tap(find.text('详细'));
      final active = network.begin('/api/updates', post: true)!;
      active.headers(200);
      active.received(12);
      final item = network.begin(
        '/api/sessions/hidden/sync?mode=recent',
        post: false,
      )!;
      millis += 10;
      item.headers(200, samples: ['${item.id},10000,11000,13000,41,35']);
      await item.observe(Stream.value(List.filled(41, 0))).drain<void>();
      millis += 1000;
      await tap(find.byTooltip('刷新耗时'));
      expect(find.text('网络请求 · 1'), findsOneWidget);
      await tap(find.text('GET · 最近消息 · 200'));
      expect(find.textContaining('网关核验', findRichText: true), findsWidgets);
      expect(find.textContaining('hidden', findRichText: true), findsNothing);
      await tap(find.text('接收量 · 53 B'));
      await tap(find.text('第 1 秒 · 53 B'));
      expect(find.textContaining('实时订阅 · '), findsOneWidget);
      await tap(find.text('轻量'));
      active.received(100);
      active.finish(TransferEnd.cancelled);
      expect(network.hasData, isFalse);
      expect(log.events.single.stage, Stage.connect);
      await tap(find.text('关闭并清空'));
      expect(network.level, NetworkLevel.off);
      await tap(find.byTooltip('清除耗时'));
      expect(find.text('暂无运行耗时记录'), findsOneWidget);
      await t.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'rejected offline access locks preserved history and pending drafts until authenticated',
    (t) async {
      final io = DeviceUsageFixture();
      final w = Workbench(io);
      await w.connect(io.address);
      final host = w.host, key = w.draftKey, title = w.view!.chat.title;
      try {
        await w.edit('原稿');
        await io.save('pending:$key', 'unknown');
        await OfflineCapture(w).capture(history: false, progress: (_) {});
        final old = (await w.library.shelf(host))!;
        final entry = (await old.list()).single;
        io.denyHistory = true;
        await w.refresh();
        expect(w.connected, isFalse);
        expect(w.accessRevision, 1);
        await expectLater(old.read(entry), throwsA(isA<OfflineAccessDenied>()));
        await t.pumpWidget(
          MaterialApp(home: OfflinePage(w, host, null, w.connection)),
        );
        await t.pumpAndSettle();
        expect(find.textContaining('核验原账号'), findsOneWidget);
        expect(find.text(title), findsNothing);
        expect(find.text('原稿'), findsNothing);
        await t.tap(find.byTooltip('刷新记录'));
        await t.pumpAndSettle();
        expect(find.textContaining('核验原账号'), findsOneWidget);
        await t.pumpWidget(const SizedBox());
        await expectLater(
          OfflineLibrary(io).shelf(host),
          throwsA(isA<OfflineAccessDenied>()),
        );
        io.denyHistory = false;
        await w.connect(io.address);
        expect(w.draft, '原稿');
        expect(w.pending, 'unknown');
        expect(
          (await (await w.library.shelf(host))!.list()).single.title,
          title,
        );
        await expectLater(old.list(), throwsA(isA<OfflineAccessDenied>()));
        expect(io.writes, isEmpty);
      } finally {
        await t.pumpWidget(const SizedBox());
        await w.library.forget(host);
        w.dispose();
        await io.cleanup();
      }
    },
  );

  testWidgets(
    'encrypted offline reading style stays local to the saved account',
    (t) async {
      final io = DeviceUsageFixture();
      final w = Workbench(io);
      await w.connect(io.address);
      final host = w.host, title = w.view!.chat.title;
      Future<void> tap(Finder target) async {
        await t.ensureVisible(target);
        await t.pumpAndSettle();
        await t.tap(target);
        await t.pumpAndSettle();
      }

      void dark(Finder target) {
        final context = t.element(target);
        expect(Theme.of(context).brightness, Brightness.dark);
        expect(context.getInheritedWidgetOfExactType<CodeLayout>()?.wrap, true);
      }

      try {
        await OfflineCapture(w).capture(history: false, progress: (_) {});
        await w.edit('断开后阅读');
        await w.savePreferences(
          w.connection,
          w.preferences,
          w.preferences.change(
            theme: 'dark',
            fontSize: 20,
            wrapCode: true,
            expandInput: false,
            expandOutput: false,
          ),
        );
        await w.disconnect();
        io.calls.clear();
        await t.pumpWidget(
          MaterialApp(
            theme: ThemeData.light(),
            home: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () => offlinePage(context, w, host),
                  child: const Text('本机记录'),
                ),
              ),
            ),
          ),
        );
        await tap(find.text('本机记录'));
        dark(find.text(title));
        await tap(find.text(title));
        dark(find.byTooltip('查找离线内容'));
        await t.scrollUntilVisible(
          find.byType(CodeBlock),
          180,
          scrollable: find.byType(Scrollable).first,
        );
        expect(t.widget<CodeBlock>(find.byType(CodeBlock)).size, 18);
        dark(find.byType(CodeBlock));
        await tap(find.byTooltip('查找离线内容'));
        dark(find.text('查找离线内容'));
        await t.pageBack();
        await t.pumpAndSettle();
        await tap(find.byTooltip('本机草稿'));
        dark(find.text('本机草稿'));
        expect(t.widget<TextField>(find.byType(TextField)).style?.fontSize, 20);
        expect(find.text('断开后阅读'), findsOneWidget);
        for (var i = 0; i < 3; i++) {
          await t.pageBack();
          await t.pumpAndSettle();
        }
        expect(
          Theme.of(t.element(find.text('本机记录'))).brightness,
          Brightness.light,
        );
        expect(w.preferences.theme, 'system');
        expect(io.calls, isEmpty);
        expect(io.writes, isEmpty);
      } finally {
        await t.pumpWidget(const SizedBox());
        await w.library.forget(host);
        w.dispose();
        await io.cleanup();
      }
    },
  );

  testWidgets(
    'retained records require device verification and expire on return',
    (t) async {
      final io = DeviceUsageFixture();
      final w = Workbench(io);
      await w.connect(io.address);
      final host = w.host, title = w.view!.chat.title;
      Future<void> tap(Finder target) async {
        await t.ensureVisible(target);
        await t.pumpAndSettle();
        await t.tap(target);
        await t.pumpAndSettle();
      }

      try {
        await w.edit('本机保留内容');
        await OfflineCapture(w).capture(history: false, progress: (_) {});
        await w.disconnect();
        io.calls.clear();
        await w.remove(host, retain: true);
        expect(w.computers, isEmpty);
        expect(await OfflineLibrary(io).shelf(host), isNull);
        await t.pumpWidget(MaterialApp(home: RetainedPage(w, w.connection)));
        await t.pumpAndSettle();
        await tap(find.text('验证屏幕锁'));
        expect(find.textContaining('未完成验证'), findsOneWidget);
        expect(find.text(host), findsNothing);
        io.verified = true;
        await tap(find.text('验证屏幕锁'));
        await tap(find.text(host));
        await tap(find.text(title));
        await tap(find.byTooltip('本机草稿'));
        expect(find.text('本机保留内容'), findsOneWidget);
        await t.enterText(find.byType(TextField), '恢复后核对');
        await t.pumpAndSettle();
        await tap(find.text('保存草稿'));
        await t.pageBack();
        await t.pumpAndSettle();
        await t.pageBack();
        await t.pumpAndSettle();
        await tap(find.text('立即锁定'));
        expect(find.text(host), findsNothing);
        expect(await w.library.shelf(host), isNull);
        expect(io.calls, isEmpty);
        await t.pumpWidget(const SizedBox());
        await w.connect(io.address);
        expect(w.draft, '恢复后核对');
        expect(await io.read('retained-records-v1'), isNull);
        expect(io.writes, isEmpty);
      } finally {
        await t.pumpWidget(const SizedBox());
        await w.library.forget(host);
        w.dispose();
        await io.cleanup();
      }
    },
  );

  testWidgets(
    'encrypted interrupted offline editor restores only after verification and moves once',
    (t) async {
      final io = DeviceUsageFixture()..verified = true;
      final w = Workbench(io);
      await w.connect(io.address);
      final host = w.host, key = w.draftKey, title = w.view!.chat.title;
      Future<void> tap(Finder f) async {
        await t.ensureVisible(f);
        await t.pumpAndSettle();
        await t.tap(f);
        await t.pumpAndSettle();
      }

      Future<void> visit() async {
        await t.pumpWidget(MaterialApp(home: RetainedPage(w, w.connection)));
        await t.pumpAndSettle();
        await tap(find.text('验证屏幕锁'));
        await tap(find.text(host));
        await tap(find.text(title));
      }

      try {
        await w.edit('原稿不能改动');
        await w.disconnect();
        await w.remove(host, retain: true);
        io.calls.clear();
        await visit();
        await t.enterText(find.byType(TextField), '未保存的编辑 🌙');
        await t.pump(const Duration(milliseconds: 300));
        await t.pumpAndSettle();
        expect(find.textContaining('已在本机暂存'), findsOneWidget);
        expect(await io.read('draft:$key'), '原稿不能改动');
        expect(await io.read('offline-edit:$key'), isNotNull);
        expect(await io.read('outbox:$key'), isNull);
        await t.pumpWidget(const SizedBox());
        io.verified = false;
        await t.pumpWidget(MaterialApp(home: RetainedPage(w, w.connection)));
        await t.pumpAndSettle();
        await tap(find.text('验证屏幕锁'));
        expect(find.text(host), findsNothing);
        expect(find.text('未保存的编辑 🌙'), findsNothing);
        io.verified = true;
        await visit();
        expect(find.textContaining('已恢复上次离线编辑'), findsOneWidget);
        expect(find.text('未保存的编辑 🌙'), findsOneWidget);
        await tap(find.text('存入待发'));
        expect(await io.read('offline-edit:$key'), isNull);
        expect(await io.read('draft:$key'), isNull);
        expect(find.text('未保存的编辑 🌙'), findsOneWidget);
        expect(io.calls, isEmpty);
        await t.pumpWidget(const SizedBox());
        await w.connect(io.address);
        expect(w.outbox.items.single.text, '未保存的编辑 🌙');
        expect(w.draft, isEmpty);
        expect(io.writes, isEmpty);
      } finally {
        await t.pumpWidget(const SizedBox());
        await w.library.forget(host);
        w.dispose();
        await io.cleanup();
      }
    },
  );

  testWidgets('previous accounts stay isolated in encrypted offline storage', (
    t,
  ) async {
    final io = DeviceUsageFixture()..verified = true;
    final w = Workbench(io);
    try {
      await w.connect(io.address);
      final host = w.host, key = w.draftKey;
      await w.edit('先前草稿');
      await w.disconnect();
      io.gatewayIdentity = 'second-user';
      await w.connect(io.address);
      expect(w.draft, isEmpty);
      await w.edit('第二份原稿');
      final otherKey = w.draftKey;
      await w.disconnect();
      await w.remove(host, retain: true);
      io.calls.clear();
      final grant = (await w.library.unlockRetained(() => true))!;
      expect(grant.accounts, hasLength(2));
      await expectLater(grant.open(host), throwsStateError);
      final earlier = await grant.openAccount(grant.accounts.last);
      final current = await grant.openAccount(grant.accounts.first);
      final row = (await earlier.directory()).entries.single;
      final editor = await earlier.beginEdit(row, disconnected: () => true);
      expect(editor.original.text, '先前草稿');
      expect(
        await editor.stage(
          const TextEditingValue(text: '离线更新'),
          disconnected: () => true,
        ),
        true,
      );
      await earlier.saveDraft(
        editor.original,
        '离线更新',
        edit: editor,
        disconnected: () => true,
      );
      expect(await io.read('offline-edit:$key'), isNull);
      expect(
        (await current.draft((await current.directory()).entries.single)).text,
        '第二份原稿',
      );
      expect(await io.read('draft:$otherKey'), '第二份原稿');
      expect(io.calls, isEmpty);
      io.gatewayIdentity = null;
      await w.connect(io.address);
      expect(w.draft, '离线更新');
      expect(grant.active, false);
      await w.disconnect();
      await w.library.reject(host);
      expect((await w.library.unlockRetained(() => true))!.accounts, isEmpty);
      io.gatewayIdentity = 'second-user';
      await w.connect(io.address);
      expect(w.draft, '第二份原稿');
      await w.disconnect();
      expect((await w.library.unlockRetained(() => true))!.accounts, isEmpty);
      expect(io.writes, isEmpty);
    } finally {
      await w.library.forget(Uri.parse(io.address).host);
      w.dispose();
      await io.cleanup();
    }
  });

  testWidgets(
    'account cleanup confirms local scope and protects unknown receipts',
    (t) async {
      final io = DeviceUsageFixture()..verified = true;
      final w = Workbench(io);
      final host = Uri.parse(io.address).host;
      try {
        await w.connect(io.address);
        final key = w.draftKey;
        await OfflineCapture(w).capture(history: false, progress: (_) {});
        await w.edit('待发原文');
        await w.storeMessage(w.generation, w.outbox);
        await w.edit('旧账号原文');
        await w.open(w.chats[1]);
        final other = w.draftKey;
        await w.edit('无历史草稿');
        await w.disconnect();
        io.gatewayIdentity = 'current-synthetic';
        await w.connect(io.address);
        final active = w.draftKey;
        await w.edit('保留当前账号');
        await w.disconnect();
        io.calls.clear();
        await t.pumpWidget(MaterialApp(home: RetainedPage(w, w.connection)));
        await t.pumpAndSettle();
        Future<void> tap(Finder f) async {
          await t.ensureVisible(f);
          await t.pumpAndSettle();
          await t.tap(f);
          await t.pumpAndSettle();
        }

        await tap(find.text('验证屏幕锁'));
        await tap(find.text(host));
        Future<void> show() async {
          await tap(find.byTooltip('按保存时间清理'));
          await tap(find.text('清除此账号的离线内容'));
        }

        await io.save('pending:$key', 'unknown');
        await show();
        expect(find.textContaining('有待核对的发送'), findsOneWidget);
        expect(await io.read('pending:$key'), 'unknown');
        await io.save('pending:$key', null);
        await show();
        expect(find.textContaining('2 份草稿'), findsOneWidget);
        await tap(find.text('取消'));
        expect(await io.read('draft:$other'), '无历史草稿');
        await show();
        await tap(find.text('清除离线内容'));
        expect(await io.read('draft:$other'), isNull);
        expect(await io.read('draft:$key'), isNull);
        expect(await io.read('outbox:$key'), isNull);
        expect(await io.read('draft:$active'), '保留当前账号');
        final grant = (await w.library.unlockRetained(() => true))!;
        expect((await (await grant.open(host)).directory()).entries, isEmpty);
        expect(io.calls, isEmpty);
        expect(io.writes, isEmpty);
      } finally {
        await t.pumpWidget(const SizedBox());
        await w.library.forget(host);
        w.dispose();
        await io.cleanup();
      }
    },
  );

  testWidgets(
    'offline quote preserves interrupted body and reaches original outbox once',
    (t) async {
      final io = DeviceUsageFixture();
      final w = Workbench(io);
      final host = Uri.parse(io.address).host;
      try {
        const answer = '核对版本后再更新列表。';
        io.messages.last['text'] = answer;
        await w.connect(io.address);
        await w.edit('保留的原稿');
        await OfflineCapture(w).capture(history: false, progress: (_) {});
        await w.disconnect();
        io.calls.clear();
        final shelf = (await w.library.shelf(host))!;
        final entry = (await shelf.list()).single;
        final editor = await shelf.beginEdit(entry, disconnected: () => true);
        expect(
          await editor.stage(
            const TextEditingValue(text: '未保存的正文'),
            disconnected: () => true,
          ),
          true,
        );
        await t.pumpWidget(
          MaterialApp(home: OfflinePage(w, host, null, w.connection)),
        );
        await t.pumpAndSettle();
        Future<void> tap(Finder f) async {
          await t.ensureVisible(f);
          await t.pumpAndSettle();
          await t.tap(f);
          await t.pumpAndSettle();
        }

        await tap(find.text(entry.title));
        await tap(find.byTooltip('更多离线答复操作'));
        await tap(find.text('引用完整答复'));
        await tap(find.byTooltip('本机草稿'));
        expect(find.text('未保存的正文'), findsOneWidget);
        await tap(find.byTooltip('查看引用 1'));
        expect(find.text(answer), findsOneWidget);
        await tap(find.byTooltip('收起引用'));
        await tap(find.text('存入待发'));
        final draft = await shelf.draft(entry);
        expect(draft.box.items.single.text, '> $answer\n\n未保存的正文');
        expect(draft.quotes.items, isEmpty);
        expect(draft.text, isEmpty);
        expect(io.calls, isEmpty);
        expect(io.writes, isEmpty);
      } finally {
        await t.pumpWidget(const SizedBox());
        await w.library.forget(host);
        w.dispose();
        await io.cleanup();
      }
    },
  );
  testWidgets(
    'locked cleanup cannot open content or restore the original grant',
    (t) async {
      final io = DeviceUsageFixture()..verified = true;
      final w = Workbench(io);
      final host = Uri.parse(io.address).host;
      try {
        await w.connect(io.address);
        final key = w.draftKey;
        final title = w.view!.chat.title;
        await w.edit('锁定的原文');
        await OfflineCapture(w).capture(history: false, progress: (_) {});
        await w.disconnect();
        await w.library.reject(host);
        io.calls.clear();
        final fresh = OfflineLibrary(io);
        await expectLater(
          fresh.shelf(host),
          throwsA(isA<OfflineAccessDenied>()),
        );
        final grant = (await fresh.unlockRetained(() => true))!;
        expect(grant.accounts, isEmpty);
        expect(grant.locked.single.host, host);
        grant.close();
        await t.pumpWidget(MaterialApp(home: RetainedPage(w, w.connection)));
        await t.pumpAndSettle();
        Future<void> tap(Finder f) async {
          await t.ensureVisible(f);
          await t.pumpAndSettle();
          await t.tap(f);
          await t.pumpAndSettle();
          expect(find.text(title), findsNothing);
          expect(find.textContaining('锁定的原文'), findsNothing);
        }

        expect(find.text(host), findsNothing);
        await tap(find.text('验证屏幕锁'));
        await tap(find.byTooltip('清除锁定账号的离线内容'));
        await tap(find.text('取消'));
        expect(await io.read('draft:$key'), '锁定的原文');
        await tap(find.byTooltip('清除锁定账号的离线内容'));
        await tap(find.text('清除离线内容'));
        // A cleared draft precedes the verified denial marker. The native
        // worker may still be busy after Flutter has settled its frames.
        final removed = find.text('已清除锁定账号的离线内容');
        for (var i = 0; i < 100 && removed.evaluate().isEmpty; i++) {
          expect(find.text(title), findsNothing);
          expect(find.textContaining('锁定的原文'), findsNothing);
          await t.pump(const Duration(milliseconds: 50));
        }
        expect(removed, findsOneWidget);
        expect(await io.read('draft:$key'), isNull);
        expect(find.text(host), findsNothing);
        await expectLater(
          fresh.shelf(host),
          throwsA(isA<OfflineAccessDenied>()),
        );
        expect((await fresh.unlockRetained(() => true))!.locked, isEmpty);
        expect(io.calls, isEmpty);
        expect(io.writes, isEmpty);
        await w.connect(io.address);
        expect(w.draft, isEmpty);
        expect(await (await w.library.shelf(host))!.list(), isEmpty);
        expect(io.writes, isEmpty);
      } finally {
        await t.pumpWidget(const SizedBox());
        await w.library.forget(host);
        w.dispose();
        await io.cleanup();
      }
    },
  );
}
