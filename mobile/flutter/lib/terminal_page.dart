import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:xterm/xterm.dart';
import 'dialogs.dart';
import 'terminal.dart';
import 'terminal_editor.dart';
import 'workbench.dart';

class TerminalPage extends StatefulWidget {
  const TerminalPage(this.w, this.binding, {super.key});
  final Workbench w;
  final String binding;
  @override
  State<TerminalPage> createState() => _TerminalPageState();
}

class _TerminalPageState extends State<TerminalPage> {
  TerminalLink? session;
  final draft = TextEditingController(), screen = TerminalController();
  late Terminal term = _newScreen();
  Timer? flush, sizing;
  bool direct = false, rendering = false, submitting = false;
  String pending = '';
  double font = 13;
  (int, int)? target;
  int revision = 0;
  TerminalEditor? editor;
  int? completing;
  PathMatches? choices;
  static const localKeys = {
    '←': '草稿光标左移',
    '→': '草稿光标右移',
    '↑': '草稿光标上移',
    '↓': '草稿光标下移',
    '退格': '草稿退格',
  };
  static const keys = {
    'Ctrl+C': '\x03',
    'Tab': '\t',
    'Enter': '\r',
    'Esc': '\x1b',
    '↑': '\x1b[A',
    '↓': '\x1b[B',
    '←': '\x1b[D',
    '→': '\x1b[C',
    '退格': '\x7f',
  };

  @override
  void initState() {
    super.initState();
    draft.addListener(() {
      revision++;
      editor?.remember(draft.value);
      if (choices != null || completing != null) {
        setState(() {
          choices = null;
          completing = null;
        });
      }
    });
    if (widget.w.connected &&
        widget.w.view?.canTerminal == true &&
        widget.w.draftKey == widget.binding) {
      session = TerminalLink(widget.w, render)..addListener(changed);
      unawaited(session!.attach());
    }
  }

  @override
  void dispose() {
    session?.dispose();
    flush?.cancel();
    sizing?.cancel();
    draft.dispose();
    screen.dispose();
    super.dispose();
  }

  Terminal _newScreen() => Terminal(
    maxLines: 3000,
    onResize: (cols, rows, _, _) {
      if (cols >= 2 && cols <= 500 && rows >= 2 && rows <= 300) {
        target = (cols, rows);
        scheduleResize();
      }
    },
    onOutput: (data) {
      // A replayed device query must never be treated as a keystroke.
      if (direct && !rendering) enqueue(data);
    },
  );

  void render(bool reset, String output) {
    rendering = true;
    try {
      if (reset) {
        screen.clearSelection();
        term = _newScreen();
        final size = target ?? session!.size;
        term.resize(size.$1, size.$2);
        setState(() {});
      }
      term.write(output);
    } finally {
      rendering = false;
    }
  }

  void changed() {
    final link = session!;
    if (!link.canDisplay) {
      menuScreen = null;
      sizing?.cancel();
      screen.clearSelection();
      term = _newScreen();
    }
    final active = link.editor;
    if (active != editor) {
      editor = active;
      draft.value = active?.value ?? TextEditingValue.empty;
      font = active?.font ?? 13;
      direct = active?.direct ?? false;
    }
    if (!link.live || link.uncertain && !link.busy) {
      choices = null;
      completing = null;
      pending = '';
      flush?.cancel();
      direct = false;
      revision++;
    }
    if (link.canInput) {
      if (pending.isNotEmpty) {
        scheduleFlush();
      } else {
        scheduleResize();
      }
    }
    setState(() {});
  }

  void scheduleResize() {
    sizing?.cancel();
    sizing = Timer(const Duration(milliseconds: 180), () {
      final size = target, link = session;
      if (link != null &&
          link.canInput &&
          size != null &&
          size != link.size &&
          pending.isEmpty) {
        link.resize(size.$1, size.$2);
      }
    });
  }

