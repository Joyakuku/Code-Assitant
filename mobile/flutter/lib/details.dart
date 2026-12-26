import 'reading_position.dart';
import 'history_image.dart';
import 'activity_sections.dart';
import 'process_groups.dart';
import 'reply_files.dart';
import 'turn_page.dart';
import 'turn_review.dart';
import 'answer_controls.dart';
import 'package:flutter/material.dart';
import 'conversation.dart';
import 'reading.dart';
import 'quote_reading.dart';
import 'quote_selection.dart';
import 'transport.dart';

class DetailPage extends StatefulWidget {
  const DetailPage(
    this.reading,
    this.row, {
    super.key,
    this.origin,
    this.commandDetail = false,
  });
  final bool commandDetail;
  final ProcessStepSource? origin;
  final Reading reading;
  final Json row;
  @override
  State<DetailPage> createState() => _DetailPageState();
}

class _DetailPageState extends State<DetailPage> {
  late final process = isProcess(widget.row);
  final scroll = ScrollController();
  List<Json> items = [];
  Map<ReplyFile, Json> files = {};
  bool loading = false, failed = false;
  String before = '', after = '';
  int? total;
  int? next = 0;
  bool backward = false;
  String pageBefore = '', pageAfter = '';
  Json get effectiveRow {
    if (items.isEmpty ||
        widget.row['role'] != 'activity' ||
        widget.row.containsKey('activityInputLength') ||
        widget.row.containsKey('activityOutputOffset')) {
      return widget.row;
    }
    final page = items.first;
    if (page['activityInputLength'] is! int ||
        page['activityOutputOffset'] is! int) {
      return widget.row;
    }
    return {
      ...widget.row,
      'activityInputLength': page['activityInputLength'],
      'activityOutputOffset': page['activityOutputOffset'],
    };
  }

  @override
  void initState() {
    super.initState();
    load();
  }

  @override
  void dispose() {
    scroll.dispose();
    super.dispose();
  }

