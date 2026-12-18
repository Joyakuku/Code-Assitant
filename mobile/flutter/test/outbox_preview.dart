import 'package:code_assistant/answers.dart';
import 'package:code_assistant/main.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'fixture.dart';
import 'reply_fixture.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final store = ProviderContainer(
    overrides: [
      transportProvider.overrideWithValue(
        ReplyFixture()
          ..populate()
          ..sample(),
      ),
    ],
  );
  final w = store.read(workbenchProvider);
  await w.connect(machine);
  await w.edit('可以给我一个最小复现步骤吗？');
  await w.storeMessage(w.generation, w.outbox);
  await quoteText(w, w.generation, '只接收最后一次刷新的结果。');
  await w.edit('这个检查放在哪一层比较合适？');
  await w.storeMessage(w.generation, w.outbox);
  await w.edit('再补一条快速切换分支的测试。');

  runApp(
    UncontrolledProviderScope(container: store, child: const AssistantApp()),
  );
}
