import 'package:code_assistant/activity_feed.dart';
import 'package:code_assistant/gateway.dart';
import 'package:code_assistant/terminal.dart';
import 'package:code_assistant/transport.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'fixture.dart';
import 'wsl_fixture.dart';

void main() {
  late WslFixture io;
  late ProviderContainer store;
  late Workbench w;

  setUp(() async {
    io = WslFixture();
    store = ProviderContainer(
      overrides: [transportProvider.overrideWithValue(io)],
    );
    w = store.read(workbenchProvider);
    await w.connect(machine);
  });

  tearDown(() async {
    store.dispose();
    await io.events.close();
  });

  Future<void> choose(String host) async {
    await w.choose(w.api.entries.singleWhere((entry) => entry.id == host));
  }

  test('only correctly nested WSL Codex entries are accepted', () {
    Json row(String id, {String kind = 'wsl-cli', String family = 'codex'}) => {
      'id': id,
      'kind': kind,
      'family': family,
    };
    final valid = row(ubuntu);
    expect(Entry.wslChild({'id': 'codex'}, valid), isTrue);
    expect(Entry.wslChild({'id': 'deepseek'}, valid), isFalse);
    expect(
      Entry.wslChild({'id': 'codex', 'family': 'deepseek'}, valid),
      isFalse,
    );
    expect(Entry.wslChild({'id': 'codex'}, row(ubuntu, kind: 'cli')), isFalse);
    expect(
      Entry.wslChild({'id': 'codex'}, row(ubuntu, family: 'deepseek')),
      isFalse,
    );
    expect(Entry.wslChild({'id': 'codex'}, row('wsl:short')), isFalse);
  });

  test(
    'same history IDs remain separated by WSL distribution and host',
    () async {
      final hosts = w.api.entries.where((entry) => entry.wsl).toList();
      expect(hosts.map((entry) => entry.id), [ubuntu, debian]);
      expect(hosts.map((entry) => entry.name).toSet(), hasLength(2));

      await choose(ubuntu);
      final ubuntuChat = w.chats.first;
      expect(ubuntuChat.id, first);
      expect(ubuntuChat.key, isNot(contains(debian)));
      expect(
        Uri.parse(ubuntuChat.route('sync')).queryParameters['host'],
        ubuntu,
      );
      final ubuntuProjects = await w.api.projects(w.entry!);
      expect(
        ubuntuProjects.map((project) => project['key']),
        contains('$ubuntu|/demo/Atlas'),
      );
      expect(
        ubuntuProjects.map((project) => project['key']),
        isNot(contains('$debian|/demo/Atlas')),
      );

      await choose(debian);
      expect(w.chats.first.id, first);
      expect(w.chats.first.key, isNot(ubuntuChat.key));
      expect(
        Uri.parse(w.chats.first.route('sync')).queryParameters['host'],
        debian,
      );
      expect(
        io.calls,
        contains(
          '/api/sessions?scope=host&host=${encode(ubuntu)}&source=all&archived=false&order=recent&offset=0',
        ),
      );
    },
  );

  test(
    'detached WSL history is read-only and enables only explicit attach',
    () async {
      io.detached['status'] = 'notLoaded';
      await choose(ubuntu);
      final snapshot = w.view!;
      expect(snapshot.writable, isFalse);
      expect(snapshot.canSend, isFalse);
      expect(snapshot.canTerminal, isFalse);
      expect(snapshot.canAttachSession, isTrue);
      expect(snapshot.access['runtime'], 'wsl');
      expect(snapshot.access['canUseSideChat'], isFalse);
      expect(snapshot.access['canEditMessages'], isFalse);

      // Loading history remains passive. The only write is the confirmed reconnect.
      await w.refresh();
      await w.older();
      expect(io.writes, isEmpty);
      await w.attachSession(snapshot, w.generation);
      expect(io.writes, [
        '/api/sessions/$first/reconnect?host=${encode(ubuntu)}',
      ]);
      expect(io.bodies.single, {'activate': true});
      expect(w.view!.writable, isTrue);
      expect(w.view!.canTerminal, isTrue);
      expect(w.view!.canAttachSession, isFalse);
      expect(
        Uri.parse(w.view!.chat.route('terminal')).queryParameters['host'],
        ubuntu,
      );
    },
  );

  test('WSL creation keeps the selected project and distribution', () async {
    await choose(debian);
    final entry = w.entry!;
    final project = (await w.api.projects(
      entry,
    )).singleWhere((row) => row['key'] == '$debian|/demo/Atlas');
    await w.create(entry, project['key'], 'Atlas', expected: project);
    expect(io.writes, ['/api/sessions?entry=${encode(debian)}']);
    expect(io.bodies.single, {
      'id': isNotEmpty,
      'title': 'Atlas',
      'project': '$debian|/demo/Atlas',
    });
    expect(w.view!.chat.id, second);
    expect(w.view!.chat.entry.id, debian);
    expect(await w.creationReceipt(entry), isEmpty);
  });

  test('WSL activity remains routed to the selected host', () {
    final topics = activityTopics(
      w.api.entries.singleWhere((e) => e.id == ubuntu),
      [first],
    );
    expect(topics, [
      {
        'kind': 'activity',
        'hosts': {
          ubuntu: [first],
        },
      },
    ]);
    expect(
      activityTopics(w.api.entries.singleWhere((e) => e.id == debian), [
        first,
      ]).single['hosts'],
      {
        debian: [first],
      },
    );
  });

  test(
    'wire-level read-only and changed identity block explicit attach',
    () async {
      await choose(ubuntu);
      final original = w.view!;
      original.wire['readOnly'] = true;
      expect(original.canAttachSession, isFalse);
      original.wire.remove('readOnly');
      expect(original.canAttachSession, isTrue);

      io.detached['endpointId'] = debian;
      await expectLater(
        w.attachSession(original, w.generation),
        throwsStateError,
      );
      expect(io.writes, isEmpty);
    },
  );

  test('unknown attach receipt stays locked and is never replayed', () async {
    await choose(ubuntu);
    io.lose = true;
    await expectLater(w.attachSession(w.view!, w.generation), throwsStateError);
    expect(w.pending, startsWith('attach:'));
    expect(w.view!.writable, isFalse);
    expect(io.writes, hasLength(1));
    io.lose = false;
    await w.reconnect();
    expect(w.pending, startsWith('attach:'));
    expect(w.canSubmit, isFalse);
    await w.acknowledge();
    expect(w.pending, isEmpty);
    expect(io.writes, hasLength(1));
  });

  test('identity and access restrictions reject WSL attach', () async {
    for (final patch in [
      {'source': 'desktop'},
      {'runtime': 'desktop'},
      {'canReconnect': false},
      {'canSend': true},
      {'readable': false},
    ]) {
      io.grants = patch;
      await choose(ubuntu);
      if (patch.containsKey('source') ||
          patch.containsKey('runtime') ||
          patch['readable'] == false) {
        expect(w.chats, isEmpty, reason: '$patch');
        expect(w.view, isNull);
      } else {
        expect(w.view!.canAttachSession, isFalse, reason: '$patch');
      }
      expect(io.writes, isEmpty);
      io.grants = {};
    }
  });
}
