import 'package:code_assistant/offline.dart';
import 'package:code_assistant/offline_capture.dart';
import 'package:code_assistant/offline_file_page.dart';
import 'package:code_assistant/transport.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'document_fixture.dart';
import 'fixture.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final io = const bool.fromEnvironment('LONG_DOCUMENT')
      ? DocumentFixture(filename: '项目手册.md', text: DocumentFixture.manual)
      : DocumentFixture();
  final w = Workbench(io);
  await w.connect(machine);
  final host = w.host;
  await OfflineCapture(
    w,
  ).capture(history: false, progress: (_) {}, attachments: true);
  await w.disconnect();
  io.offline = true;
  final shelf = (await OfflineLibrary(io).shelf(host))!;
  final entry = (await shelf.list()).single;
  final file = rows(
    (await shelf.read(entry)).messages.first['attachments'],
  ).single;
  runApp(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xff2655d4)),
      ),
      home: OfflineFilePage(shelf, entry, file, w, w.connection),
    ),
  );
}
