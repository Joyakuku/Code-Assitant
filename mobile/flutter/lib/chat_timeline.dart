import 'agent_notice.dart';
import 'turn_review.dart' show planSource, planSteps;
import 'package:flutter/material.dart';
import 'gateway.dart';
import 'offline_process.dart';
import 'reading.dart';
import 'transport.dart';

enum TimelineKind {
  question,
  commentary,
  activities,
  compaction,
  response,
  plan,
  changes,
  answer,
  other,
}

TimelineKind classify(Json row) {
  if (isContextCompaction(row)) return TimelineKind.compaction;
  if (isReasoning(row)) return TimelineKind.activities;
  if (row['role'] == 'user') {
    return row['interaction'] == 'response'
        ? TimelineKind.response
        : TimelineKind.question;
  }
  if (row['role'] == 'fileChanges') return TimelineKind.changes;
  if (row['kind'] == 'plan' || planSource(row) && planSteps(row).isNotEmpty) {
    return TimelineKind.plan;
  }
  if (row['role'] == 'assistant') {
    return switch (row['phase']) {
      'commentary' => TimelineKind.commentary,
      'final_answer' => TimelineKind.answer,
      _ => TimelineKind.other,
    };
  }
  if (isProcess(row) || row['role'] == 'activity') {
    return TimelineKind.activities;
  }
  return TimelineKind.other;
}

class TimelineSegment {
  TimelineSegment(this.kind, Json row) : items = [row];
  final TimelineKind kind;
  final List<Json> items;
  String get key => str(items.first['key']);
  static List<TimelineSegment> split(List<Json> entries) {
    final parts = <TimelineSegment>[];
    for (final row in entries) {
      // Keep the collected group intact for fingerprint and cursor checks.
      if (pureAgentNotice(row)) continue;
      final kind = classify(row);
      final previous = parts.lastOrNull;
      if (kind == TimelineKind.activities &&
          previous?.kind == kind &&
          previous!.items.first['turnId'] == row['turnId']) {
        previous.items.add(row);
      } else {
        parts.add(TimelineSegment(kind, row));
      }
    }
    return parts;
  }

  static bool _image(Json row) =>
      const ['imageView', 'ImageView'].contains(row['kind']);

  // Group by the surrounding public messages. Reasoning is still available
  // in order when expanded, but never interrupts a run of operations.
  String get summary {
    final paths = <String>{};
    int commands = 0, searches = 0, pages = 0, images = 0, thoughts = 0;
    bool running = false, fileEvent = false;
    for (final row in items) {
      final kind = row['kind'], type = str(row['activityType']);
      if (isReasoning(row)) {
        thoughts++;
      } else if (type == 'web-read') {
        pages++;
      } else if (type == 'web-search' || kind == 'webSearch') {
        searches++;
      } else if (_image(row)) {
        images++;
      } else if (kind == 'commandExecution') {
        if (['inProgress', 'running', 'started'].contains(row['status'])) {
          running = true;
        } else {
          commands++;
        }
      } else if (kind == 'fileChange' ||
          kind == 'FileChange' ||
          type.startsWith('file-')) {
        fileEvent = true;
        if ([
          'failed',
          'error',
          'errored',
          'declined',
          'pendingApproval',
          'waitingForApproval',
          'inProgress',
          'running',
          'started',
          'cancelled',
          'interrupted',
        ].contains(row['status'])) {
          continue;
        }
        for (final file in rows(row['activityFiles'])) {
          final path = str(file['path']);
          if (path.trim().isNotEmpty) paths.add(path);
        }
      }
    }
    final labels = _activityLabels(
      paths.length,
      fileEvent,
      commands,
      running,
      searches,
      pages,
      images,
    );
    if (labels.isNotEmpty) return labels.join('，');
    return thoughts == items.length ? '$thoughts 条思考摘要' : '工具活动';
  }
}

// Recent groups start at the tail, completed groups at the head. Prefix
// reuse is authorised only by the digest of the *entire* new projection.
Future<List<Json>> collectProcess(
  Reading source,
  List<Json> prior,
  bool Function() current,
) async {
  final root = source.root, count = root['processCount'];
  final keys = <String>{};
  final pages = <List<Json>>[];
  String before = '', after = '';
  final canonical = RegExp(
    r'^process-[0-9a-f]{24}$',
  ).hasMatch(str(root['key']));
  void check(bool valid) {
    if (!valid || !current() || !source.current) throw StateError('执行记录已变化');
  }

  bool verified(List<Json> all) {
    if (count is int && all.length != count) return false;
    num? last;
    for (final r in all) {
      final order = r['order'];
      if (order != null &&
          (order is! num || !order.isFinite || last != null && order <= last)) {
        return false;
      }
      if (canonical &&
          (order is! num ||
              !RegExp(r'^[a-f0-9]{24}$').hasMatch(str(r['version'])))) {
        return false;
      }
      if (order is num) last = order;
      if (r['detailCursor'] != null && r['detailCursor'] != r['key']) {
        return false;
      }
    }
    return !canonical || processFingerprint(all) == root['version'];
  }

  while (true) {
    check(true);
    final data = await source.process(previous: before, next: after);
    final page = rows(data['rows']);
    check(
      page.every((r) => keys.add(r['key'])) &&
          (count is! int || keys.length <= count),
    );
    final earlier = data['hasEarlier'] == true, later = data['hasMore'] == true;
    check(
      pages.isEmpty
          ? !(earlier && later)
          : before.isNotEmpty
          ? later
          : earlier,
    );
    final backwards = before.isNotEmpty || pages.isEmpty && earlier;
    pages.add(page);
    before = backwards ? str(data['previous']) : '';
    after = backwards ? '' : str(data['next']);
    if (before.isEmpty && after.isEmpty) {
      final result = (backwards ? pages.reversed : pages)
          .expand((e) => e)
          .toList();
      check(verified(result));
      return result;
    }
    if (canonical &&
        backwards &&
        count is int &&
        count > keys.length &&
        prior.length >= count - keys.length) {
      final prefix = prior.take(count - keys.length);
      if (prefix.every(
        (r) => !keys.contains(r['key']) && r['turnId'] == root['turnId'],
      )) {
        final merged = [...prefix, ...pages.reversed.expand((e) => e)];
        if (verified(merged)) return merged;
      }
    }
  }
}

