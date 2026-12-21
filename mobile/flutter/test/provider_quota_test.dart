import 'package:code_assistant/settings_page.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:code_assistant/provider_quota.dart';
import 'package:code_assistant/transport.dart';
import 'package:code_assistant/gateway.dart';
import 'package:flutter_test/flutter_test.dart';
import 'fixture.dart';

class _Quota extends Fixture {
  Json fields = {'accountQuota': 1}, result = {};
  int quotaReads = 0;
  @override
  Future<Json> request(String path, [Json? body]) async {
    if (path.startsWith('/api/account/quota?')) {
      expect(body, isNull);
      expect(path, '/api/account/quota?client=codex');
      quotaReads++;
      return this.result;
    }
    final result = await super.request(path, body);
    if (path == '/api/auth') result.addAll(fields);
    return result;
  }
}

void main() {
  final row = {
    'source': 'OpenAI',
    'binding': 'a' * 64,
    'updatedAt': 1800000000,
    'status': 'ok',
    'windows': [
      {'label': '5 小时', 'remaining': 28, 'unit': '%', 'resetAt': 1800000900},
    ],
  };
  testWidgets(
    'quota appears directly below About with one passive read and no polling',
    (t) async {
      final io = _Quota()..result = row;
      final work = Workbench(io);
      await work.connect(machine);
      addTearDown(() async {
        work.dispose();
        await io.events.close();
      });
      await t.pumpWidget(
        MaterialApp(home: SettingsPage(work, work.connection)),
      );
      await t.pumpAndSettle();
      expect(io.quotaReads, 1);
      await t.ensureVisible(find.text('服务商额度'));
      await t.pumpAndSettle();
      expect(find.textContaining('28 %'), findsOneWidget);
      expect(
        t.getTopLeft(find.text('服务商额度')).dy,
        greaterThan(t.getTopLeft(find.text('关于')).dy),
      );
      await t.pump(const Duration(minutes: 10));
      expect(io.quotaReads, 1);
      expect(io.writes, isEmpty);
      await t.pumpWidget(const SizedBox());
      await work.disconnect();
    },
  );
  test(
    'preserves provenance and distinguishes unsupported, unavailable and exhausted',
    () {
      expect(quotaSummary(row), contains('28 %'));
      expect(quotaSummary(row), contains('重置于'));
      expect(quotaSummary(row), contains('OpenAI'));
      expect(quotaSummary({'status': 'unsupported'}), contains('不支持'));
      expect(quotaSummary({...row, 'binding': ''}), contains('暂时'));
      expect(quotaSummary({...row, 'windows': []}), contains('暂时'));
      expect(
        quotaSummary({
          ...row,
          'status': 'exhausted',
          'windows': [
            {'remaining': 0, 'unit': 'tokens'},
          ],
        }),
        contains('额度已用尽'),
      );
      expect(
        quotaSummary({
          ...row,
          'source': 'ZCode',
          'windows': [
            {'remaining': 32, 'unit': 'tokens'},
          ],
        }),
        contains('32 tokens'),
      );
    },
  );
  test(
    'protocol, missing identity, logout and account changes are distinct and close access',
    () async {
      final io = _Quota();
      addTearDown(io.events.close);
      final gateway = Gateway(io);
      await gateway.authenticate();
      for (final entry in <AuthFailure, Json>{
        AuthFailure.protocol: {'sessionResume': 7},
        AuthFailure.incomplete: {
          'sessionSync': {'version': 1},
        },
        AuthFailure.expired: {'authenticated': false},
        AuthFailure.changed: {
          'sessionSync': {'version': 1, 'gatewayId': 'new', 'identity': 'new'},
        },
      }.entries) {
        io.fields = entry.value;
        await expectLater(
          gateway.authenticate(),
          throwsA(
            isA<GatewayIdentityRejected>().having(
              (e) => e.reason,
              'reason',
              entry.key,
            ),
          ),
        );
      }
      expect(io.writes, isEmpty);
    },
  );
}
