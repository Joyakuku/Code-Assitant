import 'dart:convert';
import 'dart:io';
import 'package:code_assistant/main.dart';
import 'package:code_assistant/preferences.dart';
import 'package:code_assistant/task_alerts.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'alert_fixture.dart';
import 'fixture.dart';

// A real one-shot Android notification. The two computers and all chat data
// are synthetic, so a new process can recover with no network or user state.
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final io = AlertFixture(), port = AndroidAlerts();
  final host = Uri.parse(machine).host;
  final scope = jsonEncode([
    host,
    jsonEncode(['g', 'i']),
  ]);
  io.vault.addAll({
    'computers': jsonEncode([host]),
    preferenceKey(scope): const DisplayPreferences(alerts: true).encoded,
    'alerts:$scope': jsonEncode({'streamId': io.stream, 'cursor': io.cursor}),
    'last:$scope': jsonEncode(['codex', 'local', first]),
  });
  final w = Workbench(io, alertPort: port);
  await w.init();
  var verified = false;
  w.addListener(() {
    if (!verified && w.view?.chat.id == second && w.host == host) {
      verified = true;
      if (io.writes.isNotEmpty || io.calls.any((p) => p.contains('/$first/'))) {
        throw StateError('Unexpected notification fallback or write');
      }
      debugPrint('ALERT_OPENED pid=$pid');
    }
  });
  runApp(
    ProviderScope(
      overrides: [workbenchProvider.overrideWith((_) => w)],
      child: const AssistantApp(),
    ),
  );
  await WidgetsBinding.instance.endOfFrame;
  await Future<void>.delayed(const Duration(seconds: 2));
  if (verified || w.connected || w.phase.isNotEmpty) return;
  await port.clear(host);
  if (!await port.available(request: true)) {
    throw StateError('Notification access required');
  }
  if (const bool.fromEnvironment('OTHER_COMPUTER')) {
    await w.connect('https://other.demo.ts.net');
    io.calls.clear();
  }
  final posted = await port.post(
    {
      'host': host,
      'scope': scope,
      'entry': 'codex',
      'id': second,
      'stream': io.stream,
    },
    'Atlas 回归完成',
    '检查离线草稿的保存时机',
  );
  if (!posted) throw StateError('Could not post test notification');
  debugPrint('ALERT_POSTED pid=$pid');
}
