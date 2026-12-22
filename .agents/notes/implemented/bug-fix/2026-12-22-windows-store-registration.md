# Agent Note: Windows 商店更新后识别原有 Codex 登记

Status: implemented

## Problem

Microsoft Store 更新可能改变 ChatGPT 和内置 CLI 的绝对路径。旧版 [Windows 普通启动入口](../../../../bridge/clients/codex/desktop_runtime_windows.py)在应用身份匹配且旧写入进程已退出时更新 settings.json。ordinary-launch.json 和 takeover.json 保留登记时的版本。下次登记直接比较新设置和旧摘要会误报外部修改，用户看到按钮立即恢复，也看不到倒计时。

## Decision

先用原调度记录中的两个路径复原登记时的设置，核对原设置摘要、调度摘要、命令和启动器。只接受 Windows 系统已登记的同一应用标识、同一包系列和安装目录内相同位置的 CLI。继续核对私有运行时、用户注册表、调度程序和文件变化。被动核验不改写原登记。

切换网关仍须核对运行中的桌面进程。显式重新登记时重新检查选中的程序与 CLI、当前文件和原有登记。确认条件后由原登记流程写入新一代配置。[操作说明](../../../../docs/windows-app.md#连接-codex)保留正常退出和重新打开的顺序。

连接探测与启动检测可以同时进行。仅当网关报告有效登记和剩余检测秒数时保留倒计时。失败时显示固定提示，禁止透传工作进程的异常内容。

## Alternatives considered

- 仅延长检测时间无法处理登记完成前的拒绝。
- 直接以新设置覆盖登记摘要会让未经确认的程序、网关或命令变化生效。
- 在每次应用启动时同步改动三份文件会增加启动失败的风险，也无法覆盖已部署的独立启动组件。新版仅在[验证商店升级](../architecture/2026-12-22-windows-registration-continuity.md)后同步更新记录。

## Consequences

外部 CLI、应用身份不明、注册表变化、调度程序异常和其他设置变化均不能使用这条路径恢复登记。相关场景见[登记回归](../../../../tests/test_codex_windows_ordinary_launch.py)、[观察窗口测试](../../../../tests/test_codex_runtime_observation.py)和[托盘测试](../../../../scripts/test-tray.py)。隔离回放不包含实际商店安装与真实桌面进程重启。
