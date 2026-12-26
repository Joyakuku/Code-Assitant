import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:uuid/uuid.dart';
import 'release_package.dart';
import 'transport.dart';

enum UpdateStep {
  current,
  incompatible,
  available,
  paused,
  interrupted,
  verifying,
  preparing,
  authorization,
  signature,
  installation,
  permission,
  downloaded,
}

/// A UI hint about a native handoff, never an authorization token. Retained
/// across a trip to Settings only for the same account, package and signer.
class _InstallHandoff {
  _InstallHandoff(this.scope, this.signer, this.release);
  final String scope, signer;
  final Release release;
  bool permission = false;
  bool matches(String owner, InstalledApp app) =>
      owner == scope && release.package == app.package && signer == app.signer;
}

/// One owner at a time. The updater cannot reconnect, start a node, or join a
/// background reader. It uses the already authenticated foreground transport.
class ReleaseController extends ChangeNotifier {
  ReleaseController(this.io, {ReleaseVerifier? verifier})
    : _verifier = verifier ?? ReleaseVerifier();
  final Transport io;
  final ReleaseVerifier _verifier;
  int _epoch = 0;
  Timer? _timer;
  Future<void> _lane = Future.value();
  bool Function() _active = () => false;
  Future<bool> Function() _canInstall = () async => false;
  String _scope = '', _settings = '', _skipped = '', _paused = '';
  String? _operation;
  InstalledApp? app;
  Release? latest, gateway, _transfer;
  bool get gatewayNewer =>
      gateway != null && gateway!.build > gateway!.data['gatewayBuild'];
  bool get pendingSignature =>
      _differentReceipt ||
      _operation != null && (latest?.state != 'installed' || _receiptDenied);
  bool _differentReceipt = false;
  bool get canReviewSignature => pendingSignature && !_differentReceipt;
  _InstallHandoff? _handoff;
  bool get installerPending =>
      app != null && _handoff?.matches(_scope, app!) == true;
  bool get permissionPending => installerPending && _handoff!.permission;
  String _gatewayPaused = '', _cancelled = '';
  final _unconfirmed = <String>{};
  final _interrupted = <String>{};

  UpdateStep step(Release r) {
    final desktop = r.platform == 'gateway';
    if (desktop ? !gatewayNewer : !newer) return UpdateStep.current;
    if (!r.compatible) return UpdateStep.incompatible;
    if (!desktop) {
      if (pendingSignature) return UpdateStep.signature;
      if (installerPending && _handoff!.release.id == r.id) {
        return permissionPending
            ? UpdateStep.permission
            : UpdateStep.installation;
      }
      if (downloaded) {
        return r.authorized ? UpdateStep.downloaded : UpdateStep.authorization;
      }
    } else if (r.ready) {
      return UpdateStep.downloaded;
    }
    if (_unconfirmed.contains(r.id)) return UpdateStep.verifying;
    if (desktop
        ? _gatewayPaused == r.id
        : _paused == r.id && _cancelled != r.id) {
      return UpdateStep.paused;
    }
    if (r.state == 'downloading') return UpdateStep.preparing;
    if (_interrupted.contains(r.id) || r.state == 'failed') {
      return UpdateStep.interrupted;
    }
    return UpdateStep.available;
  }

  bool _receiptDenied = false;
  String get gatewayVersion => str((gateway ?? latest)?.data['gatewayVersion']);
  bool busy = false, checking = true, automatic = true, autoDownload = false;
  String message = '', failure = '';
  double? progress;
  bool get online => _active() && WidgetsBindingState.foreground;
  bool get newer => latest != null && app != null && latest!.build > app!.build;
  bool get skipped => latest != null && latest!.id == _skipped;
  bool get notifyUpdate => online && newer && !skipped;
  bool get transferring => busy && !checking && !_installing;
  bool _installing = false;
  bool downloaded = false;
  String get _operationKey => 'release-operation:$_settings';

  void pause() {
    _timer?.cancel();
    _epoch++;
    _active = () => false;
    _canInstall = () async => false;
    _operation = null;
    _receiptDenied = _differentReceipt = false;
    _gatewayPaused = _cancelled = '';
    _unconfirmed.clear();
    _interrupted.clear();
    latest = gateway = _transfer = null;
    app = null;
    _scope = _settings = _skipped = _paused = message = failure = '';
    busy = downloaded = _installing = autoDownload = false;
    checking = automatic = true;
    progress = null;
    notifyListeners();
  }

  @override
  void dispose() {
    _timer?.cancel();
    _epoch++;
    _active = () => false;
    super.dispose();
  }

