part of 'workbench.dart';

class RecoverySettings {
  const RecoverySettings({
    this.preview = false,
    this.delta = true,
    this.compose = true,
  });
  final bool preview, delta, compose;
  static const fallback = RecoverySettings(delta: false, compose: false);
  static const key = 'local:recovery:v1';
  factory RecoverySettings.decode(String? raw) {
    if (raw == null) return const RecoverySettings();
    final data = obj(jsonDecode(raw));
    if (data.length != 3 ||
        ['preview', 'delta', 'compose'].any((k) => data[k] is! bool)) {
      throw const FormatException('无法核对故障排查选项');
    }
    return RecoverySettings(
      preview: data['preview'],
      delta: data['delta'],
      compose: data['compose'],
    );
  }
  String get encoded =>
      jsonEncode({'preview': preview, 'delta': delta, 'compose': compose});
  RecoverySettings change({bool? preview, bool? delta, bool? compose}) =>
      RecoverySettings(
        preview: preview ?? this.preview,
        delta: delta ?? this.delta,
        compose: compose ?? this.compose,
      );
}

extension LocalRecovery on Workbench {
  bool get useDelta => recovery.delta && preferences.delta;
  Future<void> _readRecovery() async {
    try {
      final stored = await io
          .read(RecoverySettings.key)
          .timeout(const Duration(seconds: 4));
      recovery = RecoverySettings.decode(stored);
      _recoveryRaw = stored;
      recoveryError = '';
    } catch (_) {
      recovery = RecoverySettings.fallback;
      recoveryError = '故障排查设置无法确认，已停用预览、增量读取和在线聊天操作。';
    }
  }

  Future<void> setRecovery(RecoverySettings? next) async {
    if (!_ready ||
        connected ||
        phase.isNotEmpty ||
        savingRecovery ||
        removingComputer ||
        namingComputer) {
      return;
    }
    final ticket = connection;
    savingRecovery = true;
    _changedRecovery();
    try {
      if (next != null) {
        final stored = await io.read(RecoverySettings.key);
        if (recoveryError.isEmpty && stored != _recoveryRaw) {
          throw StateError('设置已变化');
        }
        await io.save(RecoverySettings.key, next.encoded);
      }
      final previous = recovery.preview;
      await _readRecovery();
      if (next != null &&
          next.preview != previous &&
          next.encoded == _recoveryRaw) {
        await setLaunchReading(next.preview);
      }
      if (next != null && next.encoded != _recoveryRaw) {
        throw StateError('未确认保存');
      }
    } catch (_) {
      recovery = RecoverySettings.fallback;
      recoveryError = '未能确认保存，已暂停相关功能。请重新读取后核对。';
    } finally {
      savingRecovery = false;
      if (ticket == connection) _changedRecovery();
    }
  }

  // This is a separate, text-only rendering surface. It never sets view,
  // draftKey, permissions, the event cursor or the active message list.
  Future<void> _preview(Chat chat, int ticket) async {
    bool current() =>
        ticket == generation &&
        reading &&
        connected &&
        view == null &&
        selected?.key == chat.key &&
        !pickerPaused &&
        recovery.preview;
    try {
      final store = await library.shelf(host, scope: scope);
      if (!current() || store == null) return;
      final entries = await store.list();
      if (!current()) return;
      final candidates = entries.where((e) {
        if (e.damaged || e.size > 2 * 1024 * 1024) return false;
        final fields = obj(jsonDecode(e.header));
        final binding = jsonDecode(fields['binding']);
        return fields['scope'] == scope &&
            binding is List &&
            binding.isNotEmpty &&
            binding.first == chat.key;
      }).toList();
      if (candidates.isEmpty) return;
      final proof = await api.page(chat, 'mode=recent&limit=10&indexOnly=1');
      if (!current() ||
          proof['indexOnly'] != true ||
          proof['hasNewer'] == true ||
          proof['gaps'] == true ||
          proof['rows'] is! List ||
          proof['rows'].isNotEmpty) {
        return;
      }
      final fresh = Snapshot(chat, proof);
      checkReading(fresh, null);
      if (fresh.meta['id'] != chat.id ||
          fresh.account.isEmpty ||
          fresh.meta['temporary'] == true ||
          fresh.meta['attachedParent'] != null ||
          fresh.meta['loadingHistory'] == true ||
          fresh.meta['archived'] == true ||
          fresh.meta['cwd'] != chat.row['cwd']) {
        return;
      }
      final entry = candidates
          .where((e) => obj(jsonDecode(e.header))['binding'] == fresh.binding)
          .singleOrNull;
      if (entry == null ||
          (await store.existing(fresh))?.header != entry.header ||
          !current()) {
        return;
      }
      final index = rows(proof['index']);
      if (index.isEmpty ||
          index.length > 100 ||
          index.length != proof['index'].length ||
          index.map((r) => r['key']).toSet().length != index.length) {
        return;
      }
      final saved = await store.read(entry);
      if (!current()) return;
      final byKey = {for (final row in saved.messages) row['key']: row};
      final visible = <Json>[];
      var remaining = 24000;
      for (final item in index.reversed) {
        if (visible.length == 10) break;
        if (!['assistant', 'user'].contains(item['role'])) continue;
        final row = byKey[item['key']];
        if (row == null ||
            row['role'] != item['role'] ||
            row['truncated'] == true ||
            str(item['version']).isEmpty ||
            item['version'] != row['version']) {
          break;
        }
        final text = str(row['text']);
        if (text.trim().isEmpty || text.length > remaining) break;
        visible.add({
          'role': row['role'],
          'text': text,
          if (delegatedInput(row)) 'kind': 'functionCallOutput',
        });
        remaining -= text.length;
      }
      if (visible.isEmpty || !current()) return;
      _opening?.call(Stage.preview);
      previewRows = visible;
      _changedRecovery();
    } catch (_) {
      // A damaged or unverified cache never delays the live page.
    }
  }
}
