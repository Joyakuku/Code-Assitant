import 'ui_timing.dart';
import 'sketch_answer.dart';
import 'sketch_protocol.dart';
import 'question_forms.dart';
export 'question_forms.dart' show ResponseDraft;
import 'model_picker.dart';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'gateway.dart';
import 'transport.dart';
import 'workbench.dart';

Future<bool> confirm(
  BuildContext context,
  String title,
  String body,
  String action,
) async =>
    await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        scrollable: true,
        content: Text(body),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(action),
          ),
        ],
      ),
    ) ??
    false;

Future<void> renameComputer(
  BuildContext context,
  Workbench w,
  String host,
) async {
  final ticket = w.connection;
  var label = w.alias(host);
  final result = await showDialog<String>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, update) => AlertDialog(
        scrollable: true,
        title: const Text('重命名电脑'),
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(host),
            const SizedBox(height: 16),
            TextFormField(
              initialValue: label,
              autofocus: true,
              maxLength: 80,
              decoration: InputDecoration(
                labelText: '本机备注',
                helperText: '留空恢复默认名称，不会更改连接地址。',
                helperMaxLines: 3,
                errorText: Workbench.validAlias(label) ? null : '请移除控制字符',
                border: const OutlineInputBorder(),
              ),
              onChanged: (v) => update(() => label = v),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: Workbench.validAlias(label)
                ? () => Navigator.pop(ctx, label)
                : null,
            child: const Text('保存'),
          ),
        ],
      ),
    ),
  );
  if (result == null || !context.mounted || ticket != w.connection) return;
  try {
    await w.renameComputer(host, result, ticket);
  } catch (_) {
    if (context.mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('名称未保存，请重试')));
    }
  }
}

Future<void> newChat(
  BuildContext context,
  Workbench w, {
  bool Function()? sourceValid,
  Future<void> Function()? onCreated,
}) async {
  final entry = w.entry;
  if (entry == null || !entry.create) return;
  final ticket = w.generation;
  bool valid() =>
      context.mounted &&
      w.connected &&
      !w.suspended &&
      ticket == w.generation &&
      w.entry == entry &&
      sourceValid?.call() != false;
  if (!valid()) return;
  final selection = await Navigator.push<(Json, String)>(
    context,
    MaterialPageRoute(builder: (_) => CreationPage(w, entry, valid)),
  );
  if (selection == null || !valid()) return;
  await w.create(
    entry,
    selection.$1['key'],
    selection.$2,
    expected: selection.$1,
    sourceValid: valid,
    onCreated: onCreated,
  );
}

class CreationPage extends StatefulWidget {
  const CreationPage(this.w, this.entry, this.current, {super.key});
  final Workbench w;
  final Entry entry;
  final bool Function() current;
  @override
  State<CreationPage> createState() => _CreationPageState();
}

