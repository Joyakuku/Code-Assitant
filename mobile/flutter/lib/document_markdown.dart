import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:markdown/markdown.dart' as md;

import 'conversation.dart' show CodeBlock;
import 'live_text.dart' show ReadingSelection;

// Keep one Markdown namespace for reference definitions, tables, lists and
// footnotes. Only visible blocks own Flutter widgets or link recognizers.
class DocumentBlocks {
  DocumentBlocks._(this.nodes);
  final List<md.Node> nodes;
  static const backgroundThreshold = 48 * 1024;
  static Future<DocumentBlocks> load(String text) =>
      compute(parse, text, debugLabel: 'Markdown document');

  static DocumentBlocks parse(String text) {
    final document = md.Document(
      extensionSet: md.ExtensionSet.gitHubFlavored,
      encodeHtml: false,
      blockSyntaxes: const [_Fence(), _Formula()],
    );
    return DocumentBlocks._(document.parse(text).expand(_parts).toList());
  }

  // Keep structured blocks intact. A giant plain paragraph or code listing
  // should not turn into a single multi-megabyte RenderParagraph.
  static Iterable<md.Node> _parts(md.Node node) sync* {
    if (node is md.Element && node.children?.length == 1) {
      final child = node.children!.single;
      if (node.tag == 'p' && child is md.Text && child.text.length > 2048) {
        for (final part in _split(child.text, 2048)) {
          yield md.Element.text('p', part);
        }
        return;
      }
      if (node.tag == 'pre' && child is md.Element && child.tag == 'code') {
        final code = child.textContent;
        if (code.length > 30000) {
          final source = _withoutTerminator(code);
          final lang = _language(child);
          for (final part in _split(source, 4096)) {
            yield _CodePart(part, lang, source);
          }
          return;
        }
      }
    }
    yield node;
  }

  static String _language(md.Element code) =>
      code.attributes['class']?.replaceFirst('language-', '') ?? '';
  static String _withoutTerminator(String text) =>
      text.endsWith('\n') ? text.substring(0, text.length - 1) : text;

  static Iterable<String> _split(String value, int limit) sync* {
    var start = 0, end = 0, lastBreak = 0;
    for (final cluster in value.characters) {
      if (end > start && end + cluster.length - start > limit) {
        final cut = lastBreak > start + limit ~/ 2 ? lastBreak : end;
        yield value.substring(start, cut);
        start = cut;
      }
      end += cluster.length;
      if (cluster == '\n' || cluster == ' ') lastBreak = end;
    }
    if (start < end) yield value.substring(start);
  }

  Widget render(int index, double size, ValueChanged<String>? onLink) {
    final node = nodes[index];
    if (node is _CodePart) {
      return CodeBlock(
        node.language,
        node.text,
        size: size - 2,
        copySource: node.fullSource,
      );
    }
    if (node is md.Element && node.tag == 'pre' && node.children?.length == 1) {
      final code = node.children!.single;
      if (code is md.Element && code.tag == 'code') {
        return CodeBlock(
          _language(code),
          _withoutTerminator(code.textContent),
          size: size - 2,
          closed: node.attributes['complete'] == 'true',
        );
      }
    }
    return DocumentParagraph(node, size, onLink);
  }
}

class _CodePart extends md.Text {
  _CodePart(super.text, this.language, this.fullSource);
  final String language, fullSource;
}

// The CommonMark parser also returns a pre element for unfinished fences.
// A diagram preview is allowed only after its matching closing line.
class _Fence extends md.FencedCodeBlockSyntax {
  const _Fence();
  static final _closing = RegExp(r'^ {0,3}(?:`{3,}|~{3,})[ \t]*$');
  @override
  md.Node parse(md.BlockParser parser) {
    final first = parser.current;
    final start = RegExp(r'^ {0,3}([~]+|[`]+)').firstMatch(first.content)![1]!;
    final result = super.parse(parser) as md.Element;
    // peek only accepts nonnegative offsets. Inspect the final consumed
    // line and restore the cursor before returning to the block parser.
    parser.retreat();
    final last = parser.current;
    parser.advance();
    if (!identical(last, first) &&
        _closing.hasMatch(last.content) &&
        last.content.trimLeft().startsWith(start)) {
      result.attributes['complete'] = 'true';
    }
    return result;
  }
}

