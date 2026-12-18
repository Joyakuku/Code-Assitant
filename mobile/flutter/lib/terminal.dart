import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'gateway.dart';
import 'terminal_editor.dart';
import 'transport.dart';
import 'workbench.dart';

final _uuid = RegExp(r'^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$');

extension TerminalAccess on Snapshot {
  bool get canTerminal =>
      !deep &&
      writable &&
      _uuid.hasMatch(chat.id) &&
      chat.entry.codex &&
      caps['terminal'] != false &&
      str(meta['cwd']).isNotEmpty &&
      chat.row['cwd'] == meta['cwd'] &&
      [meta, chat.row].every(
        (r) =>
            (r['attachedParent'] == null || r['attachedParent'] == false) &&
            str(r['attachedParentId']).isEmpty &&
            r['temporary'] != true,
      );
}

enum TerminalPhase { ready, checking, live, paused, ended, missing }

void _check(bool ok) {
  if (!ok) throw StateError('终端状态已变化');
}

bool _boundary(String text, int i) =>
    i >= 0 &&
    i <= text.length &&
    (i == text.length || text.codeUnitAt(i) & 0xfc00 != 0xdc00);

typedef Completion = ({String label, String insert, int start, int end});
typedef PathMatches = ({List<Completion> items, bool truncated});
PathMatches completions(Json data, String text, int cursor) {
  final start = data['replaceStart'],
      end = data['replaceEnd'],
      items = data['candidates'];
  _check(
    start is int &&
        end is int &&
        start <= cursor &&
        end >= cursor &&
        _boundary(text, start) &&
        _boundary(text, end) &&
        _boundary(text, cursor) &&
        items is List &&
        items.length <= 80 &&
        data['truncated'] is bool,
  );
  bool safe(String value, int limit) =>
      value.isNotEmpty &&
      value.length <= limit &&
      !RegExp(
        r'[\x00-\x1f\x7f-\x9f\u202a-\u202e\u2066-\u2069]',
      ).hasMatch(value);
  final result = <Completion>[];
  for (final row in rows(items)) {
    final label = str(row['label']), insert = str(row['insertText']);
    if (safe(label, 1024) && safe(insert, 8192)) {
      result.add((
        label: label,
        insert: insert,
        start: start as int,
        end: end as int,
      ));
    }
  }
  final prefix = str(data['commonPrefixInsertText']);
  final partial = data['truncated'] == true || result.length != items.length;
  if (!partial && result.length > 1 && safe(prefix, 8192)) {
    return (
      items: [
        (label: prefix, insert: prefix, start: start as int, end: end as int),
      ],
      truncated: false,
    );
  }
  return (items: result, truncated: partial);
}

String terminalDraft(String text, bool bracketed) {
  _check(
    text.isNotEmpty &&
        text.length <= 65520 &&
        !RegExp(r'[\x00-\x08\x0b\x0c\x0e-\x1f\x7f-\x9f]').hasMatch(text),
  );
  final normalized = text.replaceAll(RegExp(r'\r?\n'), '\r');
  return bracketed ? '\x1b[200~$normalized\x1b[201~\r' : '$normalized\r';
}

// The bookmark survives route disposal. No command, output or draft is saved.
class _Slot {
  TerminalLink? owner;
  Future<void> saving = Future.value();
}

final _slots = Expando<_Slot>();

class TerminalLink extends ChangeNotifier {
  TerminalLink(this.w, this.render)
    : snapshot = w.view!,
      key = 'pty:${w.draftKey}',
      _slot = (_slots[w] ??= _Slot()) {
    _check(
      w.recovery.compose &&
          snapshot.canTerminal &&
          w.connected &&
          _slot.owner == null,
    );
    _slot.owner = this;
    w.addListener(_changed);
  }
  final Workbench w;
  final Snapshot snapshot;
  final String key;
  final _Slot _slot;
  final void Function(bool reset, String output) render;
  TerminalPhase phase = TerminalPhase.ready;
  String id = '', message = '项目终端';
  int cursor = 0, _epoch = 0, _generation = -1;
  bool uncertain = false, busy = false, _disposed = false, _returning = false;
  Timer? _timer;
  (int, int) size = (80, 24);
  String get route => '${snapshot.chat.route('terminal')}&mode=pty';
  bool get current =>
      !_disposed &&
      _slot.owner == this &&
      w.connected &&
      w.recovery.compose &&
      w.view?.canTerminal == true &&
      key == 'pty:${w.draftKey}' &&
      w.generation == _generation;
  bool get live => phase == TerminalPhase.live && current;
  bool get canDisplay =>
      current && (phase == TerminalPhase.live || phase == TerminalPhase.ended);
  TerminalEditor? get editor {
    if (!live) return null;
    final stored = w.terminalEditors[key];
    return stored?.id == id ? stored : null;
  }

