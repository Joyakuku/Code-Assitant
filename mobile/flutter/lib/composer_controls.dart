import 'file_controls.dart';
import 'sketch_board.dart';
import 'input_choices.dart';
import 'attachments.dart';
import 'session_action.dart';
import 'session_menu.dart';
import 'workspace_drawer.dart';
import 'slash_input.dart';
import 'queue_page.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'composer.dart';
import 'composer_goal.dart';
import 'dialogs.dart';
import 'gateway.dart';
import 'transport.dart';
import 'workbench.dart';

void _notice(BuildContext context, String message) {
  if (context.mounted) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }
}

class ComposerControls {
  ComposerControls(this.w) : s = w.view!, ticket = w.generation;
  final Workbench w;
  final Snapshot s;
  final int ticket;
  bool get current =>
      w.generation == ticket && w.view?.binding == s.binding && w.connected;
  bool get valid => current && w.view?.proof == s.proof;
  Composition get choices => w.composition;

  static const sessionOps = {
    'rename': SessionAction.rename,
    'archive': SessionAction.archive,
    'delete': SessionAction.delete,
    'fork': SessionAction.fork,
  };

  Map<String, String> get commands {
    final keys = [
      if (s.supportsPlan) ...['plan', 'default'],
      if (s.supportsSkills) 'skills',
      if (s.canModel) ...['model', 'reasoning'],
      if (s.rootWriter) 'queue',
      if (s.canPermissions) 'permissions',
      if (s.canGoal || s.goal.isNotEmpty) 'goal',
      if (s.commands.contains('compact')) 'compact',
      if (s.contextUsage != null) 'context',
      'status',
      if (s.chat.entry.create && w.recovery.compose) 'new',
      if (WorkspaceTarget(w).allows(WorkspaceTool.side)) 'side',
      if (w.recovery.compose &&
          s.meta['readOnly'] != true &&
          s.access['readOnly'] != true)
        for (final item in sessionOps.entries)
          if ((item.value == SessionAction.rename || s.idle) &&
              item.value.allowed(s.chat))
            item.key,
    ];
    return {for (final key in keys) key: slashLabels[key]!};
  }

  Future<void> invoke(BuildContext context, String op, SlashInput input) async {
    bool sourceValid() =>
        valid &&
        !w.suspended &&
        !w.pickerPaused &&
        w.selected?.key == s.chat.key &&
        w.draft == input.text &&
        w.pending.isEmpty;
    if (!sourceValid() || w.busy || w.projectBusy) return;
    final issue = input.error(op, ComposerControls(w).commands.keys);
    if (issue != null) {
      _notice(context, issue);
      return;
    }
    FocusScope.of(context).unfocus();
    Future<void> consume() async {
      if (current && w.draft == input.text) await w.edit('');
    }

    final action = sessionOps[op];
    if (action != null) {
      await sessionMenu(
        context,
        w,
        s.chat,
        direct: action,
        sourceValid: sourceValid,
        onApplied: consume,
      );
      return;
    }
    switch (op) {
      case 'new':
        await newChat(context, w, sourceValid: sourceValid, onCreated: consume);
      case 'side':
        final target = WorkspaceTarget(w);
        if (target.allows(WorkspaceTool.side)) {
          target.launch(context, WorkspaceTool.side);
          await consume();
        }
      case 'model':
      case 'reasoning':
        if (await models(
          context,
          w,
          s,
          sourceValid: sourceValid,
          effortFirst: op == "reasoning",
        )) {
          await consume();
        }
      case 'goal':
      case 'skills':
      case 'compact':
        await run(
          context,
          op,
          argument: input.argument,
          commandText: input.text,
        );
      case 'plan':
      case 'default':
        if (await update(
              context,
              Composition(mode: op, selected: choices.skills),
            ) &&
            sourceValid()) {
          await w.edit(input.argument);
        }
      default:
        await run(context, op, commandText: input.text);
        await consume();
    }
  }

  Future<bool> update(BuildContext context, Composition next) async {
    if (!current) return false;
    try {
      await w.configure(s, ticket, next);
      return true;
    } catch (_) {
      if (current && context.mounted) _notice(context, '无法保存草稿选项，请刷新后再试');
      return false;
    }
  }

