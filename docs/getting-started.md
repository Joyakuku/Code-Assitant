# Code Assitant 操作说明

在 Linux 电脑上运行网关，用手机、平板或另一台电脑继续原来的编程会话。首次使用按下列顺序操作。**已经部署好网关？** 直接[复制电脑网址](#4-获取电脑设备网址)，再[下载应用](#5-下载和安装应用)或[用浏览器连接](#6-连接设备并核对会话)。

[准备网关](#1-在-linux-电脑上准备网关) · [注册 Tailscale](#2-注册-tailscale-并添加电脑) · [启动服务](#3-启动网关并配置-serve) · [获取网址](#4-获取电脑设备网址) · [下载应用](#5-下载和安装应用) · [连接设备](#6-连接设备并核对会话) · [排查问题](#连接不上时)

> [!IMPORTANT]
> 网关只供个人 Tailscale 私网使用，没有额外的登录密码或配对码。获准访问电脑 TCP 443 的设备可以操作文件和终端。配置 Serve 前先核对访问范围，保持 Funnel 关闭。不要把登录链接、私网网址或设备信息发到公开页面。

## 1. 在 Linux 电脑上准备网关

在平时运行开发工具的 Linux 用户下操作。准备 Git、curl 和 Python 3，建议使用发行版的 Python 3.12 或更新版本。先在原客户端确认能找到要接续的项目和会话。基础网关使用 Python 标准库，其他接入的依赖见[部署手册](tailscale.md)。

```sh
git clone https://github.com/Joyakuku/Code-Assitant.git
cd Code-Assitant
python3 --version
pwd
```

记下 `pwd` 输出的仓库目录，稍后第二个终端也要进入这里。已有仓库可直接进入原目录。如果电脑上已有服务，先核对运行中的任务和转发目标，避免重复启动或覆盖已有配置。

## 2. 注册 Tailscale 并添加电脑

1. 在浏览器打开 [Tailscale 注册页](https://login.tailscale.com/start)，选择登录方式，按提示创建个人私网（tailnet）。已有账号就登录原来的私网。手机稍后也要选这个私网。
2. 按 [Linux 官方安装指南](https://tailscale.com/docs/install/linux)安装系统 Tailscale。若使用官方安装脚本，可先下载并查看内容，确认后再运行。

   ```sh
   mkdir -p .tmp
   curl -fsSL https://tailscale.com/install.sh -o .tmp/tailscale-install.sh
   less .tmp/tailscale-install.sh
   ```

   按 `q` 退出查看。确认脚本后执行以下命令，已安装的电脑跳过第一行，已登录正确私网的电脑也可跳过第二行。

   ```sh
   sh .tmp/tailscale-install.sh
   sudo tailscale up
   ```

3. 打开 `tailscale up` 给出的临时登录链接，确认添加这台电脑。登录后运行 `tailscale status`，并在 [Machines 设备页](https://login.tailscale.com/admin/machines)找到它，确认在线。若显示 **Needs approval**，请私网管理员核对设备后批准。
4. 打开 [DNS 设置](https://login.tailscale.com/admin/dns)，确认 **MagicDNS** 已开启，在 **HTTPS Certificates** 下启用 HTTPS。签发证书会将完整设备域名写入公开证书透明度日志，取名时避免包含敏感信息。参见[官方 HTTPS 说明](https://tailscale.com/docs/how-to/set-up-https-certificates)。
5. 在 [Access controls](https://login.tailscale.com/admin/acls) 核对谁能访问这台电脑的 TCP 443。多人共用私网时，先限制到可信用户和设备，再继续。只用 Code Assitant 原生应用时，手机和平板无需另装系统 Tailscale。

## 3. 启动网关并配置 Serve

**终端一** 留在仓库根目录，启动网关并保持运行。

```sh
python3 -B run.py --port 8787
```

看到类似 `Code Assitant Serve https://workpc.example.ts.net` 的输出，说明网关已启动。还需要配置 Serve 才能从其他设备访问。

**终端二** 用 `cd` 进入第 1 步记下的目录，先检查网关和现有转发。

```sh
curl --fail http://127.0.0.1:8787/api/health
tailscale serve status
tailscale serve --help
```

健康检查应返回含 `instanceId` 的 JSON。确认帮助里有 `unix:` 目标，且 HTTPS 443 根路径空闲。如果已经指向当前仓库的 `.local/serve.sock`，直接进入第 4 步。如果指向其他服务，先核对用途，避免覆盖。

```sh
sudo tailscale serve --bg --https=443 "unix:$PWD/.local/serve.sock"
tailscale serve status
```

首次启用时若终端提示访问设置页，按提示完成授权后再检查状态。Serve 通过 Unix 套接字接入网关。`8787` 只接受本机健康检查，不能作为转发目标。`--bg` 只让 Serve 在后台运行，关闭终端一会中断前台网关。长期运行见[开机自启](tailscale.md#linux-开机自启)。

## 4. 获取电脑设备网址

在网关电脑运行 `tailscale serve status`。找到指向本仓库 `.local/serve.sock` 的那一组。以下用虚构名称演示。

```text
https://workpc.example.ts.net (tailnet only)
|-- / proxy unix:/home/user/Code-Assitant/.local/serve.sock
```

**只复制第一行从 `https://` 到 `.ts.net` 的部分**，本例为 `https://workpc.example.ts.net`。它应与终端一打印的地址一致。换成你电脑的实际网址，保留完整域名。

- `login.tailscale.com` 的链接只用于登录授权。Tailscale 管理页、设备 IP、局域网地址和电脑短名称都不能填进应用。
- 不要带上 `(tailnet only)`、`:8787`、`/api/health`、聊天路径或查询参数。找不到这两行时，回到第 3 步核对转发。

## 5. 下载和安装应用

打开 [GitHub 最新版本](https://github.com/Joyakuku/Code-Assitant/releases/latest)，在 **Assets** 中按设备选择。下表的下载链接随最新正式版更新。GitHub 自动生成的 **Source code** 是源码压缩包。

| 设备 | 下载与安装 |
| --- | --- |
| Android 8.0 及以上，ARM64 或 x86_64 | [下载已签名 APK](https://github.com/Joyakuku/Code-Assitant/releases/latest/download/Code-Assitant-Android.apk)。在手机上打开下载的 APK，核对来源后按系统提示安装。若临时允许浏览器或文件管理器安装应用，完成后可关闭该权限。 |
| HarmonyOS ARM64，兼容 API 21 | [下载未签名 HAP](https://github.com/Joyakuku/Code-Assitant/releases/latest/download/Code-Assitant-HarmonyOS-arm64-unsigned.hap)。需在电脑上用自己的证书和适用于目标设备的描述文件[签名并安装](../mobile/harmony/INSTALL.md)。未签名文件不能直接点开安装。 |
| 浏览器 | 无需安装 Code Assitant。在支持的设备上[下载 Tailscale](https://tailscale.com/download)，登录同一私网并连接。已接入私网的设备可以直接打开电脑网址。 |

如需校验，请将安装包和同一版本的 [SHA256SUMS](https://github.com/Joyakuku/Code-Assitant/releases/latest/download/SHA256SUMS) 保存到同一目录，在 Linux 上运行 `sha256sum --check --ignore-missing SHA256SUMS`，确认所下载的文件显示 `OK`。鸿蒙请在自行签名前校验。

## 6. 连接设备并核对会话

| 使用方式 | 首次连接 |
| --- | --- |
| Android | 打开 Code Assitant，在「电脑的 Serve 地址」粘贴第 4 步的网址，点「连接电脑」。应用会打开浏览器。 |
| HarmonyOS | 点「连接电脑」，在「电脑的私网 HTTPS 地址」粘贴网址，点「连接」→「在浏览器中授权」。已有电脑时可从「切换电脑」→「添加电脑」进入。 |
| 浏览器 | 在已联网且获准访问的设备上直接打开第 4 步的网址，跳过下面的应用授权。 |

**原生应用首次授权**时，在浏览器登录电脑所在的 Tailscale 私网，核对账号、私网和本次新增的设备，再确认连接。Android 与鸿蒙会各自注册一个节点，默认名分别为 `android-bridge` 和 `harmony-bridge`，重名时可能带后缀。如果启用了设备审批，请管理员在 [Machines](https://login.tailscale.com/admin/machines) 核对并批准刚才的节点。即使手机系统已登录 Tailscale，应用仍需单独授权。

授权后主动切回 Code Assitant，保持应用在前台。进入工作台后，打开会话栏，找到电脑上的项目，打开一条已有会话，刷新并核对最新回复。只读查看不会启动执行器。核对来源和账号后再发送或审批。后续可直接选择已保存的电脑。

## 连接不上时

| 现象 | 下一步 |
| --- | --- |
| 启动时报 MagicDNS 错误或 Serve 不认识 `unix:` | 确认电脑已登录、DNS 设置已生效，按 Linux 安装指南更新系统 Tailscale。 |
| 健康检查成功，打开网址却失败 | 检查终端一是否还在运行、电脑是否休眠，以及 Serve 根路径是否指向同一仓库。保留证书校验，保持 Funnel 关闭。 |
| 浏览器能打开，应用找不到电脑 | 检查授权时选中的私网和应用自己的节点，确认它已获准访问电脑的 443 端口。授权超时后回应用重试。 |
| 应用能打开，手机浏览器打不开 | 内嵌节点仅供应用访问所选电脑。浏览器需要所在设备自己的私网连接。 |
| 能进工作台却找不到会话 | 核对运行网关的 Linux 用户、原客户端账号和项目目录，参见 [Codex CLI](codex-cli.md) 或 [DeepSeek Harness](deepseek-harness.md)。 |
| 更新时提示签名冲突 | 先保留原应用和未发内容，核对包名与签名。Android 本地调试包与公开 APK 使用不同签名。鸿蒙覆盖升级需沿用原签名。 |

需要撤销访问时，在 Tailscale 管理页移除对应节点或收紧访问策略。更多信息见[网关维护与连接排查](tailscale.md)及[文档中心](README.md)。
