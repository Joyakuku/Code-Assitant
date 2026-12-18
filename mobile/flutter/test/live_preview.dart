import 'package:code_assistant/main.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'fixture.dart';
import 'preview_fixture.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final io = PreviewFixture()
    ..sampleImage()
    ..active = true;
  io.messages.removeAt(1);
  io.messages.first['turnId'] = 't';
  io.messages.last = {
    'key': 'live',
    'turnId': 't',
    'turnStatus': 'inProgress',
    'role': 'assistant',
    'text': '先检查分支切换时的请求顺序。旧分支的结果如果晚于新分支返回，就可能覆盖刚刷新的列表。',
  };
  final store = ProviderContainer(
    overrides: [transportProvider.overrideWithValue(io)],
  );
  final w = store.read(workbenchProvider);
  await w.connect(machine);
  runApp(
    UncontrolledProviderScope(container: store, child: const AssistantApp()),
  );
  final ticket = w.generation;
  await Future<void>.delayed(const Duration(seconds: 8));
  for (final addition in [
    '可以给每次加载分配一个递增的序号。收到响应后，只有序号仍然匹配的请求才能更新列表。这样可以保留当前分支的选中项和阅读位置。',
    '复现时，先让第一个请求停在等待状态，然后切换分支。等第二个请求返回后，再放行第一个请求。',
    '如果列表仍然显示新分支的内容，说明过期的响应被正确忽略。还要检查错误提示和加载指示器，它们同样可能来自上一个分支。',
    '最后再试一次快速切换。连续选择三个分支，让结果按相反顺序返回，并核对搜索条件和原先的草稿。',
    '回归测试可以保留这两种顺序。这样即使将来修改加载逻辑，也能及时发现列表闪回的问题。',
  ]) {
    if (ticket != w.generation) return;
    io.messages.last = {
      ...io.messages.last,
      'text': '${io.messages.last['text']}\n\n$addition',
    };
    await w.refresh();
    await Future<void>.delayed(const Duration(milliseconds: 700));
  }
}
