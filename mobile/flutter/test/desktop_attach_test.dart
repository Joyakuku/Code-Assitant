import 'dart:async';
import 'dart:convert';
import 'package:code_assistant/main.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'desktop_fixture.dart';
import 'fixture.dart';

void main() {
  late DesktopFixture io;
  late ProviderContainer store;
  late Workbench w;
  setUp(() async {
    io = DesktopFixture();
    store = ProviderContainer(
      overrides: [transportProvider.overrideWithValue(io)],
    );
    w = store.read(workbenchProvider);
    await w.connect(machine);
    await w.edit('离线时写下的问题');
  });
  tearDown(() async {
    store.dispose();
    await io.events.close();
  });
  Future<void> attach() => w.attachSession(w.view!, w.generation);
  test(
    'notLoaded history offers explicit connect, never a send grant',
    () async {
      io.changes['status'] = 'notLoaded';
      await w.refresh();
      expect(w.view!.canAttachSession, isTrue);
      expect(w.canSubmit, isFalse);
      expect(io.writes, isEmpty);
      io.changes['queued'] = [
        {'id': 'q'},
      ];
      await w.refresh();
      expect(w.view!.canAttachSession, isFalse);
    },
  );
  test(
    'legacy notLoaded history respects in-flight submissions and live busy flags',
    () async {
      for (final changes in [
        {'running': true},
        {
          'submissions': [
            {'status': 'queued'},
          ],
        },
        {
          'submissions': [
            {'status': 'unknown'},
          ],
        },
        {
          'submissions': [
            {'status': 'sending'},
          ],
        },
        {
          'submissions': [
            {'status': 'pending'},
          ],
        },
      ]) {
        io.changes = {'status': 'notLoaded', ...changes};
        await w.refresh();
        expect(w.view!.canAttachSession, isFalse, reason: '$changes');
      }
      expect(io.writes, isEmpty);
    },
  );

  testWidgets(
    'desktop outage explains where to check without activating history',
    (t) async {
      io.changes = {
        'status': 'notLoaded',
        'actions': {
          'attach': true,
          'read': true,
          'send': false,
          'epoch': 'a' * 64,
          'desktopLink': 'disconnected',
        },
      };
      await w.refresh();
      await t.pumpWidget(
        UncontrolledProviderScope(
          container: store,
          child: const AssistantApp(),
        ),
      );
      await t.pumpAndSettle();
      expect(find.text('连接原桌面会话'), findsNothing);
      expect(w.view!.desktopReadHint, contains('应用管理'));
      await t.pumpAndSettle();
      expect(io.writes, isEmpty);
      expect(w.draft, '离线时写下的问题');
      await t.pumpWidget(const SizedBox.shrink());
      await w.disconnect();
    },
  );

  Future<void> prepareSend() async {
    final epoch = 'a' * 64;
    io.changes['actions'] = {
      'read': true,
      'attach': true,
      'epoch': epoch,
      'send': false,
    };
    io.after['actions'] = {
      'read': true,
      'attach': false,
      'epoch': epoch,
      'send': true,
    };
    await w.refresh();
    expect(w.canSubmit, isTrue);
    expect(io.writes, isEmpty);
  }

  test(
    'send gesture connects once then submits exactly the typed text',
    () async {
      await prepareSend();
      final key = w.draftKey;
      final result = await w.sendFromComposer(w.view!);
      expect(result, isTrue, reason: w.error);
      expect(io.writes.map((s) => Uri.parse(s).pathSegments.last), [
        'reconnect',
        'delivery',
      ]);
      expect(io.bodies.first.containsKey('text'), isFalse);
      expect(io.bodies.last['text'], '离线时写下的问题');
      expect(io.vault['draft:$key'], isNull);
    },
  );

  for (final code in [400, 409]) {
    test(
      'connection rejection $code leaves the draft and no receipt lock',
      () async {
        await prepareSend();
        io.rejection = code;
        expect(await w.sendFromComposer(w.view!), isFalse);
        expect(w.pending, isEmpty);
        expect(w.draft, '离线时写下的问题');
        expect(io.writes, hasLength(1));
        expect(w.canSubmit, isTrue);
      },
    );
  }

  test(
    'fresh desktop proof resolves a lost attach without replaying it',
    () async {
      await prepareSend();
      io.lose = true;
      expect(await w.sendFromComposer(w.view!), isFalse);
      expect(w.pending, startsWith('attach:'));
      io.lose = false;
      io.attached = false;
      await w.refresh();
      expect(w.pending, isEmpty);
      expect(io.writes, hasLength(1));
      expect(w.draft, '离线时写下的问题');
    },
  );

  test(
    'desktop unavailable after dispatch cannot establish non-delivery',
    () async {
      await prepareSend();
      io.rejection = 409;
      io.rejectionCode = 'desktop_unavailable';
      expect(await w.sendFromComposer(w.view!), isFalse);
      expect(w.pending, startsWith('attach:'));
      expect(w.canSubmit, isFalse);
      expect(io.writes, hasLength(1));
    },
  );

  test(
    '409 after a confirmed activation preserves the marker until verified',
    () async {
      await prepareSend();
      io.afterRejection = 409;
      expect(await w.sendFromComposer(w.view!), isFalse);
      expect(w.pending, startsWith('attach:'));
      expect(io.vault.values, contains(w.pending));
      expect(io.writes, hasLength(1));
      expect(w.canSubmit, isFalse);
      expect(w.draft, '离线时写下的问题');
    },
  );

  test('second tap during activation does not dispatch twice', () async {
    await prepareSend();
    io.receipt = Completer();
    final firstTap = w.sendFromComposer(w.view!);
    await io.posted.future;
    expect(await w.sendFromComposer(w.view!), isFalse);
    io.receipt!.complete();
    expect(await firstTap, isTrue);
    expect(io.writes, hasLength(2));
  });

  test('owner change during activation never sends the draft', () async {
    await prepareSend();
    io.after['owner'] = 'different';
    expect(await w.sendFromComposer(w.view!), isFalse);
    expect(io.writes, hasLength(1));
    expect(w.draft, '离线时写下的问题');
  });

  test('confirmed history posts the epoch without a message', () async {
    final epoch = 'a' * 64;
    io.grants['canSend'] = false;
    io.changes['actions'] = {
      'read': true,
      'attach': true,
      'epoch': epoch,
      'send': false,
    };
    io.after['actions'] = {
      'read': true,
      'attach': false,
      'epoch': 'b' * 64,
      'send': true,
    };
    io.after['access'] = {
      'source': 'desktop',
      'runtime': 'desktop',
      'canSend': true,
    };
    await w.refresh();
    expect(w.canSubmit, isTrue);
    expect(w.view!.canSend, isFalse);
    await attach();
    expect(io.bodies.single, {'activate': true, 'epoch': epoch});
  });
  test(
    'epoch replacement during confirmation cannot activate a new owner',
    () async {
      io.changes['actions'] = {'read': true, 'attach': true, 'epoch': 'first'};
      await w.refresh();
      io.onMarker = () => io.changes['actions'] = {
        'read': true,
        'attach': true,
        'epoch': 'second',
      };
      await expectLater(attach(), throwsStateError);
      expect(io.writes, isEmpty);
    },
  );
  test(
    'history stays passive and a confirmed explicit activation carries just the original draft',
    () async {
      expect(w.view!.canAttachSession, isTrue);
      final key = w.draftKey;
      await w.refresh();
      await w.older();
      expect(io.writes, isEmpty);
      expect(w.canSubmit, isFalse);
      await attach();
      expect(io.writes, ['/api/sessions/$first/reconnect?host=local']);
      expect(io.bodies.single, {'activate': true});
      expect(w.draftKey, isNot(key));
      expect(w.draft, '离线时写下的问题');
      expect(w.canSubmit, isTrue);
      expect(w.view!.canAttachSession, isFalse);
      expect(
        io.vault.keys.where((k) => k.startsWith('desktop-attach:')),
        isEmpty,
      );
      expect(io.calls[io.calls.indexOf(io.writes.single) - 1], '/api/auth');
    },
  );
  for (final duringMarker in [false, true]) {
    test(
      'verified desktop already online during confirmation, marker=$duringMarker',
      () async {
        if (duringMarker) {
          io.onMarker = () => io.attached = true;
        } else {
          io.attached = true;
        }
        await attach();
        expect(io.writes, isEmpty);
        expect(w.canSubmit, isTrue);
        expect(w.draft, '离线时写下的问题');
        expect(w.view!.canAttachSession, isFalse);
        expect(
          io.vault.keys.where((key) => key.startsWith('desktop-attach:')),
          isEmpty,
        );
      },
    );
  }
  for (final changed in [false, true]) {
    test(
      'connection waits for a passive refresh then checks the epoch, changed=$changed',
      () async {
        final hold = io.hold = Completer<void>();
        final refresh = w.refresh(directory: false);
        final connecting = attach();
        expect(w.attachingSession, isTrue);
        expect(io.writes, isEmpty);
        if (changed) {
          io.changes['actions'] = {
            'read': true,
            'attach': true,
            'epoch': 'changed',
          };
        }
        hold.complete();
        if (changed) {
          await expectLater(connecting, throwsStateError);
          expect(io.writes, isEmpty);
        } else {
          await connecting;
          expect(io.writes, hasLength(1));
          expect(w.canSubmit, isTrue);
        }
        await refresh;
        expect(w.attachingSession, isFalse);
        expect(w.draft, '离线时写下的问题');
      },
    );
  }
  test('a newly connected different owner cannot inherit a draft', () async {
    io.attached = true;
    io.after['owner'] = 'someone-else';
    await expectLater(attach(), throwsStateError);
    expect(io.writes, isEmpty);
    expect(w.canSubmit, isFalse);
    expect(w.draft, '离线时写下的问题');
  });
  test('a saved desktop draft and its receipt are never overwritten', () async {
    final binding = jsonDecode(w.view!.binding) as List;
    binding.last = 'desktop';
    final key = jsonEncode([w.scope, jsonEncode(binding)]);
    await io.save('draft:$key', '桌面草稿');
    await io.save('pending:$key', 'send:$first');
    await attach();
    expect(w.draft, '桌面草稿');
    expect(w.pending, 'send:$first');
    expect(w.canSubmit, isFalse);
    expect(io.writes, hasLength(1));
  });
  for (final field in [
    'owner',
    'provider',
    'auth',
    'cwd',
    'temporary',
    'readOnly',
    'activating',
    'preview',
    'loadingHistory',
    'attachedParent',
    'archived',
    'requests',
    'status',
    'connected',
    'readable',
  ]) {
    test('recheck $field after marker, never dispatch on mismatch', () async {
      io.onMarker = () => io.changes[field] = switch (field) {
        'owner' || 'provider' || 'auth' || 'cwd' => 'other',
        'requests' => [
          {'id': 'waiting'},
        ],
        'status' => 'active',
        'readable' => false,
        _ => true,
      };
      await expectLater(attach(), throwsStateError);
      expect(io.writes, isEmpty);
      expect(
        io.vault.keys.where((k) => k.startsWith('desktop-attach:')),
        isEmpty,
      );
      expect(w.pending, isEmpty);
    });
  }
  for (final field in [
    'source',
    'runtime',
    'canReconnect',
    'canSend',
    'readOnly',
  ]) {
    test('no reconnect after change to $field', () async {
      io.grants[field] = switch (field) {
        'source' || 'runtime' => 'cli',
        'readOnly' => true,
        _ => false,
      };
      await expectLater(attach(), throwsStateError);
      expect(io.writes, isEmpty);
    });
  }
  test(
    'directory membership and account are checked before activation',
    () async {
      io.directoryChanges['owner'] = 'another';
      await expectLater(attach(), throwsStateError);
      io.directoryChanges.clear();
      io.account = 'd' * 64;
      await expectLater(attach(), throwsStateError);
      expect(io.writes, isEmpty);
    },
  );
  test('no CLI, DeepSeek, or read-only path to activation', () async {
    for (final entry in w.api.entries.skip(1)) {
      await w.choose(entry);
      expect(w.view!.canAttachSession, isFalse);
    }
    io.readOnly = true;
    await w.choose(w.api.entries.first);
    expect(w.view!.canAttachSession, isFalse);
    expect(io.writes, isEmpty);
  });
  for (final kind in ['lost', 'wrong', 'switched']) {
    test('$kind response stays locked, never replay after reopen', () async {
      if (kind == 'lost') io.lose = true;
      if (kind == 'wrong') io.response = {'ok': true};
      if (kind == 'switched') io.after['owner'] = 'unrelated';
      await expectLater(attach(), throwsStateError);
      expect(w.pending, startsWith('attach:'));
      expect(w.view!.writable, isFalse);
      io.after.clear();
      io.lose = false;
      await w.reconnect();
      expect(w.pending, startsWith('attach:'));
      expect(w.canSubmit, isFalse);
      await w.acknowledge();
      expect(w.pending, isEmpty);
      expect(io.writes, hasLength(1));
      await w.reconnect();
      expect(w.pending, isEmpty);
    });
  }
  test(
    'second action blocked and late receipt cannot replace another chat',
    () async {
      io.receipt = Completer();
      final pending = expectLater(attach(), throwsStateError);
      await io.posted.future;
      await expectLater(attach(), throwsStateError);
      await w.open(w.chats[1]);
      await w.edit('另一条草稿');
      io.receipt!.complete();
      await pending;
      expect(w.selected!.id, second);
      expect(w.draft, '另一条草稿');
      expect(w.pending, isEmpty);
      expect(io.writes, hasLength(1));
    },
  );
  test('the final refresh never publishes a replacement owner', () async {
    io.swapOnOpen = true;
    final observed = <String?>[];
    w.addListener(() => observed.add(w.view?.meta['owner']));
    await attach();
    expect(observed, isNot(contains('swapped')));
    expect(w.view, isNull);
    expect(io.writes, hasLength(1));
  });
  test(
    'refresh while attaching is deferred and cannot duplicate activation',
    () async {
      io.receipt = Completer();
      final pending = attach();
      await io.posted.future;
      final count = io.calls.length;
      await w.refresh();
      expect(io.calls, hasLength(count));
      io.receipt!.complete();
      await pending;
      expect(w.view!.writable, isTrue);
      expect(io.writes, hasLength(1));
    },
  );
  testWidgets('cancel is passive, confirm attaches without sending', (t) async {
    await t.pumpWidget(
      UncontrolledProviderScope(container: store, child: const AssistantApp()),
    );
    await t.pumpAndSettle();
    for (final action in ['取消', '连接']) {
      await t.tap(find.text('连接原桌面会话'));
      await t.pumpAndSettle();
      expect(io.writes, isEmpty);
      await t.tap(find.text(action));
      await t.pumpAndSettle();
    }
    expect(find.text('连接原桌面会话'), findsNothing);
    expect(w.canSubmit, isTrue);
    expect(io.writes, hasLength(1));
    await t.pumpWidget(const SizedBox.shrink());
    await w.disconnect();
  });
}
