import 'dart:convert';
import 'package:flutter/material.dart';
import 'dialogs.dart';
import 'question_forms.dart';
import 'transport.dart';

/// Show one verified question at a time, never an approval or a plan.
/// Manual opening stays available while reading earlier messages.
class QuestionButton extends StatefulWidget {
  const QuestionButton(
    this.forms,
    this.cards, {
    super.key,
    required this.following,
    required this.disabled,
    required this.open,
    this.side = false,
    this.compact = false,
  });
  final QuestionForms forms;
  final List<Json> cards;
  final bool following, disabled, side, compact;
  final Future<void> Function(Json card) open;
  @override
  State<QuestionButton> createState() => _QuestionButtonState();
}

class _QuestionButtonState extends State<QuestionButton>
    with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    FocusManager.instance.addListener(_schedule);
  }

  @override
  void dispose() {
    FocusManager.instance.removeListener(_schedule);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _schedule();
  }

  bool scheduled = false;
  void _schedule() {
    if (!mounted ||
        scheduled ||
        !widget.following ||
        widget.disabled ||
        widget.forms.presenting) {
      return;
    }
    if (!widget.cards.any(widget.forms.waiting)) return;
    scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      scheduled = false;
      if (!mounted ||
          !widget.following ||
          widget.disabled ||
          widget.forms.presenting ||
          !WidgetsBindingState.foreground ||
          ModalRoute.of(context)?.isCurrent != true ||
          MediaQuery.viewInsetsOf(context).bottom != 0) {
        return;
      }
      final scaffold = Scaffold.maybeOf(context);
      if (scaffold?.isDrawerOpen == true || scaffold?.isEndDrawerOpen == true) {
        return;
      }
      final focus = FocusManager.instance.primaryFocus?.context;
      if (focus?.widget is EditableText ||
          focus?.findAncestorWidgetOfExactType<EditableText>() != null) {
        return;
      }
      final card = widget.cards.where(widget.forms.waiting).firstOrNull;
      if (card != null) _open(card);
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  Future<void> _open([Json? automatic]) async {
    final forms = widget.forms;
    if (forms.presenting || widget.disabled) return;
    forms.presenting = true;
    try {
      final cards = widget.cards.where(forms.available).toList();
      final card = automatic ?? await selectRequest(context, cards);
      if (!mounted ||
          widget.forms != forms ||
          widget.disabled ||
          card == null) {
        return;
      }
      final selected = widget.cards
          .where((c) => jsonEncode(c) == jsonEncode(card))
          .singleOrNull;
      if (selected == null || !forms.available(selected)) return;
      await widget.open(selected);
    } finally {
      forms.presenting = false;
      if (mounted) setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    // Reconsider after returning from search, a preview, or the keyboard.
    ModalRoute.isCurrentOf(context);
    MediaQuery.viewInsetsOf(context);
    _schedule();
    final forms = widget.forms, side = widget.side;
    final cards = widget.cards.where(forms.available).toList();
    if (cards.isEmpty) return const Text('回答已提交，等待更新');
    final label = cards.length > 1
        ? '${side ? "侧聊" : ""}待处理 · ${cards.length} 项'
        : forms.deferred(cards.single)
        ? (side ? '继续回答侧聊问题' : '继续回答')
        : requestLabel(cards.single, side: side);
    if (widget.compact) {
      return IconButton(
        tooltip: label,
        onPressed: widget.disabled || forms.presenting ? null : () => _open(),
        icon: Badge(
          label: Text('${cards.length}'),
          child: const Icon(Icons.pending_actions),
        ),
      );
    }
    return TextButton.icon(
      onPressed: widget.disabled || forms.presenting ? null : () => _open(),
      icon: const Icon(Icons.pending_actions),
      label: Text(label),
    );
  }
}
