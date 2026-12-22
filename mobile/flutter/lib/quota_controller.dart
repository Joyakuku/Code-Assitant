part of 'workbench.dart';

/// One foreground observation shared by the drawer and its settings detail.
/// A rebuild or reconnection may invalidate it, but cannot initiate a request.
class QuotaController extends ChangeNotifier {
  QuotaController(this._w) {
    _w.addListener(_recheck);
  }
  final Workbench _w;
  final _drawer = Object();
  final _readers = <Object>{};
  QuotaView view = const QuotaView();
  Timer? _expiry;
  int _revision = 0;
  Object? _owner;
  bool busy = false;
  bool get available =>
      _w.connected &&
      !_w.recovering &&
      !_w.suspended &&
      !_w.pickerPaused &&
      !_w._disposed &&
      _w.entry != null;
  Object get _key => (
    _w.scope,
    _w.connection,
    _w.generation,
    _w.entry?.id,
    _w.view?.account,
    _w.view?.binding,
  );

  void drawer(bool open) => observe(_drawer, open);
  void observe(Object owner, bool enabled) {
    if (enabled) {
      if (_readers.add(owner) && view.lifetime == 0) load();
    } else {
      _readers.remove(owner);
      if (_readers.isEmpty && busy) {
        _clear();
        // A settings element can be unmounted during tree finalization.
        final ticket = _revision;
        scheduleMicrotask(() {
          if (ticket == _revision && hasListeners) notifyListeners();
        });
      }
    }
  }

  void _recheck() {
    if (_owner != null && (!available || _owner != _key)) {
      _clear();
      notifyListeners();
    }
  }

  void _clear() {
    _expiry?.cancel();
    _revision++;
    _owner = null;
    busy = false;
    view = const QuotaView();
  }

  Future<void> load({bool refresh = false}) async {
    if (busy || _readers.isEmpty || !available) return;
    _clear();
    final entry = _w.entry!.id;
    final api = _w.api;
    _owner = _key;
    final ticket = _revision;
    bool current() => ticket == _revision && available && _owner == _key;
    busy = true;
    notifyListeners();
    var next = const QuotaView(message: '暂时无法读取额度');
    try {
      if (!api.supportsQuota) {
        next = const QuotaView(message: '当前网关不支持额度查询');
        return;
      }
      final enabled = await api.authenticate();
      if (!current() || !enabled.contains(entry) || !api.supportsQuota) return;
      final wallet = api.supportsWallet;
      final keyQuota = api.supportsKeyQuota;
      final suffix = [
        if (wallet) '&wallet=1',
        if (keyQuota) '&keyQuota=1',
        if (wallet && refresh) '&refresh=1',
      ].join();
      final elapsed = Stopwatch()..start();
      final wire = await _w.io.request(
        '/api/account/quota?client=${Uri.encodeQueryComponent(entry)}$suffix',
      );
      if (!current() ||
          wallet != api.supportsWallet ||
          keyQuota != api.supportsKeyQuota) {
        return;
      }
      final result = readQuota(
        wire,
        walletEntry: wallet ? entry : null,
        keyQuota: keyQuota,
      );
      if (result.lifetime > 0) {
        final remaining = Duration(seconds: result.lifetime) - elapsed.elapsed;
        if (remaining <= Duration.zero) return;
        _expiry = Timer(remaining, () {
          if (_revision != ticket) return;
          _clear();
          notifyListeners();
        });
      }
      next = result;
    } catch (_) {
      // An optional quota read cannot affect the active conversation.
    } finally {
      if (ticket == _revision) {
        if (current()) {
          view = next;
          busy = false;
        } else {
          _clear();
        }
        notifyListeners();
      }
    }
  }

  @override
  void dispose() {
    _clear();
    _w.removeListener(_recheck);
    super.dispose();
  }
}
