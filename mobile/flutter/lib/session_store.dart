part of 'workbench.dart';

/// One document per bound reader. No controller, access token or file handle.
/// Replacing text, even with the same final value, invalidates a sent revision.
final class SessionEditor {
  String? _text;
  String? get text => _text;
  set text(String? value) {
    _text = value;
    revision++;
  }

  int revision = 0;
  TextSelection? selection;
  bool dirty = false;

  void change(String value, TextSelection? range) {
    text = value;
    selection = DraftCursor.position(value, range);
    dirty = true;
  }
}

/// One active root. Online rows and their grants are dropped as a unit.
/// Only the filtered projection and its editor survive transport teardown.
final class SessionStore {
  SessionEditor editor = SessionEditor();
  LaunchReading? local;
  List<Json> rows = const [];
  ReadingPosition? anchor;
  TurnLayout? layout;
  List<(String, String)> expanded = const [];
  Map<String, String> headers = const {};
  final comments = <(String, String, String), List<Json>>{};

  void releaseOnline() {
    rows = const [];
    anchor = null;
    layout = null;
    comments.clear();
    headers = const {};
    expanded = const [];
    editor = local?.editor ?? SessionEditor();
  }

  void bindEditor(
    String key,
    String saved,
    TextSelection? selection, {
    required bool allowChanges,
  }) {
    final held = local;
    if (held != null &&
        held.editorKey == key &&
        held.input != null &&
        (held.edited && allowChanges || held.input == saved)) {
      editor = held.editor;
    } else {
      editor = SessionEditor()
        ..change(saved, selection)
        ..dirty = false;
    }
  }

  void record(TurnLayout value) {
    layout = value;
    headers = {
      for (final e in value.headers.entries)
        str(e.key['key']): e.value.count == 0
            ? e.value.label
            : '思考与执行${e.value.label.isEmpty ? "" : " · ${e.value.label}"}',
    };
    expanded = [
      for (final h in value.headers.values.where((h) => h.open).take(10))
        (h.id.$2, h.id.$3),
    ];
  }
}
