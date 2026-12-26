import 'gateway.dart';
import 'transport.dart';
import 'workbench.dart';

// A display projection only. Do not replace the active entries or make
// access decisions from this response.
class ApplicationStatus {
  const ApplicationStatus(this.id, this.name, this.detail);
  final String id, name, detail;
  bool get deep => id.startsWith('deepseek');
  static String _text(Object? raw) =>
      raw is String &&
          raw.length <= 256 &&
          !RegExp(
            r'[\x00-\x1f\x7f-\x9f\u202a-\u202e\u2066-\u2069]',
          ).hasMatch(raw)
      ? raw.trim()
      : '';

  static String _status(Json row) {
    final setup = row['setupStatus'], stage = row['connectionState'];
    if (row['enabled'] != true) {
      if (row['id'] == 'deepseek' &&
          row['bindingMode'] != 'manual' &&
          (setup == 'failed' || stage == 'error' || stage == 'timeout')) {
        return '接入失败，尚未启用。请在电脑网关检查「连接 DSH」，再刷新侧栏。';
      }
      return '未启用';
    }
    if (setup == 'recovery-required') return '需要恢复连接';
    if (setup == 'history-only') return '仅可读取本机历史';
    if (row['connected'] == true ||
        row['pipeReady'] == true ||
        setup == 'session-access') {
      return '已连接';
    }
    if ([
      'starting',
      'connecting',
    ].contains(_text(stage).isEmpty ? setup : stage)) {
      return '连接中';
    }
    if (row['id'] == 'desktop' || row['id'] == 'codex') {
      // Only known codes and exact legacy messages may select local guidance.
      if (row['setupIssue'] == 'windows-native-bundle' ||
          const {
            '请使用已编译的网关 App 初始化 Windows 原生连接',
            '缺少 Windows 原生组件，请使用带有已编译网关和启动助手的安装包',
          }.contains(row['reason'])) {
        return '请在电脑上使用带启动助手的 Windows 原生包，再从网关托盘登记 Codex 启动入口';
      }
      if (setup == 'needs-initialization') {
        return '请在电脑网关托盘检查 Codex 启动入口和连接状态';
      }
    }
    if (stage == 'error' || setup == 'failed') return '连接失败';
    if (stage == 'timeout') return '连接超时';
    if (stage == 'needs-initialization' || setup == 'needs-initialization') {
      return '需要初始化连接';
    }
    if (setup == 'needs-permission') return '等待授权';
    return row['connected'] == false ? '已启用，尚未连接' : '连接状态待核对';
  }

  static List<ApplicationStatus> parse(Json data) {
    const issue = '应用列表不完整，请刷新';
    if (data['pending'] == true) throw StateError('应用状态仍在更新，请稍后刷新');
    for (final field in ['pending', 'refreshError', 'instanceError']) {
      if (![null, false, ''].contains(data[field])) throw StateError(issue);
    }
    List<Json> list(dynamic v) {
      if (v is! List || v.length > 128 || v.any((item) => item is! Json)) {
        throw StateError(issue);
      }
      return v.cast<Json>();
    }

    final found = <String, ApplicationStatus>{};
    final supported = RegExp(r'^(?:codex|deepseek)(?::[a-f0-9]{32})?$');
    void add(Json row, String id) {
      if (found.containsKey(id) ||
          found.length >= 256 ||
          row['enabled'] is! bool) {
        throw StateError(issue);
      }
      final name = Entry.displayName(row);
      found[id] = ApplicationStatus(
        id,
        name.isNotEmpty
            ? name
            : (id == 'codex'
                  ? 'Codex'
                  : id == 'deepseek'
                  ? 'DeepSeek'
                  : '未命名实例'),
        _status(row),
      );
    }

    final parents = <String>{};
    for (final parent in list(data['clients'])) {
      final id = str(parent['id']);
      if (!supported.hasMatch(id)) continue;
      if (!parents.add(id)) throw StateError(issue);
      final children = list(parent['entries'] ?? const []);
      if (id != 'codex' || children.isEmpty) {
        add(parent, id);
        continue;
      }
      for (final row in children) {
        final raw = str(row['id']);
        if (Entry.wslChild(parent, row)) {
          add(row, raw);
          continue;
        }
        if (raw != 'desktop' &&
            !(raw.startsWith('codex:') && supported.hasMatch(raw))) {
          throw StateError(issue);
        }
        add(row, raw == 'desktop' ? 'codex' : raw);
      }
    }
    return List.unmodifiable(found.values);
  }

  static Future<List<ApplicationStatus>> read(
    Workbench w,
    int ticket,
    bool Function() visible,
  ) async {
    final api = w.api, identity = api.identity;
    void guard() {
      if (!visible() ||
          !w.connected ||
          w.suspended ||
          w.pickerPaused ||
          ticket != w.connection ||
          !identical(w.api, api) ||
          identity.isEmpty ||
          api.identity != identity) {
        throw StateError('连接已变化，请重新打开');
      }
    }

    guard();
    await api.authenticate();
    guard();
    final data = await w.io.request('/api/clients');
    guard();
    await api.authenticate();
    guard();
    return parse(data);
  }
}
