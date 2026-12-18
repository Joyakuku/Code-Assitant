import 'dart:async';
import 'package:code_assistant/queue_page.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'fixture.dart';
import 'control_fixture.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final io = ControlFixture()
    ..active = true
    ..populate();
  final w = Workbench(io);
  await w.connect(machine);
  await w.edit('主聊原稿保留');
  runApp(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xff2655d4)),
      ),
      home: Scaffold(
        body: Center(
          child: Builder(
            builder: (ctx) => FilledButton(
              onPressed: () {
                Timer(const Duration(seconds: 5), () {
                  io.desktop.first['text'] = '核对发布说明中的截图';
                  io.desktop.first['attachments'] = ['更新记录.md'];
                });
                Navigator.push(
                  ctx,
                  MaterialPageRoute(
                    builder: (_) => QueuePage(w, w.view!, w.generation),
                  ),
                );
              },
              child: const Text('打开队列'),
            ),
          ),
        ),
      ),
    ),
  );
}
