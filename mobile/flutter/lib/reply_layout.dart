import 'dart:convert';
import 'package:markdown/markdown.dart' as md;

import 'documents.dart';
import 'reply_files.dart';
import 'transport.dart';

// Keep raw citation escapes until the attributes have been checked. This
// syntax is only used for display and never creates a file grant.
class _Citation extends md.InlineSyntax {
  _Citation() : super(r':codex-file-citation\{([^{}\r\n]{1,8192})\}');
  static final field = RegExp(
    r'(path|artifact_kind|purpose)="((?:[^"\\]|\\.)*)"(?=\s|$)',
  );
  @override
  bool onMatch(md.InlineParser parser, Match match) {
    final attrs = match[1]!.trim();
    final keys = <String>{};
    String? path;
    int offset = 0;
    while (offset < attrs.length) {
      final token = field.matchAsPrefix(attrs, offset);
      if (token == null || !keys.add(token[1]!)) return true;
      if (token[1] == 'path') {
        path = token[2]!.replaceAllMapped(RegExp(r'\\(["\\])'), (m) => m[1]!);
      }
      offset = token.end;
      while (offset < attrs.length && attrs[offset].trim().isEmpty) {
        offset++;
      }
    }
    if (path != null && path.trim() == path) {
      parser.addNode(md.Element.empty('citation')..attributes['path'] = path);
    }
    return true;
  }
}

/// Parse complete messages, excluding examples and destinations which the
/// Markdown renderer might otherwise silently repair or reinterpret.
Set<String> messagePaths(String text) {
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
    if (value != null) {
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
    final blocks = doc.parseLines(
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

// Weak row keys keep parsing local to a reader. No file descriptor, page or
// callback is reused when the grant set changes under identical Markdown.
final _parsed = Expando<(String, String, Set<String>)>();
Set<String> rowPaths(Json row, String text) {
  if (!['assistant', 'user'].contains(row['role']) ||
      row['interaction'] == 'response') {
    return const {};
  }
  final old = _parsed[row], version = str(row['version']);
  if (old != null && old.$1 == version && old.$2 == text) return old.$3;
  final paths = messagePaths(text);
  _parsed[row] = (version, text, paths);
  return paths;
}

typedef FileSizeHint = ({
  double width,
  double height,
  double available,
  double scale,
});
typedef FileLabel = ({String name, bool image, FileSizeHint? size});
final _measurements = Expando<Map<(bool, int), FileSizeHint>>();
void recordFileSize(Json row, bool attachment, int index, FileSizeHint size) {
  (_measurements[row] ??= {})[(attachment, index)] = size;
}

FileLabel fileLabel(
  Json row,
  int index,
  String name,
  bool image, {
  bool attachment = false,
}) =>
    (name: name, image: image, size: _measurements[row]?[(attachment, index)]);

// Only the current online row may own this object. Merge both sources once,
// keeping distinct line targets and dropping conflicting grants.
class ReplyLinks {
  ReplyLinks(
    ReplyFiles index,
    Json row,
    String text,
    Map<ReplyFile, Json>? pages,
  ) {
    final paths = rowPaths(row, text);
    final conflicts = <String>{};
    // A truncated prefix can parse differently from the full Markdown.
    // Page grants have already passed both page and document checks.
    for (final file in [
      for (final recent in index.files(row))
        if (text == row['text'] || paths.contains(recent.reference)) recent,
      ...?pages?.keys,
    ]) {
      final prior = byPath[file.reference];
      if (prior != null && !prior.same(file)) conflicts.add(file.reference);
      byPath[file.reference] = file;
    }
    conflicts.forEach(byPath.remove);
    final seen = <(String, int)>{};
    for (final path in {...paths, ...byPath.keys}) {
      final file = byPath[path];
      if (file == null) {
        missing.add(path);
      } else if (seen.add((file.id, file.line))) {
        buttons.add(file);
      }
    }
  }
  final byPath = <String, ReplyFile>{};
  final buttons = <ReplyFile>[];
  final missing = <String>[];
  ReplyFile? lookup(String href) => byPath[displayReference(href)];
  ReplyLayout display(Json row) => ReplyLayout(
    [for (final (i, f) in buttons.indexed) fileLabel(row, i, f.name, f.image)],
    missing.length,
    {
      if (row['role'] == 'assistant')
        for (final f in byPath.values)
          if (f.image && !f.localProject && f.project.isEmpty) f.reference,
    },
  );
}

/// A visual description only. Image locations come from the message text.
/// The encrypted form contains offsets, ordinals, flags and dimensions only.
class ReplyLayout {
  const ReplyLayout(this.buttons, this.missing, this.images);
  final List<FileLabel> buttons;
  final int missing;
  final Set<String> images;
  bool get empty => buttons.isEmpty && missing == 0 && images.isEmpty;
  static const none = ReplyLayout([], 0, {});
  static List<Object> labels(List<FileLabel> labels, String text) => [
    for (final l in labels.take(512)) _label(l, text),
  ];
  static List<Object> _label(FileLabel label, String text) {
    final offset = label.name.isEmpty ? -1 : text.indexOf(label.name);
    return [
      label.image,
      offset,
      offset < 0 ? 0 : label.name.length,
      if (label.size case final m?) [m.width, m.height, m.available, m.scale],
    ];
  }

  static List<FileLabel>? readLabels(Object? raw, String text) {
    if (raw is! List || raw.length > 512) return null;
    final result = <FileLabel>[];
    for (final item in raw) {
      if (item case [bool image, int offset, int length, ...final rest]) {
        if (offset < -1 ||
            length < 0 ||
            length > 200 ||
            offset >= 0 && offset + length > text.length) {
          return null;
        }
        final name = offset < 0 ? '' : text.substring(offset, offset + length);
        if (offset >= 0 && !validFileName(name)) return null;
        FileSizeHint? size;
        if (rest case [[num w, num h, num available, num scale]]) {
          if ([
            w,
            h,
            available,
            scale,
          ].any((n) => !n.isFinite || n <= 0 || n > 8192)) {
            return null;
          }
          size = (
            width: w.toDouble(),
            height: h.toDouble(),
            available: available.toDouble(),
            scale: scale.toDouble(),
          );
        } else if (rest.isNotEmpty) {
          return null;
        }
        result.add((name: name, image: image, size: size));
      } else {
        return null;
      }
    }
    return result;
  }

  List<Object> encode(Json row, String text) {
    final paths = images.isEmpty ? const <String>{} : rowPaths(row, text);
    return [
      labels(buttons, text),
      missing,
      [
        for (final (i, path) in paths.indexed)
          if (images.contains(path)) i,
      ],
    ];
  }

  static ReplyLayout? decode(Json row) {
    final raw = row['references'], text = str(row['text']);
    if (raw == null) return none;
    if (raw case [final values, int count, List images]) {
      final buttons = readLabels(values, text);
      if (buttons == null ||
          count < 0 ||
          count > 262144 ||
          images.length > 2048) {
        return null;
      }
      final paths = images.isEmpty
          ? const <String>[]
          : rowPaths(row, text).toList();
      final positions = <String>{};
      for (final i in images) {
        if (i is! int ||
            i < 0 ||
            i >= paths.length ||
            !positions.add(paths[i])) {
          return null;
        }
      }
      return ReplyLayout(buttons, count, positions);
    }
    return null;
  }
}
