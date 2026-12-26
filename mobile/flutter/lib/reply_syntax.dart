part of 'reply_files.dart';

// Keep raw citation escapes until the attributes have been checked. This
// syntax is only used for display and never creates a file grant.
md.InlineSyntax citationSyntax(md.Node Function(String path) render) =>
    _Citation(render);

class _Citation extends md.InlineSyntax {
  final md.Node Function(String path)? render;
  _Citation([this.render])
    : super(r':codex-file-citation\{([^{}\r\n]{1,8192})\}');
  static final field = RegExp(
    r'(path|artifact_kind|purpose)="((?:[^"\\]|\\.)*)"(?=\s|$)',
  );
  @override
  bool onMatch(md.InlineParser parser, Match match) {
    final attrs = match[1]!.trim();
    bool literal() {
      if (render != null) parser.addNode(md.Text(match[0]!));
      return true;
    }

    final keys = <String>{};
    String? path;
    int offset = 0;
    while (offset < attrs.length) {
      final token = field.matchAsPrefix(attrs, offset);
      if (token == null || !keys.add(token[1]!)) return literal();
      if (token[1] == 'path') {
        path = token[2]!.replaceAllMapped(RegExp(r'\\(["\\])'), (m) => m[1]!);
      }
      offset = token.end;
      while (offset < attrs.length && attrs[offset].trim().isEmpty) {
        offset++;
      }
    }
    if (path == null ||
        path.trim() != path ||
        (render != null && displayReference(path).isEmpty)) {
      return literal();
    }
    parser.addNode(
      render?.call(path) ??
          (md.Element.empty('citation')..attributes['path'] = path),
    );
    return true;
  }
}

/// Parse complete messages, excluding examples and destinations which the
/// Markdown renderer might otherwise silently repair or reinterpret.
Set<String> _displayPaths(String text, List<md.Node>? shared) {
  if (text.length > 262144 ||
      !(text.contains('](') ||
          text.contains(']:') ||
          text.contains(':codex-file-citation{'))) {
    return const {};
  }
  final result = <String>{};
  void visit(md.Node node) {
    if (node is! md.Element || node.tag == 'code' || node.tag == 'pre') return;
    final value = switch (node.tag) {
      'a' => node.attributes['href'],
      'img' => node.attributes['src'],
      'citation' => node.attributes['path'],
      _ => null,
    };
    // An explicit Markdown destination like www.example.org has no scheme.
    // Keep it out of the local path sheet without changing the grant parser.
    if (value != null && (node.tag != 'a' || browserAddress(value) == null)) {
      final path = displayReference(value);
      if (path.isNotEmpty) result.add(path);
    }
    node.children?.forEach(visit);
  }

  try {
    final doc = md.Document(
      extensionSet: md.ExtensionSet.gitHubFlavored,
      encodeHtml: false,
      inlineSyntaxes: [_Citation()],
    );
    final blocks =
        shared ??
        doc.parseLines(
          const LineSplitter().convert(
            text.replaceAll(RegExp(r'%(?![0-9a-fA-F]{2})'), '%00'),
          ),
        );
    final html = RegExp(r'<!--|</?[a-zA-Z][\w-]*(?:\s[^<>]*)?/?>');
    for (final block in blocks) {
      if (!html.hasMatch(block.textContent)) visit(block);
    }
  } catch (_) {
    return const {};
  }
  return result;
}

Set<String> _grantPaths(String text, List<md.Node>? shared) {
  final result = <String>{};
  void collect(String raw) {
    final ref = _normal(raw);
    if (ref.isNotEmpty) result.add(ref);
  }

  void visit(md.Node node) {
    if (node is md.Element) {
      if (['code', 'pre'].contains(node.tag)) return;
      if (node.tag == 'a') collect(node.attributes['href'] ?? '');
      if (node.tag == 'img') collect(node.attributes['src'] ?? '');
      node.children?.forEach(visit);
    } else if (node is md.Text) {
      for (final m in RegExp(
        r':codex-file-citation\{([^{}\n]{1,8192})\}',
      ).allMatches(node.text)) {
        final attrs = m[1]!.trim();
        final fields = RegExp(
          r'(path|artifact_kind|purpose)="([^"\n]*)"',
        ).allMatches(attrs).toList();
        if (fields.map((f) => f[0]).join(' ') != attrs ||
            fields.map((f) => f[1]).toSet().length != fields.length) {
          continue;
        }
        for (final field in fields) {
          if (field[1] == 'path') collect(field[2]!);
        }
      }
    }
  }

  try {
    (shared ??
            md.Document(
              extensionSet: md.ExtensionSet.gitHubFlavored,
              encodeHtml: false,
            ).parseLines(const LineSplitter().convert(text)))
        .forEach(visit);
  } catch (_) {
    return const {};
  }
  return result;
}

// Never share repaired Markdown with the authorization parser. For ordinary
// links both walks can use the same tree, with independent filtering.
typedef _Syntax = ({Set<String> display, Set<String> grants});
// A recent preview and the expanded text can be presented alternately.
// Neither slot carries a file descriptor or any permission to open it.
final _syntax = Expando<(String, String, _Syntax)>();
final _expanded = Expando<(String, String, _Syntax)>();
Expando<(String, String, _Syntax)> _slot(Json row, String text) =>
    text == row['text'] ? _syntax : _expanded;
_Syntax _parseSyntax(String text) {
  List<md.Node>? shared;
  if (!text.contains(':codex-file-citation{') &&
      !text.contains(RegExp(r'%(?![0-9a-fA-F]{2})'))) {
    try {
      shared = md.Document(
        extensionSet: md.ExtensionSet.gitHubFlavored,
        encodeHtml: false,
      ).parseLines(const LineSplitter().convert(text));
    } catch (_) {
      return (display: const {}, grants: const {});
    }
  }
  return (
    display: Set.unmodifiable(_displayPaths(text, shared)),
    grants: Set.unmodifiable(_grantPaths(text, shared)),
  );
}

Set<String> messagePaths(String text) => _displayPaths(text, null);

bool _couldDisplay(String text) =>
    text.length <= 262144 &&
    (text.contains('](') ||
        text.contains(']:') ||
        text.contains(':codex-file-citation{'));

Set<String> displayPathsFor(Json row, String text) =>
    _couldDisplay(text) ? _syntaxFor(row, text).display : const {};

_Syntax _syntaxFor(Json row, String text) {
  final slot = _slot(row, text);
  final prior = slot[row], version = str(row['version']);
  if (prior != null && prior.$1 == version && prior.$2 == text) return prior.$3;
  final parsed = _parseSyntax(text);
  slot[row] = (version, text, parsed);
  return parsed;
}

Future<void> prepareReferences(
  Json row,
  String text, {
  bool grants = false,
}) async {
  if (text.length < 32768 || !grants && !_couldDisplay(text)) return;
  final slot = _slot(row, text);
  final prior = slot[row], version = str(row['version']);
  if (prior != null && prior.$1 == version && prior.$2 == text) return;
  final result = await compute(
    _parseSyntax,
    text,
    debugLabel: 'reply-references',
  );
  if (version == str(row['version'])) slot[row] = (version, text, result);
}