  void attach(
    String scope,
    bool Function() active,
    Future<bool> Function() canInstall,
  ) {
    pause();
    _scope = scope;
    _active = active;
    _canInstall = canInstall;
    _run((ticket) async {
      final installed = await InstalledApp.read();
      _guard(ticket);
      if (_handoff?.matches(scope, installed) != true) _handoff = null;
      app = installed;
      _settings = 'release-settings:$scope:${installed.channel}';
      final raw = await io.read(_settings);
      _guard(ticket);
      final prefs = raw == null ? <String, dynamic>{} : jsonDecode(raw) as Json;
      automatic = prefs['check'] != false;
      autoDownload = prefs['download'] == true;
      _skipped = str(prefs['skip']);
      _paused = str(prefs['pause']);
      _cancelled = str(prefs['cancelled']);
      if (automatic) await _check(ticket, false);
    });
    _timer = Timer.periodic(const Duration(hours: 6), (_) {
      if (online && automatic && !busy) check(manual: false);
    });
  }

  void _guard(int ticket) {
    if (ticket != _epoch || !online) throw const _Interrupted();
  }

  Future<void> _run(
    Future<void> Function(int) action, {
    bool install = false,
    bool transfer = false,
  }) async {
    if (busy || !online) return;
    final ticket = ++_epoch;
    busy = true;
    _installing = install;
    checking = !transfer && !install;
    message = failure = '';
    progress = null;
    notifyListeners();
    try {
      await action(ticket);
    } catch (e) {
      if (ticket != _epoch || e is _Interrupted) return;
      final transfer = _transfer;
      if (transfer != null && !install && !_unconfirmed.contains(transfer.id)) {
        _interrupted.add(transfer.id);
      }
      failure = switch (e) {
        FormatException() => '版本或签名校验失败，请重新检查更新。',
        GatewayHttpFailure(status: 403) => '设备未获授权，请在电脑上核对。',
        GatewayHttpFailure(status: 409) => '更新文件或权限已变化，请检查更新。',
        GatewayHttpFailure(status: 404) => '电脑没有此版本，请重新检查更新。',
        FileSystemException() => '无法写入安装包，请检查手机存储空间。',
        PlatformException() => '无法验证或打开安装包，请核对签名、版本及机型。',
        _UpdateError(:final reason) => reason,
        _ =>
          _operation != null && install
              ? '签名结果待核对，请检查更新。'
              : '暂时无法连接更新服务，请稍后重试。',
      };
    } finally {
      if (ticket == _epoch) {
        busy = checking = _installing = false;
        _transfer = null;
        progress = null;
        notifyListeners();
      }
    }
  }

  Future<void> preferences({bool? check, bool? download, bool? skip}) =>
      _run((ticket) async {
        final nextCheck = check ?? automatic,
            nextDownload = download ?? autoDownload;
        final nextSkip = skip == null
            ? _skipped
            : skip
            ? latest!.id
            : '';
        final nextPause = download == true ? '' : _paused;
        await _save(nextCheck, nextDownload, nextSkip, nextPause);
        _guard(ticket);
        automatic = nextCheck;
        autoDownload = nextDownload;
        _skipped = nextSkip;
        _paused = nextPause;
        if (check == true || download == true && automatic) {
          await _check(ticket, false);
        }
      });

  Future<void> _save(bool check, bool download, String skip, String paused) =>
      io.save(
        _settings,
        jsonEncode({
          'check': check,
          'download': download,
          'skip': skip,
          'pause': paused,
          if (_cancelled.isNotEmpty && paused == _cancelled)
            'cancelled': _cancelled,
        }),
      );

  Future<Release> _query(
    int ticket,
    String action, {
    Json? args,
    Release? expected,
    bool desktop = false,
  }) async {
    _guard(ticket);
    final platform = expected?.platform ?? (desktop ? 'gateway' : 'android');
    final channel = platform == 'gateway' ? 'public' : app!.channel;
    final raw = await io.request('/api/releases/$action', {
      'platform': platform,
      'channel': channel,
      ...?args,
    });
    _guard(ticket);
    final r = await _verifier.verify(raw, channel, platform: platform);
    _guard(ticket);
    if (platform == 'android' && r.package != app!.package) {
      throw const _UpdateError('该版本属于另一安装包，请使用与本机包名和签名一致的版本。');
    }
    if (expected != null &&
        (expected.id != r.id ||
            expected.seq != r.seq ||
            expected.device != r.device ||
            !r.compatible)) {
      throw const FormatException();
    }
    final key = 'release-highest:$platform:$channel',
        prior = await io.read(key);
    _guard(ticket);
    if (prior != null) r.checkWatermark(jsonDecode(prior) as Json);
    final current = jsonEncode({'seq': r.seq, 'build': r.build, 'id': r.id});
    if (prior != current) await io.save(key, current);
    _guard(ticket);
    return r;
  }