  Future<void> menu(BuildContext context) async {
    final upload = canUpload(s), reference = canReferenceProject(s);
    final attach =
        !s.cards.any(w.questionForms.manual) && (upload || reference);
    final plan = choices.plan(s);
    final permit = w.writePermit;
    bool available() =>
        current &&
        valid &&
        !w.onlineActionsPaused &&
        !w.busy &&
        !w.projectBusy &&
        w.pending.isEmpty &&
        !w.pickerPaused &&
        !w.suspended &&
        permit != null &&
        w.writePermit == permit;
    if (!available()) return;
    final op = await showModalBottomSheet<String>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) {
        Widget item(String key, IconData icon, [String? detail]) =>
            sheetChoice(ctx, key, icon, commands[key]!, detail: detail);
        return ActionSheet('添加附件与工具', [
          if (s.supportsPlan)
            sheetChoice(
              ctx,
              'mode',
              Icons.tune_rounded,
              plan ? '工作模式 · 计划' : '工作模式 · 默认',
            ),
          if (attach && upload)
            sheetChoice(
              ctx,
              s.deep ? 'image' : 'upload',
              Icons.attach_file_rounded,
              s.deep ? '选择图片' : '上传本机文件',
            ),
          if (attach && upload)
            sheetChoice(ctx, 'sketch', Icons.draw_outlined, '草图绘制'),
          if (attach && reference)
            sheetChoice(ctx, 'project', Icons.folder_open_outlined, '引用项目文件'),
          if (s.supportsSkills)
            item(
              'skills',
              Icons.grid_view_rounded,
              choices.skills.isEmpty
                  ? null
                  : choices.skills.map((v) => v.name).join('、'),
            ),
          if (s.rootWriter)
            sheetChoice(ctx, 'queue', Icons.forum_outlined, '消息管理'),
          if (s.writable || w.outbox.occupied)
            sheetChoice(
              ctx,
              'outbox',
              Icons.outbox_outlined,
              '本机待发',
              detail: w.outbox.damaged
                  ? '待发记录异常'
                  : w.outbox.occupied
                  ? '${w.outbox.items.length} 条 · 手动发送'
                  : null,
            ),
          if (commands.containsKey('context'))
            item('context', Icons.data_usage_rounded),
          if (s.canPermissions)
            item(
              'permissions',
              Icons.shield_outlined,
              s.deep
                  ? str(s.meta['permissionLabel'] ?? s.meta['permissionMode'])
                  : permissionNames[s.meta['permissionMode']],
            ),
          if (commands.containsKey('goal'))
            item('goal', Icons.flag_outlined, goalNames[s.goalState] ?? '尚未设置'),
          if (commands.containsKey('compact')) item('compact', Icons.compress),
          item('status', Icons.info_outline),
        ]);
      },
    );
    if (!context.mounted || !available()) return;
    if (op == 'mode') {
      final mode = await showModalBottomSheet<String>(
        context: context,
        useSafeArea: true,
        showDragHandle: true,
        builder: (ctx) => ActionSheet('工作模式', [
          for (final key in const ['default', 'plan'])
            sheetChoice(
              ctx,
              key,
              (key == 'plan') == plan
                  ? Icons.check_rounded
                  : Icons.circle_outlined,
              commands[key]!,
              detail: key == 'plan' ? '先讨论方案，确认后再执行' : null,
            ),
        ]),
      );
      if (mode != null &&
          context.mounted &&
          available() &&
          (mode == 'plan') != plan) {
        await run(context, mode);
      }
    } else if (op == 'sketch') {
      if (attach &&
          upload &&
          canUpload(w.view!) &&
          !w.view!.cards.any(w.questionForms.manual)) {
        await drawSketch(context, w, s);
      }
    } else if (op == 'upload' || op == 'image' || op == 'project') {
      if (attach && !w.view!.cards.any(w.questionForms.manual)) {
        if (op == 'upload') {
          await chooseLocalAttachment(context, w);
        } else {
          await chooseAttachment(context, w, op!);
        }
      }
    } else if (op == 'outbox') {
      await showMessageManager(
        context,
        w,
        s,
        ticket,
        section: MessageSection.local,
      );
    } else if (op != null) {
      await run(context, op);
    }
  }

  Future<void> run(
    BuildContext context,
    String op, {
    String argument = '',
    String? commandText,
  }) async {
    if (!valid || !commands.containsKey(op)) return;
    if (op != 'goal') FocusScope.of(context).unfocus();
    switch (op) {
      case 'plan':
      case 'default':
        await update(context, Composition(mode: op, selected: choices.skills));
      case 'skills':
        final next = await Navigator.push<List<Skill>>(
          context,
          MaterialPageRoute(builder: (_) => _SkillPicker(this, argument)),
        );
        if (next != null && context.mounted && current) {
          final updated = await update(
            context,
            Composition(mode: choices.mode, selected: next),
          );
          if (updated && current && commandText == w.draft) await w.edit('');
        }
      case 'queue':
        await showMessageManager(context, w, s, ticket);
      case 'permissions':
        await _permissions(context);
      case 'model':
      case 'reasoning':
        await models(context, w, s);
      case 'compact':
        await _command(context, 'compact', '', commandText);
      case 'goal':
        final starting = argument.isNotEmpty && s.commands.contains('create');
        if (starting && !supportsGoalText(w)) {
          _notice(context, goalPlainText);
          return;
        }
        final choice = await goalPanel(
          context,
          w,
          s,
          () => valid,
          argument: starting ? argument : '',
        );
        if (choice == null || !context.mounted || !valid) return;
        await _command(context, choice.action, choice.text, commandText);
      case 'context':
        await _usage(context, commandText);
      case 'status':
        await showDialog<void>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: Text(commands[op]!),
            scrollable: true,
            content: SelectableText(
              [
                s.chat.title,
                s.chat.entry.name,
                [
                  str(s.meta['model']),
                  str(s.meta['effort']),
                ].where((e) => e.isNotEmpty).join(' · '),
                if (s.supportsPlan)
                  s.meta['collaborationMode'] == 'plan' ? '计划模式' : '默认模式',
                if (permissionNames.containsKey(s.meta['permissionMode']))
                  permissionNames[s.meta['permissionMode']]!,
                str(s.meta['cwd'] ?? s.chat.row['cwd']),
                if (s.contextSummary.isNotEmpty) s.contextSummary,
              ].where((v) => v.isNotEmpty).join('\n\n'),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('关闭'),
              ),
            ],
          ),
        );
    }
  }

  Future<void> _usage(BuildContext context, String? commandText) async {
    final permit = w.writePermit;
    bool available() =>
        valid &&
        permit != null &&
        w.writePermit == permit &&
        w.view!.commands.contains('compact') &&
        w.pending.isEmpty &&
        !w.busy &&
        !w.projectBusy &&
        (commandText == null || w.draft == commandText);
    final choice = await showModalBottomSheet<String>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => ListenableBuilder(
        listenable: w,
        builder: (ctx, _) {
          final usage = current ? w.view?.contextUsage : null;
          final ratio = usage?.fraction;
          return ActionSheet(slashLabels['context']!, [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (usage == null)
                    const Text('会话已变化，请重新打开')
                  else ...[
                    if (ratio != null) ...[
                      Text('${(ratio * 100).round()}% 已用'),
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        child: LinearProgressIndicator(
                          value: ratio.clamp(0, 1),
                          borderRadius: BorderRadius.circular(4),
                        ),
                      ),
                    ],
                    SelectableText(
                      '${usage.cached ? '上次记录' : '当前对话'} · ${usage.count}',
                      style: Theme.of(ctx).textTheme.bodySmall,
                    ),
                  ],
                ],
              ),
            ),
            if (usage != null &&
                s.commands.contains('compact') &&
                current &&
                w.view!.commands.contains('compact'))
              sheetChoice(
                ctx,
                'compact',
                Icons.compress_rounded,
                commandLabels['compact']!,
                enabled: available(),
              ),
          ]);
        },
      ),
    );
    if (choice == 'compact' && context.mounted && available()) {
      await _command(context, 'compact', '', commandText);
    }
  }

  Future<void> _permissions(BuildContext context) async {
    PermissionCatalog catalog;
    try {
      catalog = await w.permissions(s, ticket);
    } catch (_) {
      if (context.mounted && current) _notice(context, '权限选项已变化，请刷新后重试');
      return;
    }
    if (!context.mounted || !valid) return;
    final preset = await showModalBottomSheet<String>(
      context: context,
      useSafeArea: true,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 0, 18, 12),
              child: Text('对话权限', style: Theme.of(ctx).textTheme.titleLarge),
            ),
            for (final option in catalog.options.entries)
              ListTile(
                title: Text(catalog.label(option.key)),
                enabled: catalog.allows(option.key),
                leading: Icon(
                  option.key == 'full-access'
                      ? Icons.warning_amber
                      : Icons.shield_outlined,
                ),
                trailing: option.key == catalog.current
                    ? const Icon(Icons.check)
                    : null,
                subtitle: Text(
                  option.value.isNotEmpty
                      ? option.value
                      : s.deep
                      ? option.key
                      : switch (option.key) {
                          'ask' => '需要批准时由你确认',
                          'auto-review' => '由自动审查机制判断申请',
                          _ => '允许不经逐次确认访问文件和网络',
                        },
                ),
                onTap: () => Navigator.pop(ctx, option.key),
              ),
          ],
        ),
      ),
    );
    if (preset == null ||
        !valid ||
        !context.mounted ||
        !catalog.allows(preset)) {
      return;
    }
    final full = !s.deep && preset == 'full-access';
    if (!await confirm(
      context,
      '切换为${catalog.label(preset)}？',
      '对话「${s.chat.title}」\n${s.deep
          ? 'DeepSeek 原生权限方案（$preset）可能改变命令、文件和网络访问的审批要求。请核对后确认。'
          : full
          ? '完全访问将允许在沙箱外执行命令、修改文件并访问网络，操作可能无需再次批准。仅在信任当前任务时开启。'
          : '仅更改当前对话的权限设置。'}',
      full ? '确认完全访问' : '确认切换',
    )) {
      return;
    }
    if (valid && context.mounted) {
      await w.act(s, 'permissions', {
        'preset': preset,
        'confirmed': full || s.deep,
        if (s.deep) 'label': catalog.label(preset),
      });
    }
  }

  Future<void> _command(
    BuildContext context,
    String op, [
    String argument = '',
    String? commandText,
  ]) async {
    final permit = w.writePermit;
    if (!valid || permit == null || !s.commands.contains(op)) return;
    final title = commandLabels[op]!;
    String text = '';
    if (op == 'create' || op == 'edit') {
      if (!supportsGoalText(w)) {
        _notice(context, goalPlainText);
        return;
      }
      text = argument.trim();
      if (text.isEmpty || text.length > 4000) return;
    } else {
      final detail = switch (op) {
        'compact' => '将请求原会话压缩上下文，部分历史细节可能不再保留。',
        'cancel' => '取消后无法继续此目标。此操作不会停止已经开始的命令。',
        'pause' =>
          s.deep && s.caps['goalPauseStops'] == true
              ? '暂停目标还会停止当前任务。'
              : '暂停后不再自动推进此目标。',
        _ => '将在当前对话中继续执行目标。',
      };
      if (!await confirm(
        context,
        '$title？',
        '${s.chat.title}\n$detail',
        title,
      )) {
        return;
      }
    }
    if (!context.mounted) return;
    if (!valid ||
        w.writePermit != permit ||
        w.pending.isNotEmpty ||
        w.suspended ||
        w.pickerPaused ||
        w.onlineActionsPaused ||
        w.busy ||
        w.projectBusy ||
        commandText != null && commandText != w.draft ||
        !w.view!.commands.contains(op)) {
      _notice(context, op == 'compact' ? '压缩条件已变化，请重新打开' : '目标或会话已变化，请重新打开');
      return;
    }
    final done = await w.act(s, 'composer-action', {
      'action': op,
      'objective': text,
    });
    if (done && current && commandText == w.draft) await w.edit('');
  }
}

