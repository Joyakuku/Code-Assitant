import 'package:code_assistant/offline_capture.dart';
import 'package:code_assistant/offline_page.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'fixture.dart';
import 'reply_fixture.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final io = ReplyFixture()..sample();
  io.messages.first['text'] = 'Atlas 分支切换后，为什么有时还会闪一下旧内容？';
  io.messages.last['text'] =
      'Atlas 的旧请求返回得更晚，覆盖了新分支的列表。现在只有**最后一次刷新**可以更新界面。\n\n'
      '改动在[列表刷新逻辑](lib/features/branches/controller.dart#L128-L142)，复测步骤见[回归记录](<docs/测试记录/分支切换.md#L24>)。\n\n'
      '![刷新时序图](docs/diagrams/refresh-order.png)';
  if (const bool.fromEnvironment('LONG_REPLY')) {
    io.messages.last['text'] = [
      for (int i = 1; i <= 20; i++) '第 $i 轮切换后，已核对当前分支、列表内容和滚动位置。旧请求未覆盖新结果。',
      '## 回归结果',
      '在快速切换的 20 轮测试中，**Atlas** 都保留了最新分支的列表。',
      '### 复测方法',
      '1. 打开分支列表，切换到另一个分支。\n2. 在请求结束之前切回原分支。\n3. 等待两次请求返回，检查列表。',
      '### 还要验证什么？',
      '网络较慢时，还需要检查加载提示何时消失。建议同时记录每次请求的编号和耗时。',
      '### 后续工作',
      io.messages.last['text'] as String,
    ].join('\n\n');
  }
  final w = Workbench(io);
  await w.connect(machine);
  final host = w.host;
  await OfflineCapture(w).capture(history: false, progress: (_) {});
  await w.disconnect();
  runApp(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xff2655d4)),
      ),
      home: OfflinePage(w, host, null, w.connection),
    ),
  );
}
