import 'dart:convert';
import 'package:code_assistant/transport.dart';
import 'transfer_fixture.dart';
import 'fixture.dart';

class DocumentFixture extends TransferFixture {
  DocumentFixture({this.filename = '验证手册.md', String? text}) {
    messages.first['attachments'] = [
      {'name': filename, 'uploadId': second, 'type': 'file'},
    ];
    content = utf8.encode(text ?? sample);
  }
  final String filename;
  static final manual = [
    '# Atlas 项目手册',
    '本机副本包含 2,000 条检查记录。参阅[发布说明][notes]。',
    '## 交付检查',
    '| 项目 | 状态 |\n| --- | --- |\n| 阅读位置 | 已保存 |\n| 网络访问 | 已关闭 |',
    '```dart\nfinal ready = checks.every((c) => c.ok);\n```',
    '## 复测记录',
    for (int i = 1; i <= 2000; i++) '**记录 $i**　确认文档分段显示，切换视图后仍可继续阅读。🧭',
    '[notes]: docs/release.md#L7',
  ].join('\n\n');
  static final sample = [
    '# Atlas 验证手册',
    '本机保存的操作记录，可以断开连接后继续阅读。',
    '## 发布前检查',
    '1. 核对当前分支和版本号。\n2. 在手机上验证长文、代码和附件。\n3. 记录仍需真机确认的项目。',
    '[项目说明](docs/intro.md)',
    for (int i = 1; i <= 65; i++)
      '### 第 $i 轮复测\n\n第 $i 次检查 · 保持原有的阅读位置，返回后核对草稿和目录。',
  ].join('\n\n');
  @override
  Json get item => {...super.item, 'name': filename, 'mime': 'text/plain'};
}