  Future<void> check({bool manual = true}) =>
      _run((ticket) => _check(ticket, manual));
  Future<void> _check(
    int ticket,
    bool manual, {
    bool allowDownload = true,
  }) async {
    latest = null;
    downloaded = false;
    final r = await _query(
      ticket,
      'check',
      args: manual ? {'manual': true} : null,
    );
    final raw = await io.read(_operationKey);
    _guard(ticket);
    final saved = raw == null ? <String, dynamic>{} : jsonDecode(raw) as Json;
    _operation =
        saved['seq'] == r.seq &&
            saved['id'] == r.id &&
            saved['device'] == r.device
        ? saved['operation'] as String?
        : null;
    _differentReceipt = raw != null && _operation == null;
    latest = r;
    if (_differentReceipt) {
      message = '上次签名属于其他版本或设备，请在电脑上核对后再处理。';
      return;
    }
    if (!newer) {
      message = '已是最新版本';
      if (raw != null && app?.build == r.build && app?.version == r.version) {
        await io.save(_operationKey, null);
        _guard(ticket);
        _operation = null;
      }
      return;
    }
    if (!r.compatible) {
      message = '请先在电脑上升级网关，再检查更新。';
      return;
    }
    await _reconcile(ticket, r, allowDownload: allowDownload);
  }

  // A manual review can read the original receipt or the current download
  // status. It never starts a download, signature, or Android installer.
  Future<void> review(Release expected) => _run((ticket) async {
    final desktop = expected.platform == 'gateway';
    if (!identical(expected, desktop ? gateway : latest) ||
        !expected.compatible) {
      return;
    }
    if (!desktop && _differentReceipt) {
      message = '请在电脑上核对原版本与设备的签名记录。';
      return;
    }
    if (!desktop && _operation != null) {
      await _reconcile(ticket, expected, allowDownload: false);
      return;
    }
    final r = await _query(ticket, 'status', expected: expected);
    _unconfirmed.remove(r.id);
    if (desktop) {
      gateway = r;
      message = r.ready
          ? '网关已下载，请在电脑上确认安装。'
          : r.state == 'downloading'
          ? '电脑正在下载网关。'
          : '网关下载已停止。';
      return;
    }
    latest = r;
    downloaded = false;
    await _reconcile(ticket, r, allowDownload: false);
  });

  Future<void> _reconcile(
    int ticket,
    Release r, {
    required bool allowDownload,
  }) async {
    if (_operation != null) {
      try {
        latest = await _query(
          ticket,
          'status',
          args: {'operation': _operation},
          expected: r,
        );
        _receiptDenied = false;
      } on GatewayHttpFailure catch (error) {
        _guard(ticket);
        if (error.denied) _receiptDenied = true;
        rethrow;
      }
      final state = latest!.state;
      if (state == 'failed') {
        await io.save(_operationKey, null);
        _guard(ticket);
        _operation = null;
        throw const _UpdateError('本机签名未成功，请核对电脑上的授权和密钥。');
      }
      if (state != 'installed') {
        message = '签名待核对，请稍后检查更新。';
        return;
      }
    }
    if (!r.local) {
      final file = latest!.file(app!.cache, _scope);
      final present = await file.exists();
      _guard(ticket);
      if (present) {
        downloaded = true;
        message = '已下载，安装前会再次校验。';
        return;
      }
    }
    if (r.local && latest!.ready) {
      downloaded = true;
      message = _operation != null
          ? '已核对原签名，仍需确认安装。'
          : r.authorized
          ? '电脑已备好安装包，确认安装后使用原密钥签名。'
          : '需要电脑授权';
    } else if (allowDownload &&
        autoDownload &&
        !skipped &&
        _paused != r.id &&
        !_unconfirmed.contains(r.id) &&
        r.state != 'downloading') {
      checking = false;
      await _prepare(ticket);
    }
  }

