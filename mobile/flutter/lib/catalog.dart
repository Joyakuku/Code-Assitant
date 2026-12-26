import 'dart:convert';
import 'gateway.dart';
import 'transport.dart';

enum Activity { none, running, awaiting }

bool canObserve(Json row) =>
    row['connected'] != false &&
    row['readOnly'] != true &&
    obj(row['access'])['readOnly'] != true;

Activity activityOf(Json row) {
  if (!canObserve(row)) return Activity.none;
  if (row['awaitingResponse'] == true || rows(row['requests']).isNotEmpty) {
    return Activity.awaiting;
  }
  if (row['status'] == 'active' ||
      row['status'] != 'idle' &&
          (row['running'] == true || row['turnStatus'] == 'inProgress')) {
    return Activity.running;
  }
  return Activity.none;
}

// This projection is never used for control readiness or session selection.
Future<Map<String, Activity>> readActivity(
  Gateway api,
  Entry entry,
  List<String> ids,
  bool Function() current, {
  void Function(bool)? subscriptionAllowed,
}) async {
  final result = <String, Activity>{};
  if (entry.deep || ids.isEmpty) return result;
  bool supported = true;
  Future<void> guard() async {
    if (!current() ||
        !(await api.authenticate(
          updateSupport: (topics) {
            supported = supported && topics.contains('activity');
          },
        )).contains(entry.id) ||
        !current()) {
      throw StateError('接入已变化');
    }
  }

  await guard();
  for (int start = 0; start < ids.length; start += 500) {
    final batch = ids.skip(start).take(500).toSet();
    final data = await api.io.request('/api/activity', {
      'hosts': {entry.host: batch.toList()},
    });
    if (!current() || data['sessions'] is! List) throw StateError('状态不可用');
    for (final row in rows(data['sessions'])) {
      final id = str(row['id']);
      if (row['host'] != entry.host || !batch.contains(id)) continue;
      if (result.containsKey(id)) throw StateError('会话状态重复');
      result[id] = row['connected'] == true ? activityOf(row) : Activity.none;
    }
  }
  await guard();
  subscriptionAllowed?.call(supported);
  return result;
}

class CatalogGroup {
  CatalogGroup(
    this.key,
    this.name,
    this.path,
    this.project,
    this.backend, {
    this.pinned = false,
  });
  final String key, name, path, project, backend;
  final bool pinned;
  String subtitle = '';
  final chats = <Chat>[];
  int running = 0, awaiting = 0;
  String summary(bool collapsed) => [
    if (subtitle.isNotEmpty) subtitle,
    if (collapsed && awaiting > 0) '$awaiting 待回应',
    if (collapsed && running > 0) '$running 运行中',
  ].join(' · ');
}

List<CatalogGroup> catalog(
  Iterable<Chat> chats,
  Activity Function(Chat) state,
) {
  final pinned = CatalogGroup('pinned', '置顶', '', '', '', pinned: true);
  final groups = <String, CatalogGroup>{};
  final names = <String, int>{};
  final paths = <(String, String), int>{};
  for (final chat in chats) {
    final row = chat.row;
    final cwd = str(row['cwd']).trim();
    final clean = cwd.replaceFirst(RegExp(r'[\\/]+$'), '');
    final path = clean.isEmpty ? cwd : clean;
    final backend = str(row['backend']);
    var project = str(row['projectId']);
    final fallback = str(row['projectKey']);
    if (project.isEmpty && fallback != '${chat.entry.host}|unassigned') {
      project = fallback;
    }
    final key = jsonEncode([
      chat.entry.id,
      chat.entry.host,
      backend,
      project.isEmpty ? 'cwd' : 'project',
      project.isEmpty ? path : project,
    ]);
    final group = row['bridgePinned'] == true
        ? pinned
        : groups.putIfAbsent(key, () {
            final name = chat.project;
            names[name] = (names[name] ?? 0) + 1;
            paths[(name, path)] = (paths[(name, path)] ?? 0) + 1;
            return CatalogGroup(key, name, path, project, backend);
          });
    group.chats.add(chat);
    switch (state(chat)) {
      case Activity.awaiting:
        group.awaiting++;
      case Activity.running:
        group.running++;
      case Activity.none:
        break;
    }
  }
  for (final group in groups.values) {
    final name = group.name;
    if (group.chats.every(
      (chat) =>
          chat.row['projectKey'] == '${chat.entry.host}|unassigned' ||
          group.project.isEmpty && chat.row['projectName'] == '未归类',
    )) {
      continue;
    }
    if (names[name]! > 1 || name == pinned.name && pinned.chats.isNotEmpty) {
      final same = paths[(name, group.path)]! > 1;
      group.subtitle = [
        group.path,
        if (same) group.project,
        if (same) group.backend,
      ].where((s) => s.isNotEmpty).join(' · ');
    }
  }
  return [if (pinned.chats.isNotEmpty) pinned, ...groups.values];
}
