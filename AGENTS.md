# Code Assitant 项目导航

先读[架构导航](docs/architecture/README.md)、[运行边界](ARCHITECTURE.md)和[验收流程](CONTRIBUTING.md)。以用户最新设计为目标，以源码和对应版本测试判定完成范围。旧记录只说明当时状态。

- **移动端首要体验要求是[后台恢复无感](docs/frontend-maintenance.md#后台恢复无感)。** Android 和鸿蒙回到前台要能在原处继续阅读和编辑。性能优化与此冲突时，保留无感体验，调整或撤回造成退化的优化。不得放宽身份、权限和写入核验。涉及恢复路径的改动先按[无感验收](tests/README.md#后台恢复无感验收)检查。
- 网关仅通过 Linux、macOS 或 Windows 的系统 Tailscale Serve 接入。逐连接核验系统守护进程，禁止仅凭回环或转发头放行。移动端内嵌 tsnet，仅访问选定主机 HTTPS 443。保留证书、来源、设备、CSRF、重定向与文件边界。禁止恢复局域网入口、独立云服务、SSH 入口转发或 Funnel。保留业务 SSH。
- 保留原 owner、provider、auth、cwd。被动读取和通知不得激活会话。发送、审批、停止不参与只读合并。写入未知时核对回执，禁止自动重放。停止应用、切换账号或恢复接入前即时核验进程和任务。
- 共享业务归 bridge/features，客户端协议归 bridge/clients，平台操作归 bridge/platforms。遵守子目录 AGENTS.md。平台不得反向依赖业务或客户端。区分本机与 SSH 目标，维护远端源码独立性。
- Android 仅维护 mobile/flutter。鸿蒙仅维护 mobile/harmony，变更前先读[前端规范](docs/frontend-maintenance.md)和[ArkUI 入口](docs/architecture/harmony-arkts-visual-handoff.md)。共享 Go 模块改动必须核对两端。后台保持只在所选模式需要、身份和目标有效且平台明确允许时执行只读同步。鸿蒙缺少适用资格、完全待机或停止时关闭代理和业务连接，不以无关任务保活。恢复时仅在同一主机和路由重新探测后复用节点，写入前复核身份。撤权、移除、取消或销毁时关闭节点。
- 网关仅提供私网 API，不恢复网页入口。双端离线预览资源归 mobile/shared，变更同步摘要、许可、构建白名单和原生渲染测试。系统授权浏览器、本地渲染器和独立上游 DSH Web 接入不受影响。
- 真实客户端操作、构建、安装、开机自启、推送和发布按当次用户授权执行。使用[项目技能](.agents/skills/README.md)。非平凡改动使用 write-notes-like-deepseek，鸿蒙和跨平台界面使用 apple-design。稳定的重复流程优先复用现有脚本与技能。
- 测试按[测试说明](tests/README.md)执行，设备与隔离结果分开记录。临时文件放 .tmp，本机数据放 .local，均不提交。
- 遇到鸿蒙正文跳闪、重排、回跳或异常加载时使用[正文跳变排查技能](.agents/skills/harmony-reading-diagnosis/SKILL.md)。每遇到新模式，在同一轮更新技能的识别信号、排除方法、应对措施和回归入口。未证实的线索标为待验证，后续确认或排除时同步修订。
- **每次增量改动都必须写入[改动概要](CHANGELOG.md#未发布)。** 每完成一项改动，在交付前按日期追加一条，简述改了什么、影响范围、验证结果及未验项。小修、测试、配置和文档改动也要记录。保留已有条目，非平凡改动仍须同步决策笔记。

<!-- coordination:start -->
### 开发环境与分支协调

- 开发、修复、架构调整、联调、同步、构建及发布先使用项目技能 project-coordinator。先查看本机状态和待办，再判断改动归属。
- 每台电脑只维护 main、mobile 和本机网关。Windows 和 WSL 默认使用 gateway/windows，Linux 使用 gateway/linux，macOS 使用 gateway/macos。WSL 明确以 Linux 为目标时可指定 Linux。
- 未经明确指定，不检出、修改、合并、构建、推送或发布其他系统网关分支。公共集成 CI 可验证所有平台。保留已有工作目录和未提交改动。
- 共享业务、协议、公共工具和通用架构进入 main。宿主专属实现进入本系统网关分支。Android 与鸿蒙统一在 mobile 开发。跨端任务按归属拆分，分别提交和验证。
- 其他系统可复用的优化通过 GitHub Issue 交接。先查重，优先补充已有事项，写明脱敏问题、参考提交、适用平台和验收条件。按当次授权对外写入。
- 交付时记录已完成、未验项和待适配平台。仅报告实际验证过的系统，其他平台保留原稳定版本。不得在规则、技能、笔记或 Issue 中记录个人信息、设备身份、真实网络地址、凭据或私人工作环境。
- 保留系统私网逐连接核验、设备身份与写入权限、后台恢复无感和未知写入不重放。每次改动写入 CHANGELOG.md，非平凡决定同步笔记。真实设备、安装、切换服务、自启、推送和发行按当次授权执行。
<!-- coordination:end -->
