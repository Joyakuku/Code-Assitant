# Code Assitant 操作说明

先按[下载与版本核对](downloads.md)选择 Windows 或 Linux 正式网关，在电脑上运行，再用 Android 或鸿蒙应用[连接设备](#6-连接设备并核对会话)。升级前先保存浏览器工作台的本地草稿和书签。私网网址只供应用连接，浏览器访问根路径会返回 404。

[准备网关](#1-在电脑上准备网关) · [注册 Tailscale](#2-注册-tailscale-并添加电脑) · [启动服务](#3-启动网关并配置-serve) · [获取网址](#4-获取电脑设备网址) · [下载应用](#5-下载和安装应用) · [连接设备](#6-连接设备并核对会话) · [断线后继续工作](#7-切回应用或断线后继续工作) · [排查问题](#连接不上时)

> [!IMPORTANT]
> 网关只供个人 Tailscale 私网使用，没有额外的登录密码或配对码。获准访问电脑 TCP 443 的设备可以操作文件和终端。配置 Serve 前先核对访问范围，保持 Funnel 关闭。不要把登录链接、私网网址或设备信息发到公开页面。

**已安装用户**　先核对[版本与下载渠道](downloads.md)。Android 0.5.3 沿用原本机版身份。旧公开版 0.5.2 请保留原应用与草稿，并排安装后重新连接。鸿蒙 2.6.2 需原设备签名。使用旧私网协议时按[迁移顺序](private-releases.md#首次切换到私网协议-v2)操作。

**Windows 自动转发便携版**　如果压缩包内有 `Code-Assitant.exe` 和“使用说明”，请按[便携版操作说明](windows-app.md)安装并登录系统 Tailscale，完整解压后双击应用。托盘核验成功后复制地址，直接前往第 5 步。以下手动启动和转发命令适用于源码版。

**Linux x86_64**　使用[原生压缩包](downloads.md)时，完整解压到独立目录。已包含 `run.py`、`manage.py` 和运行组件，可跳过克隆步骤，按下面的 Linux 步骤设置私网。如需图形界面，再按[打开托盘](gateway-hosts.md#打开托盘)安装可选依赖。macOS 以下仅列源码验证步骤，尚未发布正式包。

## 1. 在电脑上准备网关

在原开发工具里确认能找到要接续的项目和会话。用同一个普通用户打开终端，准备 [Git](https://git-scm.com/downloads) 和 [Python](https://www.python.org/downloads/)，建议使用 Python 3.13。基础网关只需要 Python 标准库。下面的命令从仓库根目录运行，两个终端都要进入同一目录。

| 网关电脑 | 使用的 Tailscale | 跳到启动步骤 |
| --- | --- | --- |
| Windows 10 / 11 | Windows 系统服务，使用 PowerShell，在 Windows 本机运行 Python | [Windows](#windows-启动) |
| macOS | Homebrew 开源命令行版，系统级 `tailscaled` | [macOS](#macos-和-linux-启动) |
| Linux | 支持 Unix 套接字目标的系统 `tailscaled` | [Linux](#macos-和-linux-启动) |

选择源码部署时，在个人用户目录下执行以下两行。也可在 [GitHub Releases](https://github.com/Joyakuku/Code-Assitant/releases/latest) 下载 **Source code (zip)**，完整解压后进入含 `run.py` 的文件夹。使用已有仓库时先核对运行中的任务和转发目标，避免覆盖现有服务。

```sh
git clone https://github.com/Joyakuku/Code-Assitant.git
cd Code-Assitant
```

Windows 运行 `py -3 --version`，若只安装了 `python`，确认版本后用它替换下文的 `py -3`。macOS 和 Linux 运行 `python3 --version`。网关会在仓库中创建私有的 `.local`，请勿预先创建共享目录、放在同步盘或上传其中的数据。

## 2. 注册 Tailscale 并添加电脑

打开 [Tailscale 注册页](https://login.tailscale.com/start)，选择登录方式，按提示创建个人私网（tailnet）。已有账号就登录原来的私网。手机稍后也要选这个私网。按电脑系统完成以下一项。

### Windows 安装

从 [Tailscale 官网](https://tailscale.com/download/windows)安装 Windows 版，打开系统托盘中的 Tailscale，选择登录并在浏览器中确认。重新打开 PowerShell，运行 `Get-Service Tailscale` 和 `tailscale status`。服务应为 `Running`。如找不到命令，检查安装目录是否已加入 PATH。

### macOS 安装

网关使用 [Homebrew 的 tailscale 公式](https://formulae.brew.sh/formula/tailscale)，由 root 运行开源守护进程。**App Store 版和独立图形版的沙盒不支持这里使用的 Unix 套接字转发。** 电脑已经使用图形版时，先了解[各版本差异](https://tailscale.com/kb/1065/macos-variants)，安排好现有连接的迁移。不要同时运行两套 Tailscale，也不要在仅靠当前私网远程操作时停掉原连接。

在已安装 [Homebrew](https://brew.sh/) 的 Mac 上执行。第二行会注册系统服务并随系统启动。已在运行开源系统服务的电脑可跳过前两行。

```sh
brew install tailscale
sudo "$(command -v brew)" services start tailscale
sudo "$(brew --prefix tailscale)/bin/tailscale" up
ls -l /var/run/tailscaled.socket
```

按终端提示登录。确认 `command -v tailscale` 指向 Homebrew 版本，且最后一行能找到控制套接字。日常启动网关用普通用户。

### Linux 安装

按 [Linux 官方指南](https://tailscale.com/docs/install/linux)安装系统 Tailscale。使用官方安装脚本时可先下载并查看内容。

```sh
mkdir -p .tmp
curl -fsSL https://tailscale.com/install.sh -o .tmp/tailscale-install.sh
less .tmp/tailscale-install.sh
```

按 `q` 退出查看。确认后执行以下命令，已经安装的电脑跳过第一行，已登录正确私网的电脑也可跳过第二行。打开终端给出的临时登录链接，确认添加电脑。

```sh
sh .tmp/tailscale-install.sh
sudo tailscale up
```

### 三个系统都要检查

1. 运行 `tailscale status`，并在 [Machines 设备页](https://login.tailscale.com/admin/machines)确认这台电脑在线。若显示 **Needs approval**，请私网管理员核对设备后批准。
2. 打开 [DNS 设置](https://login.tailscale.com/admin/dns)，确认 **MagicDNS** 已开启，在 **HTTPS Certificates** 下启用 HTTPS。签发证书会将完整设备域名写入公开证书透明度日志，取名时避免包含敏感信息。参见[官方 HTTPS 说明](https://tailscale.com/docs/how-to/set-up-https-certificates)。
3. 在 [Access controls](https://login.tailscale.com/admin/acls) 核对谁能访问这台电脑的 TCP 443。多人共用私网时，先限制到可信用户和设备，再继续。只用 Code Assitant 原生应用时，手机和平板无需另装系统 Tailscale。

## 3. 启动网关并配置 Serve

终端一运行网关，看到类似 `Code Assitant Serve https://workpc.example.ts.net` 的输出后保持运行。终端二检查本机健康状态和已有转发。健康检查应返回含 `instanceId` 的 JSON。**仅在 HTTPS 443 根路径空闲时新增转发**。如果已经指向当前实例，直接进入第 4 步。如果指向其他服务，先核对用途，避免覆盖。首次启用时若提示访问设置页，按提示完成授权。

### Windows 启动

使用自动转发便携版时，双击应用即可，不要再运行以下命令。源码版在终端一使用普通 PowerShell。

```powershell
py -3 -B run.py --port 8787 --serve-port 8788
```

在终端二检查状态。

```powershell
Invoke-RestMethod http://127.0.0.1:8787/api/health
tailscale serve status
```

确认可以新增转发后，在终端二运行并保持窗口打开。

```powershell
tailscale serve --https=443 http://127.0.0.1:8788
```

可在第三个窗口执行 `tailscale serve status`。网关只接受系统 Tailscale 工作进程发起的回环连接。直接用浏览器打开 `8788` 会被拒绝。端口占用时，可将两条命令里的 `8788` 同时换成另一个空闲端口。不要为这两个端口添加防火墙入站规则。停止时先在终端二按 Ctrl+C 结束转发，确认规则已撤销，再停止网关，避免其他进程占用后端端口。

### macOS 和 Linux 启动

在终端一运行网关。

```sh
python3 -B run.py --port 8787
```

在终端二进入同一仓库，检查现有转发和 `unix:` 目标支持。

```sh
curl --fail http://127.0.0.1:8787/api/health
tailscale serve status
tailscale serve --help
```

确认可以新增转发后，在终端二运行以下命令。

```sh
sudo "$(command -v tailscale)" serve --bg --https=443 "unix:$(pwd -P)/.local/serve.sock"
tailscale serve status
```

`--bg` 只让 Serve 在后台运行，关闭终端一会中断前台网关。长期运行见 [Linux 开机自启](tailscale.md#linux-开机自启)。三套系统的 `8787` 都只用于本机健康检查，不能作为转发目标。

### 可选 · 接续 Codex 桌面

在 Windows 的[应用接入](windows-app.md#应用接入)中点「Codex」，检查手机访问是否已启用。需要首次登记时，保存工作并正常退出 Codex，点「登记启动入口」，等到「等待启动」再从开始菜单打开。已有登记时先点「检查连接」，无需重复登记。其他系统见[电脑托盘](gateway-hosts.md#codex-启动后的连接)。只用 CLI 时无需登记桌面入口。

## 4. 获取电脑设备网址

在网关电脑运行 `tailscale serve status`。找到根路径指向当前网关的那一组。Windows 应指向 `http://127.0.0.1:8788`（或自选端口），macOS 和 Linux 应指向本仓库的 `.local/serve.sock`。以下是 Windows 示例。

```text
https://workpc.example.ts.net (tailnet only)
|-- / proxy http://127.0.0.1:8788
```

**只复制第一行从 `https://` 到 `.ts.net` 的部分**，本例为 `https://workpc.example.ts.net`。它应与终端一打印的地址一致。换成你电脑的实际网址，保留完整域名。

- `login.tailscale.com` 的链接只用于登录授权。Tailscale 管理页、设备 IP、局域网地址和电脑短名称都不能填进应用。
- 不要带上 `(tailnet only)`、`:8787`、`:8788`、`/api/health`、聊天路径或查询参数。找不到这两行时，回到第 3 步核对转发。

## 5. 下载和安装应用

打开 [GitHub 最新版本](https://github.com/Joyakuku/Code-Assitant/releases/latest)，在 **Assets** 中按设备选择。下表的下载链接随最新正式版更新。GitHub 自动生成的 **Source code** 是源码压缩包。

| 设备 | 下载与安装 |
| --- | --- |
| Android 8.0 及以上，ARM64 或 x86_64 | [下载已签名 APK](https://github.com/Joyakuku/Code-Assitant/releases/latest/download/Code-Assitant-Android.apk)。在手机上打开下载的 APK，核对来源后按系统提示安装。若临时允许浏览器或文件管理器安装应用，完成后可关闭该权限。 |
| HarmonyOS ARM64，兼容 API 21 | [下载未签名 HAP](https://github.com/Joyakuku/Code-Assitant/releases/latest/download/Code-Assitant-HarmonyOS-arm64-unsigned.hap)。需在电脑上用自己的证书和适用于目标设备的描述文件[签名并安装](../mobile/harmony/INSTALL.md)。未签名文件不能直接点开安装。 |

如需校验，将安装包和同一版本的 [SHA256SUMS](https://github.com/Joyakuku/Code-Assitant/releases/latest/download/SHA256SUMS) 保存到同一目录。Windows PowerShell 运行 `Get-FileHash .\Code-Assitant-Android.apk -Algorithm SHA256`，macOS 运行 `shasum -a 256 Code-Assitant-Android.apk`，Linux 运行 `sha256sum --check --ignore-missing SHA256SUMS`。按所下载的文件替换文件名，对照校验文件中的同名行。鸿蒙请在自行签名前校验。

## 6. 连接设备并核对会话

在「选择电脑」页，Android 首次使用可直接填写地址，鸿蒙先点「连接电脑」。已有电脑时，点「添加电脑」录入另一台电脑。

把第 4 步复制的网址粘贴到「电脑的 Serve 地址」，点「连接电脑」。首次连接时按提示在浏览器中授权。鸿蒙出现「在浏览器中授权」时点它继续。

**原生应用首次授权**时，在浏览器登录电脑所在的 Tailscale 私网，核对账号、私网和本次新增的设备，再确认连接。Android 与鸿蒙会各自注册一个节点，默认名分别为 `android-bridge` 和 `harmony-bridge`，重名时可能带后缀。如果启用了设备审批，请管理员在 [Machines](https://login.tailscale.com/admin/machines) 核对并批准刚才的节点。即使手机系统已登录 Tailscale，应用仍需单独授权。

授权后主动切回 Code Assitant，保持应用在前台。进入工作台后，打开左侧对话栏，点应用图标选择接入。找到项目，打开已有对话并核对最新回复。需要[新建对话](project-chats.md)时，点「搜索对话」右端的方笔图标。只读查看不会启动执行器。核对来源和账号后再发送或审批。后续可直接选择已保存的电脑。

## 7. 切回应用或断线后继续工作

**Android**　在「设置 → 通用」打开「启动时显示最近一屏」。退到后台时若在底部，下次优先显示最近已保存的正文。若在回看，先恢复原阅读位置，再按提示查看新消息。每台电脑只保存上次符合条件的主聊。需要长期保留多条会话，请另用「保存离线记录」。

进程突然被系统回收时，最后尚未提交的片段需要联网补齐。正文可读和允许发送可能相隔一段时间。反复等待时，到「设置 → 关于 → 本次运行耗时」查看各阶段。详见[缓存上限及清理](../mobile/flutter/README.md#回到原会话)与[设备验证范围](../VERIFICATION.md)。

**如果刚才正在读一段长回复，直接回到原会话。** 本机核验通过后，可以在重连期间继续上滑、选字或展开执行记录。回看时，新消息不会把你拉到底部。想继续跟随最新回复，滚到末尾即可。

| 你看到的情况 | 接下来怎么做 |
| --- | --- |
| 正文可读，发送按钮暂时不可用 | 在可编辑的原输入框里继续写。主聊和侧聊各自保留输入。等应用核对电脑、账号、会话和操作权限后再发送、审批或上传。 |
| 只能阅读，不能输入 | 保持应用在前台，等原会话核验完成。旧预览可能只能用来阅读。若提示账号或权限发生变化，先核对当前电脑和账号。 |
| 点过发送，随后网络中断 | **先别再点发送。** 返回原会话，核对消息、任务状态和发送回执。结果仍不明确时保留原稿，避免在另一条会话重复提交。 |
| 鸿蒙提示「下一条尚未合并」 | 先从「撰写下一条」复制需要的文字，核对原稿、附件和上一条发送结果，再决定如何合并。关闭窗口前请另存这段文字。 |

**系统回收应用后**，Android 只能恢复已保存且核验通过的内容。鸿蒙的普通输入保存在内存中，切换会话、更新应用或退出前请另存重要文字。已保存的离线记录可供阅读，不能用它判断电脑上的任务是否完成。网关重启后，临时侧聊可能已结束，请先回到所属主聊核对。

### 后台保持

在「设置 → 通用 → 后台保持」选择模式。首次安装或原来没有这个设置时默认选择「智能保持」。切换模式不会修改任务提醒或申请通知权限。

- **关闭**。离开应用即暂停业务连接，回来后再核验并同步。
- **智能保持**。当前电脑上有已授权任务正在运行时，尽量继续同步。任务全部结束后先核对最后的回答。如果只剩审批或问题，按现有提醒偏好处理后待机。待机期间电脑新开的任务或恢复的任务，要到下次打开应用时才能看到。
- **持久在线**。即使没有任务也尝试保持连接，可能增加耗电。网络中断、系统休眠或收回运行时间都会影响同步。划掉最近任务会停止本次保持，下次打开仍使用原来的选择。

Android 的「后台同步」是一条低打扰运行通知。应用回到前台或进入完全待机时会撤下。若需要在通知栏看到它，请在系统的应用通知设置中允许通知，并确认「后台同步」类别未关闭。应用内的任务提醒可以继续关闭。

Android 需要支持后台同步的电脑网关。保持期间读取当前主聊和离开应用时打开的一条侧聊，其他对话只更新任务状态。系统同步通知可停止本次保持，电脑上的任务继续执行。鸿蒙当前签名受系统限制，退后台仍暂停联网。两端只使用个人私网，离线期间无法实时提醒。看到「返回时补齐」或「任务范围未确认」时，请回到前台核对。

### Android 通知与后台排查

1. 要接收选择请求和任务完成提醒，检查「设置 → 通知 → 任务提醒」、对应会话的提醒偏好以及系统通知权限。正文增量、工具进度和普通异常不单独触发系统任务提醒。若连续收到完成提醒，先核对电脑端是否记录了多个完成轮次。
2. 要判断后台同步是否受限，先看「通用 → 后台保持」的状态。智能保持在任务结束后会待机。如需检查空闲时的连接，可临时选择持久在线，再检查系统的后台运行限制和「后台同步」通知类别。
3. 返回时仍需重新核验身份。持续看不到最新文字时，确认电脑、账号和原会话一致，核对网关是否在线。重连后进入「本机待发」手动处理，结果未知时先[核对回执](message-management.md)。

## 连接不上时

| 现象 | 下一步 |
| --- | --- |
| 电脑端提示私网核验过期 | 在「Tailscale 私网」点「重新核验」。若系统要求重新登录，先完成系统登录，再核验并复制地址。 |
| Linux 上找不到 DSH Web | 先确认绑定的是 Web 档案，再按[连接检查](gateway-hosts.md#linux-查看-dsh-web)核对原实例。 |
| 回到应用后显示未连接主机 | 先看电脑列表里是否仍有原电脑。若还在，保留已有配置，按[连接恢复与排查](tailscale.md#连接恢复与排查)检查电脑是否在线，再重试。仅凭连接状态无法判断账号是否已移除。 |
| 启动时报 MagicDNS 错误 | 确认电脑已登录、DNS 设置已生效，检查 `tailscale status` 能否运行。 |
| Windows 出现私有目录权限错误 | 使用原 Windows 用户。新部署请在个人目录解压，让网关首次运行时自行创建 `.local`。保留已有数据，不要放宽目录权限。 |
| Windows 网关健康但应用报告 502 | 确认 PowerShell 转发仍在运行、端口与 `--serve-port` 一致且系统 Tailscale 为当前正式版。检查 `Get-Service Tailscale`，不要改用代理软件中转。 |
| macOS 或 Linux 不认识 `unix:`、找不到套接字 | 核对系统 Tailscale 版本和转发路径。Mac 确认使用 Homebrew 的开源守护进程并能看到 `/var/run/tailscaled.socket`。路径过长时改用较短的仓库目录。 |
| 健康检查成功，打开网址却失败 | 检查终端一是否还在运行、电脑是否休眠，以及 Serve 根路径是否指向同一仓库。保留证书校验，保持 Funnel 关闭。 |
| 浏览器已授权，应用仍找不到电脑 | 检查授权时选中的私网和应用自己的节点，确认它已获准访问电脑的 443 端口。授权超时后回应用重试。 |
| 浏览器访问私网根网址显示 404 | 网关已停止提供网页。把网址粘贴到 Android 或鸿蒙应用连接电脑。 |
| 能看到历史，却提示电脑端未打开 | 在电脑托盘的 Codex 详情中点「检查连接」。显示“已登记、未连接”时，核对是否从已登记入口启动了 Codex。已连接后仍需在手机上点选要继续的原会话。 |
| 能进工作台却找不到会话 | 核对运行网关的系统用户、原客户端账号和项目目录，参见 [Codex CLI](codex-cli.md) 或 [DeepSeek Harness](deepseek-harness.md)。 |
| 更新时提示签名冲突 | 先保留原应用和未发内容，核对包名与签名。Android 仅同包名且同证书时可原位更新。鸿蒙覆盖升级需沿用原签名。 |

需要撤销访问时，在 Tailscale 管理页移除对应节点或收紧访问策略。更多信息见[网关维护与连接排查](tailscale.md)及[文档中心](README.md)。
