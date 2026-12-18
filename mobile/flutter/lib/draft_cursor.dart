import 'dart:convert';
import 'dart:async';
import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'transport.dart';

/// A selection is a local hint, never part of a draft's delivery identity.
/// Keep both directed offsets. Never restore an input method's composing range.
class DraftCursor {
  static bool valid(String text, TextSelection selection) {
    if (!selection.isValid || selection.end > text.length) return false;
    bool boundary(int n) =>
        n == 0 ||
        n == text.length ||
        !((text.codeUnitAt(n - 1) & 0xfc00) == 0xd800 &&
            (text.codeUnitAt(n) & 0xfc00) == 0xdc00);
    return boundary(selection.start) && boundary(selection.end);
  }

  static TextEditingValue value(String text, TextSelection? selection) =>
      TextEditingValue(
        text: text,
        selection: selection != null && valid(text, selection)
            ? selection
            : TextSelection.collapsed(offset: text.length),
      );

  static TextSelection? position(String text, TextSelection? selection) =>
      selection == null ||
          !valid(text, selection) ||
          selection.isCollapsed && selection.end == text.length
      ? null
      : selection;

  static String _digest(String text) =>
      sha256.convert(utf8.encode(text)).toString();
  static String? encode(String text, TextSelection? selection) {
    final s = position(text, selection);
    return s == null
        ? null
        : jsonEncode([
            1,
            _digest(text),
            s.baseOffset,
            s.extentOffset,
            s.affinity == TextAffinity.upstream,
            s.isDirectional,
          ]);
  }

  static TextSelection? parse(String text, String? raw) {
    if (text.isEmpty || raw == null || raw.length > 180) return null;
    try {
      if (jsonDecode(raw) case [
        1,
        String hash,
        int base,
        int extent,
        bool upstream,
        bool directed,
      ]) {
        if (hash == _digest(text)) {
          return position(
            text,
            TextSelection(
              baseOffset: base,
              extentOffset: extent,
              affinity: upstream
                  ? TextAffinity.upstream
                  : TextAffinity.downstream,
              isDirectional: directed,
            ),
          );
        }
      }
    } catch (_) {
      /* Older or damaged position metadata must not hide a draft. */
    }
    return null;
  }
}

/// One in-flight write and one latest value per editor. Route changes can
/// await a pending write without persisting text, or reopening the keyboard.
class DraftCursors {
  DraftCursors(this.io);
  final Transport io;
  final _pending = <String, Future<void>>{};
  final _latest = <String, TextEditingValue?>{};
  Future<void> write(String key, String text, TextSelection? selection) {
    final port = io;
    if (port is PrivateTransport) {
      return port
          .queueEdit('cursor:$key', DraftCursor.encode(text, selection))
          .catchError((Object _) {
            /* Optional caret hint. */
          });
    }
    _latest[key] = selection == null
        ? null
        : DraftCursor.value(text, selection);
    return _pending.putIfAbsent(
      key,
      () => Future.microtask(() async {
        try {
          while (_latest.containsKey(key)) {
            final next = _latest.remove(key);
            try {
              await io.save(
                'cursor:$key',
                next == null
                    ? null
                    : DraftCursor.encode(next.text, next.selection),
              );
            } catch (_) {
              /* Position loss must not interrupt editing or delivery. */
            }
          }
        } finally {
          _pending.remove(key);
        }
      }),
    );
  }

  Future<void> drain(String key) async {
    while (_pending.containsKey(key)) {
      await _pending[key];
    }
  }

  Future<TextSelection?> read(String key, String text) async {
    while (_pending.containsKey(key)) {
      await _pending[key];
    }
    if (text.isEmpty) return null;
    try {
      return DraftCursor.parse(text, await io.read('cursor:$key'));
    } catch (_) {
      return null;
    }
  }
}