String timelineStatus(Snapshot s, {required bool online}) {
  final meta = s.meta;
  if (!online ||
      meta['connected'] != true ||
      meta['loadingHistory'] == true ||
      s.wire['hasNewer'] == true ||
      s.wire['readable'] == false ||
      meta['readable'] == false) {
    return '';
  }
  if (rows(meta['requests']).isNotEmpty) return '等待你的确认';
  if (!s.active ||
      meta['readOnly'] == true ||
      s.access['readOnly'] == true ||
      s.chat.readOnly ||
      s.wire['readOnly'] == true ||
      ![null, 'inProgress'].contains(meta['turnStatus'])) {
    return '';
  }
  final items = rows(s.wire['rows']), turn = s.turn;
  if (turn.isEmpty ||
      turn == 'history' ||
      items.lastOrNull?['turnId'] != turn ||
      items.any(
        (r) =>
            r['turnId'] == turn &&
            (r['role'] == 'error' ||
                ![null, false, ''].contains(r['turnError']) ||
                ![null, 'inProgress', 'active'].contains(r['turnStatus'])),
      )) {
    return '';
  }
  final activity = obj(meta['liveActivity']);
  if (activity.isEmpty && s.deep) return '执行中';
  if (activity['turnId'] != turn) return '';
  return switch (activity['phase']) {
    'thinking' => '思考中',
    'tool' => '正在执行工具',
    'output' => '正在输出',
    'running' => '执行中',
    _ => '',
  };
}

class TimelineStatus extends StatelessWidget {
  const TimelineStatus(this.label, {this.pending = false, super.key});
  final String label;
  final bool pending;
  @override
  Widget build(BuildContext context) => Visibility(
    visible: !pending,
    maintainState: true,
    maintainAnimation: true,
    maintainSize: true,
    child: Semantics(
      liveRegion: true,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(18, 12, 18, 16),
        child: Row(
          children: [
            Icon(
              switch (label) {
                '正在执行工具' => Icons.terminal,
                '正在输出' => Icons.edit_outlined,
                '等待你的确认' => Icons.pending_actions_outlined,
                _ => Icons.timelapse_rounded,
              },
              size: 17,
              color: Theme.of(context).colorScheme.primary,
            ),
            const SizedBox(width: 8),
            Flexible(
              child: Text(label, style: Theme.of(context).textTheme.labelLarge),
            ),
          ],
        ),
      ),
    ),
  );
}

class Arrival extends StatelessWidget {
  const Arrival({required this.child, required this.animate, super.key});
  final bool animate;
  final Widget child;
  @override
  Widget build(BuildContext context) {
    if (!animate || MediaQuery.disableAnimationsOf(context)) return child;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0.35, end: 1),
      duration: const Duration(milliseconds: 160),
      builder: (_, value, content) => Opacity(opacity: value, child: content),
      child: child,
    );
  }
}

List<String> _activityLabels(
  int files,
  bool fileEvent,
  int commands,
  bool running,
  int searches,
  int pages,
  int images,
) => [
  if (files > 0) '已编辑 $files 个文件' else if (fileEvent) '文件变更',
  if (commands > 0) '已运行 $commands 条命令',
  if (running) '正在运行命令',
  if (searches > 0) '已搜索网页 $searches 次',
  if (pages > 0) '已浏览网页 $pages 次',
  if (images > 0) '已查看 $images 张图像',
];

// Separate prose pages advertise aggregate counts without disclosing bodies.
// Ignore inconsistent counts. Never derive a permission from this summary.
String publicProcessLabel(Json row) {
  final stats = obj(row['processStats']);
  final total = row['processCount'];
  if (total is! int || total < 1 || stats.isEmpty) return '';
  int count(String key) {
    final n = stats[key];
    return n is int && n > 0 && n <= (key == 'files' ? 100000 : total) ? n : 0;
  }

  final commands = count('commands'),
      running = count('running'),
      searches = count('searches'),
      pages = count('pages'),
      images = count('images');
  if (commands + running + searches + pages + images > total) return '';
  return _activityLabels(
    count('files'),
    false,
    commands,
    running > 0,
    searches,
    pages,
    images,
  ).join('，');
}
