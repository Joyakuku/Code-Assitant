import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:code_assistant/settings_page.dart';
import 'package:code_assistant/quota_page.dart';
import 'package:code_assistant/sidebar.dart';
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
  Completer<void>? quotaBarrier;
  @override
  Future<Json> request(String path, [Json? body]) async {
    if (path.startsWith('/api/account/quota?')) {
      expectSync(body, isNull);
      final suffix = fields['walletQuota'] == 1
          ? '&wallet=1${fields['keyQuota'] == 1 ? '&keyQuota=1' : ''}${quotaReads == 0 ? '' : '&refresh=1'}'
          : '';
      expectSync(path, '/api/account/quota?client=codex$suffix');
      quotaReads++;
      if (quotaBarrier != null) await quotaBarrier!.future;
      return this.result;
    }
    final result = await super.request(path, body);
    if (path == '/api/auth') result.addAll(fields);
    return result;
  }
}

String quotaSummary(Json wire, {String? walletEntry}) =>
    readQuota(wire, walletEntry: walletEntry).description;

void main() {
  final wallet =
      jsonDecode(
            File('../../tests/fixtures/wegoo-wallet.json').readAsStringSync(),
          )['wallet']
          as Json;
  test(
    'Wegoo preserves zero and debt and rejects wrong routes, unknown units and inactive bindings',
    () {
      String read(Json overrides) =>
          quotaSummary({...wallet, ...overrides}, walletEntry: 'codex');
      expect(read({}), contains('维构 AI · 账户钱包 ¥-0.0625 CNY'));
      expect(
        read({'amount': '0.00', 'precision': 2, 'currency': 'USD'}),
        contains(r'$0.00 USD'),
      );
      expect(quotaSummary(wallet), isNot(contains('¥')));
      for (final changes in <Json>[
        {'binding': 'wrong'},
        {'entry': 'other'},
        {'kind': 'unknown'},
        {'source': 'other'},
        {'amount': '-1e2'},
        {'amount': -1},
        {'precision': 2},
        {'validFor': 0},
        {'validFor': 301},
        {'currency': 'tokens'},
        {'status': 'exhausted'},
        {'status': 'unauthorized'},
        {'status': 'unbound'},
        {'status': 'unitUnknown'},
      ]) {
        expect(read(changes), isNot(contains('¥')));
      }
      expect(read({'status': 'unauthorized'}), contains('重新授权'));
      expect(read({'status': 'unitUnknown'}), contains('单位'));
    },
  );
  test(
    'Wegoo key quota needs negotiation and distinguishes unlimited from money',
    () {
      final sample = {...wallet, 'kind': 'keyQuota'};
      QuotaView read() =>
          readQuota(sample, walletEntry: 'codex', keyQuota: true);
      expect(quotaSummary(sample, walletEntry: 'codex'), isNot(contains('¥')));
      expect(read().description, contains('密钥剩余额度 ¥-0.0625 CNY'));
      sample['unlimited'] = true;
      expect(read().lifetime, 0);
      sample.remove('amount');
      expect(read().message, contains('密钥未设上限'));
      sample['entry'] = 'other';
      expect(read().lifetime, 0);
    },
  );
  testWidgets(
    'Wegoo reads only on open and refresh, then clears without polling',
    (t) async {
      final io = _Quota()
        ..fields = {'accountQuota': 1, 'walletQuota': 1, 'keyQuota': 1}
        ..result = {...wallet, 'kind': 'keyQuota'};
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
      expect(io.quotaReads, 0);
      await t.ensureVisible(find.text('服务商额度'));
      await t.pumpAndSettle();
      await t.tap(find.text('服务商额度'));
      await t.pumpAndSettle();
      expect(find.textContaining('¥-0.0625'), findsOneWidget);
      expect(find.text('维构 AI · 密钥剩余额度'), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsNothing);
      await t.tap(find.byTooltip('刷新额度'));
      await t.pumpAndSettle();
      expect(io.quotaReads, 2);
      await t.pump(const Duration(minutes: 5));
      expect(find.textContaining('¥'), findsNothing);
      expect(io.quotaReads, 2);
      expect(io.writes, isEmpty);
      await t.pumpWidget(const SizedBox());
      await work.disconnect();
    },
  );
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
    'dedicated quota page expires in place with one passive read and no polling',
    (t) async {
      final io = _Quota()..result = {...row, 'validFor': 8};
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
      expect(io.quotaReads, 0);
      await t.ensureVisible(find.text('服务商额度'));
      await t.pumpAndSettle();
      await t.tap(find.text('服务商额度'));
      await t.pumpAndSettle();
      expect(find.byType(QuotaDetails), findsOneWidget);
      expect(find.text('剩余 28%'), findsOneWidget);
      expect(
        t
            .widget<LinearProgressIndicator>(
              find.byType(LinearProgressIndicator),
            )
            .value,
        .28,
      );
      await t.pump(const Duration(seconds: 9));
      expect(find.text('剩余 28%'), findsNothing);
      expect(io.quotaReads, 1);
      expect(io.writes, isEmpty);
      await t.pumpWidget(const SizedBox());
      await work.disconnect();
    },
  );
  testWidgets(
    'closing the last observer drops the pending reply and the spinner',
    (t) async {
      final io = _Quota()
        ..result = row
        ..quotaBarrier = Completer<void>();
      final work = Workbench(io);
      await work.connect(machine);
      addTearDown(() async {
        work.dispose();
        await io.events.close();
      });
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(body: QuotaShortcut(work.quota, open: () {})),
        ),
      );
      work.quota.drawer(true);
      await t.pump();
      expect(io.quotaReads, 1);
      expect(work.quota.busy, isTrue);
      work.quota.drawer(false);
      await t.pump();
      io.quotaBarrier!.complete();
      await t.pumpAndSettle();
      expect(find.text('—'), findsOneWidget);
      expect(work.quota.busy, isFalse);
      expect(work.quota.view.percent, isNull);
      expect(io.writes, isEmpty);
      await t.pumpWidget(const SizedBox());
      await work.disconnect();
    },
  );

  testWidgets(
    'large type wraps long quota labels and preserves a nonzero fraction in dark mode',
    (t) async {
      final label = '服务商额度窗口' * 10;
      final io = _Quota()
        ..result = {
          ...row,
          'windows': [
            {'label': label, 'remaining': 0.2, 'unit': '%'},
          ],
        };
      final work = Workbench(io);
      await work.connect(machine);
      addTearDown(() async {
        work.dispose();
        await io.events.close();
      });
      await t.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(),
          home: Scaffold(
            body: MediaQuery(
              data: const MediaQueryData(textScaler: TextScaler.linear(2)),
              child: SizedBox(
                width: 286,
                child: SingleChildScrollView(child: QuotaDetails(work.quota)),
              ),
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(find.text(label), findsOneWidget);
      expect(find.text('<1%'), findsOneWidget);
      expect(find.text('剩余 0.2%'), findsOneWidget);
      expect(t.takeException(), isNull);
      expect(io.quotaReads, 1);
      expect(io.writes, isEmpty);
      await t.pumpWidget(const SizedBox());
      await work.disconnect();
    },
  );

  testWidgets(
    'drawer and settings share the lowest percent, with no second read or write',
    (t) async {
      final io = _Quota()
        ..result = {
          ...row,
          'windows': [
            {'label': '每周', 'remaining': 71, 'unit': '%'},
            {'label': '5 小时', 'remaining': 28, 'unit': '%'},
            {'label': '令牌', 'remaining': 1, 'unit': 'tokens'},
          ],
        };
      final work = Workbench(io);
      await work.connect(machine);
      addTearDown(() async {
        work.dispose();
        await io.events.close();
      });
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(width: 306, child: Sidebar(work, false)),
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(io.quotaReads, 0);
      work.quota.drawer(true);
      await t.pumpAndSettle();
      expect(find.text('28%'), findsOneWidget);
      expect(
        t.getSize(find.byType(QuotaShortcut)).width,
        greaterThanOrEqualTo(48),
      );
      await t.tap(find.byType(QuotaShortcut));
      await t.pumpAndSettle();
      expect(find.text('剩余 71%'), findsOneWidget);
      expect(find.textContaining('剩余 1 tokens'), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsNWidgets(2));
      expect(io.quotaReads, 1);
      await t.pageBack();
      await t.pumpAndSettle();
      expect(find.text('28%'), findsOneWidget);
      work.quota.drawer(false);
      await work.disconnect();
      await t.pumpAndSettle();
      expect(find.text('28%'), findsNothing);
      expect(io.writes, isEmpty);
      await t.pumpWidget(const SizedBox());
    },
  );
  test(
    'preserves provenance and distinguishes unsupported, unavailable and exhausted',
    () {
      expect(quotaSummary(row), contains('28 %'));
      expect(quotaSummary(row), contains('重置于'));
      for (final ttl in [0, -1, 301, null, '2']) {
        expect(quotaSummary({...row, 'validFor': ttl}), contains('暂时'));
      }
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
