import 'dart:collection';
import 'dart:developer' show Timeline;
import 'dart:ui' show FrameTiming, FramePhase;
import 'package:flutter/widgets.dart';

enum Surface {
  drawer('会话栏'),
  workspace('工作区'),
  search('搜索对话内容'),
  settings('设置'),
  chat('切换会话'),
  project('目录与文件'),
  git('Git'),
  create('新建对话'),
  models('模型');

  const Surface(this.label);
  final String label;
}

class Visit {
  Visit(this.target, this.first, this.start, this.hz);
  final Surface target;
  final bool first;
  final int start;
  final double hz;
  int? feedback, ready, local, sync;
  int end = 0;
  final frames = <({int build, int raster})>[];

  void synced() => sync = Timeline.now - start;
  void restored() => local = Timeline.now - start - (sync ?? 0);
  void content() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      ready ??= Timeline.now - start;
    });
  }
}

/// One bounded, monotonic sampling window per interaction. Engine timings may
/// arrive in batches after the next page has opened.
class UiTiming {
  final visits = Queue<Visit>();
  final _seen = <Surface>{};
  bool _enabled = false;
  bool get enabled => _enabled;
  void enable(bool value) {
    if (value == _enabled) return;
    _enabled = value;
    if (value) {
      WidgetsBinding.instance.addTimingsCallback(record);
    } else {
      WidgetsBinding.instance.removeTimingsCallback(record);
      clear();
    }
  }

  void clear() {
    visits.clear();
    _seen.clear();
  }

  Visit? start(Surface target, {bool waiting = false}) {
    if (!_enabled) return null;
    final fps = WidgetsBinding
        .instance
        .platformDispatcher
        .views
        .first
        .display
        .refreshRate;
    final now = Timeline.now;
    if (visits.isNotEmpty) visits.last.end = now;
    final v = Visit(target, _seen.add(target), now, fps > 0 ? fps : 60);
    visits.add(v);
    if (visits.length > 96) visits.removeFirst();
    if (!waiting) v.content();
    return v;
  }

  void record(List<FrameTiming> batch) {
    if (!_enabled || visits.isEmpty) return;
    for (final frame in batch) {
      final time = frame.timestampInMicroseconds(FramePhase.buildStart);
      for (final v in visits.toList().reversed) {
        if (time < v.start) continue;
        final elapsed = time - v.start;
        if ((v.end == 0 || time < v.end) &&
            v.frames.length < 240 &&
            (elapsed <= 600000 ||
                (v.ready != null &&
                    elapsed >= v.ready! - 100000 &&
                    elapsed <= v.ready! + 200000))) {
          v.feedback ??=
              frame.timestampInMicroseconds(FramePhase.rasterFinish) - v.start;
          v.frames.add((
            build: frame.buildDuration.inMicroseconds,
            raster: frame.rasterDuration.inMicroseconds,
          ));
        }
        break;
      }
    }
  }

  static String p95(Iterable<int?> samples) {
    final values = samples.whereType<int>().toList()..sort();
    if (values.isEmpty) return '—';
    return (values[(values.length * .95).ceil() - 1] / 1000).toStringAsFixed(1);
  }

  List<String> summary() {
    final groups = <(Surface, bool, double), List<Visit>>{};
    for (final v in visits) {
      (groups[(v.target, v.first, v.hz)] ??= []).add(v);
    }
    return [
      for (final e in groups.entries.toList().reversed)
        describe(e.key, e.value),
    ];
  }

  String describe((Surface, bool, double) key, List<Visit> items) {
    final (target, first, hz) = key;
    final frames = items.expand((v) => v.frames).toList();
    final over = frames
        .where((f) => f.build > 1000000 / hz || f.raster > 1000000 / hz)
        .length;
    final ratio = frames.isEmpty
        ? '—'
        : '${(100 * over / frames.length).toStringAsFixed(1)}%';
    return '${target.label} · ${first ? "首次" : "重复"} ×${items.length} · ${hz.round()} Hz\n'
        '首帧 ${p95(items.map((v) => v.feedback))}  内容 ${p95(items.map((v) => v.ready))}\n'
        '构建 ${p95(frames.map((f) => f.build))}  绘制 ${p95(frames.map((f) => f.raster))}  超预算 $ratio（${frames.length} 帧）'
        '${target == Surface.chat ? "\n同步 ${p95(items.map((v) => v.sync))}  本地恢复 ${p95(items.map((v) => v.local))}" : ""}';
  }
}
