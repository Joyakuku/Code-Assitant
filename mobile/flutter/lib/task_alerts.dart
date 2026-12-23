import 'dart:async';
import 'dart:convert';
import 'gateway.dart';
import 'transport.dart';
import 'timing.dart';

abstract interface class AlertPort {
  Future<bool> available({bool request = false});
  Future<bool> post(Json route, String title, String body);
  Future<void> clear(String host);
  Future<Json?> take();
  void listen(void Function()? callback);
}

enum AlertDelivery {
  posted,
  receipt,
  refused;

  bool get accepted => this != refused;
}

class AndroidAlerts implements AlertPort {
  static const channel = PrivateTransport.channel;
  @override
  Future<bool> available({bool request = false}) async =>
      await channel.invokeMethod<bool>(
        request ? 'enableAlerts' : 'alertsAvailable',
      ) ==
      true;
  @override
  Future<bool> post(Json route, String title, String body) async =>
      (await delivery(route, title, body)).accepted;

  Future<AlertDelivery> delivery(Json route, String title, String body) async =>
      switch (await channel.invokeMethod<String>('postAlert', {
        'route': jsonEncode(route),
        'title': title,
        'body': body,
      })) {
        'posted' => AlertDelivery.posted,
        'receipt' => AlertDelivery.receipt,
        _ => AlertDelivery.refused,
      };
  @override
  Future<void> clear(String host) =>
      channel.invokeMethod<void>('clearAlerts', {'host': host});
  @override
  Future<Json?> take() async {
    final raw = await channel.invokeMethod<String>('takeAlert');
    return raw == null ? null : obj(jsonDecode(raw));
  }

  @override
  void listen(void Function()? callback) {
    channel.setMethodCallHandler(
      callback == null
          ? null
          : (call) async {
              if (call.method == 'alertTap') callback();
            },
    );
  }
}

bool validThread(Entry e, String id) => e.deep
    ? id.trim().isNotEmpty &&
          id.length <= 512 &&
          !RegExp(r'[\x00-\x1f\x7f]').hasMatch(id)
    : RegExp(r'^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$').hasMatch(id);

Entry? alertEntry(List<Entry> entries, Json event) {
  final host = str(event['host']);
  return entries
      .where(
        (e) =>
            host == (e.deep ? 'desktop:${e.id}' : e.host) &&
            event['provider'] == e.family &&
            event['clientId'] == (e.deep ? e.id : 'codex') &&
            validThread(e, str(event['threadId'])),
      )
      .singleOrNull;
}

class AlertFeed {
  AlertFeed(
    this.api,
    this.port,
    this.host,
    this.scope,
    this.visible,
    this.report, {
    this.backgroundGeneration,
    this.timing,
    this.discover,
    this.reject,
  });
  final Future<void> Function()? discover;
  final void Function()? reject;
  final int? backgroundGeneration;
  final TimingLog? timing;
  final Gateway api;
  // A foreground feed and its passive successor use the same durable cursor.
  // Serialize the read/post/commit transaction across ownership changes.
  static final _delivery = Expando<Future<void>>();
  Future<void> _deliver() async {
    final pending = _delivery[api.io];
    final done = Completer<void>();
    _delivery[api.io] = done.future;
    try {
      await pending;
      if (!_closed) await _receive();
    } finally {
      done.complete();
      if (_delivery[api.io] == done.future) _delivery[api.io] = null;
    }
  }

  final AlertPort port;
  final String host, scope;
  final List<Entry> Function() visible;
  final void Function(String) report;
  StreamSubscription<void>? _subscription;
  Timer? _poll, _debounce, _retry;
  bool _closed = false, _dirty = false, _reading = false;
  String get key => 'alerts:$scope';

  void close() {
    _closed = true;
    _poll?.cancel();
    _debounce?.cancel();
    _retry?.cancel();
    _subscription?.cancel();
  }

  void start() {
    _watch();
    _poll = Timer.periodic(const Duration(seconds: 45), (_) => refresh());
    unawaited(refresh());
  }

  bool _rejected(Object failure) {
    if (_closed) return true;
    if (failure is GatewayIdentityRejected ||
        failure is GatewayHttpFailure && failure.denied) {
      reject?.call();
      return _closed;
    }
    return false;
  }

  void _watch() {
    if (_closed) return;
    void retry() {
      if (_closed || _retry?.isActive == true) return;
      _retry = Timer(const Duration(seconds: 10), () {
        _watch();
        unawaited(refresh());
      });
    }

    _subscription = api.io
        .updates([
          {'kind': 'notifications'},
        ])
        .listen(
          (_) {
            if (!_closed && _debounce?.isActive != true) {
              _debounce = Timer(const Duration(milliseconds: 200), refresh);
            }
          },
          onDone: retry,
          onError: (Object failure) {
            if (!_rejected(failure)) retry();
          },
          cancelOnError: true,
        );
  }

