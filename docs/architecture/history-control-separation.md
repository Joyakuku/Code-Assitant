# 历史展示与实时控制

本页说明网关读取与执行的权限边界。鸿蒙本机预览与在线阅读的衔接另见[阅读连续性](../../.agents/notes/implemented/architecture/2026-12-15-harmony-reading-continuity.md)。

## 移动端区间复核

[会话同步](../../bridge/features/sessions/sync.py)在 `recent` 与 `range` 上返回同一投影算法生成的 `sourceVersion`。这是读取时的来源标记，不能充当会话身份、行版本、文件凭据或写入许可。命令输出与控制状态都可能改变它。当前用户在读旧段时，按需核对原定位项，重用仍然有效的正文。

原协议请求参数不变。先核对当前账号、会话绑定、主侧关系和读取代次，再检查来源版本与区间端点。完整区间才允许采信对应行的改写。删除需要明确的 `deleted`，端点丢失时网关只有在原生历史完整时才出具缺失证明。未升级的网关可能没有该版本字段，移动端保留可展示的旧段，继续通过原分页和资源核验路径补读。旧客户端可忽略附加字段。无新增订阅、长期日志或写入路径。参见[协议取舍](mobile-timeline-plan.md#5-网关怎样提供足够的证据)。

## 行为与权限边界

进入会话后，缓存和最近历史先显示；更早内容由用户翻页时读取。历史读取不以
Desktop 完整快照到达为前提。原 owner 仍负责发送、停止、审批及实时补丁。
历史没有控制权限，过期的请求和历史 turn 状态不能作为当前操作依据。

```mermaid
flowchart LR
  UI[Web / 手机] --> H[缓存与分页历史]
  H --> S[只读持久化记录 / 客户端历史接口]
  UI --> C[原实时控制连接]
  C --> O[原 Desktop owner / 原 CLI runtime]
```

- `LiveSession.history_state` 保存历史，`state` 保留原实时快照和 revision 补丁基底。
- 后台读取缓存与连接 owner 分离；快速历史优先，慢历史最多使 owner 起步延迟 100 ms。
- 首次展示只转换当前窗口中的消息正文；向前翻页扩大窗口。工具调用与结果跨页时保持关联，
  携带的旧调用不会使后续实时更新自动扩大到整段历史。
- 缓存不提供待审批请求。控制请求仍即时核验原 runtime，不进入只读请求合并或重试队列。
- 断开后，文件与图片的展示、授权使用同一份当前历史证据；认证、设备绑定、路径边界不变。
- Claude/DSH 旧页只合并消息和文件引用，不覆盖当前状态、权限、审批、模型或草稿。
  切换会话、账号或接入后，迟到的分页响应作废。

## 各接入的历史来源

| 接入 | 读取方式 | 保留的限制 |
| --- | --- | --- |
| Codex Desktop | 可兼容的 `thread_history_1.sqlite` 只读索引，按条目窗口查询；否则读取当前 rollout 尾部的完整 turn | 内部索引结构、进度与当前文件不匹配，或工具结果缺少对应调用时回退；这不是原 Desktop IPC 分页 RPC |
| Codex CLI | 复用同一持久化历史读取和展示窗口；原 daemon 仍负责实时控制 | 不用历史缓存伪造 CLI 已连接；控制侧仍可能取得较大状态 |
| Claude Code Desktop | 能力支持时使用原 `getTranscriptTail/getTranscriptPage` | 旧连接脚本或 Cowork 沿用完整 transcript；需更新连接脚本后才有新能力 |
| Claude Code CLI | 本机及 SSH 的 JSONL 反向分页；游标限定会话、文件版本和记录边界 | 单页扫描上限 4 MiB；文件变化使旧游标失效，显式重新读取最近页 |
| DSH | 原生记录分页，固定 `throughSeq`、使用 `beforeSeq` 读取更早页 | 截断页不能从最后一个历史 turn 推断当前状态 |

CLI 的历史、元信息和控制状态并非完全相同。Claude CLI 冷读取及日志变化后仍需扫描元信息，
以保留 cwd、权限、模型和上下文语义；SSH 列表后台刷新仍会扫描日志。未宣称所有冷路径都已
固定成本。分散在不同页的任务工具记录可能缺少前页任务上下文；原始消息仍可向前翻阅。

## 分页验证

检查读取期间的文件变化、消息键与游标连续性、跨页工具结果、账号切换后的失效，以及只读路径不会恢复或切换执行器。可从 [Codex 历史与控制](../../tests/test_history_control_separation.py)、[Claude CLI 历史](../../tests/test_claude_cli_history.py)和[桌面分页](../../tests/test_desktop_paged_turn_state.py)开始。

## 移动端消息存档

Android/iOS 存档把回合日期与清理标记、消息预览、正文分块分开保存。最近页使用消息索引，过程展开使用回合区间索引，正文按消息版本与偏移读取；首屏不遍历整个会话或解码整回合。旧记录在后台逐回合转换，成功事务才清除旧 JSON。

前台网络请求与本地预览并行；原生缓存导入、状态查询和写入均不阻塞网络首屏。缓存只负责展示，控制权限仍来自当前原生 owner。具体表、迁移与回归边界见[消息级原生历史](https://github.com/Joyakuku/codex-mobile-bridge/blob/4419d1ad3a3d73db5b8526401a8e4d57dabb3ca6/.agents/notes/implemented/architecture/2026-11-23-message-level-native-history.md)。

原始rollout缺失时，Codex可从同一已授权home的原生消息索引读取保存历史；不等原执行器连接，不改变原生运行态。传输来源与不完整提示见[原生保存记录来源](https://github.com/Joyakuku/codex-mobile-bridge/blob/4419d1ad3a3d73db5b8526401a8e4d57dabb3ca6/.agents/notes/implemented/bug-fix/2026-11-24-retained-native-history-source.md)。
