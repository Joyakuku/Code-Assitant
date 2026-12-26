import 'transport.dart';

const effortLabels = {
  'none': '无',
  'minimal': '最低',
  'low': '低',
  'medium': '中',
  'high': '高',
  'xhigh': '极高',
  'persistent': '持续',
  'max': 'Max',
  'ultra': 'Ultra',
};

class ModelOption {
  ModelOption(Json data, bool deep, {bool effortAllowed = true})
    : id = str(data['id']),
      name = str(data['displayName'] ?? data['name'] ?? data['id']) {
    final raw = data['efforts'] ?? [];
    if (id.isEmpty ||
        RegExp(r'[\s\p{C}]', unicode: true).hasMatch(id) ||
        (deep
            ? !RegExp(r'^[^/]{1,128}/.{1,256}$').hasMatch(id)
            : id.length > 200) ||
        name.trim().isEmpty ||
        raw is! List ||
        raw.any(
          (v) =>
              v is! String ||
              (deep
                  ? !RegExp(r'^[A-Za-z0-9_-]{1,64}$').hasMatch(v)
                  : v == 'persistent' || !effortLabels.containsKey(v)),
        )) {
      throw const FormatException('无法核对模型');
    }
    efforts = effortAllowed ? raw.cast<String>().toSet().toList() : [];
    preferred = efforts.contains(data['defaultEffort'])
        ? data['defaultEffort']
        : efforts.firstOrNull ?? '';
  }
  final String id, name;
  late final String preferred;
  late final List<String> efforts;
  String prefer(String requested) =>
      efforts.contains(requested) ? requested : preferred;
}

class ModelDirectory {
  ModelDirectory(
    Json data, {
    required bool deep,
    required this.model,
    required this.effort,
  }) : stamp = deep ? '' : str(data['catalog']) {
    final raw = data['models'];
    if (raw is! List ||
        raw.length > 2000 ||
        rows(raw).length != raw.length ||
        !deep &&
            (!RegExp(r'^[a-f0-9]{24}$').hasMatch(stamp) ||
                data['fresh'] != true ||
                str(data['model']) != model ||
                str(data['effort']) != effort) ||
        deep &&
            (obj(data['capabilities'])['models'] == false ||
                obj(data['cache'])['state'] == 'stale' ||
                data['modelError'] != null &&
                    data['modelError'] != false &&
                    data['modelError'] != '')) {
      throw const FormatException('模型目录不可用');
    }
    options = [
      for (final row in rows(raw))
        ModelOption(
          row,
          deep,
          effortAllowed: !deep || obj(data['capabilities'])['effort'] != false,
        ),
    ];
    if (options.map((m) => m.id).toSet().length != options.length) {
      throw const FormatException('模型标识重复');
    }
  }
  final String stamp, model, effort;
  late final List<ModelOption> options;
  ModelOption? find(String id) => options.where((m) => m.id == id).singleOrNull;
  bool allows(String id, String strength) {
    final row = find(id);
    return row != null &&
        (row.efforts.isEmpty
            ? strength.isEmpty
            : row.efforts.contains(strength)) &&
        (id != model || strength.isNotEmpty && strength != effort);
  }

  bool matches(Json args) =>
      args['model'] is String &&
      args['effort'] is String &&
      args.length == (stamp.isEmpty ? 2 : 3) &&
      (stamp.isEmpty || args['catalog'] == stamp) &&
      allows(args['model'], args['effort']);
}
