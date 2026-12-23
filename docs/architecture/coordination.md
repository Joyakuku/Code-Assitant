# 换一台电脑继续开发

从完整历史的 main 检出开始。项目内的 [统筹技能](../../.agents/skills/project-coordinator/SKILL.md)和 [统一命令](../../scripts/repo.py)在每条长期分支都能使用。运行命令前按[开发环境](../../CONTRIBUTING.md#开发环境)安装依赖。主线签名测试使用已安装 requirements-test.txt 的 Python，网关构建使用对应宿主工具链。

## 首次准备

~~~sh
python -B scripts/repo.py init
python -B scripts/repo.py doctor
python -B scripts/repo.py issues
~~~

首次准备只抓取 main、mobile 和本系统网关，不重置已有本地分支。使用默认通配抓取配置时会将本仓库 origin 的抓取范围改为这三条，保留旧引用。自定义配置原样保留。再次运行可更新远端引用，不自动合入当前工作区。用 status 核对缓存的领先和落后数，在对应干净目录审阅后使用 git merge --ff-only 合入远端版本。有分叉时先审查来源，不强推。

| 宿主 | 本机网关 | 共同维护 |
| --- | --- | --- |
| Windows、WSL | gateway/windows | main、mobile |
| Linux | gateway/linux | main、mobile |
| macOS | gateway/macos | main、mobile |

WSL 明确面向 Linux 时在子命令前指定 --host linux。WSL 不代替 Windows 原生验收。init 复用已有工作树，其余目录由 --root 指定，默认位于 CODEX_HOME 下的 worktrees，按分支名和仓库名分层。每个目录有独立的本机配置和缓存。若缺少锁定的历史对象，只按完整提交号补取。禁止在部署目录切换分支。

## 修改与交接

1. 用 status 确认本机三条线的目录、版本、改动、核心与规则。用 issues 查本机、移动端、公共和待分类事项。issues --search 关键词 可跨平台查重，包含已关闭的事项。查询失败时标记待核实。
2. main 管理协议、业务和公共工具。按 gateway_assembly.owner 判断跨系统运行库。平台实现进入本机网关。mobile 统一维护 Android、鸿蒙、共享 tsnet 和离线资源，用普通 PR 整合到 main，再将主线整合结果同步回 mobile。发布和接入凭据只留在获准的环境。
3. 在网关工作树执行 prepare，每次输出一个新的临时快照。调试可看到本平台工作区的修改、删除和新增源码。只改分支源码。正式组装从已提交对象读取，禁止打包调试目录。执行 test 做隔离验收。主线另测签名、兼容及回退，移动端另按[后台恢复验收](../../tests/README.md#后台恢复无感验收)复测。SDK 缺失或仅完成隔离测试时单列未验项。
4. 其他系统适配用[跨平台模板](../../.github/ISSUE_TEMPLATE/cross-platform.md)。一个目标共用一条 Issue，添加目标平台和模块标签，注明参考提交及验收条件。保留未完成的复选框。适配后附提交，验证通过再勾选。全部完成或注明不适用原因后关闭。外部创建、编辑和关闭均按授权执行，回执未知先查重。
5. 在本分支记录 CHANGELOG 和决定。暂存后用 privacy --staged 扫描索引差异。privacy 核对整个索引，privacy --history 只读检查各引用可达的技能、脚本、笔记和文档历史，privacy --draft 文件 扫描含标题的草稿。扫描仅报告文件、行号和类别。例外只接受已审查的合成测试和公开常量，按路径、类别与整行摘要精确匹配。禁止批量忽略目录。个人数据及真实凭据不得进入例外，人工复核截图和自由文本。

## 同步与独立发布

每个网关用 sync --check 比较本机 main。主线 CI 的 impact 汇总三端差异。平台独立采纳。以下操作要求目标工作树干净，提交号使用 40 位完整值。命令生成待审查差异，不提交、不推送。

| 操作 | 运行位置与来源 | 结果 |
| --- | --- | --- |
| sync --apply SHA --part rules | 本机网关，来源 main | 更新版本清单指定的技能、规则和工具，保留本平台根规则与核心锁 |
| sync --apply SHA --part core | 本机网关，来源 main | 单独更新核心锁，重新运行平台契约 |
| sync --apply SHA --part mirror | main，来源已验收的本机网关 | 只同步平台专属副本并记录来源，不合并整条精简分支 |

规则分发以[清单](../../.agents/governance/manifest.json)为准。公共段落同步更新主线 AGENTS 和 coordination.md，网关副本按提交和文件摘要验收。新规则不得改变已锁定的核心。平台补丁独立增加宿主版本。使用既有锁的 minProtocol 和 maxProtocol 记录安装器兼容范围，移动端私网路径另按 /api/v2/ 验收。

| 产品 | v0.13.3 批次中的版本 | 正式标签 |
| --- | --- | --- |
| 主线批次 | v0.13.3 | `vX.Y.Z`，唯一 Latest |
| Linux | v0.13.1 | `linux-vX.Y.Z` |
| Windows | v0.13.2 | `windows-vX.Y.Z` |
| macOS | 尚未发布 | 全链路验收前不创建正式标签 |
| Android | 0.5.2（9） | 与鸿蒙共用 `mobile-v0.13.3` |
| HarmonyOS | 2.6.1（150） | 与 Android 共用 `mobile-v0.13.3` |

移动端使用 `mobile-vX.Y.Z` 联合下载页，后缀对应创建该页时的主线批次。各应用独立比较构建号。仅改文档时不改产品版本、签名清单、核心锁或已发布标签。当前附件见[正式下载表](../downloads.md)。

标签只在对应产品完成验收后创建。平台候选同批保存 candidate.json 和包，记录来源、核心、版本、架构、大小与摘要。按[官方发布](../mobile-release.md)在 main 复核来源和独立验收，沿用 v1 和 v2 清单。未升级的平台沿用上次通过验收的文件及记录。只有主线正式批次设为 Latest。回退前核对前一稳定包、数据格式、配置、身份和运行任务，禁止降低签名验证要求。

## 迁移基线

2026-12-22 盘点保留六条旧远端分支。codex/cross-platform-serve、codex/gateway-protocol-v2、codex/mobile-resume-continuity 已合入主线。codex/windows-store-registration、codex/windows-v0.12.0、codex/windows-v0.13.0 尚未完整合入。Windows 的锁仍引用登记分支上的预览提交。保留历史分支及发布标签，不纳入三条线的日常更新。