// Only standalone display math. Never reinterpret formula markers inside
// code, or swallow a following section when the delimiter is missing.
class _Formula extends md.BlockSyntax {
  const _Formula();
  static final _opening = RegExp(r'^(?:\$\$|\\\[)');
  @override
  RegExp get pattern => _opening;
  static final _boundary = RegExp(r'^ {0,3}(?:`{3,}|~{3,}|#{1,6}\s|>|$)');

  ({int lines, String body})? _read(md.BlockParser parser) {
    final first = parser.current.content;
    if (!pattern.hasMatch(first) || parser.parentSyntax != null) return null;
    final end = first.startsWith(r'$$') ? r'$$' : r'\]';
    final buffer = StringBuffer();
    for (var i = 0; ; i++) {
      final line = parser.peek(i)?.content;
      if (line == null || buffer.length + line.length > 4100) return null;
      if (i > 0) {
        if (_boundary.hasMatch(line) || line.trim().isEmpty) return null;
        buffer.writeln();
      }
      final part = i == 0 ? line.substring(2) : line;
      final stop = part.indexOf(end);
      if (stop >= 0) {
        if (part.substring(stop + 2).trim().isNotEmpty) return null;
        buffer.write(part.substring(0, stop));
        final body = buffer.toString();
        if (body.trim().isEmpty || body.length > 4096) return null;
        return (lines: i + 1, body: body);
      }
      buffer.write(part);
    }
  }

  @override
  bool canParse(md.BlockParser parser) => _read(parser) != null;

  @override
  md.Node parse(md.BlockParser parser) {
    final result = _read(parser)!;
    for (int i = 0; i < result.lines; i++) {
      parser.advance();
    }
    return md.Element(
      'pre',
      [
        md.Element.text('code', result.body.trim(), {'class': 'language-math'}),
      ],
      {'complete': 'true'},
    );
  }
}

class DocumentParagraph extends StatefulWidget {
  const DocumentParagraph(this.node, this.size, this.onLink, {super.key});
  final md.Node node;
  final double size;
  final ValueChanged<String>? onLink;
  @override
  State<DocumentParagraph> createState() => _ParagraphState();
}

class _ParagraphState extends State<DocumentParagraph>
    implements MarkdownBuilderDelegate {
  final _links = <TapGestureRecognizer>[];

  @override
  GestureRecognizer createLink(String text, String? href, String title) {
    final link = TapGestureRecognizer()
      ..onTap = () {
        if (!mounted) return;
        final open = widget.onLink;
        if (open == null) {
          ScaffoldMessenger.maybeOf(
            context,
          )?.showSnackBar(const SnackBar(content: Text('离线附件不打开链接')));
        } else if (href != null) {
          open(href);
        }
      };
    _links.add(link);
    return link;
  }

  @override
  TextSpan formatText(MarkdownStyleSheet styleSheet, String code) => TextSpan(
    text: code.replaceFirst(RegExp(r'\n$'), ''),
    style: styleSheet.code,
  );

  void _disposeLinks() {
    for (final link in _links) {
      link.dispose();
    }
    _links.clear();
  }

  @override
  void dispose() {
    _disposeLinks();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    _disposeLinks();
    final style = MarkdownStyleSheet.fromTheme(Theme.of(context)).copyWith(
      p: TextStyle(fontSize: widget.size, height: 1.65),
      blockSpacing: 12,
    );
    final node = widget.node;
    if (node is md.Text) {
      return SelectableText(node.text, style: style.p);
    }
    final builder = MarkdownBuilder(
      delegate: this,
      selectable: true,
      styleSheet: style,
      builders: const {},
      paddingBuilders: const {},
      checkboxBuilder: null,
      bulletBuilder: null,
      imageDirectory: null,
      listItemCrossAxisAlignment: MarkdownListItemCrossAxisAlignment.baseline,
      onSelectionChanged: (_, selection, _) =>
          ReadingSelection.changed(context, selection),
      contextMenuBuilder: (context, state) =>
          AdaptiveTextSelectionToolbar.editableText(editableTextState: state),
      imageBuilder: (uri, title, alt) {
        if (widget.onLink == null || uri.hasScheme || uri.hasAuthority) {
          return Text(alt ?? '图片');
        }
        return TextButton.icon(
          onPressed: () => widget.onLink?.call(uri.toString()),
          icon: const Icon(Icons.image_outlined),
          label: Text(alt?.isNotEmpty == true ? alt! : '查看图片'),
        );
      },
    );
    final children = builder.build([node]);
    return children.length == 1
        ? children.single
        : Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: children,
          );
  }
}
