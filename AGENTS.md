# Code Assitant 项目导航

先读[架构导航](docs/architecture/README.md)、[运行边界](ARCHITECTURE.md)和[验收流程](CONTRIBUTING.md)。以用户最新设计为目标，以源码和对应版本测试判定完成范围。旧记录只说明当时状态。

- 网关仅通过 Linux、macOS 或 Windows 的系统 Tailscale Serve 接入。逐连接核验系统守护进程，禁止仅凭回环或转发头放行。移动端内嵌 tsnet，仅访问选定主机 HTTPS 443。保留证书、来源、设备、CSRF、重定向与文件边界。禁止恢复局域网入口、独立云服务、SSH 入口转发或 Funnel。保留业务 SSH。
- 保留原 owner、provider、auth、cwd。被动读取和通知不得激活会话。发送、审批、停止不参与只读合并。写入未知时核对回执，禁止自动重放。停止应用、切换账号或恢复接入前即时核验进程和任务。
- 共享业务归 bridge/features，客户端协议归 bridge/clients，平台操作归 bridge/platforms。遵守子目录 AGENTS.md。平台不得反向依赖业务或客户端。区分本机与 SSH 目标，维护远端源码独立性。
- Android 仅维护 mobile/flutter。鸿蒙仅维护 mobile/harmony，变更前先读[前端规范](docs/frontend-maintenance.md)和[ArkUI 入口](docs/architecture/harmony-arkts-visual-handoff.md)。共享 Go 模块改动必须核对两端。鸿蒙退后台停止代理和业务连接，不申请后台保活。恢复时仅在同一主机和路由重新探测后复用节点，写入前复核身份。撤权、移除、取消或销毁时关闭节点。
- Web 宿主与尺寸独立。资源变动保持 URL、顺序、白名单和网关资源清单同步。测试夹具中的旧宿主代码不得参与客户端构建。
- 真实客户端操作、构建、安装、开机自启、推送和发布按当次用户授权执行。使用[项目技能](.agents/skills/README.md)。非平凡改动使用 write-notes-like-deepseek，鸿蒙和跨平台界面使用 apple-design。稳定的重复流程优先复用现有脚本与技能。
- 测试按[测试说明](tests/README.md)执行，设备与隔离结果分开记录。临时文件放 .tmp，本机数据放 .local，均不提交。
