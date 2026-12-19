# 验证记录

## v0.9.2 电脑网关

2026 年 12 月 19 日，[GitHub Actions](https://github.com/Joyakuku/Code-Assitant/actions/workflows/source.yml) 使用 Python 3.13 在 Windows、macOS、Linux 上运行[网关隔离测试](tests/README.md#跨平台网关)。各平台均通过网关进程启动、健康检查、访问拒绝、合成代理认证、CSRF 和正常退出检查。Windows 核对命名管道、独占端口与真实跨进程 TCP 表，macOS 核对 Unix 套接字两端的进程及用户身份。

未连接真实 Tailscale 账号、桌面客户端或移动设备。请在目标电脑按[操作说明](docs/getting-started.md)验证证书、私网访问和历史会话读取。APK、HAP 与 v0.9.1 相同，本轮未重建或安装。

## v0.9 验证记录

2026 年 12 月 18 日，Linux x86_64。验证对象为 Code Assitant 的独立源码快照。复现命令见[测试说明](tests/README.md)。

| 范围 | 验证方式 |
| --- | --- |
| Linux 网关 | 隔离 Python 回归、Serve 来源、健康检查、CSRF、原会话归属及停用旧安装包接口 |
| 浏览器 | Node 测试与 Chromium 宽、窄窗口合成工作台 |
| Android | Flutter 静态分析与单元测试、节点生命周期、双 ABI 私网库、ARM64 调试 APK |
| HarmonyOS | Go 与 Node 测试、源码归档、ARM64 未签名 HAP 和包内资源核验 |
| 工程 | 模块边界、决策笔记、文档链接和发布清单 |

仅验证本地构建与隔离场景。未安装到设备，未切换已运行的网关，未在真实客户端发送、审批或启动串流。移动数据切换、直连与 DERP、设备身份恢复、签名覆盖与串流画质仍需实机核验。历史记录见[鸿蒙验收矩阵](docs/architecture/harmony-native-coverage.md)。

### v0.9 回归结果

| 检查 | 结果 |
| --- | --- |
| Python 3.14.10 源码回归 | 4,926 通过，56 跳过，合计 4,982 |
| Node 24.24.0 | 2,260 通过 |
| Playwright Chromium | 宽窄窗口共 622 项，612 项首轮通过，2 项恢复夹具场景后复跑通过，8 项跳过。未跑 WebKit |
| Flutter | 静态分析无问题，2,204 项测试通过，Java 节点检查通过 |
| Go | tsnet 与 internal/probe 测试通过 |
| 本地构建 | Android ARM64 调试 APK 验签及资源检查通过，鸿蒙 ARM64 未签名 HAP 和源码归档检查通过 |

部分独立 Python 发行版未启用 posix_spawn 的 setsid 支持。本机先在此类环境遇到 Linux 进程隔离夹具报错，改用发行版 Python 后通过，保留原有隔离要求。

鸿蒙构建工具自动切换到内置 JDK 21。编译器给出了 ArkTS 兼容性和异常处理警告，未阻止生成 HAP。构建工具临时安装 pnpm 时，npm 报告 1 项高危依赖提示，范围尚未确认。构建通过不能证明已完成安全审计。
