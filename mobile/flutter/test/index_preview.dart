import 'package:code_assistant/offline_capture.dart';
import 'package:code_assistant/offline_page.dart';
import 'package:code_assistant/transport.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'usage_fixture.dart';

Future<void> seedLegacy(DeviceUsageFixture io, Workbench w) async {
  await w.connect(io.address);
  await OfflineCapture(w).capture(history: false, progress: (_) {});
  final key = w.draftKey;
  final box = w.outbox.add('旧版待发内容');
  await w.disconnect();
  // Older Android builds wrote encrypted fields without the inventory hint.
  for (final item in {'draft': '旧版草稿原文', 'outbox': box.raw}.entries) {
    final name = '${item.key}:$key';
    io.names.add(name);
    await PrivateTransport.channel.invokeMethod<bool>('save', {
      'name': name,
      'value': item.value,
    });
  }
  io.calls.clear();
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final io = DeviceUsageFixture(id: 'legacy-preview');
  final w = Workbench(io);
  final host = Uri.parse(io.address).host;
  await w.library.forget(host);
  await seedLegacy(io, w);
  runApp(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      home: OfflinePage(w, host, null, w.connection),
    ),
  );
}
