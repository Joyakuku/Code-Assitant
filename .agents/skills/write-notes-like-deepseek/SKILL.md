---
name: write-notes-like-deepseek
description: 为 Code Assitant 的非平凡改动维护决策笔记，记录技术取舍、失败原因、替代关系与验证范围。适用于架构、行为、跨模块约定、数据格式、流程或测试策略变更。
---

# 维护决策笔记

按[项目规则](../../../AGENTS.md)区分记录。每次增量写入 `CHANGELOG.md`。非平凡决定还要在 `.agents/notes/` 说明约束、选择和后果。纯排版、无行为变化的改名或补丁、发布打标无需新建笔记。操作步骤留在使用文档，笔记用相对链接引用。历史记录不构成本次授权。

## 先查已有决定

先看相关源码、测试及现行文档。按模块、符号或机制查找提案、实现记录与否决理由，排除归档。

```sh
rg --hidden --glob '!.agents/notes/archived/**' '模块名或关键词' .agents/notes/
```

- 依据未变时直接校正原文中的路径、默认值与证据。用户要求保留的设计及文档保持原样。
- 选择或理由改变时另写决定，保留原取舍。按[流转与替代](references/when-to-write.md)处理相关笔记。清除旧实现前用[简化检查](references/simplification-checklist.md)确认调用与兼容范围。
- 只在缺少必要授权或确需用户取舍时询问。提交、发布和真实设备操作遵循当次授权。

## 写入与校验

路径为 `.agents/notes/<状态>/<分类>/yyyy-mm-dd-topic.md`，保留首次提出日期。按[六类用途](references/classification.md)选择目录，按[文件格式](references/note-format.md)使用对应模板。正文用简体中文。只记录真实备选及其优劣，无备选时保留该节并写“无”。

按[内容检查](references/quality-gate.md)核实依据与未验项，用[行文和隐私检查](references/prose-checklist.md)清除会话痕迹。遵守[归档规则](references/archiving.md)，已归档记录永久只读。

在仓库根运行 `npm run verify-notes`。遇到结构、链接或归档错误时查[校验说明](references/verification.md)。

本项目版本依据 [DeepSeek Harness](https://github.com/deepseek-ai/deepseek-harness) 实践，基于 [czm15053/write-notes-like-deepseek@72573a5](https://github.com/czm15053/write-notes-like-deepseek/commit/72573a5b179de7798bbb7c4aeacdc0df6bf62439) 精简。见[来源与许可](../README.md#来源与许可)。
