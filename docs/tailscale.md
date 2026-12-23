# Windows、macOS 和 Linux 网关部署与维护

[选择网关包](downloads.md) · [Windows 自动转发](windows-app.md) · [Linux 托盘](gateway-hosts.md#打开托盘)

Windows 便携版会管理自己的临时转发。以下手动 Serve 配置适用于自行维护网关的部署。macOS 部分为源码环境说明。

首次部署请按[操作说明](getting-started.md)注册 Tailscale、启动网关、获取电脑网址并连接设备。已有部署可直接查看[开机自启](#linux-开机自启)、[更新与重启](#更新工作台与重启网关)或[连接排查](#连接恢复与排查)。

## 私有访问

建议使用 Python 3.13、Git 和已登录的系统 Tailscale。Linux 的 ZCode 还需 Python 支持 posix_spawn setsid。先设置 MagicDNS 与 HTTPS。网关基础入口使用 Python 标准库。使用 SSH 和系统钥匙串时，在所选 Python 环境安装 [可选依赖](../requirements-optional.txt)。部分客户端连接器还需要 Node.js。Linux 下 Claude Desktop 自动连接不可用，可按接入能力选择 CLI。

从旧仓库迁移时不要直接覆盖工作目录。先核对当前任务、监听进程和 Serve 规则，备份本机数据并安排维护窗口。在相同端口或套接字上不得同时启动两个实例。新仓库不含旧配置、签名和账号。

网关复用已登录的系统 Tailscale 和 Serve，无需额外电脑节点。关闭 Funnel。能被 Tailscale 策略放行到这台电脑 HTTPS 443 的设备都可以控制工作台，包括文件与终端。共享私网须先收紧授权范围。撤销访问请移除节点或调整策略。

按[前台启动与 Serve 配置](getting-started.md#3-启动网关并配置-serve)选择本机对应的方式。网关始终使用开发工具所在的普通用户。端口 8787 仅供本机健康检查，手机只填写 Serve 的 HTTPS 根网址。

| 系统 | Serve 转发目标 | 网关如何识别来源 |
| --- | --- | --- |
| Windows | `http://127.0.0.1:8788`，可用 `--serve-port` 同步调整 | 核对 TCP 连接的客户端进程与系统服务受保护管道的服务端进程 |
| macOS | `unix:仓库绝对路径/.local/serve.sock` | 需要开源版 tailscaled，核对 root 身份和 `/var/run/tailscaled.socket` 的进程 |
| Linux | `unix:仓库绝对路径/.local/serve.sock` | 核对 root 身份和 `/run/tailscale/tailscaled.sock` 的进程 |

三者都在读取 HTTP 前核验代理，拒绝 Funnel、非私网地址和错误来源。会话 Cookie 绑定私网来源，写操作继续校验 Origin 和 CSRF。旧网关的账号登录和扫码接口已停用，各业务客户端仍按原账号和会话归属核验。保留本机历史数据，不要上传 `.local/`。

## 前台维护

[Windows 自动转发便携版](windows-app.md)由网关进程维护临时 Serve，停机请选择“停止网关并退出”。以下 Windows 手动流程适用于源码版。

Windows 使用前台 Serve，先启动网关再开转发。网关关闭后其端口可能由别的进程占用，因此不要保留后台转发。macOS 和 Linux 的 `--bg` 只保持 Serve 规则。切换版本前检查 `tailscale serve status`、健康检查中的实例标识和仓库内的 `.local/gateway.pid`，确认当前账号与工作目录。

在仓库根目录读取重启影响。Windows PowerShell 用 `py -3` 替换 `python3`。查询失败时先排查原因。

```sh
python3 -B -c "from pathlib import Path; from bridge.app.lifecycle import request_pairing; print(list(request_pairing(Path('.local').resolve(), {'action':'restart-impact'})))"
```

确认可以中断任务并再次核对实例后，Windows 先在 Serve 窗口按 Ctrl+C，再运行 `py -3 -B stop.py`。macOS 和 Linux 前台实例使用 `python3 -B stop.py`。自定义 `--config` 时，启停要使用同一路径，Unix 转发目标也要指向该配置目录。保留数据目录，确认进程已停，再更新源码并按[启动步骤](getting-started.md#3-启动网关并配置-serve)重新核验。

## Linux 开机自启

在用户服务目录创建 `~/.config/systemd/user/bridge-private.service`，替换项目绝对路径。Tailscale 由系统服务维护。Serve 的后台转发独立持久化。

    [Unit]
    Description=Bridge private gateway
    StartLimitIntervalSec=0
    [Service]
    WorkingDirectory=/absolute/path/to/Code-Assitant
    ExecStart=/usr/bin/python3 -B run.py --port 8787
    Restart=on-failure
    RestartSec=10
    UMask=0077
    [Install]
    WantedBy=default.target

启用服务并验证状态。

    systemctl --user daemon-reload
    systemctl --user enable --now bridge-private.service
    sudo loginctl enable-linger "$USER"
    systemctl --user is-active bridge-private.service
    curl --fail http://127.0.0.1:8787/api/health

### 可选的重启排队

需要缩短重启时新连接的中断窗口时，可让用户级 systemd 持有 Unix 监听套接字。在同一用户服务目录创建 `bridge-private.socket`。路径必须与网关实际配置目录和 Serve 目标一致。

    [Unit]
    Description=Bridge private listener
    [Socket]
    ListenStream=/absolute/path/to/Code-Assitant/.local/serve.sock
    SocketMode=0600
    DirectoryMode=0700
    Accept=no
    RemoveOnStop=yes
    [Install]
    WantedBy=sockets.target

在同名 `bridge-private.service` 的 `[Unit]` 内加入以下依赖。

    Requires=bridge-private.socket
    After=bridge-private.socket

仅在维护窗口迁移。先核对健康检查端口与套接字的占用进程、运行中的任务、配置目录权限和 Serve 转发目标。确认可中断后停止原服务，确保原监听已退出，再重新加载配置并启用 socket。不要让两个进程分别绑定同一路径。

    systemctl --user daemon-reload
    systemctl --user enable --now bridge-private.socket
    systemctl --user start bridge-private.service
    systemctl --user is-active bridge-private.socket bridge-private.service
    curl --fail http://127.0.0.1:8787/api/health

再从获准设备验证实际工作台。日常只重启 service，保留 socket。新连接可在队列和客户端超时范围内等待，已有连接仍需重建。仅停止 service 时新访问可再次启动它。完整停用要同时停止 socket 和 service，并按需禁用两者。回退到手动监听前还需移除上述依赖并重新加载配置。

## 更新工作台与重启网关

私网 HTTPS 地址用于应用连接，网关不再分发网页，根路径返回 404。用本机 /api/health 判断进程是否响应，再用移动端分别核对私网认证、会话身份和权限。升级网关前先从原浏览器工作台保存所需草稿和书签。

**重启会清除临时侧聊，结束网关托管的终端和当前应用串流。** 收起右栏只隐藏视图。重启前保存需要保留的内容，检查运行任务和未完成的写入。重启影响中的「应用串流」包括平板已确认、仍在打开窗口的操作。结束后需在平板重新选择应用。

前台运行的实例见[前台维护](#前台维护)。以下步骤适用于 Linux 用户级 systemd 服务。

1. 用 `systemctl --user show bridge-private.service -p MainPID -p WorkingDirectory` 核对进程与工作目录。检查本机健康检查端口、Unix 套接字和 `tailscale serve status` 的转发目标是否属于同一工程。
2. 在仓库根目录查询[重启影响](../bridge/app/service.py)。下列只读命令适用于默认数据目录，仅输出任务类别。查询失败时先排查原因。

   ```sh
   python3 -B - <<'PYTHON'
   from pathlib import Path
   from bridge.app.lifecycle import request_pairing
   impact = request_pairing(Path('.local').resolve(), {'action': 'restart-impact'})
   print(list(impact))
   PYTHON
   ```

3. 有受影响的任务时，先等待完成或确认哪些内容可以中断。执行前再次核对实例和影响范围。以下命令适用于用户级 systemd 服务，已启用的 socket 保持运行。

   ```sh
   systemctl --user restart bridge-private.service
   systemctl --user is-active bridge-private.service
   curl --fail http://127.0.0.1:8787/api/health
   tailscale serve status
   ```

4. 确认进程号与健康检查返回的实例标识已更新，Serve 仍转发到预期套接字，Funnel 仍关闭。随后在已授权设备重新加载工作台，核验新界面和最新消息。

## 连接恢复与排查

电脑概览提示核验过期时，先在「Tailscale 私网」点「重新核验」。若系统已退出登录，先在系统 Tailscale 登录原私网再核验。手机内嵌节点另行授权。刷新网关核验不会重新登记 Codex，也不会变更设备的更新签名权限。

若只是回到 Android 后短暂只读，先看[恢复与后台排查](getting-started.md#android-通知与后台排查)。本机预览已显示、私网已连接和原会话已允许发送是三个不同状态。

手机内嵌 tsnet 只连接所选电脑的 HTTPS 443。鸿蒙退后台时关闭代理和业务流，已就绪节点可随进程保留。回前台检查同一目标和路由，探测失败或进程被回收时重新建连。已核验的本机内容可继续阅读，写入要等在线身份和会话核验。发送、授权或停止时断线，请先查原会话与任务状态，避免重复提交。

| 现象 | 先检查什么 |
| --- | --- |
| 已保存的电脑显示未连接 | 先在电脑运行 `tailscale status`。若电脑离线，先恢复电脑的私网连接。上线后用 `tailscale serve status` 核对 HTTPS 根地址和转发目标，再回到应用重试原电脑。不要先删除设备、清空应用数据或卸载重装。 |
| 首次授权后仍连接不上 | 回到应用，确认手机节点已获批准，保存的地址与 Serve 显示的 HTTPS 根地址一致，设备策略允许访问该主机的 443 端口。 |
| 电脑健康检查正常，手机打不开 | 本机健康检查只覆盖网关进程。用 `tailscale serve status` 核对当前系统对应的转发目标，再检查电脑是否休眠、手机节点是否在线。 |
| 切网后列表可见，聊天不更新 | 缓存内容不能证明在线。保持应用在前台，检查是否能刷新列表并读到最新消息。若仅某个会话异常，再检查原桌面客户端或业务 SSH 目标。 |
| 同一设备有时快、有时慢 | 在手机实际访问时用电脑上的 `tailscale status` 查看对应节点，分别记录直连和 DERP 中继。节点离线或只有探测结果时，不能据此判断业务流量路径。 |

排查无需开启 Funnel、公开端口或关闭证书校验。分享诊断信息前请移除私网域名、设备地址、授权链接和聊天内容。具体超时与测试范围见[私网链路与验证记录](architecture/private-link.md)。
