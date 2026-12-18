import 'package:code_assistant/main.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'delta_fixture.dart';
import 'fixture.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final io = DeltaFixture()..asyncQuestions = true;
  io.alter = (page) {
    final questions = page['meta']['requests'].first['params']['questions'];
    questions.first['options'] = [
      {'label': '消息列表', 'description': '检查滚动位置和实时更新'},
      {'label': '输入框', 'description': '检查草稿恢复和发送状态'},
    ];
  };
  final w = Workbench(io);
  await w.connect(machine);
  await w.edit('先复测切换分支时的滚动位置');
  runApp(
    ProviderScope(
      overrides: [workbenchProvider.overrideWith((_) => w)],
      child: const AssistantApp(),
    ),
  );
}
