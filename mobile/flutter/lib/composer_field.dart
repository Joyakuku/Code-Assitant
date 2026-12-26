import 'dart:ui' show FlutterView;

import 'package:flutter/material.dart';

/// Main and side drafts keep one input node while the owner check makes the
/// field read-only. A focused EditableText reopens its IME when unlocked.
class ComposerField extends StatefulWidget {
  const ComposerField({
    super.key,
    required this.controller,
    required this.maxLines,
    required this.decoration,
    this.minLines,
    this.onTap,
    this.onChanged,
    this.readOnly = false,
    this.canRequestFocus = true,
  });

  final TextEditingController controller;
  final int? minLines;
  final int maxLines;
  final InputDecoration decoration;
  final VoidCallback? onTap;
  final ValueChanged<String>? onChanged;
  final bool readOnly;
  final bool canRequestFocus;

  @override
  State<ComposerField> createState() => _ComposerFieldState();
}

class _ComposerFieldState extends State<ComposerField>
    with WidgetsBindingObserver {
  final focus = FocusNode();
  late FlutterView view;
  bool open = false;
  int revision = 0;
  TextEditingValue? dismissed;

  bool get active =>
      focus.hasPrimaryFocus &&
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

  @override
  void initState() {
    super.initState();
    focus.addListener(reset);
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    view = View.of(context);
  }

  @override
  void didUpdateWidget(ComposerField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller || widget.readOnly) reset();
  }

  void reset() {
    revision++;
    open = false;
    dismissed = null;
  }

  @override
  void didChangeMetrics() {
    if (!active || widget.readOnly) return;
    // Raw window insets survive Scaffold's resize and MediaQuery removal.
    if (view.viewInsets.bottom > 0) {
      reset();
      open = true;
    } else if (open) {
      open = false;
      final ticket = ++revision;
      // Home may hide the keyboard before reporting inactivity. Only accept
      // a completed foreground frame with the same focused, editable field.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted &&
            revision == ticket &&
            active &&
            !widget.readOnly &&
            view.viewInsets.bottom == 0) {
          dismissed = widget.controller.value;
        }
      });
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    revision++;
    open = false;
    if (state == AppLifecycleState.resumed) {
      open = focus.hasPrimaryFocus && view.viewInsets.bottom > 0;
      if (open) dismissed = null;
      return;
    }
    if (state != AppLifecycleState.hidden &&
        state != AppLifecycleState.paused) {
      return;
    }
    final value = widget.controller.value;
    if (focus.hasPrimaryFocus &&
        view.viewInsets.bottom == 0 &&
        dismissed == value &&
        value.composing.isCollapsed) {
      focus.unfocus();
    }
    dismissed = null;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => TextField(
    controller: widget.controller,
    focusNode: focus,
    readOnly: widget.readOnly,
    canRequestFocus: widget.canRequestFocus,
    minLines: widget.minLines,
    maxLines: widget.maxLines,
    decoration: widget.decoration,
    onChanged: widget.onChanged,
    onTap: () {
      reset();
      open = active && view.viewInsets.bottom > 0;
      widget.onTap?.call();
    },
  );
}
