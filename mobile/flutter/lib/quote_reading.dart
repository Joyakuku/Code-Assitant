import 'package:flutter/material.dart';
import 'activity_copy.dart';
import 'activity_fragments.dart';
import 'answers.dart';
import 'body_reader.dart';
import 'quote_selection.dart';
import 'reading.dart';
import 'transport.dart';

bool sameQuoteRow(Json original, Json? latest) =>
    latest != null &&
    str(original['key']).isNotEmpty &&
    const [
      'key',
      'version',
      'turnId',
      'role',
      'kind',
      'phase',
      'interaction',
      'truncated',
      'text',
      'activityInputLength',
      'activityOutputOffset',
    ].every((field) => original[field] == latest[field]);

/// The menu binds to a reader, root row, optional process page and one field.
/// Never search for the selected substring in a later message.
class ReadingQuote {
  ReadingQuote(this.reading, {this.step, this.page, this.part, this.active});

  final Reading reading;
  final ProcessStepSource? step;
  final Json? page;
  final ActivityPart? part;
  final bool Function()? active;
  Json get row => step?.row ?? reading.root;
  String get sourceKey => str(row['key']);

  bool get current {
    final s = reading.liveSnapshot;
    if (s == null ||
        !reading.current ||
        reading.auxiliary != null ||
        s.wire['sourceVersion'] != reading.snapshot.wire['sourceVersion'] ||
        (step != null &&
            (!identical(step!.reading, reading) ||
                !step!.valid ||
                !step!.current)) ||
        (step == null && isProcess(reading.root)) ||
        active?.call() == false) {
      return false;
    }
    final root = reading.root;
    return sameQuoteRow(
      root,
      reading.messages.where((item) => item['key'] == root['key']).singleOrNull,
    );
  }

  Object? owner() {
    final w = reading.w;
    final side = reading.side;
    if (w.busy ||
        w.projectBusy ||
        w.pending.isNotEmpty ||
        w.onlineActionsPaused ||
        !w.recovery.compose ||
        !current ||
        (side == null
            ? w.view?.writable != true
            : side.view?.editable != true || side.actionsPaused)) {
      return null;
    }
    return (
      w.connection,
      reading.ticket,
      reading.snapshot.binding,
      reading.snapshot.wire['sourceVersion'],
      side,
      reading.root['key'],
      reading.root['version'],
      row['turnId'],
      row['key'],
      row['version'],
      page?['offset'],
      part,
    );
  }

  String _content(Json record, Json? body) {
    if (part != null) {
      if (record['role'] != 'activity' || isReasoning(record)) {
        throw StateError('执行步骤已变化');
      }
      if (part == ActivityPart.body) return str((body ?? record)['text']);
      final fragments = activityFragments(record, page: body);
      if (fragments?[part] != null) return fragments![part]!;
      throw StateError('输入或输出已变化');
    }
    if (!const ['user', 'assistant'].contains(record['role']) ||
        isReasoning(record) ||
        record['interaction'] == 'response') {
      throw StateError('正文来源不可用');
    }
    if (body != null) return str(body['text']);
    if (record['truncated'] != true) return str(record['text']);
    final saved = reading.bodies.lookup(reading.liveSnapshot!, record);
    if (saved == null || !saved.complete) throw StateError('请等待正文加载完整');
    return saved.text;
  }

  Future<String> resolve(QuoteSlice selection) async {
    final identity = owner();
    if (identity == null) throw StateError('引用来源已变化，请重新打开');
    var record = row;
    final origin = step;
    if (origin != null) {
      record = await origin.verify();
      if (!sameQuoteRow(row, record)) throw StateError('执行记录已变化');
    }
    Json? body;
    final displayed = page;
    if (displayed != null) {
      final offset = displayed['offset'], total = displayed['bodyLength'];
      if (offset is! int || total is! int) throw StateError('正文位置已变化');
      body = await reading.body(record, offset, total);
      for (final key in const [
        'key',
        'version',
        'offset',
        'bodyLength',
        'next',
        'text',
        'activityInputLength',
        'activityOutputOffset',
      ]) {
        if (body[key] != displayed[key]) throw StateError('正文已变化');
      }
      if (part != null &&
          !record.containsKey('activityInputLength') &&
          !record.containsKey('activityOutputOffset')) {
        record = {
          ...record,
          'activityInputLength': body['activityInputLength'],
          'activityOutputOffset': body['activityOutputOffset'],
        };
      }
    }
    if (identity != owner()) throw StateError('引用来源已变化，请重新打开');
    return selection.resolve(_content(record, body));
  }

  Future<void> save(QuoteSlice selection) async {
    final side = reading.side;
    if (side != null) {
      await side.quoteReading(this, selection);
    } else {
      final w = reading.w;
      final initial = w.quotes;
      final text = await resolve(selection);
      if (!identical(initial, w.quotes) || owner() == null) {
        throw StateError('草稿或来源已变化');
      }
      await quoteText(w, reading.ticket, text, source: sourceKey);
    }
  }

  Widget wrap(Widget child, String source, {String? whole}) {
    if (reading.auxiliary != null ||
        source.isEmpty ||
        isReasoning(row) ||
        row['interaction'] == 'response' ||
        part == null && !const ['assistant', 'user'].contains(row['role'])) {
      return child;
    }
    return QuoteRegion(
      source: source,
      owner: owner,
      save: save,
      whole: whole,
      child: child,
    );
  }
}
