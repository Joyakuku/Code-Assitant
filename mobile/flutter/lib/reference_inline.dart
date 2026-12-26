import 'package:flutter/material.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:markdown/markdown.dart' as md;
import 'chat_links.dart';
import 'reply_files.dart';

Color referenceBlue(BuildContext context) =>
    Theme.of(context).brightness == Brightness.dark
    ? const Color(0xff80bdff)
    : const Color(0xff0969cc);

// Display only. The original href is still matched against the live row's
// manifest. Neither this label nor its line hint is ever used to fetch a file.
String documentLabel(String raw, String path) {
  final last = path.split(RegExp(r'[\\/]')).last;
  final hint = RegExp(r'(?:#L|:)([1-9][0-9]{0,6})(?:-L?[1-9][0-9]{0,6})?$');
  final line = hint.firstMatch(path)?[1];
  final label = raw.trim();
  final name = label.isEmpty || label == path || label == last
      ? last.replaceFirst(hint, '')
      : label;
  final shown = name.isEmpty ? path : name;
  if (line == null) return shown;
  final suffix = RegExp(
    r'(?:[（(]\s*(?:line\s*|L|第\s*)?\d+(?:-L?\d+)?(?:\s*行)?\s*[）)]|(?:#L|:)\d+(?:-L?\d+)?|(?:^|\s)(?:line\s+|L)\d+(?:-L?\d+)?|第\s*\d+\s*行)$',
    caseSensitive: false,
  );
  final stem = shown
      .replaceFirst(suffix, '')
      .trimRight()
      .replaceFirst(suffix, '')
      .trimRight();
  final base = stem.isEmpty || RegExp(r'^\d+$').hasMatch(stem)
      ? last.replaceFirst(hint, '')
      : stem;
  return '${base.isEmpty ? shown : base} (line $line)';
}

class DocumentLinkSyntax extends md.LinkSyntax {
  @override
  md.Node createNode(
    String destination,
    String? title, {
    required List<md.Node> Function() getChildren,
  }) {
    final node = super.createNode(destination, title, getChildren: getChildren);
    if (node is! md.Element ||
        node.children?.any((n) => n is md.Element && n.tag == 'img') == true) {
      return node;
    }
    final href = node.attributes['href'] ?? '';
    if (browserAddress(href) != null) return node;
    final path = displayReference(href);
    if (path.isEmpty) return node;
    return inlineDocument(href, path, node.textContent, children: node.children)
      ..attributes.addAll(node.attributes);
  }
}

md.Element inlineDocument(
  String href,
  String path,
  String title, {
  List<md.Node>? children,
}) {
  final text = documentLabel(title, path);
  final keep =
      children != null &&
      title.isNotEmpty &&
      (text == title || text.startsWith('$title (line '));
  return md.Element('a', [
    md.Element.empty('document-icon')..attributes['href'] = href,
    if (keep) ...children,
    if (!keep || text != title)
      md.Text(keep ? text.substring(title.length) : text),
  ])..attributes['href'] = href;
}

class DocumentIconBuilder extends MarkdownElementBuilder {
  DocumentIconBuilder(this.size, this.open);
  final double size;
  final ValueChanged<String> open;
  @override
  Widget? visitElementAfterWithContext(
    BuildContext context,
    md.Element element,
    TextStyle? preferredStyle,
    TextStyle? parentStyle,
  ) {
    final href = element.attributes['href'] ?? '';
    return Text.rich(
      TextSpan(
        children: [
          WidgetSpan(
            alignment: PlaceholderAlignment.middle,
            child: InlineDocumentIcon(size, () => open(href)),
          ),
        ],
      ),
    );
  }
}

// Geometry for the first inline file in a visible message is sampled with
// the same reader as attachments. It carries neither an href nor a file grant.
class InlineReferenceFrame extends InheritedWidget {
  const InlineReferenceFrame(this.sample, {required super.child, super.key});
  final ValueChanged<BuildContext> sample;
  @override
  bool updateShouldNotify(InlineReferenceFrame oldWidget) =>
      sample != oldWidget.sample;
}

class InlineDocumentIcon extends StatelessWidget {
  const InlineDocumentIcon(this.size, this.onTap, {super.key});
  final double size;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) {
    context.dependOnInheritedWidgetOfExactType<InlineReferenceFrame>()?.sample(
      context,
    );
    return ExcludeSemantics(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.only(right: 2),
          child: Icon(
            Icons.insert_drive_file_outlined,
            size: size,
            color: referenceBlue(context),
          ),
        ),
      ),
    );
  }
}
