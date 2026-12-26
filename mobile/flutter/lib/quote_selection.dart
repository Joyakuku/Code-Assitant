import 'package:flutter/material.dart';
import 'draft_cursor.dart';
import 'reference_inline.dart';

/// Keep UTF-16 offsets, including reversed selections. A rich-text fragment
/// can only be minted from the editable that actually owns the menu.
class QuoteSlice {
  QuoteSlice(this.source, [TextSelection? selection])
    : selectedText = null,
      display = source,
      range =
          selection ??
          TextSelection(baseOffset: 0, extentOffset: source.length);
  const QuoteSlice._display(
    this.source,
    this.display,
    this.range,
    this.selectedText,
  );
  final String? selectedText;

  final String source, display;
  final TextSelection range;

  String resolve(String original) {
    if (original != source ||
        !DraftCursor.valid(display, range) ||
        range.isCollapsed) {
      throw StateError('选中文字已变化，请重新选择');
    }
    final result = selectedText ?? range.textInside(display);
    if (result.trim().isEmpty) {
      throw StateError('请只选择可引用的文字');
    }
    return result;
  }
}

// WidgetSpan and a literal U+FFFC take exactly one UTF-16 position each.
// Strip only document icons in the original live selection. Reject other
// embedded widgets instead of silently joining text on either side of them.
String? _textWithoutIcons(EditableTextState field, TextEditingValue value) {
  final range = value.selection;
  if (!range.textInside(value.text).contains('\uFFFC')) return null;
  final tree = field.widget.controller.buildTextSpan(
    context: field.context,
    style: field.widget.style,
    withComposing: false,
  );
  if (tree.toPlainText(includeSemanticsLabels: false) != value.text) {
    throw StateError('选中文字已变化，请重新选择');
  }
  final out = StringBuffer();
  var offset = 0, start = range.start;
  tree.visitChildren((span) {
    if (span is TextSpan) {
      offset += span.text?.length ?? 0;
    } else {
      if (offset >= range.start && offset < range.end) {
        if (span is! WidgetSpan || span.child is! InlineDocumentIcon) {
          throw StateError('请只选择可引用的文字');
        }
        out.write(value.text.substring(start, offset));
        start = offset + 1;
      }
      offset++;
    }
    return offset < range.end;
  });
  out.write(value.text.substring(start, range.end));
  return out.toString();
}

/// No gesture recognizer or extra layout around the content. The toolbar
/// looks up the current owner on demand, including in cached Markdown cells.
class QuoteRegion extends InheritedWidget {
  const QuoteRegion({
    required this.source,
    required this.owner,
    required this.save,
    required super.child,
    this.whole,
    super.key,
  });

  final String source;
  final Object? Function() owner;
  final Future<void> Function(QuoteSlice slice) save;
  final String? whole;

  static QuoteRegion? of(BuildContext context) =>
      context.findAncestorWidgetOfExactType<QuoteRegion>();

  @override
  bool updateShouldNotify(QuoteRegion oldWidget) => false;
}

Widget quoteToolbar(
  BuildContext context,
  EditableTextState field, {
  String? code,
}) {
  final cell = field.context;
  final region = QuoteRegion.of(cell);
  final owner = region?.owner();
  final value = field.textEditingValue;
  final selection = value.selection;
  final selected =
      DraftCursor.valid(value.text, selection) &&
      !selection.isCollapsed &&
      selection.textInside(value.text).trim().isNotEmpty;
  final whole = code != null ? '引用代码' : region?.whole;
  final wholeText = code ?? region?.source;
  Future<void> add(bool all) async {
    if (owner == null || region == null || !field.mounted) return;
    final messenger = ScaffoldMessenger.maybeOf(cell);
    try {
      final live = QuoteRegion.of(cell);
      if (live == null ||
          owner != live.owner() ||
          region.source != live.source ||
          field.textEditingValue != value ||
          ModalRoute.of(cell)?.isCurrent != true) {
        throw StateError('选中文字已变化，请重新选择');
      }
      final text = all ? wholeText! : value.text;
      final slice = QuoteSlice._display(
        region.source,
        text,
        all
            ? TextSelection(baseOffset: 0, extentOffset: text.length)
            : selection,
        all ? null : _textWithoutIcons(field, value),
      );
      final presented = ModalRoute.of(cell);
      field.hideToolbar();
      await live.save(slice);
      if (field.mounted && field.textEditingValue == value) {
        field.userUpdateTextEditingValue(
          value.copyWith(
            selection: TextSelection.collapsed(offset: selection.end),
          ),
          SelectionChangedCause.toolbar,
        );
      }
      // A command's sheet belongs to the exact page the user selected.
      // Never dismiss a replacement page after an asynchronous body check.
      if (presented is ModalBottomSheetRoute &&
          presented.isCurrent &&
          cell.mounted &&
          identical(ModalRoute.of(cell), presented)) {
        Navigator.pop(cell);
      }
    } catch (e) {
      if (messenger != null && messenger.mounted && field.mounted) {
        messenger
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(
              content: Text(e is StateError ? e.message : '无法核对来源，请重新选择'),
            ),
          );
      }
    }
  }

  return AdaptiveTextSelectionToolbar.buttonItems(
    anchors: field.contextMenuAnchors,
    buttonItems: [
      if (owner != null && selected)
        ContextMenuButtonItem(label: '引用所选文字', onPressed: () => add(false)),
      if (owner != null &&
          whole != null &&
          wholeText != null &&
          wholeText.trim().isNotEmpty)
        ContextMenuButtonItem(label: whole, onPressed: () => add(true)),
      ...field.contextMenuButtonItems,
    ],
  );
}
