# windows 宿主维护

先通过 git show 读取 gateway-core.lock 中 core 提交的 AGENTS.md、ARCHITECTURE.md、CONTRIBUTING.md、docs/gateway-hosts.md 和适用子目录规则。遵守 [构建说明](README.md)。提交时在本分支 CHANGELOG.md 记录平台变动、验证与未验项，非平凡决策同步本分支 .agents/notes。

仅修改本平台专属文件。通用修复和跨宿主运行库进入主线，随后审核并推进锁文件。禁止把完整组装树加入分支。系统 Serve 逐连接核验、本机控制授权、进程代次、文件边界和未知写入不重放在所有构建中保持。构建、真实设备、接管、部署、推送和发布按当次授权执行。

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
