import 'package:code_assistant/main.dart';
import 'package:code_assistant/transport.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'fixture.dart';
import 'side_resume_fixture.dart';

class _Preview extends SideResumeFixture {
  @override
  Future<Json> request(String path, [Json? body]) {
    if (body == null && Uri.parse(path).path.endsWith('/subagents')) {
      return ledger.request(path);
    }
    return super.request(path, body);
  }
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final store = ProviderContainer(
    overrides: [transportProvider.overrideWithValue(_Preview())],
  );
  final w = store.read(workbenchProvider);
  await w.connect(machine);
  await w.edit('核对切换分支后的列表刷新顺序。');
  runApp(
    UncontrolledProviderScope(container: store, child: const AssistantApp()),
  );
}
