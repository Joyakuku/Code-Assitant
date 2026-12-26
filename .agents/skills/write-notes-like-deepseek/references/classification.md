# 笔记分类

按维护者将来查找这项决定的目的选择一个目录。使用[脚本定义的分类](../scripts/agent-note-tree.ts)，沿用 [DeepSeek Harness](https://github.com/deepseek-ai/deepseek-harness) 的做法。

| 目录 | 适用的决定 |
| --- | --- |
| `feature` | 新能力或下游可观察的产品选择 |
| `bug-fix` | 缺陷修复、事故复盘与防复发措施 |
| `simplification` | 收窄已有实现、移除重复逻辑或入口，未新增能力 |
| `architecture` | 源码组织、依赖方向、运行时职责或协议约定 |
| `process` | 工具、依赖管理、工作流与发布检查 |
| `testing` | 测试策略、夹具或验收方法 |

重构没有独立分类。普通机械改名无需新建笔记，合并重复路径可用 `simplification`，改变职责归属用 `architecture`。