  Future<void> refresh() async {
    if (_closed) return;
    if (_reading) {
      _dirty = true;
      return;
    }
    _reading = true;
    try {
      do {
        _dirty = false;
        await _deliver();
      } while (!_closed && _dirty);
    } catch (failure) {
      if (!_rejected(failure)) report('暂时无法接收提醒，请检查连接和通知权限');
    } finally {
      _reading = false;
    }
  }

  bool _number(dynamic n) => n is int && n >= 0 && n <= 9007199254740991;
  Future<void> _receive() async {
    final raw = await api.io.read(key);
    if (_closed) return;
    final saved = raw == null ? <String, dynamic>{} : obj(jsonDecode(raw));
    final after = saved['cursor'] ?? 0;
    if (!_number(after)) throw const FormatException();
    await api.authenticate(passive: true);
    if (_closed) return;
    final page = await api.io.request('/api/mobile/events?after=$after');
    if (_closed) return;
    final stream = str(page['streamId']), cursor = page['cursor'];
    final same = stream == saved['streamId'];
    if (stream.isEmpty ||
        stream.length > 128 ||
        !_number(cursor) ||
        same && cursor < after ||
        page['enabled'] is! bool ||
        page['events'] is! List ||
        (page['events'] as List).length > 200) {
      throw const FormatException();
    }
    final enabled = page['enabled'] == true;
    final events = <Json>[];
    if (same && enabled) {
      var last = after;
      for (final event in page['events']) {
        final n = obj(event)['sequence'];
        if (!_number(n) || n <= last || n > cursor) {
          throw const FormatException();
        }
        last = n;
        if (event['unread'] != true) continue;
        if (event['kind'] == 'attention' &&
            const bool.fromEnvironment(
              'ANDROID_TASK_ONLY_ALERTS',
              defaultValue: true,
            )) {
          timing?.alert(event, '应用内异常');
          continue;
        }
        if (const {
          'completion',
          'request',
          'attention',
        }.contains(event['kind'])) {
          events.add(event as Json);
          timing?.alert(event, '收到');
        }
      }
    }
    Future<void> save(int n) =>
        api.io.save(key, jsonEncode({'streamId': stream, 'cursor': n}));
    var allowed = events.isEmpty ? const [] : await api.authenticate();
    var attemptedDiscovery = false;
    if (_closed) return;
    for (final event in events) {
      var entry = alertEntry(visible(), event);
      if (entry == null) {
        // A targeted resume publishes just the current entry. Never advance
        // over another enabled target until discovery has resolved its scope.
        final host = str(event['host']);
        final id = host == 'local'
            ? 'codex'
            : host.startsWith('desktop:')
            ? host.substring(8)
            : host;
        if (!allowed.contains(id) ||
            api.entries.any((e) => e.id == id) ||
            !RegExp(r'^(codex|deepseek)(:[a-f0-9]{32})?$').hasMatch(id) &&
                !Entry.wslId(id) ||
            alertEntry([Entry(id, '', false)], event) == null) {
          continue;
        }
        // Join sidebar discovery if it is running. On failure the unchanged
        // cursor lets the next feed signal or normal poll try again.
        if (attemptedDiscovery || discover == null) return;
        attemptedDiscovery = true;
        await discover!();
        if (_closed) return;
        allowed = await api.authenticate();
        if (_closed) return;
        if (!allowed.contains(id)) continue;
        if (!api.entries.any((e) => e.id == id)) return;
        entry = alertEntry(visible(), event);
        if (entry == null) continue;
      }
      if (!allowed.contains(entry.id)) continue;
      final route = {
        'host': host,
        'scope': scope,
        'entry': entry.id,
        'id': event['threadId'],
        'stream': stream,
        'sequence': event['sequence'],
        'backgroundGeneration': ?backgroundGeneration,
      };
      final title = str(event['title']), body = str(event['body']);
      if (_closed) return;
      final heading = title.isEmpty ? '任务提醒' : title;
      final detail = body.isEmpty ? '电脑任务有新进展' : body;
      final platform = port;
      final AlertDelivery outcome;
      try {
        outcome = platform is AndroidAlerts
            ? await platform.delivery(route, heading, detail)
            : await platform.post(route, heading, detail)
            ? AlertDelivery.posted
            : AlertDelivery.refused;
      } catch (_) {
        timing?.alert(event, '投递未确认');
        rethrow;
      }
      timing?.alert(event, switch (outcome) {
        AlertDelivery.posted => '已提交系统',
        AlertDelivery.receipt => '已有回执，未重复提醒',
        AlertDelivery.refused => '系统未接受',
      });
      if (!outcome.accepted) throw StateError('通知不可用');
      if (_closed) return;
      await save(event['sequence']);
      if (_closed) return;
    }
    if (!same || cursor != after) await save(cursor);
    if (!_closed) {
      report(
        !enabled
            ? '电脑尚未开启手机通知'
            : await port.available()
            ? '按后台保持设置接收任务提醒'
            : '请在系统设置中允许任务提醒',
      );
    }
  }
}
