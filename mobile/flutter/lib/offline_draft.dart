import 'dart:async';
import 'package:flutter/material.dart';
import 'dialogs.dart';
import 'offline.dart';
import 'draft_cursor.dart';
import 'draft_quotes.dart';
import 'quote_bar.dart';
import 'outbox_page.dart';
import 'outbox.dart';
import 'workbench.dart';

class OfflineDraftPage extends StatefulWidget {
  const OfflineDraftPage(
    this.shelf,
    this.entry,
    this.w,
    this.ticket, {
    this.fontSize,
    this.embedded = false,
    this.onReady,
    this.loadingHeight = 0,
    super.key,
  });
  final OfflineShelf shelf;
  final OfflineEntry entry;
  final Workbench w;
  final int? fontSize;
  final bool embedded;
  final VoidCallback? onReady;
  final double loadingHeight;
  final int ticket;
  @override
  State<OfflineDraftPage> createState() => OfflineDraftState();
}

class OfflineDraftState extends State<OfflineDraftPage>
    with WidgetsBindingObserver {
  final text = TextEditingController();
  LocalDraft? draft;
  OfflineEdit? edit;
  Timer? timer;
  bool staging = false, recovered = false, held = false;
  int change = 0, visit = 0;
  bool active(int token) => token == visit && disconnected && !held;
  bool get tooLong => text.text.length > 100000;
  bool saving = false;
  String error = '';
  bool get current =>
      mounted &&
      widget.w.connection == widget.ticket &&
      (widget.shelf.retained
          ? widget.shelf.unlocked
          : widget.w.computers.contains(widget.shelf.host));
  bool get disconnected =>
      current &&
      !widget.w.connected &&
      !widget.w.removingComputer &&
      widget.w.phase.isEmpty;
  bool get dirty => draft != null && draft!.text != text.text;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    text.addListener(changed);
    load();
  }

  @override
  void dispose() {
    timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    text.dispose();
    super.dispose();
  }

  void changed() {
    if (edit == null ||
        saving ||
        held ||
        !disconnected ||
        draft!.locked ||
        error.isNotEmpty) {
      return;
    }
    if (!dirty && !staging && !edit!.hasCheckpoint) return;
    timer?.cancel();
    change++;
    recovered = false;
    staging = !tooLong;
    if (staging) {
      if (!dirty) {
        unawaited(flush());
      } else {
        timer = Timer(const Duration(milliseconds: 180), flush);
      }
    }
    // Selection changes can occur during layout. Text changes already
    // request a rebuild through the field's onChanged callback.
  }

  Future<bool> flush({bool discard = false}) async {
    timer?.cancel();
    final editor = edit;
    if (editor == null || !disconnected || (!discard && tooLong)) return false;
    final ticket = ++change;
    var ok = false;
    try {
      final next = discard
          ? DraftCursor.value(draft!.text, draft!.cursor)
          : text.value;
      ok = await editor.stage(next, disconnected: () => disconnected);
    } catch (_) {
      ok = false;
    }
    if (current && ticket == change && !saving) {
      setState(() {
        staging = false;
        if (!ok) error = '暂存未确认。请复制正文后重新打开核对。';
      });
    }
    return ok;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive &&
        disconnected &&
        !saving &&
        staging &&
        edit != null) {
      unawaited(flush());
    }
    if (state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused) {
      visit++;
    }
    if (widget.shelf.retained) {
      if (state == AppLifecycleState.hidden ||
          state == AppLifecycleState.paused) {
        timer?.cancel();
        held = true;
        // A popped route may still be mounted until the next frame.
        // Remove the text synchronously, even while rendering is suspended.
        edit = null;
        draft = null;
        text.clear();
      }
      return;
    }
    if (widget.w.connected) return;
    if (state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused) {
      if (!held && current) {
        if (staging && !saving && edit != null) unawaited(flush());
        setState(() => held = true);
      }
    } else if (state == AppLifecycleState.resumed && held && current) {
      recheck();
    }
  }

  Future<void> recheck() async {
    final ticket = ++change;
    try {
      final editor = edit;
      if (editor != null && !await editor.settle()) throw StateError('暂存未确认');
      final fresh = await widget.shelf.beginEdit(
        widget.entry,
        disconnected: () => disconnected,
      );
      if (!mounted ||
          !current ||
          change != ticket ||
          WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
        return;
      }
      if (editor != null && !editor.matches(fresh)) throw StateError('记录已变化');
      setState(() {
        held = false;
        staging = false;
      });
    } catch (_) {
      if (mounted && current && change == ticket) {
        setState(() {
          held = false;
          edit = null;
          draft = null;
          text.clear();
          error = '离线记录已变化或无法核验，请返回重新打开。';
        });
      }
    }
  }

  // A quote or the full editor must not race an inline checkpoint.
  Future<bool> releaseEditor() async {
    if (!current || held || saving || tooLong || (error.isNotEmpty && dirty)) {
      return false;
    }
    if (!dirty && !staging) return true;
    final initial = text.value;
    final ok = await flush();
    return ok && current && !saving && !held && text.value == initial;
  }

  Future<void> load() async {
    try {
      final session = disconnected
          ? await widget.shelf.beginEdit(
              widget.entry,
              disconnected: () => disconnected,
            )
          : null;
      final data = session?.original ?? await widget.shelf.draft(widget.entry);
      if (!current) return;
      setState(() {
        edit = null;
        draft = data;
        text.value =
            session?.restored ?? DraftCursor.value(data.text, data.cursor);
        recovered = session?.restored != null;
        edit = session;
      });
      widget.onReady?.call();
    } catch (_) {
      if (current) setState(() => error = '无法核对原会话，请返回重新打开');
    }
  }

  Future<void> mail([LocalMessage? item, String? body]) async {
    final token = visit;
    final original = draft;
    final editor = edit;
    if (!active(token) ||
        saving ||
        original == null ||
        original.locked ||
        editor == null ||
        error.isNotEmpty ||
        (item != null && dirty)) {
      return;
    }
    setState(() => saving = true);
    try {
      if (!await flush()) {
        if (active(token)) error = '暂存未确认，请先复制正文并重新打开核对。';
        return;
      }
      if (!active(token)) return;
      final next = await widget.shelf.changeMail(
        original,
        item == null ? text.text : body,
        item: item,
        edit: editor,
        disconnected: () => active(token),
      );
      if (!active(token)) return;
      if (next.entry.draftOnly && !next.occupied && !dirty && mounted) {
        Navigator.pop(context);
        return;
      }
      final session = await widget.shelf.beginEdit(
        next.entry,
        disconnected: () => active(token),
      );
      if (!active(token)) return;
      draft = session.original;
      edit = session;
      text.value = DraftCursor.value(draft!.text, draft!.cursor);
      recovered = false;
    } catch (_) {
      if (active(token)) error = '本机待发保存未确认，请重新打开核对。';
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  Future<void> removeQuote(DraftQuote quote) async {
    final token = visit;
    final session = edit;
    if (session == null ||
        !active(token) ||
        saving ||
        error.isNotEmpty ||
        tooLong) {
      return;
    }
    if (!await confirm(context, '移除这段引用？', '会立即更新本机引用，草稿正文和待发内容保留。', '移除引用')) {
      return;
    }
    if (!active(token) || saving || session != edit) return;
    setState(() => saving = true);
    try {
      if (!await flush() || !active(token)) throw StateError('暂存未确认');
      await widget.shelf.removeQuote(
        session,
        quote,
        disconnected: () => active(token),
      );
      if (!active(token)) return;
      if (widget.entry.draftOnly &&
          !session.original.box.occupied &&
          session.original.text.isEmpty &&
          session.original.extras.length == 1 &&
          session.original.quotes.items.length == 1 &&
          mounted) {
        Navigator.pop(context);
        return;
      }
      final fresh = await widget.shelf.beginEdit(
        widget.entry,
        disconnected: () => active(token),
      );
      if (!active(token)) return;
      draft = fresh.original;
      edit = fresh;
      staging = false;
    } catch (_) {
      if (active(token)) error = '移除未确认，请先复制正文，重新打开后核对引用。';
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  Future<void> clearText() async {
    final token = visit;
    final value = text.text;
    if (value.isEmpty ||
        !active(token) ||
        saving ||
        !await confirm(context, '清除草稿正文？', '仅清除当前正文，保留技能、附件和引用。', '清除正文') ||
        !active(token) ||
        saving ||
        text.text != value) {
      return;
    }
    setState(text.clear);
    if (dirty) {
      await save(confirmedClear: true);
    } else if (edit != null) {
      await flush(discard: true);
    }
  }

  Future<void> save({bool confirmedClear = false}) async {
    final token = visit;
    final original = draft;
    final editor = edit;
    if (!active(token) ||
        saving ||
        !dirty ||
        original == null ||
        original.locked ||
        editor == null ||
        error.isNotEmpty ||
        tooLong) {
      return;
    }
    final value = text.value;
    if (value.text.isEmpty &&
        !confirmedClear &&
        !await confirm(context, '清除草稿正文？', '仍会保留技能、附件和引用。', '清除正文')) {
      return;
    }
    if (!active(token) ||
        saving ||
        original != draft ||
        value.text != text.text) {
      return;
    }
    setState(() => saving = true);
    try {
      if (!await flush()) {
        if (active(token)) error = '暂存未确认，请先复制正文并重新打开核对。';
        return;
      }
      if (!active(token)) return;
      await widget.shelf.saveDraft(
        original,
        value.text,
        selection: value.selection,
        edit: editor,
        disconnected: () => active(token),
      );
      if (!active(token) ||
          !mounted ||
          ModalRoute.of(context)?.isCurrent != true) {
        return;
      }
      if (widget.embedded) {
        await load();
        if (!mounted || !active(token)) return;
      } else {
        Navigator.pop(context);
      }
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('草稿已保存到本机')));
    } catch (_) {
      if (active(token)) error = '保存未确认，草稿或身份可能已变化。请先复制正文，再重新打开核对。';
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.w,
    builder: (context, _) {
      if (widget.embedded && (!current || held)) {
        return const Icon(Icons.lock_outline);
      }
      if (held) {
        return const Scaffold(body: Center(child: Icon(Icons.lock_outline)));
      }
      if (!current) {
        return Scaffold(
          appBar: AppBar(),
          body: const Center(child: Text('电脑或登录身份已变化')),
        );
      }
      final readOnly =
          !disconnected || draft?.locked != false || error.isNotEmpty;
      if (widget.embedded &&
          draft == null &&
          error.isEmpty &&
          widget.loadingHeight > 0) {
        return SizedBox(
          height: widget.loadingHeight,
          child: const Center(child: LinearProgressIndicator()),
        );
      }
      final fields = <Widget>[
        Text(
          widget.embedded ? '本机草稿' : widget.entry.title,
          style: widget.embedded
              ? Theme.of(context).textTheme.titleSmall
              : Theme.of(context).textTheme.titleLarge,
        ),
        if (!widget.embedded) const SizedBox(height: 12),
        if (!widget.embedded || draft?.locked == true)
          Text(
            draft?.locked == true
                ? '这条消息的发送结果待核对，草稿暂时只读。'
                : widget.w.connected
                ? '已连接，请在原对话中编辑。'
                : '仅保存在本机。重新连接原账号和对话后可继续编辑，不会自动发送。',
          ),
        if (error.isNotEmpty)
          Text(
            error,
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        if (draft == null && error.isEmpty) const LinearProgressIndicator(),
        if (draft != null) ...[
          for (final item in draft!.extras) Text(item),
          if (draft!.quotes.items.isNotEmpty)
            QuoteBar(
              draft!.quotes,
              text.text,
              current: () => current && !held && draft != null,
              changes: widget.w,
              latest: () => draft?.quotes ?? const DraftQuotes.empty(),
              remove:
                  readOnly ||
                      saving ||
                      tooLong ||
                      (widget.entry.draftOnly &&
                          dirty &&
                          draft!.text.isEmpty &&
                          draft!.quotes.items.length == 1 &&
                          draft!.extras.length == 1 &&
                          !draft!.box.occupied)
                  ? null
                  : removeQuote,
            ),
          SizedBox(height: widget.embedded ? 8 : 16),
          TextField(
            controller: text,
            style: TextStyle(
              fontSize: (widget.fontSize ?? widget.w.preferences.fontSize)
                  .toDouble(),
            ),
            minLines: widget.embedded ? 3 : 4,
            maxLines: widget.embedded ? 6 : 12,
            readOnly: readOnly || saving,
            onChanged: (_) => setState(() {}),
            decoration: widget.embedded
                ? InputDecoration(
                    hintText: '撰写本机草稿',
                    filled: true,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(16),
                      borderSide: BorderSide.none,
                    ),
                  )
                : const InputDecoration(
                    labelText: '草稿正文',
                    border: OutlineInputBorder(),
                  ),
          ),
          if (dirty && !readOnly)
            Padding(
              padding: const EdgeInsets.only(top: 8, bottom: 8),
              child: Text(
                tooLong
                    ? '超过 10 万个字符，暂时无法保存，请缩短正文。'
                    : recovered
                    ? '已恢复上次离线编辑。保存后才会更新原草稿。'
                    : staging
                    ? '正在暂存…'
                    : '已在本机暂存。保存后才会更新原草稿。',
                style: TextStyle(
                  color: tooLong
                      ? Theme.of(context).colorScheme.error
                      : Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          if (!readOnly && widget.embedded)
            Wrap(
              children: [
                TextButton(
                  onPressed: saving || !dirty || tooLong ? null : save,
                  child: const Text('保存草稿'),
                ),
                TextButton(
                  onPressed: saving || text.text.isEmpty ? null : clearText,
                  child: const Text('清除正文'),
                ),
                if (draft!.canStore(text.text))
                  TextButton(
                    onPressed: saving ? null : () => mail(),
                    child: const Text('存入待发'),
                  ),
              ],
            )
          else if (!readOnly) ...[
            if (draft!.canStore(text.text))
              FilledButton.tonal(
                onPressed: saving ? null : () => mail(),
                child: const Text('存入待发'),
              ),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: saving || !dirty || tooLong ? null : save,
              child: const Text('保存草稿'),
            ),
          ],
          if (draft!.box.occupied) ...[
            if (dirty && !readOnly) const Text('请先保存正文，再编辑或移除待发消息。'),
            const SizedBox(height: 16),
            OutboxPanel(
              draft!.box,
              enabled: !readOnly && !saving && !dirty,
              change: mail,
            ),
          ],
        ],
      ];
      return PopScope<void>(
        canPop: !dirty && !saving,
        onPopInvokedWithResult: (popped, _) async {
          if (popped || saving || !dirty) return;
          final token = visit;
          final value = text.text;
          final discard = await confirm(
            context,
            '放弃修改？',
            '本次离线编辑还没有保存。',
            '放弃修改',
          );
          if (!discard ||
              !active(token) ||
              !context.mounted ||
              saving ||
              text.text != value) {
            return;
          }
          if (edit == null || edit!.failed) {
            Navigator.pop(context);
            return;
          }
          setState(() => saving = true);
          final cleared = await flush(discard: true);
          if (!current || !context.mounted) return;
          if (cleared) {
            Navigator.pop(context);
          } else {
            setState(() {
              saving = false;
              error = '放弃修改未确认，请重新打开核对。';
            });
          }
        },
        child: widget.embedded
            ? Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 18,
                  vertical: 8,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: fields,
                ),
              )
            : Scaffold(
                appBar: AppBar(title: const Text('本机草稿')),
                body: SafeArea(
                  child: ListView(
                    padding: const EdgeInsets.all(18),
                    children: fields,
                  ),
                ),
              ),
      );
    },
  );
}