  Future<void> load({bool earlier = false}) async {
    if (loading || !widget.reading.current) return;
    setState(() {
      loading = true;
      failed = false;
      backward = earlier;
    });
    try {
      final result = process
          ? await widget.reading.process(
              previous: earlier ? before : '',
              next: earlier ? '' : after,
            )
          : await widget.reading.body(widget.row, next!, total);
      if (!mounted) return;
      if (process) {
        pageBefore = earlier ? before : '';
        pageAfter = earlier ? '' : after;
        items = rows(result['rows']);
        before = str(result['previous']);
        after = str(result['next']);
        if (scroll.hasClients) scroll.jumpTo(0);
      } else {
        if (items.isNotEmpty &&
            widget.row['role'] == 'activity' &&
            [
              'activityInputLength',
              'activityOutputOffset',
            ].any((k) => result[k] != items.first[k])) {
          throw StateError('工具内容边界已变化');
        }
        total = result['bodyLength'];
        next = result['next'];
        items.add(result);
        if (next == null && widget.row == widget.reading.root) {
          if (items.any((part) => rows(part['files']).isNotEmpty) &&
              total != null &&
              total! <= 2000000) {
            for (final part in items) {
              if (rows(part['files']).isEmpty) continue;
              await prepareReferences(part, str(part['text']), grants: true);
              if (!mounted || !widget.reading.current) return;
            }
            await prepareReferences(
              widget.row,
              items.map((part) => str(part['text'])).join(),
              grants: true,
            );
            if (!mounted || !widget.reading.current) return;
          }
          files = bodyFiles(widget.reading, items);
        }
      }
    } catch (_) {
      failed = true;
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  Widget images(ProcessStepSource origin, {Json? body}) {
    final attachments = rows((body ?? origin.row)['attachments']);
    return Wrap(
      spacing: 8,
      children: [
        for (final i in Iterable<int>.generate(attachments.length))
          Builder(
            builder: (context) {
              final source = HistoryImage(
                widget.reading,
                i,
                step: origin,
                body: body,
              );
              if (source.path.isEmpty) {
                return Chip(
                  label: Text(source.name, overflow: TextOverflow.ellipsis),
                );
              }
              return ActionChip(
                label: Text(source.name, overflow: TextOverflow.ellipsis),
                avatar: const Icon(Icons.photo_outlined, size: 17),
                tooltip: '查看图片 · ${source.name}',
                onPressed: loading
                    ? null
                    : () => Navigator.push(
                        context,
                        MaterialPageRoute<void>(
                          builder: (_) => HistoryImagePage(source),
                        ),
                      ),
              );
            },
          ),
      ],
    );
  }

  Widget step(Json r) {
    final origin = ProcessStepSource(
      widget.reading,
      r,
      previous: pageBefore,
      next: pageAfter,
      active: () => mounted && items.contains(r),
    );
    final text = str(r['text']);
    return Column(
      key: PageStorageKey(('step', r['key'], r['version'])),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          str(r['title'] ?? r['toolName']).isNotEmpty
              ? str(r['title'] ?? r['toolName'])
              : switch ((r['role'], r['kind'], r['phase'])) {
                  ('assistant', _, 'commentary') => '进度',
                  ('reasoning', _, _) || (_, 'reasoning', _) => '思考摘要',
                  ('assistant', _, _) => '回复',
                  ('user', _, _) => inputAuthor(r),
                  (_, 'commandExecution', _) => '命令',
                  (_, 'webSearch', _) => '网页搜索',
                  (_, 'plan', _) => '计划',
                  _ => str(r['kind']).isEmpty ? '执行步骤' : str(r['kind']),
                },
          style: Theme.of(context).textTheme.titleMedium,
        ),
        if (planSource(r)) PlanList(r),
        if (rows(r['attachments']).isNotEmpty) images(origin),
        if (r['role'] == 'activity' && text.isNotEmpty)
          ActivitySections(widget.reading, r, origin: origin)
        else
          ReadingQuote(widget.reading, step: origin).wrap(
            SelectableText(
              text,
              contextMenuBuilder: quoteToolbar,
              style: const TextStyle(height: 1.5),
            ),
            text,
          ),
        if (r['truncated'] == true)
          TextButton(
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute<void>(
                builder: (_) => DetailPage(
                  widget.reading,
                  r,
                  origin: origin,
                  commandDetail: r['kind'] == 'commandExecution',
                ),
              ),
            ),
            child: const Text('查看步骤全文'),
          ),
        const Divider(height: 30),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.reading.w,
    builder: (context, _) {
      final valid = widget.reading.current;
      final groups = process ? groupSteps(items) : const <ProcessGroup>[];
      final count = process ? groups.length : items.length;
      return Scaffold(
        appBar: AppBar(
          title: Text(
            process
                ? '执行过程'
                : widget.commandDetail
                ? '命令详情'
                : '步骤详情',
          ),
          actions: [
            if (valid &&
                !process &&
                widget.origin == null &&
                !loading &&
                !failed &&
                items.isNotEmpty &&
                widget.row['role'] == 'assistant' &&
                widget.row['phase'] == 'final_answer' &&
                !isReasoning(widget.row) &&
                next == null)
              copyButton(context, items.map((r) => str(r['text'])).join()),
          ],
        ),
        body: SafeArea(
          child: !valid
              ? const Center(child: Text('消息已更新，请返回重新打开'))
              : Column(
                  children: [
                    if (loading) const LinearProgressIndicator(),
                    if (failed)
                      TextButton.icon(
                        onPressed: () => load(earlier: backward),
                        icon: const Icon(Icons.refresh),
                        label: const Text('读取失败，点此重试'),
                      ),
                    Expanded(
                      child: ListView.builder(
                        controller: scroll,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 10,
                        ),
                        itemCount: count + 2,
                        itemBuilder: (context, i) {
                          if (i == 0) {
                            return before.isEmpty
                                ? const SizedBox.shrink()
                                : TextButton(
                                    onPressed: loading
                                        ? null
                                        : () => load(earlier: true),
                                    child: const Text('上一页过程'),
                                  );
                          }
                          if (i > count) {
                            if (files.isNotEmpty) {
                              final reading = widget.reading;
                              return Wrap(
                                spacing: 8,
                                children: [
                                  for (final entry in files.entries)
                                    OutlinedButton.icon(
                                      onPressed: () => openReplyFile(
                                        context,
                                        reading,
                                        entry.key,
                                        body: entry.value,
                                      ),
                                      icon: Icon(
                                        entry.key.image
                                            ? Icons.image_outlined
                                            : Icons.description_outlined,
                                      ),
                                      label: Text(
                                        entry.key.name,
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                ],
                              );
                            }
                            return (process
                                    ? after.isNotEmpty
                                    : next != null && items.isNotEmpty)
                                ? TextButton(
                                    onPressed: loading ? null : load,
                                    child: Text(
                                      process
                                          ? '下一页过程'
                                          : '继续读取步骤（$next / $total）',
                                    ),
                                  )
                                : const SizedBox.shrink();
                          }
                          if (process) {
                            final group = groups[i - 1];
                            if (group.items.length == 1) {
                              return step(group.items.first);
                            }
                            return ExpansionTile(
                              key: PageStorageKey((
                                widget.reading.snapshot.chat.key,
                                group.identity,
                              )),
                              tilePadding: EdgeInsets.zero,
                              initiallyExpanded:
                                  widget.reading.w.preferences.expandGroups,
                              title: Text(group.title),
                              children: group.items.map(step).toList(),
                            );
                          }
                          final r = items[i - 1], text = str(r['text']);
                          return Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              if (i == 1 &&
                                  widget.origin != null &&
                                  rows(r['attachments']).isNotEmpty)
                                images(widget.origin!, body: r),
                              if (i == 1 &&
                                  planSource(widget.row) &&
                                  next == null &&
                                  items.length == 1)
                                PlanList(widget.row, body: r),
                              if (text.isNotEmpty)
                                if (widget.row['role'] == 'activity')
                                  ActivitySections(
                                    widget.reading,
                                    effectiveRow,
                                    reveal: widget.commandDetail,
                                    page: r,
                                    origin: widget.origin,
                                  )
                                else
                                  ReadingQuote(
                                    widget.reading,
                                    step: widget.origin,
                                    page: r,
                                  ).wrap(
                                    SelectableText(
                                      text,
                                      contextMenuBuilder: quoteToolbar,
                                      style: TextStyle(
                                        fontSize: widget
                                            .reading
                                            .w
                                            .preferences
                                            .fontSize
                                            .toDouble(),
                                        height: 1.55,
                                      ),
                                    ),
                                    text,
                                  ),
                            ],
                          );
                        },
                      ),
                    ),
                  ],
                ),
        ),
      );
    },
  );
}
