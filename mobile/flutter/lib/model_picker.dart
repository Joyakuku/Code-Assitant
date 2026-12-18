import 'package:flutter/material.dart';
import 'model_directory.dart';
import 'transport.dart';

Future<Json?> chooseModel(
  BuildContext context, {
  required Future<ModelDirectory> Function(bool) read,
  required bool Function() current,
  bool effortFirst = false,
}) => showModalBottomSheet<Json>(
  context: context,
  useSafeArea: true,
  isScrollControlled: true,
  showDragHandle: true,
  builder: (_) => _Picker(read, current, effortFirst),
);

class _Picker extends StatefulWidget {
  const _Picker(this.read, this.current, this.effortFirst);
  final Future<ModelDirectory> Function(bool) read;
  final bool Function() current;
  final bool effortFirst;
  @override
  State<_Picker> createState() => _PickerState();
}

class _PickerState extends State<_Picker> {
  final filter = TextEditingController();
  final scroll = ScrollController();
  ModelDirectory? directory;
  ModelOption? selected;
  String strength = '', error = '';
  bool loading = false, details = false;
  int page = 0;
  static const size = 8;
  List<ModelOption> get filtered {
    final key = filter.text.trim().toLowerCase();
    return [
      for (final row in directory?.options ?? <ModelOption>[])
        if (key.isEmpty || '${row.name} ${row.id}'.toLowerCase().contains(key))
          row,
    ];
  }

  @override
  void initState() {
    super.initState();
    details = widget.effortFirst;
    load(false);
  }

  @override
  void dispose() {
    filter.dispose();
    scroll.dispose();
    super.dispose();
  }

  void top() {
    if (scroll.hasClients) scroll.jumpTo(0);
  }

  void step(bool show) {
    FocusScope.of(context).unfocus();
    top();
    setState(() => details = show);
  }

  Future<void> load(bool refresh) async {
    if (loading) return;
    final prior = selected?.id;
    setState(() {
      loading = true;
      directory = null;
      selected = null;
      error = '';
    });
    try {
      if (!widget.current()) throw StateError('会话已变化');
      final value = await widget.read(refresh);
      if (!mounted) return;
      if (!widget.current()) throw StateError('会话已变化');
      directory = value;
      if (value.options.length <= size) filter.clear();
      selected = value.find(prior ?? value.model);
      strength =
          selected?.prefer(prior == null ? value.effort : strength) ?? '';
      details = details && selected != null;
      final index = filtered.indexWhere((m) => m == selected);
      page = index < 0 ? 0 : index ~/ size;
      top();
    } catch (_) {
      if (mounted) {
        error = widget.current() ? '无法核对模型，请刷新后重试' : '会话或草稿已变化，请重新打开';
      }
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  void choose(ModelOption row) {
    if (loading || !filtered.contains(row)) return;
    strength = row.prefer(selected == row ? strength : directory!.effort);
    selected = row;
    step(true);
  }

  void apply() {
    final row = selected, d = directory;
    if (!details ||
        loading ||
        row == null ||
        d == null ||
        !d.allows(row.id, strength)) {
      return;
    }
    if (!widget.current()) {
      setState(() {
        error = '会话或草稿已变化，请重新打开';
        directory = null;
        selected = null;
      });
      return;
    }
    Navigator.pop(context, {
      'model': row.id,
      'effort': strength,
      if (d.stamp.isNotEmpty) 'catalog': d.stamp,
    });
  }

  Widget option(String label, String note, bool picked, VoidCallback action) =>
      ListTile(
        title: Text(label),
        subtitle: note.isEmpty ? null : Text(note),
        selected: picked,
        trailing: Icon(picked ? Icons.check_circle : Icons.circle_outlined),
        onTap: action,
      );
  @override
  Widget build(BuildContext context) {
    final d = directory, row = selected, items = filtered;
    final show = details && row != null;
    final enabled = show && d != null && d.allows(row.id, strength) && !loading;
    final theme = Theme.of(context);
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SafeArea(
        top: false,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * .85,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: ListView(
                  controller: scroll,
                  shrinkWrap: true,
                  keyboardDismissBehavior:
                      ScrollViewKeyboardDismissBehavior.onDrag,
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  children: [
                    Row(
                      children: [
                        if (show)
                          IconButton(
                            tooltip: '返回模型列表',
                            onPressed: () => step(false),
                            icon: const Icon(Icons.arrow_back),
                          ),
                        Expanded(
                          child: Text(
                            show ? '思考强度' : '选择模型',
                            style: theme.textTheme.titleLarge,
                          ),
                        ),
                        IconButton(
                          tooltip: '关闭选择器',
                          onPressed: () => Navigator.pop(context),
                          icon: const Icon(Icons.close),
                        ),
                      ],
                    ),
                    if (loading) ...[
                      const Text('正在核对模型'),
                      const LinearProgressIndicator(),
                    ],
                    if (error.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 16),
                        child: Semantics(liveRegion: true, child: Text(error)),
                      ),
                    if (d != null && show) ...[
                      ListTile(
                        title: Text(row.name),
                        subtitle: row.id == row.name ? null : Text(row.id),
                        onTap: () => step(false),
                      ),
                      if (row.efforts.isEmpty)
                        const ListTile(title: Text('思考强度由原客户端决定')),
                      for (final e in row.efforts)
                        option(
                          effortLabels[e] ?? e,
                          effortLabels.containsKey(e) ? e : '',
                          strength == e,
                          () => setState(() => strength = e),
                        ),
                    ] else if (d != null) ...[
                      if (d.options.length > size)
                        TextField(
                          controller: filter,
                          decoration: InputDecoration(
                            hintText: '搜索模型名称或编号',
                            prefixIcon: const Icon(Icons.search),
                            suffixIcon: filter.text.isEmpty
                                ? null
                                : IconButton(
                                    tooltip: '清空搜索',
                                    icon: const Icon(Icons.clear),
                                    onPressed: () {
                                      filter.clear();
                                      setState(() => page = 0);
                                    },
                                  ),
                          ),
                          onChanged: (_) => setState(() => page = 0),
                        ),
                      if (items.isEmpty)
                        ListTile(
                          title: Text(
                            d.options.isEmpty ? '当前接入没有提供可用模型' : '没有匹配的模型',
                          ),
                        ),
                      for (final m in items.skip(page * size).take(size))
                        option(
                          m.name,
                          m.name == m.id ? '' : m.id,
                          m == row,
                          () => choose(m),
                        ),
                    ],
                  ],
                ),
              ),
              const Divider(height: 1),
              Row(
                children: [
                  IconButton(
                    tooltip: '刷新模型目录',
                    onPressed: loading ? null : () => load(true),
                    icon: const Icon(Icons.refresh),
                  ),
                  const Spacer(),
                  if (show)
                    FilledButton(
                      onPressed: enabled ? apply : null,
                      child: const Text('应用'),
                    )
                  else if (items.length > size) ...[
                    IconButton(
                      tooltip: '上一页',
                      onPressed: page == 0
                          ? null
                          : () {
                              top();
                              setState(() => page--);
                            },
                      icon: const Icon(Icons.chevron_left),
                    ),
                    Flexible(
                      child: Text(
                        '${page + 1} / ${(items.length + size - 1) ~/ size}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    IconButton(
                      tooltip: '下一页',
                      onPressed: (page + 1) * size >= items.length
                          ? null
                          : () {
                              top();
                              setState(() => page++);
                            },
                      icon: const Icon(Icons.chevron_right),
                    ),
                  ],
                  const SizedBox(width: 16),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
