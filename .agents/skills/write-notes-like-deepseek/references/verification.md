# 校验说明

在具备项目 Node 依赖的仓库根运行 `npm run verify-notes`。三项检查沿用 [DeepSeek Harness](https://github.com/deepseek-ai/deepseek-harness) 的方法。

| 检查 | 失败时先核对 |
| --- | --- |
| [目录与链接](../scripts/verify-agent-note-tree.ts) | 活跃状态、六个分类、路径深度、日期文件名及笔记树内的相对链接。禁止 `INDEX.md`。树外的源码、文档和页内锚点需要另查。 |
| [格式](../scripts/verify-agent-note-format.ts) | 头部空行、唯一状态、首节、必需标题及已实施记录中的禁用标题。按[文件格式](note-format.md)核对。 |
| [归档](../scripts/verify-archived-agent-notes.ts) | 归档头部、清单条目与文件是否一一对应、文件 SHA-256 是否匹配，以及已有条目是否保持不变。 |

归档对照默认使用 Git 的 `HEAD`。复核已提交的修改时，可将 `AGENT_NOTE_ARCHIVE_BASE_REF` 指向变更前可读取的提交。没有 Git 或读不到基线清单时，只能核对当前磁盘与清单。遇到摘要不符时先查原始字节与换行。仅给确认来源且尚无记录的历史文件补登记时才使用归档校验器的 `--write`。

[源码锚点检查](../scripts/check-note-anchors.ts)可辅助排查 `// Note:` 和 `# Note:` 注释，只输出报告。测试脚本时可将 `AGENT_NOTE_ROOT` 指向独立夹具，实测仓库前清除此覆盖。
