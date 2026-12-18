import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'reading.dart';
import 'transport.dart';

enum ActivityPart { input, output, body }

/// The gateway counts Unicode code points. A command and its output can
/// occupy different pages, including either half of the two LF separator.
class ActivityText {
  ActivityText(this.row, {this.shown});
  final Json row;
  final Json? shown;
  dynamic get length => row['activityInputLength'];
  dynamic get offset => row['activityOutputOffset'];
  bool get split =>
      length is int &&
      offset is int &&
      length >= 0 &&
      (offset == length || offset == length + 2);

  Map<ActivityPart, String> get choices => {
    if (row['role'] == 'activity' && !isProcess(row)) ...{
      if (!split) ActivityPart.body: '完整内容',
      if (split && length > 0)
        ActivityPart.input: row['kind'] == 'commandExecution' ? '命令' : '输入',
      if (split && (length == 0 || offset > length)) ActivityPart.output: '输出',
    },
  };

  String select(String text, ActivityPart part) {
    if (!choices.containsKey(part) || text.isEmpty || text.length > 524288) {
      throw StateError('内容不可用');
    }
    if (part == ActivityPart.body) return text;
    final runes = text.runes;
    final end = length as int, start = offset as int;
    if (start > runes.length ||
        start != end &&
            String.fromCharCodes(runes.skip(end).take(2)) != '\n\n' ||
        start == end && end > 0 && end != runes.length) {
      throw StateError('输入与输出边界不匹配');
    }
    final result = String.fromCharCodes(
      part == ActivityPart.input ? runes.take(end) : runes.skip(start),
    );
    if (result.isEmpty) throw StateError('内容为空');
    return result;
  }

  Future<String> read(
    Reading reading,
    ActivityPart part,
    bool Function() active,
  ) async {
    void check() {
      if (!active() ||
          !reading.current ||
          !choices.containsKey(part) ||
          reading.root['turnId'] != null &&
              reading.root['turnId'] != row['turnId']) {
        throw StateError('过程已变化');
      }
    }

    check();
    if (row['truncated'] != true && shown == null) {
      return select(str(row['text']), part);
    }
    final buffer = StringBuffer();
    int? total;
    int start = 0;
    await reading.verifySource();
    for (var i = 0; i < 32; i++) {
      check();
      final page = await reading.body(row, start, total);
      check();
      total = page['bodyLength'];
      final text = str(page['text']);
      if (total! > 524288 ||
          buffer.length + text.length > 524288 ||
          page['truncated'] == true ||
          page['turnId'] != null && page['turnId'] != row['turnId'] ||
          page['activityInputLength'] != length ||
          page['activityOutputOffset'] != offset ||
          i == 0 &&
              shown != null &&
              ![
                'key',
                'version',
                'offset',
                'next',
                'text',
                'bodyLength',
                'activityInputLength',
                'activityOutputOffset',
              ].every((key) => page[key] == shown![key])) {
        throw StateError('过程正文已变化或过长');
      }
      buffer.write(text);
      if (page['next'] == null) {
        final result = select(buffer.toString(), part);
        await reading.verifySource();
        check();
        return result;
      }
      start = page['next'];
    }
    throw StateError('内容超过复制上限');
  }
}

class ActivityCopy extends StatefulWidget {
  const ActivityCopy(
    this.reading,
    this.row, {
    super.key,
    this.shown,
    this.disabled = false,
  });
  final Reading reading;
  final Json row;
  final Json? shown;
  final bool disabled;
  @override
  State<ActivityCopy> createState() => _ActivityCopyState();
}

class _ActivityCopyState extends State<ActivityCopy> {
  int generation = 0;
  String? busy;
  Timer? timer;
  void cancel() {
    generation++;
    timer?.cancel();
    busy = null;
  }

  @override
  void didUpdateWidget(ActivityCopy oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.disabled ||
        widget.row != oldWidget.row ||
        widget.reading != oldWidget.reading) {
      cancel();
    }
  }

  @override
  void dispose() {
    cancel();
    super.dispose();
  }

  void notice(String text) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> copy(
    ActivityText source,
    ActivityPart part,
    String label,
  ) async {
    if (busy != null || widget.disabled) return;
    final id = ++generation, route = ModalRoute.of(context);
    bool active() =>
        mounted &&
        generation == id &&
        widget.reading.current &&
        route?.isCurrent == true;
    setState(() => busy = label);
    timer = Timer(const Duration(seconds: 30), () {
      if (!mounted || id != generation) return;
      if (active()) notice('读取超时，可继续分段阅读');
      setState(cancel);
    });
    try {
      final result = await source.read(widget.reading, part, active);
      if (!active()) return;
      timer?.cancel();
      await Clipboard.setData(ClipboardData(text: result));
      if (active()) notice('已复制$label');
    } catch (_) {
      if (active()) notice('复制失败，请核对内容或继续分段阅读');
    } finally {
      if (mounted && id == generation) setState(cancel);
    }
  }

  @override
  Widget build(BuildContext context) {
    final source = ActivityText(widget.row, shown: widget.shown);
    return Wrap(
      children: [
        if (busy != null)
          TextButton.icon(
            onPressed: () => setState(cancel),
            icon: const Icon(Icons.close),
            label: Text('取消读取$busy'),
          )
        else
          for (final action in source.choices.entries)
            TextButton.icon(
              onPressed: widget.disabled
                  ? null
                  : () => copy(source, action.key, action.value),
              icon: const Icon(Icons.copy_rounded, size: 16),
              label: Text('复制${action.value}'),
            ),
      ],
    );
  }
}