  Future<void> download() => _run(_prepare, transfer: true);
  Future<void> _prepare(int ticket) async {
    final r = latest!;
    if (!newer ||
        !r.compatible ||
        pendingSignature ||
        _unconfirmed.contains(r.id) ||
        r.state == 'downloading' ||
        downloaded) {
      return;
    }
    _transfer = r;
    if (_paused == r.id) {
      await _save(automatic, autoDownload, _skipped, '');
      _guard(ticket);
      _paused = _cancelled = '';
    }
    _interrupted.remove(r.id);
    message = '电脑正在下载更新';
    notifyListeners();
    Release next = r;
    if (!r.ready) {
      _unconfirmed.add(r.id);
      next = await _query(
        ticket,
        'download',
        args: {'seq': r.seq},
        expected: r,
      );
      next = await _poll(ticket, next, signing: false);
      _unconfirmed.remove(r.id);
      latest = next;
    }
    if (!next.ready) throw const _UpdateError('电脑未能完成下载，请重试。');
    latest = _transfer = next;
    if (!r.local) await _receive(ticket, next);
    _guard(ticket);
    downloaded = true;
    message = r.local ? '电脑已备好安装包，确认安装后使用原密钥签名。' : '已下载并校验安装包';
  }

  Future<Release> _poll(int ticket, Release r, {required bool signing}) async {
    final watch = Stopwatch()..start();
    while (r.state == (signing ? 'installing' : 'downloading')) {
      final count = r.data['received'];
      if (!signing && count is int) progress = (count / r.size).clamp(0, 1);
      notifyListeners();
      if (watch.elapsed > const Duration(minutes: 15)) {
        throw TimeoutException('更新准备超时');
      }
      await Future<void>.delayed(const Duration(seconds: 2));
      r = await _query(
        ticket,
        'status',
        expected: r,
        args: signing ? {'operation': _operation} : null,
      );
    }
    return r;
  }

  Future<File> _receive(int ticket, Release r) async {
    _guard(ticket);
    final file = r.file(app!.cache, _scope);
    message = '正在从电脑接收并校验安装包';
    progress = 0;
    notifyListeners();
    // Do not overlap writes when the previous foreground owner is unwinding.
    final future = _lane.then((_) {
      _guard(ticket);
      return cacheApk(
        io: io as BinaryTransport,
        release: r,
        file: file,
        operation: _operation,
        guard: () => _guard(ticket),
        progress: (n) {
          _guard(ticket);
          if (n / r.length >= (progress ?? 0) + .01 || n == r.length) {
            progress = n / r.length;
            notifyListeners();
          }
        },
      );
    });
    _lane = future.then<void>((_) {}, onError: (Object _) {});
    return future;
  }

  Future<void> cancel() async {
    if (!transferring || !online || _transfer == null) return;
    final r = _transfer!;
    ++_epoch;
    busy = false;
    await _run((ticket) async {
      if (r.platform == 'gateway') {
        _unconfirmed.add(r.id);
        gateway = await _query(
          ticket,
          'cancel',
          expected: r,
          args: {'seq': r.seq},
        );
        _unconfirmed.remove(r.id);
        _gatewayPaused = r.id;
        message = gateway!.ready ? '网关已下载，请在电脑上确认安装。' : '电脑网关下载已暂停';
        return;
      }
      _cancelled = '';
      _paused = r.id;
      await _save(automatic, autoDownload, _skipped, _paused);
      _guard(ticket);
      if (!r.ready) {
        _unconfirmed.add(r.id);
        latest = await _query(
          ticket,
          'cancel',
          args: {'seq': r.seq},
          expected: r,
        );
      }
      _unconfirmed.remove(r.id);
      message = '下载已暂停';
    });
  }

  // Pausing has already released this device's server-side interest. End
  // the local task without deleting a package shared by another consumer.
  Future<void> cancelPaused(Release expected) => _run((ticket) async {
    if (!identical(expected, latest) || step(expected) != UpdateStep.paused) {
      return;
    }
    _cancelled = expected.id;
    await _save(automatic, autoDownload, _skipped, _paused);
    _guard(ticket);
    message = '已取消本次下载。已缓存的内容保留，后续下载需主动开始。';
  });

  Future<void> checkGateway() => _run((ticket) async {
    gateway = null;
    gateway = await _query(
      ticket,
      'check',
      desktop: true,
      args: {'manual': true},
    );
  });

  Future<void> downloadGateway() => _run((ticket) async {
    final r = gateway;
    if (r == null ||
        !r.compatible ||
        !gatewayNewer ||
        r.ready ||
        _unconfirmed.contains(r.id) ||
        r.state == 'downloading') {
      return;
    }
    _gatewayPaused = '';
    _interrupted.remove(r.id);
    _unconfirmed.add(r.id);
    _transfer = r;
    message = '正在下载电脑网关';
    notifyListeners();
    final response = await _query(
      ticket,
      'download',
      args: {'seq': r.seq},
      expected: r,
    );
    gateway = await _poll(ticket, response, signing: false);
    _unconfirmed.remove(r.id);
    if (!gateway!.ready) throw const _UpdateError('网关下载中断，请重新下载。');
    message = '网关已下载，安装仍需在电脑命令行确认。';
  }, transfer: true);

