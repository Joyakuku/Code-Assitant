import 'package:flutter/widgets.dart';

/// One cursor for the active tail of a reading viewport. Text and revisions
/// stay in the timeline. Unread work is the interval [shown, source.length),
/// even when a transport update contains thousands of paragraphs.
class ParagraphPlayback {
  final backlog = ValueNotifier(false);
  ParagraphCursor? current;
  VoidCallback? _skip, _remeasure;
  bool _queued = false, _disposed = false;

  bool get presenting => current?.entering != null;

  void attach(
    ParagraphCursor cursor,
    VoidCallback skip,
    VoidCallback remeasure,
  ) {
    current = cursor;
    _skip = skip;
    _remeasure = remeasure;
  }

  void detach(ParagraphCursor cursor) {
    if (current != cursor) return;
    current = null;
    _skip = _remeasure = null;
    sync();
  }

  // A row can acquire or release its cursor during sliver layout. Update
  // just the floating shortcut after the list has committed that frame.
  void sync() {
    if (_queued || _disposed) return;
    _queued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _queued = false;
      if (!_disposed) backlog.value = current?.backlog ?? false;
    });
  }

  void skip() => _skip?.call();
  void remeasure() => _remeasure?.call();

  void dispose() {
    _disposed = true;
    current = null;
    _skip = _remeasure = null;
    backlog.dispose();
  }
}

class ParagraphCursor {
  ParagraphCursor(this.shown);
  int shown;
  int? entering;
  bool backlog = false;
  final _blocks = _BlockScanner();

  // Called once per new fade, at a confirmed boundary. Look ahead by at
  // most two nonblank blocks without advancing the presentation cursor.
  bool catchingUp(String source, {required bool complete}) {
    if (!backlog) return false;
    final scan = _BlockScanner(shown);
    var count = 0;
    while (count < 2) {
      final end = scan.next(source, complete);
      if (end == null) return false;
      if (source.substring(scan.start, end).trim().isNotEmpty) count++;
    }
    return true;
  }

  // A partial line resumes at its old end without rescanning the backlog.
  void advance(String source, {required bool complete, required bool animate}) {
    while (entering == null) {
      final end = _blocks.next(source, complete);
      if (end == null) break;
      if (end <= shown) continue;
      final start = _blocks.start;
      if (animate &&
          start >= shown &&
          source.substring(start, end).trim().isNotEmpty) {
        entering = start;
      }
      shown = end;
    }
    backlog = entering != null && shown < source.length;
  }
}

class _BlockScanner {
  _BlockScanner([int offset = 0])
    : _line = offset,
      _scanned = offset,
      _next = offset;
  int _line, _scanned, _next, start = 0;
  String _fence = '', _math = '';
  bool _continued = false, _gap = false, _references = false;

  static final _opening = RegExp(r'^ {0,3}([`]{3,}|~{3,})');
  static final _closing = RegExp(r'^ {0,3}([`]+|~+)[ \t]*$');
  static final _container = RegExp(
    r'^(?: {0,3}(?:[-+*]|\d+[.)]|>)(?:\s|$)| {4}|\t)',
  );
  static final _reference = RegExp(r'\[[^\]\n]*\](?!\()');

  int? next(String text, bool complete) {
    start = _next;
    while (_scanned < text.length) {
      final end = text.indexOf('\n', _scanned);
      if (end < 0) break;
      final line = text.substring(_line, end).trimRight();
      if (_gap && line.isNotEmpty) {
        _gap = false;
        // Preserve loose lists, quotes and indented continuations in one
        // Markdown parse, including blank lines between numbered items.
        if (!_container.hasMatch(line) && !line.startsWith(' ')) {
          _continued = false;
          if (!_references) return _next = _line;
        }
      }
      _scanned = _line = end + 1;
      if (_fence.isNotEmpty) {
        final match = _closing.firstMatch(line)?[1];
        if (match != null &&
            match[0] == _fence[0] &&
            match.length >= _fence.length) {
          _fence = '';
          if (!_continued && !_references) return _next = _line;
        }
      } else if (_math.isNotEmpty) {
        if (line.endsWith(_math)) {
          _math = '';
          if (!_continued && !_references) return _next = _line;
        }
      } else if (line.isEmpty) {
        if (_continued) {
          _gap = true;
        } else if (!_references) {
          return _next = _line;
        }
      } else {
        _fence = _opening.firstMatch(line)?[1] ?? '';
        if (_fence.isNotEmpty) continue;
        final trimmed = line.trimLeft();
        if (trimmed.startsWith(r'$$') || trimmed.startsWith(r'\[')) {
          final closing = trimmed.startsWith(r'$$') ? r'$$' : r'\]';
          if (trimmed.length == 2 || !trimmed.endsWith(closing)) {
            _math = closing;
          }
          continue;
        }
        // Reference definitions can resolve text across blank lines.
        _references |= _reference.hasMatch(line);
        _continued |= _container.hasMatch(line);
      }
    }
    _scanned = text.length;
    if (complete && _next < text.length) return _next = text.length;
    return null;
  }
}
