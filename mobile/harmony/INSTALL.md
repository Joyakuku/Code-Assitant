# Code Assitant 安装与覆盖升级

## 首次安装

1. 在电脑上从 [GitHub Releases](https://github.com/Joyakuku/Code-Assitant/releases/latest) 下载 `Code-Assitant-HarmonyOS-arm64-unsigned.hap`，先按[操作说明](../../docs/getting-started.md#5-下载和安装应用)核对校验值。当前工程面向 ARM64，兼容版本为 HarmonyOS 6.0.1（API 21）。
2. **下载的 HAP 尚未签名。** 准备与包名 `io.github.try2love.codexbridge.harmony.experimental` 匹配的证书、私钥和包含目标设备的调试描述文件，使用 HarmonyOS SDK 的签名工具对 HAP 签名。签名材料只保存在本机。没有现成签名配置时，也可按[构建指南](README.md#构建与验证)准备源码和资源，用 DevEco Studio 打开 `mobile/harmony`，连接自己的设备，配置工程签名后运行。
3. 已取得签名包时，用 USB 连接并在设备上允许调试。先用 `hdc list targets` 确认只有目标设备，再执行 `hdc install /path/to/signed.hap`，替换为实际签名包路径。已装过的设备请按下节覆盖升级。
4. 打开 Code Assitant，按[连接设备](../../docs/getting-started.md#6-连接设备并核对会话)完成授权。暂时没有签名条件时，可以在已接入同一私网的设备上使用浏览器。

## 覆盖升级

覆盖安装时沿用设备上原应用的包名、签名与存储。不要卸载、清除应用数据或替换签名。签名、私网身份和本地配置不得加入源码包。

同版本覆盖安装时，按[安装前后核验步骤](README.md#真机覆盖安装与核验)检查首次安装时间和更新时间。安装前先保留未发文字，确认设备空闲。安装后核对原电脑、授权、阅读、归档和待确认回执。普通输入不保证跨进程恢复。

仅更新原生界面无需重启网关。如果同时更改网关实现或 Web 资源清单，请按[网关更新步骤](../../docs/tailscale.md#更新工作台与重启网关)检查任务并重启网关。临时侧聊会随网关重启清除，请提前保存需要的内容。

首次连接请输入电脑的 Serve HTTPS 根地址，完成 Tailscale 授权。无法连接时可重试、切换电脑或查看离线记录。