  bool get canInput => live && !uncertain && !busy;
  bool _valid(int t) => t == _epoch && current;
  void _guard(int t) => _check(_valid(t));
  void _set(TerminalPhase next, String text) {
    if (next == TerminalPhase.live) {
      if (w.terminalEditors[key]?.id != id) {
        w.terminalEditors[key] = TerminalEditor(id, snapshot.chat.key);
      }
      if (uncertain) w.terminalEditors[key]!.direct = false;
    } else if (next == TerminalPhase.ready ||
        next == TerminalPhase.ended ||
        next == TerminalPhase.missing) {
      w.terminalEditors.remove(key);
    }
    phase = next;
    message = text;
    if (!_disposed) notifyListeners();
  }

  void _halt(TerminalPhase state, String text) {
    ++_epoch;
    _timer?.cancel();
    busy = false;
    _set(state, text);
  }

  void _changed() {
    if (_disposed) return;
    if (!current && phase != TerminalPhase.paused) {
      _returning =
          w.suspended &&
          (phase == TerminalPhase.live || phase == TerminalPhase.checking);
      _halt(TerminalPhase.paused, '已暂停，请核对原终端');
    }
    if (_returning &&
        w.recovery.compose &&
        w.connected &&
        w.view?.canTerminal == true &&
        key == 'pty:${w.draftKey}') {
      _returning = false;
      unawaited(attach());
    }
  }

  Future<void> _verify(int t) async {
    _guard(t);
    try {
      final fresh = await w.verifyTarget(snapshot, _generation);
      _guard(t);
      _check(fresh.canTerminal);
    } on StateError {
      if (_valid(t)) {
        w.terminalEditors.remove(key);
        _halt(TerminalPhase.paused, '请核对原会话和终端权限');
      }
      rethrow;
    }
  }

  Future<void> _save(int t, {bool clear = false, bool locked = false}) async {
    _guard(t);
    final next = clear ? null : jsonEncode({'id': id, 'uncertain': locked});
    final saving = w.io.save(key, next);
    _slot.saving = saving.catchError((Object _) {});
    await saving;
    _guard(t);
    uncertain = locked;
    if (clear) id = '';
  }

  Future<Json> _post(int t, String action, [Json fields = const {}]) async {
    _guard(t);
    final data = await w.io.request(route, {
      'action': action,
      'id': id,
      ...fields,
    });
    _guard(t);
    return data;
  }

  void _source(Json data) {
    _check(
      data['mode'] == 'pty' &&
          data['host'] == snapshot.chat.entry.host &&
          data['cwd'] == snapshot.meta['cwd'],
    );
  }

  Future<Json> _poll(int t, {bool wait = false}) async {
    _guard(t);
    final data = await w.io.request(
      '$route&id=$id&after=$cursor&waitMs=${wait ? 1000 : 0}',
    );
    _guard(t);
    _source(data);
    return data;
  }

  void _failed(int t, Object error) {
    if (!_valid(t)) return;
    if (error is GatewayHttpFailure && error.denied) {
      w.terminalEditors.remove(key);
      _halt(TerminalPhase.paused, '请核对原会话和终端权限');
    } else if (error is TerminalMissing && id.isNotEmpty) {
      _halt(TerminalPhase.missing, '原终端已失效，未重新启动');
    } else {
      _halt(
        TerminalPhase.paused,
        uncertain ? '输入结果未知，请核对原终端' : '连接未确认，请核对会话和权限',
      );
    }
  }

  Future<void> attach({bool create = false}) async {
    if (_disposed ||
        busy ||
        phase == TerminalPhase.checking ||
        phase == TerminalPhase.live ||
        create && phase != TerminalPhase.ready) {
      return;
    }
    _generation = w.generation;
    if (!current) {
      _set(TerminalPhase.paused, '请返回原会话重新打开');
      return;
    }
    final t = ++_epoch;
    _set(TerminalPhase.checking, '核对终端中');
    try {
      await _slot.saving;
      _guard(t);
      final raw = await w.io.read(key);
      _guard(t);
      cursor = 0;
      if (raw == null) {
        id = '';
        uncertain = false;
        if (!create) {
          _set(TerminalPhase.ready, '项目终端');
          return;
        }
        await _verify(t);
        final info = await w.io.request(route);
        _guard(t);
        _source(info);
        _check(info['directory'] == 'project');
        id = uuid.v4();
        await _save(t);
        final data = await _post(t, 'open', {
          'cols': size.$1,
          'rows': size.$2,
          'directory': 'project',
        });
        _source(data);
        _receive(t, data, first: true);
      } else {
        final mark = obj(jsonDecode(raw));
        _check(_uuid.hasMatch(str(mark['id'])) && mark['uncertain'] is bool);
        id = mark['id'];
        uncertain = mark['uncertain'];
        await _verify(t);
        _receive(t, await _poll(t), first: true);
      }
    } catch (e) {
      _failed(t, e);
    }
  }

