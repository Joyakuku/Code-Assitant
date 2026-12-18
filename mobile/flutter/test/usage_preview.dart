import 'package:code_assistant/offline_capture.dart';
import 'package:code_assistant/settings_page.dart';
import 'package:code_assistant/retained_page.dart';
import 'package:code_assistant/offline_page.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'usage_fixture.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  const previous = bool.fromEnvironment('SHOW_PREVIOUS');
  final io = DeviceUsageFixture();
  final w = Workbench(io);
  await w.connect(io.address);
  if (previous) {
    await w.edit('先前账号的项目笔记');
    await w.disconnect();
    io.gatewayIdentity = 'synthetic-current';
    await w.connect(io.address);
  }
  const style = String.fromEnvironment('SHOW_READING');
  if (style.isNotEmpty) {
    await w.savePreferences(
      w.connection,
      w.preferences,
      w.preferences.change(
        theme: style,
        wrapCode: true,
        fontSize: 20,
        expandOutput: false,
      ),
    );
  }
  await OfflineCapture(w).capture(history: false, progress: (_) {});
  await w.edit('准备更新任务');
  await w.storeMessage(w.generation, w.outbox);
  await w.edit('补充一条说明');
  await w.open(w.chats[1]);
  await w.edit('尚未保存历史的会话');
  final offline =
      style.isNotEmpty || const bool.fromEnvironment('SHOW_OFFLINE');
  final host = w.host;
  const retained = bool.fromEnvironment('SHOW_RETAINED');
  const denied = bool.fromEnvironment('SHOW_REJECTION');
  if (denied) {
    io.denyHistory = true;
    await w.refresh();
    if (retained) io.verified = true;
  } else if (retained) {
    await w.disconnect();
    await w.remove(host, retain: true);
    io.verified = true;
  } else if (offline) {
    await w.disconnect();
  }
  runApp(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData(colorSchemeSeed: const Color(0xff2853ce)),
      home: retained
          ? RetainedPage(w, w.connection)
          : offline || denied
          ? OfflinePage(w, host, null, w.connection)
          : SettingsPage(w, w.connection),
    ),
  );
}
