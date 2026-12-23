# Code Assitant 安装与覆盖升级

主线 v0.13.3 沿用 HarmonyOS 2.6.1（150）的原始未签名 HAP。已装同版无需重复安装。升级时请先核对[设备签名授权](../../docs/private-releases.md#首次授权本机签名)和当前构建号。

## 首次安装

1. 在电脑上从 [GitHub Releases](https://github.com/Joyakuku/Code-Assitant/releases/latest) 下载 `Code-Assitant-HarmonyOS-arm64-unsigned.hap`，先按[操作说明](../../docs/getting-started.md#5-下载和安装应用)核对校验值。当前工程面向 ARM64，兼容版本为 HarmonyOS 6.0.1（API 21）。
2. **下载的 HAP 尚未签名。** 准备与包名 `io.github.try2love.codexbridge.harmony.experimental` 匹配的证书、私钥和包含目标设备的调试描述文件，使用 HarmonyOS SDK 的签名工具对 HAP 签名。签名材料只保存在本机。没有现成签名配置时，也可按[构建指南](README.md#构建与验证)准备源码和资源，用 DevEco Studio 打开 `mobile/harmony`，连接自己的设备，配置工程签名后运行。
3. 已取得签名包时，用 USB 连接并在设备上允许调试。先用 `hdc list targets` 确认只有目标设备，再执行 `hdc install /path/to/signed.hap`，替换为实际签名包路径。已装过的设备请按下节覆盖升级。
4. 打开 Code Assitant，按[连接设备](../../docs/getting-started.md#6-连接设备并核对会话)完成授权。浏览器仅用于授权，网关根路径返回 404。缺少签名材料时请保留原安装，准备好证书和描述文件后再继续。

## 覆盖升级

覆盖安装时沿用设备上原应用的包名、签名与存储。不要卸载、清除应用数据或替换签名。签名、私网身份和本地配置不得加入源码包。

同版本覆盖安装时，按[安装前后核验步骤](README.md#真机覆盖安装与核验)检查首次安装时间和更新时间。安装前先保留未发文字，确认设备空闲。安装后核对原电脑、授权、阅读、归档和待确认回执。普通输入不保证跨进程恢复。

仅更新原生界面无需重启网关。如果同时更改网关运行代码，请按[网关更新步骤](../../docs/tailscale.md#更新工作台与重启网关)检查任务并重启网关。临时侧聊会随网关重启清除，请提前保存需要的内容。

首次连接请输入电脑的 Serve HTTPS 根地址，完成 Tailscale 授权。无法连接时可重试、切换电脑或查看离线记录。

## 通过个人电脑网关更新

旧版没有内置更新器。先按上文手动覆盖一次，保留该次已签名的 HAP 作为可信参考。网关和应用均支持新协议后，在「设置 → 关于 → 版本更新」检查版本、查看更新日志或跳过当前版本。默认只自动检查，点下载或开启自动下载后，电脑才获取安装包。平板只通过选定电脑的 Tailscale 私网查询状态。

### 首次授权

电脑需安装 HarmonyOS Command Line Tools，使用已配置的 DevEco 签名材料。确保网关用户可运行 HDC、Hvigor、Java 和 Node，并已在本机完成 SDK 初始化。网关使用工具链提供的 Hvigor 和验签工具，当前按 6.0.1（API 21）工程配置签名。首次覆盖前先核对设备、原应用以及本机签名资料，确保 HDC 列表中只有这台设备。

准备一份仅当前用户可读写的本机 JSON 配置。下列值均需按自己的电脑替换。不要把文件放到可提交的源码目录。

```json
{
  "target": "HDC设备标识",
  "tools": "/absolute/path/to/command-line-tools",
  "profile": "/absolute/path/to/private/build-profile.json5",
  "reference": "/absolute/path/to/trusted-signed.hap"
}
```

- `target` 为 `hdc list targets` 显示的唯一已授权设备，可使用 USB 或已经配对的调试连接。无线地址变化后须重新核对和授权。
- `profile` 为本机已有的 DevEco 工程签名配置，默认产品应明确指定一个签名配置。证书、签名描述文件和密钥库都使用绝对路径。Linux 和 macOS 上文件归当前用户所有，权限设为 0600。不要把密码写入命令行。
- `reference` 为与当前设备已安装版本一致、确认使用原签名的 HAP。网关核对其包名、版本、签名证书链和描述文件。重新授权前请保存当前版本对应的可信签名包。证书或描述文件变更需要重新核验。

在平板完成一次检查，复制页面上的 16 位设备编号。在网关安装目录执行以下命令。若网关使用自定义配置，在 `devices` 前加 `--config` 和配置文件绝对路径。

```sh
python3 -B manage.py devices grant harmony <设备编号> --profile /absolute/path/to/harmony-release.json
python3 -B manage.py devices list
python3 -B manage.py devices revoke harmony <设备编号>
```

上例三行分别用于授权、查看和撤销。只在需要时单独执行对应命令。授权时在本机再次核对编号和 HDC 目标，确认后输入 `YES`。登录身份变化或重新安装后须核对新编号。平板也可检查电脑网关并请求下载，网关安装和重启仍须在电脑端确认。

### 后续安装

1. 电脑下载并验证清单中的未签名 HAP。签名和 HDC 安装使用电脑本地文件，私钥和签后文件不会随公开版本发布。
2. 在平板保存输入、处理待发和结果不明的消息，关闭活动终端、侧聊和未结束的传输。保持 HDC 已连接，在版本更新页核对目标版本并确认安装。电脑签名后复查签名、包内容和已绑定安装身份，再执行保数据覆盖。
3. 应用可能会关闭。重新打开后核对版本、原电脑和账号、归档与草稿。如果连接中断，先使用「核对安装结果」查询原请求，仍不明确时在电脑核对实际安装版本。不要重复覆盖、卸载或清除数据。仅有私网连接时可以检查和下载，须另行连接 HDC 才能安装。