  void _receive(int t, Json data, {bool first = false}) {
    _guard(t);
    final next = data['cursor'], out = data['output'], reset = data['reset'];
    _check(
      next is int &&
          next >= 0 &&
          next <= 1000000000000 &&
          out is String &&
          out.length <= 524288 &&
          reset is bool &&
          data['running'] is bool &&
          (reset
              ? next >= out.runes.length
              : next - cursor == out.runes.length),
    );
    if (first || reset || out.isNotEmpty) render(first || reset, out);
    _guard(t);
    cursor = next;
    if (data['running'] == false) {
      _halt(TerminalPhase.ended, uncertain ? '已退出，最后的输入未确认' : '终端已退出');
      return;
    }
    if (first) _set(TerminalPhase.live, uncertain ? '输入结果待核对' : '已连接');
    if (_valid(t)) {
      _timer = Timer(const Duration(milliseconds: 40), () async {
        try {
          _receive(t, await _poll(t, wait: true));
        } catch (e) {
          _failed(t, e);
        }
      });
    }
  }

  Future<bool> _write(
    Future<void> Function(int) operation, {
    bool review = false,
  }) async {
    if (!live || busy || uncertain != review) return false;
    final t = _epoch;
    busy = true;
    notifyListeners();
    try {
      await _verify(t);
      await operation(t);
      _guard(t);
      return true;
    } catch (e) {
      _failed(t, e);
      return false;
    } finally {
      if (_valid(t)) {
        busy = false;
        notifyListeners();
      }
    }
  }

  Future<bool> send(String data) {
    if (data.isEmpty || data.length > 65536) return Future.value(false);
    return _write((t) async {
      await _save(t, locked: true);
      for (int start = 0; start < data.length;) {
        int end = (start + 3000).clamp(0, data.length);
        if (!_boundary(data, end)) end--;
        final ack = await _post(t, 'input', {
          'inputId': uuid.v4(),
          'data': data.substring(start, end),
        });
        _check(ack['accepted'] == true);
        start = end;
      }
      await _save(t);
    });
  }

  Future<bool> acknowledge() => _write((t) async {
    final state = await _poll(t);
    _check(state['running'] == true);
    await _save(t);
    message = '已连接';
  }, review: true);

  Future<bool> resize(int cols, int rows) {
    if (cols < 2 || rows < 2 || cols > 500 || rows > 300) {
      return Future.value(false);
    }
    return _write((t) async {
      _check(
        (await _post(t, 'resize', {'cols': cols, 'rows': rows}))['resized'] ==
            true,
      );
      size = (cols, rows);
    });
  }

  Future<PathMatches> complete(String text, int cursor) async {
    _check(
      canInput &&
          text.isNotEmpty &&
          text.runes.length <= 4096 &&
          !RegExp(r'[\r\n\x00]').hasMatch(text) &&
          _boundary(text, cursor),
    );
    final t = _epoch;
    try {
      await _verify(t);
      _check(canInput);
      final result = await _post(t, 'complete', {
        'text': text,
        'selectionStart': cursor,
      });
      _check(canInput);
      return completions(result, text, cursor);
    } on GatewayHttpFailure catch (error) {
      if (error.denied) _failed(t, error);
      rethrow;
    }
  }

  Future<void> end() async {
    if (!current ||
        busy ||
        id.isEmpty ||
        ![
          TerminalPhase.live,
          TerminalPhase.ended,
          TerminalPhase.missing,
        ].contains(phase)) {
      return;
    }
    final close = live;
    _halt(TerminalPhase.checking, '正在核对原终端');
    final t = _epoch;
    try {
      await _verify(t);
      if (close) {
        final latest = await _poll(t);
        _check(latest['running'] is bool);
        if (latest['running'] == true) {
          _check((await _post(t, 'close'))['closed'] == true);
        }
      }
      await _save(t, clear: true);
      cursor = 0;
      _set(TerminalPhase.ready, '已结束，可新建终端');
    } catch (e) {
      _failed(t, e);
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    ++_epoch;
    w.removeListener(_changed);
    if (_slot.owner == this) _slot.owner = null;
    super.dispose();
  }
}