class _CreationPageState extends State<CreationPage> {
  String query = '', title = '', error = '', pending = '';
  bool loading = true;
  Json? selected;
  List<Json> choices = [];
  bool get current => mounted && widget.current();
  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    setState(() {
      loading = true;
      error = '';
      choices = [];
      selected = null;
    });
    final w = widget.w, entry = widget.entry;
    final visit = w.timing.ui.start(Surface.create, waiting: true);
    try {
      if (!current) return;
      final id = await w.creationReceipt(entry);
      if (!current) return;
      pending = id;
      if (id.isEmpty) {
        final list = await w.api.projects(entry);
        if (!current) return;
        choices = list;
        visit?.content();
      }
    } catch (_) {
      error = '暂时无法读取项目，请检查连接后刷新';
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  Future<void> acknowledge() async {
    final id = pending;
    if (!current || loading || id.isEmpty) return;
    setState(() => loading = true);
    try {
      if (!await confirm(
            context,
            '已核对会话列表？',
            '只清除本机待确认标记，不会创建、删除或重发对话。',
            '已核对',
          ) ||
          !current) {
        return;
      }
      await widget.w.acknowledgeCreation(widget.entry, id, () => current);
      if (mounted) Navigator.pop(context);
    } catch (_) {
      error = '记录已变化，请返回列表重新核对';
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final filtered = choices
        .where(
          (p) => [
            p['name'],
            p['cwd'],
          ].any((v) => str(v).toLowerCase().contains(query)),
        )
        .toList();
    final ok =
        current &&
        !loading &&
        selected != null &&
        filtered.contains(selected) &&
        title.trim().runes.length <= 120;
    return Scaffold(
      appBar: AppBar(
        title: const Text('新建对话'),
        actions: [
          if (pending.isEmpty)
            TextButton(
              onPressed: !ok
                  ? null
                  : () => Navigator.pop(context, (selected!, title.trim())),
              child: const Text('创建'),
            ),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640),
            child: ListView.builder(
              padding: const EdgeInsets.fromLTRB(18, 12, 18, 24),
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              itemCount: 1 + filtered.length,
              itemBuilder: (context, i) {
                if (i == 0) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        widget.entry.name,
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      const SizedBox(height: 16),
                      if (!current)
                        const Text('会话或草稿已变化，请返回重试')
                      else if (pending.isNotEmpty) ...[
                        const Text('上次创建的结果待确认。请先返回会话列表核对，避免重复创建。'),
                        const SizedBox(height: 12),
                        OutlinedButton(
                          onPressed: loading ? null : acknowledge,
                          child: const Text('已核对会话列表'),
                        ),
                      ] else ...[
                        TextFormField(
                          initialValue: title,
                          maxLength: 120,
                          onChanged: (v) => setState(() => title = v),
                          decoration: InputDecoration(
                            labelText: '对话标题（可选）',
                            border: const OutlineInputBorder(),
                            errorText: title.trim().runes.length > 120
                                ? '标题不能超过 120 个字符'
                                : null,
                          ),
                        ),
                        TextFormField(
                          initialValue: query,
                          onChanged: (v) => setState(() {
                            query = v.trim().toLowerCase();
                            selected = null;
                          }),
                          decoration: const InputDecoration(
                            prefixIcon: Icon(Icons.search),
                            hintText: '搜索项目或路径',
                            border: OutlineInputBorder(),
                          ),
                        ),
                        Row(
                          children: [
                            const Expanded(child: Text('选择项目')),
                            IconButton(
                              tooltip: '刷新项目',
                              onPressed: loading ? null : load,
                              icon: const Icon(Icons.refresh),
                            ),
                          ],
                        ),
                        if (!loading && error.isEmpty && filtered.isEmpty)
                          Text(
                            choices.isEmpty ? '没有可用项目，请在电脑上核对接入。' : '没有匹配的项目',
                          ),
                      ],
                      if (loading && pending.isEmpty)
                        const LinearProgressIndicator(),
                      if (error.isNotEmpty) Text(error),
                    ],
                  );
                }
                final p = filtered[i - 1],
                    chosen = selected == p,
                    path = str(p['cwd']);
                return ListTile(
                  selected: chosen,
                  selectedTileColor: Theme.of(
                    context,
                  ).colorScheme.secondaryContainer,
                  leading: Icon(
                    chosen ? Icons.check_circle : Icons.folder_outlined,
                  ),
                  title: Text(str(p['name'])),
                  subtitle: path.isEmpty || path == p['name']
                      ? null
                      : Text(path),
                  onTap: !current
                      ? null
                      : () {
                          FocusScope.of(context).unfocus();
                          setState(() => selected = p);
                        },
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

Future<bool> models(
  BuildContext context,
  Workbench w,
  Snapshot s, {
  bool Function()? sourceValid,
  bool effortFirst = false,
}) async {
  final ticket = w.generation;
  bool valid() =>
      context.mounted &&
      w.connected &&
      !w.suspended &&
      !w.pickerPaused &&
      ticket == w.generation &&
      s.proof == w.view?.proof &&
      w.view?.canModel == true &&
      sourceValid?.call() != false;
  if (!valid()) return false;
  final visit = w.timing.ui.start(Surface.models, waiting: true);
  final selected = await chooseModel(
    context,
    effortFirst: effortFirst,
    current: valid,
    read: (refresh) async {
      final data = await w.api.modelDirectory(s, refresh: refresh);
      if (valid()) {
        w.rememberModelNames(s, data);
        visit?.content();
      }
      return data;
    },
  );
  return selected != null && valid() && await w.act(s, 'settings', selected);
}

String requestLabel(Json card, {bool side = false}) {
  if (card['method'] == planMethod) return '查看计划';
  if (!side && sketchAvailable(obj(card['sketchProof']))) return '有待标注的草图';
  if (rows(card['questions']).isNotEmpty) return side ? '回答侧聊问题' : '回答问题';
  return side ? '查看侧聊审批' : '查看待审批操作';
}

Future<Json?> selectRequest(BuildContext context, List<Json> cards) async {
  if (cards.length < 2) return cards.firstOrNull;
  return showModalBottomSheet<Json>(
    context: context,
    useSafeArea: true,
    showDragHandle: true,
    builder: (ctx) => SafeArea(
      child: ListView(
        shrinkWrap: true,
        children: [
          for (final (i, card) in cards.indexed)
            ListTile(
              title: Text('${i + 1} · ${requestLabel(card)}'),
              subtitle: Text(
                requestSummary(card),
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
              ),
              onTap: () => Navigator.pop(ctx, card),
            ),
        ],
      ),
    ),
  );
}

String requestSummary(Json card) {
  final params = obj(card['params']);
  for (final value in [
    rows(card['questions']).firstOrNull?['question'],
    params['planContent'],
    params['command'],
    params['reason'],
    params['grantRoot'],
    card['tool'],
    card['method'],
    card['id'],
  ]) {
    if (str(value).trim().isNotEmpty) return str(value);
  }
  return '';
}

Future<void> respond(
  BuildContext context,
  Workbench w,
  Snapshot s,
  Json card,
) async {
  final ticket = w.generation;
  final forms = w.questionForms;
  final draft = forms.open(card);
  while (w.generation == ticket && w.view?.proof == s.proof) {
    if (!context.mounted) return;
    bool current() =>
        ticket == w.generation &&
        w.view?.proof == s.proof &&
        w.connected &&
        !w.suspended &&
        !w.pickerPaused &&
        w.recovery.compose &&
        w.pending.isEmpty &&
        !w.busy &&
        !w.projectBusy &&
        forms.owns(card, draft) &&
        forms.available(card) &&
        w.view!.cards.any((c) => jsonEncode(c) == jsonEncode(card));
    if (!current()) return;
    final response = await (obj(card['sketchProof']).isNotEmpty
        ? sketchAnswer(context, w, s, card, draft, current)
        : chooseResponse(context, s, card, draft, w, current));
    if (response == null || !context.mounted || !current()) return;
    final ok = await w.act(s, 'respond', {
      'requestId': card['id'],
      'version': card['version'],
      'response': response,
    });
    if (ok && ticket == w.generation) forms.accepted(card);
    final updated = w.view;
    if (!ok ||
        response['action'] != 'skip' ||
        updated == null ||
        updated.binding != s.binding ||
        updated.turn != s.turn ||
        ticket != w.generation) {
      return;
    }
    final next = updated.cards.where((c) => c['id'] == card['id']).singleOrNull;
    if (next == null || !draft.restore(card, next, response['questionId'])) {
      return;
    }
    forms.carry(next, draft);
    s = updated;
    card = next;
  }
}

Future<Json?> chooseResponse(
  BuildContext context,
  Snapshot s,
  Json card,
  ResponseDraft draft,
  Listenable changes,
  bool Function() current,
) async {
  final questions = rows(card['questions']);
  final params = obj(card['params']);

  final choices = draft.choices, custom = draft.custom;
  final allowed = decisionOptions(card, s.deep);
  final response = await showDialog<Json>(
    context: context,
    builder: (ctx) => ListenableBuilder(
      listenable: changes,
      builder: (ctx, _) {
        if (!current()) {
          return AlertDialog(
            title: const Text('请求已变化'),
            content: const Text('请关闭并重新查看待处理事项。'),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('关闭'),
              ),
            ],
          );
        }
        return StatefulBuilder(
          builder: (ctx, update) {
            final answers = <String, dynamic>{};
            for (final q in questions) {
              final id = str(q['id']);
              final values = <String>{
                ...?choices[id],
                if ((multipleAnswers(card, q, s.deep) ||
                        (choices[id]?.isEmpty ?? true)) &&
                    (custom[id] ?? '').trim().isNotEmpty)
                  custom[id]!.trim(),
              }.toList();
              if (id.isNotEmpty && values.isNotEmpty) {
                answers[id] = s.deep ? {'answers': values} : values;
              }
            }
            return AlertDialog(
              title: Text(questions.isEmpty ? '确认操作' : '回答问题'),
              scrollable: true,
              content: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (questions.isEmpty)
                    SelectableText(
                      const JsonEncoder.withIndent(
                        '  ',
                      ).convert(params.isEmpty ? card : params),
                    ),
                  for (final q in questions)
                    Builder(
                      builder: (context) {
                        final id = str(q['id']);
                        final many = multipleAnswers(card, q, s.deep);
                        final set = choices.putIfAbsent(id, () => {});
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              str(q['question'] ?? q['header'] ?? q['prompt']),
                            ),
                            for (final o in rows(q['options']))
                              CheckboxListTile(
                                contentPadding: EdgeInsets.zero,
                                title: Text(str(o['label'])),
                                subtitle: o['description'] == null
                                    ? null
                                    : Text(str(o['description'])),
                                value: set.contains(o['label']),
                                onChanged: (v) => update(() {
                                  if (!many) set.clear();
                                  if (v == true) {
                                    set.add(o['label']);
                                  } else {
                                    set.remove(o['label']);
                                  }
                                }),
                              ),
                            if (q['allowCustom'] != false)
                              TextFormField(
                                key: ValueKey(id),
                                initialValue: custom[id],
                                enabled: many || set.isEmpty,
                                maxLength: 20000,
                                maxLines: 4,
                                minLines: 1,
                                decoration: const InputDecoration(
                                  hintText: '输入回答',
                                ),
                                onChanged: (v) => update(() => custom[id] = v),
                              ),
                            if (card['method'] == asyncQuestionMethod)
                              TextButton.icon(
                                icon: const Icon(Icons.skip_next_outlined),
                                label: const Text('跳过此题'),
                                onPressed: () async {
                                  if (await confirm(
                                        ctx,
                                        '跳过此题？',
                                        '此题将从待回答列表移除，其他回答不会一起提交。',
                                        '确认跳过',
                                      ) &&
                                      ctx.mounted) {
                                    Navigator.pop(ctx, {
                                      'action': 'skip',
                                      'questionId': id,
                                    });
                                  }
                                },
                              ),
                            if (q != questions.last) const Divider(height: 24),
                          ],
                        );
                      },
                    ),
                ],
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: Text(questions.isEmpty ? '稍后' : '稍后回答'),
                ),
                if (questions.isEmpty)
                  for (final decision in allowed)
                    TextButton(
                      onPressed: () =>
                          Navigator.pop(ctx, {'decision': decision}),
                      child: Text(
                        decision == 'accept'
                            ? '本次允许'
                            : decision == 'cancel'
                            ? '取消操作'
                            : '拒绝',
                      ),
                    ),
                if (questions.isNotEmpty)
                  FilledButton(
                    onPressed: validReply(card, {'answers': answers}, s.deep)
                        ? () => Navigator.pop(ctx, {'answers': answers})
                        : null,
                    child: const Text('提交回答'),
                  ),
              ],
            );
          },
        );
      },
    ),
  );
  return response;
}
