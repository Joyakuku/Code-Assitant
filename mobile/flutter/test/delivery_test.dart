import 'dart:async';
import 'dart:io';

import 'package:code_assistant/delivery.dart';
import 'package:code_assistant/gateway.dart';
import 'package:code_assistant/settings_page.dart';
import 'package:code_assistant/transport.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fixture.dart';

Json notificationData({
  String? revision,
  Map<String, bool>? flags,
  List<Json>? channels,
}) => {
  'revision': revision ?? 'a' * 64,
  'flags':
      flags ??
      {
        'requests': true,
        'completion': true,
        'thirdPartyEnabled': false,
        'securityEnabled': true,
        'addressEnabled': true,
        'includeTitle': true,
        'includeAnswer': false,
      },
  'channels':
      channels ??
      [
        {'id': 'bark', 'configured': false, 'enabled': false},
        {'id': 'ntfy', 'configured': true, 'enabled': true},
        {'id': 'pushplus', 'configured': true, 'enabled': false},
        {
          'id': 'webhook:legacy',
          'name': '默认 Webhook',
          'configured': true,
          'enabled': false,
        },
      ],
};

class IdentityFixture extends Fixture {
  bool switchIdentityOnAuth = false;

  @override
  Future<Json> request(String path, [Json? body]) async {
    final result = await super.request(path, body);
    if (path == '/api/auth' && switchIdentityOnAuth) {
      switchIdentityOnAuth = false;
      result['sessionSync'] = {
        ...obj(result['sessionSync']),
        'identity': 'other',
      };
    }
    return result;
  }
}

void main() {
  group('DeliverySettings', () {
    test(
      'parses status without exposing credentials and labels duplicate hooks',
      () {
        final settings = DeliverySettings(
          notificationData(
            channels: [
              {'id': 'bark', 'configured': false, 'enabled': false},
              {'id': 'ntfy', 'configured': true, 'enabled': true},
              {'id': 'pushplus', 'configured': true, 'enabled': false},
              {
                'id': 'webhook:legacy',
                'name': 'Build alerts',
                'configured': true,
                'enabled': true,
                'url': 'https://private.invalid/secret',
              },
              {
                'id': 'webhook:${'a' * 32}',
                'name': 'Build alerts',
                'configured': true,
                'enabled': false,
                'token': 'private-token',
              },
            ],
          ),
        );

        expect(settings.state('requests'), isTrue);
        expect(settings.state('bark'), isNull);
        expect(settings.state('ntfy'), isTrue);
        expect(
          settings.channels[3].displayTitle,
          'Webhook · Build alerts（默认渠道）',
        );
        expect(
          settings.channels[4].displayTitle,
          'Webhook · Build alerts（自定义 1）',
        );
        expect(settings.toString(), isNot(contains('private-token')));
      },
    );

    test(
      'rejects malformed revisions, missing flags, duplicate ids and unsafe names',
      () {
        expect(
          () => DeliverySettings(notificationData(revision: 'short')),
          throwsFormatException,
        );
        expect(
          () => DeliverySettings(notificationData(flags: {'requests': true})),
          throwsFormatException,
        );
        expect(
          () => DeliverySettings(
            notificationData(
              channels: [
                {'id': 'bark', 'configured': false, 'enabled': false},
                {'id': 'ntfy', 'configured': true, 'enabled': true},
                {'id': 'ntfy', 'configured': true, 'enabled': false},
                {
                  'id': 'webhook:legacy',
                  'name': '默认 Webhook',
                  'configured': true,
                  'enabled': false,
                },
              ],
            ),
          ),
          throwsFormatException,
        );
        expect(
          () => DeliverySettings(
            notificationData(
              channels: [
                {'id': 'bark', 'configured': false, 'enabled': false},
                {'id': 'ntfy', 'configured': true, 'enabled': true},
                {'id': 'pushplus', 'configured': true, 'enabled': false},
                {
                  'id': 'webhook:legacy',
                  'name': 'Bad\nName',
                  'configured': true,
                  'enabled': false,
                },
              ],
            ),
          ),
          throwsFormatException,
        );
      },
    );
  });

  group('notification gateway operations', () {
    late Fixture io;
    late Workbench w;

    setUp(() async {
      io = Fixture();
      w = Workbench(io);
      await w.connect(machine);
    });

    tearDown(() async {
      w.dispose();
      await io.events.close();
    });

    test('reads settings and performs one revision-checked update', () async {
      final before = await w.deliverySettings(w.connection);
      expect(before.state('requests'), isTrue);
      expect(io.writes, isEmpty);

      final after = await w.projectMutation(
        () => w.deliverySettings(
          w.connection,
          previous: before,
          id: 'requests',
          enabled: false,
        ),
      );
      expect(after.state('requests'), isFalse);
      expect(after.revision, isNot(before.revision));
      expect(io.writes, ['/api/notifications/channels/overview']);
      expect(io.bodies.single, {
        'id': 'requests',
        'enabled': false,
        'revision': before.revision,
      });
    });

    test('revision conflict is surfaced without an automatic retry', () async {
      final before = await w.deliverySettings(w.connection);
      io.notificationConflict = true;
      await expectLater(
        w.projectMutation(
          () => w.deliverySettings(
            w.connection,
            previous: before,
            id: 'completion',
            enabled: false,
          ),
        ),
        throwsA(isA<HttpException>()),
      );
      expect(io.writes, hasLength(1));
      expect(io.bodies.single['revision'], before.revision);
    });

    test('lost write receipt remains unknown until an explicit read', () async {
      final before = await w.deliverySettings(w.connection);
      io.lose = true;
      io.loseAfterNotificationWrite = true;
      await expectLater(
        w.projectMutation(
          () => w.deliverySettings(
            w.connection,
            previous: before,
            id: 'requests',
            enabled: false,
          ),
        ),
        throwsA(isA<TimeoutException>()),
      );
      expect(io.writes, hasLength(1));
      expect(io.notificationFlags['requests'], isFalse);

      io.lose = false;
      final refreshed = await w.deliverySettings(w.connection);
      expect(refreshed.state('requests'), isFalse);
      expect(io.writes, hasLength(1));
    });

    test('identity change before authorization prevents a write', () async {
      final isolated = IdentityFixture();
      final api = Gateway(isolated)
        ..identity = '["g","i"]'
        ..gatewayId = 'g';
      isolated.switchIdentityOnAuth = true;
      await expectLater(api.deliverySettings(), throwsStateError);
      expect(isolated.writes, isEmpty);
      await isolated.events.close();
    });

    testWidgets(
      'channel switch is available in settings and refresh recovers state',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(home: SettingsPage(w, w.connection)),
        );
        await tester.tap(find.text('通知'));
        await tester.pumpAndSettle();
        expect(find.text('请求处理'), findsOneWidget);
        expect(find.text('ntfy'), findsOneWidget);

        await tester.tap(find.widgetWithText(SwitchListTile, '请求处理'));
        await tester.pumpAndSettle();
        expect(io.notificationFlags['requests'], isFalse);
        expect(io.writes, hasLength(1));

        await tester.drag(find.byType(ListView).last, const Offset(0, -700));
        await tester.pumpAndSettle();
        await tester.tap(find.text('刷新通知设置'));
        await tester.pumpAndSettle();
        await tester.drag(find.byType(ListView).last, const Offset(0, 700));
        await tester.pumpAndSettle();
        expect(find.text('请求处理'), findsOneWidget);
        expect(
          io.calls.where(
            (path) => path == '/api/notifications/channels/overview',
          ),
          hasLength(3),
        );
      },
    );
  });
}
