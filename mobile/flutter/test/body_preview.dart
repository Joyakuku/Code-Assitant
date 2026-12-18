import 'dart:async';
import 'package:code_assistant/main.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'body_fixture.dart';
import 'fixture.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final io = BodyFixture()
    ..preview = '先保留已经读到的内容。'
    ..chunks = [
      '先保留已经读到的内容。网络不稳定时，可以从断开的地方继续读取。\n\n**第一步**  记录已收到的文字长度，包括中文和表情 🌙。',
      '\n\n**第二步**  再次确认会话和消息版本，只请求还缺少的部分。',
      '\n\n如果原文有变化，就停止拼接。这样可以避免把两个版本的内容混在一起。',
    ]
    ..failures = 4;
  final store = ProviderContainer(
    overrides: [transportProvider.overrideWithValue(io)],
  );
  final w = store.read(workbenchProvider);
  await w.connect(machine);
  await w.edit('继续看看第二步');
  Timer(
    const Duration(seconds: 2),
    () => debugPrint('synthetic body offsets ${io.offsets}'),
  );
  runApp(
    UncontrolledProviderScope(container: store, child: const AssistantApp()),
  );
}