  // A lost signing receipt is not an invitation to repeat a write. The
  // owner can explicitly retire it and must separately approve a new request.
  Future<void> retireSignature(Release reviewed) => _run((ticket) async {
    if (!identical(latest, reviewed) || !pendingSignature) return;
    await io.save(_operationKey, null);
    _guard(ticket);
    _operation = null;
    _differentReceipt = _receiptDenied = false;
    await _check(ticket, false, allowDownload: false);
  });

  Future<void> reviewInstallation() => _run((ticket) async {
    final handoff = _handoff;
    if (handoff == null || !installerPending) return;
    final installed = await InstalledApp.read();
    _guard(ticket);
    if (!identical(handoff, _handoff) || !handoff.matches(_scope, installed)) {
      throw const _UpdateError('应用或账号已变化，请重新核对安装版本。');
    }
    final target = handoff.release;
    if (installed.build == target.build &&
        installed.version == target.version) {
      app = installed;
      downloaded = false;
      message = '已安装 ${installed.version}';
    } else {
      message = handoff.permission
          ? '如已允许安装，请再次确认。'
          : '尚未核对到目标版本。如需继续，请再次确认安装。';
    }
    _handoff = null;
  });

  Future<void> install(Release confirmed, bool Function() visible) => _run((
    ticket,
  ) async {
    String? submitted;
    final clock = Stopwatch()..start();
    Future<void> ensureSafe() async {
      _guard(ticket);
      if (!visible() ||
          !identical(confirmed, latest) ||
          !downloaded ||
          (_operation != null && _operation != submitted && pendingSignature) ||
          _differentReceipt ||
          !newer ||
          !confirmed.compatible ||
          !confirmed.authorized ||
          clock.elapsed > const Duration(minutes: 10) ||
          !await _canInstall()) {
        throw const _UpdateError('请先完成当前操作，核对待发送内容后重新确认安装。');
      }
      _guard(ticket);
      if (!visible()) throw const _Interrupted();
    }

    await ensureSafe();
    Release r = await _query(
      ticket,
      'status',
      expected: confirmed,
      args: _operation == null ? null : {'operation': _operation},
    );
    if (!r.authorized) throw const _UpdateError('请先在电脑命令行授权此设备。');
    if (r.local) {
      if (_operation == null) {
        if (!r.ready) throw const _UpdateError('请先在电脑上完成下载。');
        await ensureSafe();
        final operation = const Uuid().v4();
        await io.save(
          _operationKey,
          jsonEncode({
            'seq': r.seq,
            'id': r.id,
            'device': r.device,
            'operation': operation,
          }),
        );
        _guard(ticket);
        _operation = submitted = operation;
        await ensureSafe();
        message = '等待电脑使用原密钥签名';
        notifyListeners();
        r = await _query(
          ticket,
          'install',
          expected: r,
          args: {'seq': r.seq, 'sha256': r.sha, 'operation': _operation},
        );
      }
      r = await _poll(ticket, r, signing: true);
      if (r.state != 'installed') throw const _UpdateError('签名结果待核对，请检查更新。');
    }
    _guard(ticket);
    final file = await _receive(ticket, r);
    await ensureSafe();
    final token = await PrivateTransport.channel.invokeMethod<String>(
      'verifyRelease',
      {
        'file': file.path,
        'sha256': r.digest,
        'build': r.build,
        'version': r.version,
      },
    );
    await ensureSafe();
    // Recheck authorization after a long transfer or native verification.
    final finalState = await _query(
      ticket,
      'status',
      expected: r,
      args: _operation == null ? null : {'operation': _operation},
    );
    if (!finalState.authorized || finalState.digest != r.digest) {
      throw const FormatException();
    }
    await ensureSafe();
    final handoff = _handoff = _InstallHandoff(_scope, app!.signer, r);
    final result = await PrivateTransport.channel.invokeMethod<String>(
      'openRelease',
      {'token': token},
    );
    handoff.permission = result == 'permission';
    _guard(ticket);
    latest = finalState;
    message = result == 'permission' ? '允许此应用安装更新后，请返回再次确认。' : '请在系统安装器中确认。';
  }, install: true);
}

class _Interrupted implements Exception {
  const _Interrupted();
}

class _UpdateError implements Exception {
  const _UpdateError(this.reason);
  final String reason;
}
