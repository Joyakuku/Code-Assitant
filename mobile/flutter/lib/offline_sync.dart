part of 'workbench.dart';

extension OfflineSync on Workbench {
  bool get _eligible {
    final s = view;
    return connected &&
        !suspended &&
        !pickerPaused &&
        archiveAvailable &&
        preferences.syncSaved &&
        !preferencesInvalid &&
        s != null &&
        s.meta['status'] == 'idle' &&
        s.meta['notFullyIdle'] != true &&
        messages.isNotEmpty;
  }

  void _scheduleSync() {
    _syncTimer?.cancel();
    if (!_eligible) {
      if (!preferences.syncSaved) syncIssue = '';
      return;
    }
    final signature = jsonEncode([
      generation,
      messages.last['key'],
      messages.last['version'],
      messages.length,
    ]);
    if (_synced == signature) return;
    _syncTimer = Timer(const Duration(seconds: 2), () => updateSaved());
  }

  Future<void> updateSaved() async {
    _syncTimer?.cancel();
    if (!_eligible || _syncing == generation) return;
    final s = view!, ticket = generation;
    _syncing = ticket;
    bool current() => ticket == generation && _eligible && identical(s, view);
    try {
      final shelf = await library.shelf(host, scope: scope);
      if (!current() || shelf == null) return;
      final previous = await shelf.existing(s);
      if (!current() || previous == null) return;
      final fresh = await verifyTarget(s, ticket, writable: false);
      if (!current()) return;
      if (fresh.meta['status'] != 'idle' ||
          fresh.meta['notFullyIdle'] == true ||
          fresh.wire['temporary'] == true ||
          fresh.wire['attachedParent'] != null ||
          fresh.wire['loadingHistory'] == true ||
          fresh.wire['readable'] == false ||
          fresh.meta['readable'] == false ||
          fresh.meta['loadingHistory'] == true ||
          fresh.meta['temporary'] == true ||
          fresh.meta['attachedParent'] != null ||
          fresh.wire['rows'] is! List ||
          rows(fresh.wire['rows']).length !=
              (fresh.wire['rows'] as List).length) {
        throw StateError('会话不可用');
      }
      final page = rows(fresh.wire['rows']);
      final boundary = page.indexWhere((r) => r['key'] == fresh.wire['before']);
      if (boundary > 0) page.removeRange(0, boundary);
      if (page.isEmpty ||
          page.length > messages.length ||
          jsonEncode(page) !=
              jsonEncode(
                messages.skip(messages.length - page.length).toList(),
              )) {
        throw StateError('消息已变化');
      }
      await shelf.append(fresh, page, previous, scope: scope, current: current);
      if (current()) {
        _synced = jsonEncode([
          generation,
          messages.last['key'],
          messages.last['version'],
          messages.length,
        ]);
        syncIssue = '';
      }
    } catch (_) {
      if (current()) syncIssue = '本次更新未确认。请查看离线记录，历史不连续时需手动重新保存。';
    } finally {
      if (_syncing == ticket) _syncing = null;
      if (current()) _offlineChanged();
    }
  }
}
