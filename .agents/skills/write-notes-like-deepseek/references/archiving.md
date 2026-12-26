# 归档与冻结

沿用 [DeepSeek Harness](https://github.com/deepseek-ai/deepseek-harness) 的归档原则。按决定是否仍有约束力判断，篇幅与时间不作依据。

- 仍规定权限、所有权、安全底线、禁止行为、复发风险或重新引入条件的记录留在活跃目录。部分取代时保留两篇并互链。
- 仅 `implemented/` 中已失去现行约束、仍有独立历史价值的记录可归档。已有完整接替记录、独有内容与链接均已迁移的冗余文件，可在授权范围内删除。
- 提案和否决记录不归档。提案失效后按[流转规则](when-to-write.md)处理。否决理由仍能防止重犯时保留原文。

## 执行前后

先运行 `npm run verify-notes`。确认归档清单有效，目标文件第 3 行为 `Status: implemented`，并采用 LF 换行。归档脚本逐行匹配，Windows 检出的 CRLF 会导致状态行识别失败。不得改动已归档文件的换行或编码。

从仓库根调用[归档脚本](../scripts/archive-agent-note.ts)，将占位路径替换为实际文件。

```sh
npx tsx .agents/skills/write-notes-like-deepseek/scripts/archive-agent-note.ts ".agents/notes/implemented/<分类>/<文件名>.md"
```

如需在接替记录末尾追加历史链接，可传 `--superseded-by` 和允许修改的活跃笔记路径。脚本在第 4 行插入 `Archived: YYYY-MM-DD`，第 5 行留空，移入 `archived/<分类>/` 并将原文摘要登记到 `archived/manifest.json`。脚本报告活跃笔记中的入站链接，还要核对源码和文档的引用。

在活跃记录中更新现行依据，引用历史快照才链接归档。再次运行校验。归档文件永久只读，不编辑、迁移或删除，清单仅可追加。
