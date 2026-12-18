// Recognition is independent of permissions. A command cannot turn into a
// message when a refresh revokes the action or the user switches editors.
const slashLabels = {
  'plan': '计划模式',
  'default': '默认模式',
  'skills': '选择技能',
  'model': '选择模型',
  'reasoning': '思考强度',
  'queue': '消息队列',
  'permissions': '对话权限',
  'goal': '管理目标',
  'compact': '压缩上下文',
  'context': '上下文用量',
  'status': '会话详情',
  'new': '新建对话',
  'side': '侧聊',
  'rename': '重命名',
  'fork': '创建分支',
  'archive': '归档',
  'delete': '永久删除',
};

class SlashInput {
  SlashInput(this.text)
    : match = text.startsWith('/') ? _pattern.firstMatch(text) : null;
  static final _pattern = RegExp(r'^/([^\s/]*)(?:\s+([\s\S]*))?$');
  final String text;
  final RegExpMatch? match;
  String get query => match?[1]?.toLowerCase() ?? '';
  String get argument => match?[2] ?? '';
  String get command => slashLabels.containsKey(query) ? query : '';
  bool get reserved => text == '/' || command.isNotEmpty;

  Iterable<String> matches(Iterable<String> enabled) sync* {
    if (match == null) return;
    final token = query;
    for (final key in enabled) {
      if (match![2] == null
          ? key.contains(token) || slashLabels[key]!.contains(token)
          : key == token) {
        yield key;
      }
    }
  }

  String? error(String op, Iterable<String> enabled) {
    if (!matches(enabled).contains(op)) return '当前对话无法使用 /$op，输入已保留';
    if (argument.isNotEmpty &&
        !const {'plan', 'default', 'skills', 'goal'}.contains(op)) {
      return '请单独使用 /$op，输入已保留';
    }
    return null;
  }
}