  void hint(String message) {
    if (mounted) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(message)));
    }
  }

  void enqueue(String data) {
    final link = session!;
    if (!link.live ||
        submitting ||
        link.uncertain && !link.busy ||
        data.isEmpty) {
      return;
    }
    if (data.length + pending.length > 65536) {
      pending = '';
      flush?.cancel();
      hint('输入过长，已取消尚未发送的按键');
      return;
    }
    pending += data;
    scheduleFlush();
  }

  void scheduleFlush() {
    if (flush?.isActive == true) return;
    flush = Timer(const Duration(milliseconds: 35), () {
      if (session!.canInput && pending.isNotEmpty) {
        final data = pending;
        pending = '';
        session!.send(data);
      }
    });
  }

  Future<void> submit() async {
    final link = session!, original = draft.text, rev = revision;
    if (submitting ||
        direct ||
        completing != null ||
        pending.isNotEmpty ||
        original.isEmpty ||
        !link.canInput) {
      return;
    }
    try {
      setState(() {
        submitting = true;
        choices = null;
      });
      if (original.contains(RegExp(r'[\r\n]')) &&
          !await confirm(context, '发送多行内容？', '终端可能逐行执行这些内容。', '确认发送')) {
        return;
      }
      if (!mounted || revision != rev || !link.canInput || pending.isNotEmpty) {
        return;
      }
      final data = terminalDraft(original, term.bracketedPasteMode);
      final ok = await link.send(data);
      if (mounted && ok && draft.text == original && rev == revision) {
        draft.clear();
      }
    } on StateError {
      hint('请移除控制字符，长度不能超过 65,520');
    } finally {
      if (mounted) setState(() => submitting = false);
    }
  }

  void shortcut(String key) {
    if (submitting) return;
    if (!direct) {
      if (key == 'Tab' && draft.text.isNotEmpty) {
        complete();
        return;
      }
      if (key == 'Esc' || localKeys.containsKey(key)) {
        draft.value = editTerminalDraft(
          draft.value,
          key == 'Esc' ? '清空草稿' : key,
        );
        return;
      }
    }
    if (completing != null) return;
    if (choices != null) setState(() => choices = null);
    enqueue(keys[key]!);
  }

  void applyChoice(Completion item) {
    if (!session!.canInput || direct || submitting || pending.isNotEmpty) {
      return;
    }
    final text = draft.text.replaceRange(item.start, item.end, item.insert);
    if (text.length > 65520) {
      hint('补全后内容过长');
      return;
    }
    setState(() => choices = null);
    draft.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(
        offset: item.start + item.insert.length,
      ),
    );
  }

  Future<void> complete() async {
    final link = session!, original = draft.value, rev = revision;
    if (!link.canInput ||
        direct ||
        submitting ||
        completing != null ||
        pending.isNotEmpty) {
      return;
    }
    if (!original.selection.isValid || !original.selection.isCollapsed) {
      hint('请将光标放在路径内');
      return;
    }
    bool same() =>
        mounted &&
        link.canInput &&
        !direct &&
        completing == rev &&
        rev == revision &&
        draft.value == original;
    setState(() {
      completing = rev;
      choices = null;
    });
    try {
      final matches = await link.complete(
        original.text,
        original.selection.baseOffset,
      );
      if (!same()) return;
      if (matches.items.isEmpty) {
        hint(matches.truncated ? '仅返回部分结果，没有可用路径' : '没有可补全的路径');
      } else if (!matches.truncated && matches.items.length == 1) {
        applyChoice(matches.items.single);
      } else {
        setState(() => choices = matches);
      }
    } catch (_) {
      if (same()) hint('无法补全，请检查单行路径和连接');
    } finally {
      if (mounted && completing == rev) setState(() => completing = null);
    }
  }

  Widget shortcuts(TerminalLink link) => ValueListenableBuilder(
    valueListenable: draft,
    builder: (_, value, _) => SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          for (final key in keys.keys)
            TextButton(
              onPressed:
                  submitting ||
                      !direct && !link.canInput ||
                      completing != null &&
                          !localKeys.containsKey(key) &&
                          key != 'Esc'
                  ? null
                  : () => shortcut(key),
              child: Text(
                !direct && key == 'Esc'
                    ? '清空草稿'
                    : !direct && key == 'Tab' && value.text.isNotEmpty
                    ? (completing == null ? '补全路径' : '正在补全')
                    : key,
                semanticsLabel: !direct
                    ? localKeys[key] ?? (key == 'Enter' ? '向终端发送回车' : null)
                    : null,
              ),
            ),
        ],
      ),
    ),
  );

  Widget candidates(PathMatches matches) => SingleChildScrollView(
    scrollDirection: Axis.horizontal,
    child: Row(
      children: [
        IconButton(
          tooltip: '收起候选',
          onPressed: () => setState(() => choices = null),
          icon: const Icon(Icons.close),
        ),
        Text(matches.truncated ? '仅显示部分匹配项' : '选择路径'),
        for (final item in matches.items)
          TextButton(
            onPressed: () {
              if (identical(matches.items, choices?.items)) applyChoice(item);
            },
            child: Text(item.label),
          ),
      ],
    ),
  );

  Future<void> end() async {
    final link = session!;
    final id = link.id;
    if (link.live &&
        !await confirm(
          context,
          '结束当前终端？',
          '将停止此终端内的进程。\n${link.snapshot.meta['cwd']}',
          '结束终端',
        )) {
      return;
    }
    if (!mounted || id != link.id || link.busy || pending.isNotEmpty) return;
    await link.end();
    if (mounted && link.phase == TerminalPhase.ready) {
      draft.clear();
      render(true, '');
    }
  }

  Terminal? menuScreen;

  void menu(String action) {
    final source = menuScreen;
    menuScreen = null;
    if (!mounted || session?.canDisplay != true || source != term) return;
    switch (action) {
      case 'copy':
        final selected = screen.selection;
        final text = term.buffer.getText(selected);
        if (text.trim().isNotEmpty) {
          Clipboard.setData(ClipboardData(text: text));
        }
      case 'clear':
        rendering = true;
        try {
          term.write('\x1b[2J\x1b[3J\x1b[H');
        } finally {
          rendering = false;
        }
      case 'larger':
        setState(() => editor?.font = font = (font + 1).clamp(10, 28));
      case 'smaller':
        setState(() => editor?.font = font = (font - 1).clamp(10, 28));
      case 'close':
        end();
    }
  }

  @override
  Widget build(BuildContext context) {
    final link = session;
    if (link == null) {
      return Scaffold(
        appBar: AppBar(),
        body: const Center(child: Text('请返回原会话重新打开')),
      );
    }
    final colors = Theme.of(context).colorScheme;
    final live = link.live, locked = link.uncertain && !link.busy;
    final finished = [
      TerminalPhase.ended,
      TerminalPhase.missing,
    ].contains(link.phase);
    final ready = link.phase == TerminalPhase.ready;
    final compact =
        MediaQuery.sizeOf(context).height -
            MediaQuery.viewInsetsOf(context).bottom <
        420;
    return Scaffold(
      appBar: AppBar(
        title: const Text('项目终端'),
        actions: [
          if (live && !locked)
            IconButton(
              tooltip: direct ? '切换到编写' : '切换到直接输入',
              onPressed: link.busy || submitting
                  ? null
                  : () {
                      if (pending.isNotEmpty) return;
                      FocusScope.of(context).unfocus();
                      setState(() {
                        editor?.direct = direct = !direct;
                        choices = null;
                        completing = null;
                        revision++;
                      });
                    },
              icon: Icon(
                direct ? Icons.edit_outlined : Icons.keyboard_outlined,
              ),
            ),
          if (link.canDisplay)
            PopupMenuButton<String>(
              tooltip: '终端操作',
              onOpened: () => menuScreen = term,
              onCanceled: () => menuScreen = null,
              onSelected: menu,
              itemBuilder: (_) => [
                PopupMenuItem(
                  value: 'copy',
                  child: Text(screen.selection == null ? '复制输出' : '复制选区'),
                ),
                const PopupMenuItem(value: 'larger', child: Text('放大字号')),
                const PopupMenuItem(value: 'smaller', child: Text('缩小字号')),
                const PopupMenuItem(value: 'clear', child: Text('清屏')),
                if (live || finished)
                  PopupMenuItem(
                    value: 'close',
                    enabled: !link.busy && !submitting,
                    child: Text(
                      finished ? '关闭记录' : '结束终端',
                      style: TextStyle(color: colors.error),
                    ),
                  ),
              ],
            ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            if (link.current && (!compact || !live || locked))
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
                child: Row(
                  children: [
                    Icon(
                      live ? Icons.terminal : Icons.folder_outlined,
                      color: colors.primary,
                      size: 19,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        strPath(link),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.bodyMedium,
                      ),
                    ),
                    if (live && !locked)
                      Text(
                        direct ? '直接输入' : '编写',
                        style: TextStyle(color: colors.primary),
                      ),
                  ],
                ),
              ),
            Expanded(
              child: ready && link.current
                  ? Center(
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.all(24),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.terminal_rounded,
                              size: 46,
                              color: colors.primary,
                            ),
                            const SizedBox(height: 16),
                            Text(
                              link.snapshot.chat.project,
                              style: Theme.of(context).textTheme.titleLarge,
                            ),
                            const SizedBox(height: 8),
                            const Text(
                              '在这台电脑的项目目录启动终端。\n返回对话后，终端仍会运行。',
                              textAlign: TextAlign.center,
                            ),
                            const SizedBox(height: 24),
                            FilledButton(
                              onPressed: () => link.attach(create: true),
                              child: const Text('打开项目终端'),
                            ),
                          ],
                        ),
                      ),
                    )
                  : !link.canDisplay
                  ? Center(
                      child: link.phase == TerminalPhase.checking
                          ? const CircularProgressIndicator()
                          : Icon(
                              Icons.terminal,
                              size: 46,
                              color: colors.onSurfaceVariant,
                            ),
                    )
                  : Semantics(
                      label: '终端输出',
                      child: TerminalView(
                        term,
                        key: ObjectKey(term),
                        controller: screen,
                        readOnly: !live || locked || !direct,
                        deleteDetection: true,
                        simulateScroll: false,
                        shortcuts: const {},
                        padding: const EdgeInsets.all(8),
                        alwaysShowCursor: true,
                        textStyle: TerminalStyle(fontSize: font, height: 1.28),
                      ),
                    ),
            ),
            if (!ready && (!live || locked))
              Flexible(
                fit: FlexFit.loose,
                flex: 0,
                child: SingleChildScrollView(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    child: Wrap(
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: 10,
                      children: [
                        Text(link.message),
                        if (link.phase == TerminalPhase.paused)
                          TextButton(
                            onPressed: link.attach,
                            child: const Text('核对原终端'),
                          ),
                        if (finished)
                          TextButton(onPressed: end, child: const Text('关闭记录')),
                        if (live && locked)
                          TextButton(
                            onPressed: link.acknowledge,
                            child: const Text('已核对，继续输入'),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            if (live && !locked) ...[
              TextFieldTapRegion(
                child: choices == null ? shortcuts(link) : candidates(choices!),
              ),
              if (!direct)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 8, 8),
                  child: Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: draft,
                          autocorrect: false,
                          enableSuggestions: false,
                          keyboardType: TextInputType.multiline,
                          maxLines: compact ? 1 : 3,
                          minLines: 1,
                          decoration: const InputDecoration(
                            hintText: '编写命令，回车换行',
                            border: OutlineInputBorder(),
                            isDense: true,
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: '发送到终端',
                        onPressed:
                            link.canInput && !submitting && completing == null
                            ? submit
                            : null,
                        icon: const Icon(Icons.send_rounded),
                      ),
                    ],
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }

  String strPath(TerminalLink link) => link.snapshot.meta['cwd'] as String;
}
