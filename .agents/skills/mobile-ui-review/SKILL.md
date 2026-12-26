---
name: mobile-ui-review
description: 在 Code Assitant 项目复查安卓 Flutter 和鸿蒙 ArkUI 界面、复现用户截图、对照已确认 Demo、跑双端回归或整理验收证据时使用。包括无网交互样例、模拟器、经授权的真机阅读恢复与草稿检查。
---

# 双端移动界面回归

先用 project-coordinator 确认当前分支、工作树和待办。公共入口在 main，移动端实现和测试在登记的 mobile 工作树。先读 mobile 的 AGENTS.md、tests/README.md 与 docs/frontend-maintenance.md。跨平台视觉检查沿用 apple-design，涉及鸿蒙正文跳闪、锚点或补页时联用 harmony-reading-diagnosis。

## 选范围并运行

从 main 根目录运行以下命令。脚本仅运行本机测试，自动找到 mobile 工作树，默认不构建包、不访问设备。要求 Python 3.10+、仓库使用的 Node、Flutter 和已准备的依赖。优先使用 FLUTTER_ROOT 或移动工作树 .tmp 下的既有 SDK。Flutter 缓存缺失时在移动端的 mobile/flutter 运行 `flutter pub get --offline`。遇到源或工具不匹配，保留失败记录。

```sh
python -B .agents/skills/mobile-ui-review/scripts/review.py plan
python -B .agents/skills/mobile-ui-review/scripts/review.py run --suite smoke
python -B .agents/skills/mobile-ui-review/scripts/review.py run --suite recovery --only android --only harmony
```

| 任务 | 运行范围 |
| --- | --- |
| 视觉、通知、引用、目标、变更卡和命令 | `smoke`，加本轮变更的专项测试 |
| 订阅、阅读位置、前后台、撤权或草稿 | 加 `recovery`，再做双端联网恢复 |
| 大批改动、候选交付 | `full`，再按真实能力补原生构建、模拟器和真机 |
| 定向复跑 | 保持原套件，追加 `--only android`、`--only harmony`、`--only analyze` 或 `--only staging`，可重复 |

- 每次运行写入 mobile 工作树的 `.tmp/mobile-ui-review/run-*/`。读取 `report.md`、`results.json` 与失败步骤日志。用 `review.py report <批次名>` 重新核对输入。跳过、输入变化、未启动、空结果与失败分开说明。仅一端重跑通过时不得替换另一端结论。
- 从原型逐项核对实际入口、显示条件、正常操作、失败、撤销或返回。原型与当前源码优先采用用户最新确认的版本。历史范围见 mobile 的 `docs/architecture/mobile-ui-scenarios.md`。未提供触发数据时不要造出真实能力。

## 复现与交付

若当前要求只运行自动化，完成这一层并注明真机和模拟器未验。未经本次授权不调用设备采样、模拟器、构建或安装。补跑 recovery 时，刚完成同一输入版本的静态分析与工程测试可复用。

1. 在 [样例与模拟器](references/fixtures.md) 选择已有样例。只在新建隔离目录构建。使用不含真实路径或会话文字的测试数据，截图前确认样例在前台。
2. 按 [真机与证据](references/handsets.md) 验证。依当次授权调试、构建和保数据安装。自动化、模拟器、真机样例、真机真实连接分列。缺少系统能力或被锁屏遮挡时保留未验。
3. 核对两端版本、签名身份、时间点、阅读与输入状态、任务并发、通知去重、恢复前后位置及维护过的源码范围。保留真实授权、读取与写入校验。未确认的写入只查回执。禁用真实消息和审批等作为样例。
4. 仅把脱敏结果、差异、已知限制和复测入口写入 mobile 的 VERIFICATION.md、CHANGELOG.md 与相应笔记。设备地址、凭据、用户内容和原始日志不入库。按授权提供脱敏后的本地样例截图或录屏。不要自行提交、推送或发布。
