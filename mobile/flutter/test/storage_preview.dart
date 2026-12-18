import 'package:code_assistant/history_image.dart';
import 'package:code_assistant/offline_capture.dart';
import 'package:code_assistant/offline_page.dart';
import 'package:code_assistant/reading.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'fixture.dart';
import 'preview_fixture.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final io = DevicePreviewFixture()..sampleImage();
  final w = Workbench(io);
  await w.connect(machine);
  await w.edit('请保留这条草稿');
  await OfflineCapture(w).capture(history: false, progress: (_) {});
  await HistoryImage(Reading(w, w.messages.first), 0).load();
  runApp(
    MaterialApp(
      theme: ThemeData(colorSchemeSeed: Colors.teal),
      home: OfflinePage(w, w.host, w.scope, w.connection),
    ),
  );
}
