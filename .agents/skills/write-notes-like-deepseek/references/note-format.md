# 文件格式

使用首次提出日期命名。第 1 行以 `# Agent Note: ` 开头，第 3 行写唯一状态，第 2、4 行留空。状态与所在目录一致。第一个二级标题为 `## Problem`。按需选用对应模板，替换其中的提示文字。

| 目录及模板 | 第 3 行 | 问题之后的二级标题 |
| --- | --- | --- |
| [proposed](../templates/proposed.md) | `Status: proposed` | Proposal、Alternatives considered、Acceptance criteria、Risks |
| [implemented](../templates/implemented.md) | `Status: implemented` | Decision、Alternatives considered、Consequences |
| [rejected](../templates/rejected.md) | `Status: rejected — 一句话原因` | Proposal、Alternatives considered，保留已有风险说明 |

已实施的决定用现在时。需要单列协议、数据格式或依赖时，可在决定与备选之间补充章节。验证证据可并入后果或单列 `## Verification`。移除 Proposal、Plan、Migration plan、Acceptance criteria 及对应中文计划标题。

正文用简体中文。脚本兼容部分中文标题，详见[格式校验器](../scripts/verify-agent-note-format.ts)。[归档记录](archiving.md)另有固定头部。
