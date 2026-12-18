import 'package:code_assistant/main.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'fixture.dart';
import 'tail_fixture.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final io = TailFixture()
    ..preview = '下面按模块列出排查过程。'
    ..customTitle = '检查分支切换后的加载顺序';
  io.chunks = [
    '${io.preview}\n\n${List.generate(
          100,
          (i) => '第 ${i + 1} 次检查时，目录请求先返回，文件清单随后到达。两次响应都记录了各自的分支版本。',
        ).join('\n\n')}\n\n**已核对前 100 次请求。** 现在检查网络较慢时的情况。',
  ];
  final store = ProviderContainer(
    overrides: [transportProvider.overrideWithValue(io)],
  );
  final w = store.read(workbenchProvider);
  await w.connect(machine);
  await w.edit('再检查一下侧栏');
  runApp(
    UncontrolledProviderScope(container: store, child: const AssistantApp()),
  );
  await Future<void>.delayed(const Duration(seconds: 5));
  final length = io.full.runes.length;
  io.grow(done: true);
  io.chunks.last = '\n\n**复现结果**\n\n切换分支后，旧请求晚到了 380 毫秒。建议只在请求版本与当前分支一致时更新列表。';
  await w.refresh(directory: false);
  await Future<void>.delayed(const Duration(seconds: 1));
  debugPrint('synthetic append expected=$length offsets=${io.offsets}');
}
