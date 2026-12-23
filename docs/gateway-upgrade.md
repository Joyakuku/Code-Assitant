# 在电脑上更新私网网关

先按[版本与下载表](downloads.md)辨认安装渠道。Windows 桌面版从[便携应用](windows-app.md#更新电脑网关)操作，Linux 和 Windows 原生版本按对应平台清单判断。主线 v0.13.3 的兼容源码批次号不代表原生网关需要升级。

以下步骤适用于使用 `manage.py` 的部署。迁移、安装和回退在电脑的交互命令行确认。移动端可以查询和下载。每台电脑独立从 GitHub 获取清单并验签，安装时使用本机已校验的网关包。应用的本机签名授权另由 `manage.py devices` 管理，详见[发布与升级](mobile-release.md)。

使用启动网关的普通用户和 Python 环境。先确认系统 Tailscale 已联网、HTTPS 根地址和目标正确，Funnel 关闭。清单验签需要 Python 的 `cryptography` 或 OpenSSL 3。命令示例在含 `manage.py` 的目录运行，Windows 将 `python3` 换成 `py -3`。

双端移动程序继续读取兼容渠道。电脑端的独立平台包、可选托盘、启动与解除方式见[维护电脑网关](gateway-hosts.md)。未完成首次原生接入时，仅能读取历史并不能证明电脑控制通道可用。

## 一次性迁移

先核对[进程、任务和 Serve](tailscale.md#前台维护)。保留原源码和启动参数，备份私有数据。所有命令使用原来的 `--config` 路径。默认是运行目录的 `.local/config.json`，即使文件不存在也由其父目录定位原身份和数据。不要提供一个新的空目录。

**使用中的版本已经有管理命令。** 先查看状态，再检查更新。下例假设网关正在前台运行，并使用默认配置目录。

```sh
python3 -B manage.py status
python3 -B manage.py check
python3 -B manage.py preflight
python3 -B manage.py migrate
```

**旧版本没有管理命令。** 将本项目正式发行的新版源码解压到另一个目录，使用该目录里的管理工具。先按[旧版维护流程](tailscale.md#前台维护)核对任务、上传、终端及待确认写入。只有确认空闲后才停止旧进程。旧版无法在停机瞬间阻止并发请求，期间请勿继续操作客户端。新工具不会代替用户停止这类旧实例。

```sh
python3 -B manage.py --config /old/project/.local/config.json --from-stopped /old/project preflight --port 8787
python3 -B manage.py --config /old/project/.local/config.json --from-stopped /old/project migrate --port 8787
```

将示例路径替换成原配置和原源码目录。自定义 `--codex-home`、`--codex-bin`、`--ipc-path`、`--origin` 或 Windows `--serve-port` 时在操作名之后填入原参数，文件路径使用绝对路径。仍有进程记录、端口被占用或找不到原身份时取消，逐项查清后再继续。

| 环境 | 迁移前及迁移时 |
| --- | --- |
| Linux 用户服务 | 在操作名前加 `--service bridge-private.service` 或实际单元名。运行中的新版会核对 MainPID。旧版停机迁移还要核对 WorkingDirectory，使用套接字激活时先按维护流程停止旧服务和对应套接字。管理工具只为已存在的用户服务新增专用覆盖文件，不开启自启。 |
| Linux 与 macOS 前台 | 保留原 Serve 的 Unix 套接字转发。切换完成后，网关由命令行在独立进程运行。 |
| Windows | 先在前台 Serve 窗口按 Ctrl+C，再运行预检或切换。工具要求转发已暂停，避免旧端口释放后被接管。新进程核验成功后会在独立窗口重新启动前台 Serve。请保留窗口并核对实际转发。 |

确认目录、实例、目标版本和 SHA-256 后，手动输入完整目标版本号。若任务、审批、待核对写入、传输或连接状态变化，切换会取消。任务覆盖不完整时先处理未连接的接入。不会预约后台重启。此前台命令不会替换源码工作树。

## 迁移后

稳定启动器位于原配置目录下的 `managed/launch.py`。前台部署以后从这里启动。Linux 用户服务继续使用原单元。启动器与 `--manage` 都会核对所选版本文件，不需要切换源码目录。以下路径以默认配置目录为例。

```sh
# 仅在网关已经停止时启动
python3 -B .local/managed/launch.py

# 在另一个终端查看、下载、确认升级
python3 -B .local/managed/launch.py --manage status
python3 -B .local/managed/launch.py --manage check
python3 -B .local/managed/launch.py --manage download
python3 -B .local/managed/launch.py --manage install
```

每次替换前再次验证。新网关试运行时限制私网业务，核对本机控制记录、健康端口、运行目录、原网关身份、参数和来源。Linux 与 macOS 核对 Serve 规则，Windows 先核对转发仍处于暂停状态。完成后用 `tailscale serve status` 核对转发，并从已授权移动端确认只读工作台和原会话恢复。不要用健康端口代替私网验证。

## 回退与中断

- 新版启动或核验失败时，管理工具尝试恢复已验收的旧版并复查。首次迁移失败则恢复原启动方式，原本停机的旧版保持停机。未能确认进程归属时保留现场，不按 PID 强杀进程。
- 升级成功后需要回退时，运行 `python3 -B .local/managed/launch.py --manage rollback`，按提示确认。只能选择本机记录的上一份已验收网关，首次迁移后还没有这样的版本。
- 命令被打断时，从最初解压的管理工具目录执行 `python3 -B manage.py --config /old/project/.local/config.json status`。若提示切换未完成，核对真实进程和任务后使用相同参数运行 `recover`。恢复过程核对试运行身份，若只丢失了激活回执，核实后完成激活。勿重复安装或删除管理记录。
- 版本文件位于 `managed/versions/`，运行参数和切换记录位于 `managed/state.json`。请勿在版本目录安装依赖、编辑文件或写入缓存。排查前台进程可在本机查看 `managed/startup.log`，服务部署查看本机用户服务日志。避免公开记录和日志中的本机信息。
