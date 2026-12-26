# 项目级 Agent Skills

这里维护项目级 Skill。引入的 Skill 标明上游基线，项目原生 Skill 随本仓库维护。先读[开发导航](../../AGENTS.md)，再按任务选用对应的 `SKILL.md`。

| Skill | 用途 | 来源提交 |
| --- | --- | --- |
| [project-coordinator](project-coordinator/SKILL.md) | 开发入口，协调本机三条分支、专项技能与 Issue。 | 本项目维护 |
| [mobile-ui-review](mobile-ui-review/SKILL.md) | 双端界面对照、无网样例、自动化与模拟器回归、已授权的真机恢复采样。 | 本项目维护 |
| [gateway-maintainer](gateway-maintainer/SKILL.md) | 组装本机网关，核对核心升级与验收。 | 本项目维护 |
| [release-manager](release-manager/SKILL.md) | 独立版本、候选来源、签名与回退。 | 本项目维护 |
| [write-notes-like-deepseek](write-notes-like-deepseek/SKILL.md) | 记录非平凡决定、备选方案、后果和验证；校验脚本见 `scripts/`。 | [czm15053/write-notes-like-deepseek@72573a5](https://github.com/czm15053/write-notes-like-deepseek/commit/72573a5b179de7798bbb7c4aeacdc0df6bf62439) |
| [apple-design](apple-design/SKILL.md) | 评审鸿蒙、Apple 和跨平台界面的可读性、层级、触控、无障碍与明暗主题。 | [dickwu/apple-design-skill@ab027f0](https://github.com/dickwu/apple-design-skill/commit/ab027f02f51572fcf494cbc182dd26b888a1d2bd) |
| [harmony-perf-lab](harmony-perf-lab/SKILL.md) | 复用鸿蒙构建和签名，执行已授权的保数据覆盖安装与八档连接配对测试，支持隔离串流和草图探查。 | 本项目维护 |
| [harmony-reading-diagnosis](harmony-reading-diagnosis/SKILL.md) | 结合调试包数值事件和网关行索引定位正文跳闪、历史重排、首屏慢与滚动回跳。 | 本项目维护 |
| [harmony-visual-reply](harmony-visual-reply/SKILL.md) | Codex 与 DSH 按底图来源选择鸿蒙手绘、用户上图标注或助手发图圈改，等待并核对回图。 | 本项目维护 |
| [harmony-stream-apps](harmony-stream-apps/SKILL.md) | Codex 与 DSH 按明确请求管理平板可信应用清单。 | 本项目维护 |

## 在本项目中使用

- 鸿蒙以[前端维护规范](../../docs/frontend-maintenance.md)为准。HIG 用于发现问题，建议需落到 ArkUI、实际设备和现有交互。旧网页、其他平台控件和示例框架不决定鸿蒙实现。
- [决策笔记](../notes/)解释取舍。先查后续替代关系和现有实现，再更新所属记录。保留仍有价值的历史理由与封存原文，移除已被吸收的提案。部署只看[私网说明](../../docs/tailscale.md)。
- 封存笔记保留归档时的相对路径。遇到失效的笔记链接，在 [implemented](../notes/implemented/) 下按原分类和文件名查找目标，保持封存原文与校验封印不变。
- 升级时逐项审阅上游变化，保留项目适用范围，核对脚本、引用和许可证，更新来源提交并运行 `npm run verify-notes`。

### 两端发现与调用

Codex 在本仓库的项目 Skill 目录发现 `.agents/skills/<名称>/SKILL.md`。DSH 将同一目录列为 `project-agents`，由当前会话的 `sessionSkillCatalog.list` 返回可选项。项目根必须是本仓库，新增后重新查看当前会话的技能目录。可明确指定「使用 harmony-stream-apps 查询平板应用清单」。问答仍用 harmony-visual-reply。只有清单工具接受登记操作，两个 Skill 均无观看和控制入口。

## 来源与许可

`write-notes-like-deepseek` 上游 README 声明 MIT；该固定提交没有 README 所链接的 `LICENSE` 文件。Apple Design Skill 自带 MIT 许可证，保留在其目录中。项目副本不会自动跟随上游变化；更新必须审阅差异并显式调整来源提交。