class _SkillPicker extends StatefulWidget {
  const _SkillPicker(this.controls, this.query);
  final ComposerControls controls;
  final String query;
  @override
  State<_SkillPicker> createState() => _SkillPickerState();
}

class _SkillPickerState extends State<_SkillPicker> {
  late final search = TextEditingController(text: widget.query);
  late final chosen = {
    for (final skill in widget.controls.choices.skills) skill.id: skill,
  };
  Timer? debounce;
  int request = 0;
  SkillPage? page;
  bool loading = true;
  @override
  void initState() {
    super.initState();
    load();
  }

  @override
  void dispose() {
    debounce?.cancel();
    search.dispose();
    super.dispose();
  }

  Future<void> load({int offset = 0, bool reload = false}) async {
    debounce?.cancel();
    final token = ++request, c = widget.controls;
    setState(() => loading = true);
    SkillPage? value;
    try {
      value = await c.w.skills(
        c.s,
        c.ticket,
        chosen.keys.toList(),
        query: search.text,
        offset: offset,
        reload: reload,
      );
    } catch (_) {}
    if (!mounted || token != request) return;
    setState(() {
      page = value;
      loading = false;
      if (value != null && !value.cached) {
        for (final skill in value.selected) {
          chosen[skill.id] = skill;
        }
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final p = page, c = widget.controls;
    return ListenableBuilder(
      listenable: c.w,
      builder: (context, _) {
        final valid = c.current && c.w.view!.supportsSkills;
        return Scaffold(
          appBar: AppBar(
            title: Text('技能 · ${chosen.length}/8'),
            actions: [
              IconButton(
                tooltip: '刷新技能',
                onPressed: valid && !loading ? () => load(reload: true) : null,
                icon: const Icon(Icons.refresh),
              ),
              TextButton(
                onPressed: valid && !loading
                    ? () => Navigator.pop(context, chosen.values.toList())
                    : null,
                child: const Text('完成'),
              ),
            ],
          ),
          body: !valid
              ? const Center(child: Text('会话已变化，请返回聊天'))
              : SafeArea(
                  child: Column(
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                        child: TextField(
                          controller: search,
                          maxLength: 200,
                          textInputAction: TextInputAction.search,
                          decoration: const InputDecoration(
                            prefixIcon: Icon(Icons.search),
                            hintText: '搜索技能',
                            counterText: '',
                            filled: true,
                            border: OutlineInputBorder(
                              borderSide: BorderSide.none,
                            ),
                          ),
                          onSubmitted: (_) => load(),
                          onChanged: (_) {
                            request++;
                            debounce?.cancel();
                            setState(() => loading = true);
                            debounce = Timer(
                              const Duration(milliseconds: 300),
                              load,
                            );
                          },
                        ),
                      ),
                      if (chosen.isNotEmpty)
                        SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          padding: const EdgeInsets.symmetric(horizontal: 16),
                          child: Row(
                            children: [
                              for (final skill in chosen.values)
                                Padding(
                                  padding: const EdgeInsets.only(right: 6),
                                  child: InputChip(
                                    label: Text(skill.name),
                                    onDeleted: loading
                                        ? null
                                        : () => setState(
                                            () => chosen.remove(skill.id),
                                          ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      Expanded(
                        child: loading
                            ? const Center(child: CircularProgressIndicator())
                            : p == null
                            ? Center(
                                child: TextButton(
                                  onPressed: () => load(),
                                  child: const Text('目录不可用，点按重试'),
                                ),
                              )
                            : ListView(
                                key: ValueKey(request),
                                children: [
                                  if (p.cached)
                                    const ListTile(
                                      title: Text('当前是缓存目录，请刷新后选择'),
                                    ),
                                  if (p.total == 0)
                                    const ListTile(title: Text('没有匹配的技能')),
                                  for (final skill in p.items)
                                    CheckboxListTile(
                                      title: Text(skill.name),
                                      subtitle: skill.description.isEmpty
                                          ? null
                                          : Text(
                                              skill.description,
                                              maxLines: 3,
                                              overflow: TextOverflow.ellipsis,
                                            ),
                                      value: chosen.containsKey(skill.id),
                                      onChanged:
                                          p.cached ||
                                              chosen.length >= 8 &&
                                                  !chosen.containsKey(skill.id)
                                          ? null
                                          : (v) => setState(() {
                                              if (v == true) {
                                                chosen[skill.id] = skill;
                                              } else {
                                                chosen.remove(skill.id);
                                              }
                                            }),
                                    ),
                                  if (p.total > 20)
                                    Wrap(
                                      alignment: WrapAlignment.spaceEvenly,
                                      crossAxisAlignment:
                                          WrapCrossAlignment.center,
                                      children: [
                                        TextButton(
                                          onPressed: p.offset > 0
                                              ? () =>
                                                    load(offset: p.offset - 20)
                                              : null,
                                          child: const Text('上一页'),
                                        ),
                                        Text(
                                          '${p.offset ~/ 20 + 1} / ${(p.total / 20).ceil()}',
                                        ),
                                        TextButton(
                                          onPressed: p.offset + 20 < p.total
                                              ? () =>
                                                    load(offset: p.offset + 20)
                                              : null,
                                          child: const Text('下一页'),
                                        ),
                                      ],
                                    ),
                                ],
                              ),
                      ),
                    ],
                  ),
                ),
        );
      },
    );
  }
}

class DraftOptions extends StatelessWidget {
  const DraftOptions(this.controls, this.locked, {super.key});
  final ComposerControls controls;
  final bool locked;
  @override
  Widget build(BuildContext context) {
    final s = controls.s, chosen = controls.choices;
    Widget chip(
      String name,
      IconData icon,
      Composition next, {
      bool valid = true,
    }) => Padding(
      padding: const EdgeInsets.only(right: 6),
      child: InputChip(
        avatar: Icon(icon, size: 17),
        label: Text(valid ? name : '不可用 · $name'),
        deleteButtonTooltipMessage: '移除$name',
        onDeleted: locked ? null : () => controls.update(context, next),
      ),
    );
    return Align(
      alignment: Alignment.centerLeft,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            if (chosen.plan(s))
              chip(
                '计划模式',
                Icons.checklist,
                Composition(mode: 'default', selected: chosen.skills),
                valid: s.supportsPlan,
              ),
            for (final skill in chosen.skills)
              chip(
                skill.name,
                Icons.auto_awesome_outlined,
                Composition(
                  mode: chosen.mode,
                  selected: chosen.skills.where((e) => e.id != skill.id),
                ),
                valid: s.supportsSkills,
              ),
          ],
        ),
      ),
    );
  }
}

Future<void> reviewPlan(
  BuildContext context,
  Workbench w,
  Snapshot snapshot,
  Json card,
) async {
  final original = str(obj(card['params'])['planContent']),
      ticket = w.generation;
  var plan = original, feedback = '';
  final response = await showDialog<Json>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, change) => AlertDialog(
        title: const Text('计划已就绪'),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextFormField(
              initialValue: original,
              minLines: 4,
              maxLines: 12,
              maxLength: 99000,
              decoration: const InputDecoration(
                labelText: '计划正文',
                border: OutlineInputBorder(),
              ),
              onChanged: (v) => change(() => plan = v),
            ),
            TextField(
              minLines: 1,
              maxLines: 4,
              maxLength: 20000,
              decoration: const InputDecoration(
                labelText: '修改意见',
                hintText: '让 Codex 重新规划',
              ),
              onChanged: (v) => change(() => feedback = v),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('稍后'),
          ),
          if (feedback.trim().isNotEmpty)
            FilledButton(
              onPressed: plan != original
                  ? null
                  : () => Navigator.pop(ctx, {
                      'action': 'revise',
                      'text': feedback.trim(),
                    }),
              child: const Text('提交修改意见'),
            )
          else
            FilledButton(
              onPressed: plan.trim().isEmpty
                  ? null
                  : () => Navigator.pop(ctx, {
                      'action': 'implement',
                      if (plan != original) 'planContent': plan,
                    }),
              child: Text(plan == original ? '执行计划' : '执行编辑后的计划'),
            ),
          if (plan != original && feedback.trim().isNotEmpty)
            const Text('请保留原计划并提交修改意见，或清空意见后执行编辑后的计划。'),
        ],
      ),
    ),
  );
  if (response == null ||
      !context.mounted ||
      ticket != w.generation ||
      snapshot.proof != w.view?.proof) {
    return;
  }
  if (response['action'] == 'implement' &&
      !await confirm(
        context,
        '开始执行计划？',
        '将在「${snapshot.chat.title}」中按确认的计划执行，可能修改项目文件。',
        '开始执行',
      )) {
    return;
  }
  if (context.mounted && ticket == w.generation) {
    await w.act(snapshot, 'respond', {
      'requestId': card['id'],
      'version': card['version'],
      'response': response,
    });
  }
}
