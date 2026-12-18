import 'dart:convert';

/// A snapshot of user-selected text. Source keys are local metadata, not grants.
class DraftQuote {
  DraftQuote(this.text, this.source) {
    if (text.trim().isEmpty || text.length > 100000 || source.length > 500) {
      throw StateError('请选取非空文字，每段最多 100000 字符');
    }
  }
  final String text, source;
}

class DraftQuotes {
  const DraftQuotes.empty() : items = const [], prefix = '';
  DraftQuotes._(Iterable<DraftQuote> values)
    : items = List.unmodifiable(values),
      prefix = values
          .map((q) => '> ${q.text.replaceAll('\n', '\n> ')}')
          .join('\n\n') {
    if (items.length > 8) throw StateError('每条消息最多引用 8 段');
  }
  final List<DraftQuote> items;
  final String prefix;
  String message(String text) => items.isEmpty
      ? text
      : text.isEmpty
      ? prefix
      : '$prefix\n\n$text';
  int lengthWith(String text) =>
      prefix.length +
      text.length +
      (items.isNotEmpty && text.isNotEmpty ? 2 : 0);
  bool fits(String text) => lengthWith(text) <= 100000;
  DraftQuotes add(String text, String source) {
    if (items.length >= 8) throw StateError('每条消息最多引用 8 段');
    return DraftQuotes._([
      ...items,
      DraftQuote(text, source.length <= 500 ? source : ''),
    ]);
  }

  DraftQuotes remove(DraftQuote item) {
    if (!items.contains(item)) throw StateError('引用已变化');
    return DraftQuotes._(items.where((q) => q != item));
  }

  String? get encoded => items.isEmpty
      ? null
      : jsonEncode({
          'version': 1,
          'items': [
            for (final q in items) {'text': q.text, 'source': q.source},
          ],
        });
  factory DraftQuotes.restore(String? raw) {
    if (raw == null) return const DraftQuotes.empty();
    final data = jsonDecode(raw);
    if (data is! Map ||
        data['version'] != 1 ||
        data['items'] is! List ||
        (data['items'] as List).length > 8) {
      throw StateError('引用记录无效');
    }
    return DraftQuotes._([
      for (final row in data['items']) DraftQuote(row['text'], row['source']),
    ]);
  }
}
