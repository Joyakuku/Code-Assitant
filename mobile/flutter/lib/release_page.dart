import 'package:flutter/material.dart';
import 'dialogs.dart';
import 'preferences.dart';
import 'release_controller.dart';
import 'workbench.dart';

/// Only the icon repaints. A version announcement cannot reflow the timeline,
/// move the composer, or replace task notifications.
class ReleaseBadge extends StatelessWidget {
  const ReleaseBadge(this.updates, this.icon, {super.key});
  final ReleaseController updates;
  final IconData icon;
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: updates,
    builder: (context, child) => Badge(
      isLabelVisible: updates.notifyUpdate,
      child: Icon(icon, semanticLabel: updates.notifyUpdate ? '有新版本' : null),
    ),
  );
}

class ReleaseTile extends StatelessWidget {
  const ReleaseTile(this.w, {super.key});
  final Workbench w;
  @override
  Widget build(BuildContext context) {
    final updates = w.releases;
    return ListenableBuilder(
      listenable: updates,
      builder: (context, child) => ListTile(
        leading: ReleaseBadge(updates, Icons.system_update_rounded),
        title: const Text('版本更新'),
        subtitle: Text(
          updates.notifyUpdate
              ? '发现新版本 ${updates.latest!.version}'
              : '检查更新和下载设置',
        ),
        trailing: const Icon(Icons.chevron_right),
        onTap: () {
          final scope = w.scope;
          Navigator.push(
            context,
            MaterialPageRoute<void>(builder: (_) => ReleasePage(w, scope)),
          );
        },
      ),
    );
  }
}

class ReleasePage extends StatelessWidget {
  const ReleasePage(this.w, this.scope, {super.key});
  final Workbench w;
  final String scope;
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('版本更新')),
    body: SafeArea(
      child: ListenableBuilder(
        listenable: Listenable.merge([w, w.releases]),
        builder: (context, child) {
          if (!w.connected || w.scope != scope || w.recovering) {
            return Center(
              child: Text(w.recovering ? '正在核对电脑…' : '电脑或账号已变化，请返回设置。'),
            );
          }
          if (!w.api.supportsReleases) {
            return const Center(
              child: Padding(
                padding: EdgeInsets.all(24),
                child: Text('这台电脑的网关尚不支持版本更新。请先在电脑上升级网关。'),
              ),
            );
          }
          final u = w.releases, r = u.latest, app = u.app;
          final enabled = !u.busy && u.online && app != null;
          final installing = r != null && u.downloaded && r.authorized;
          return ListView(
            padding: const EdgeInsets.symmetric(vertical: 8),
            children: [
              if (app != null)
                ListTile(
                  title: Text('当前版本 ${app.version}（${app.build}）'),
                  subtitle: Text(
                    app.channel == 'public' ? '公开发行签名' : '本机签名 · 使用原密钥覆盖升级',
                  ),
                ),
              SwitchListTile(
                title: const Text('自动检查'),
                subtitle: const Text('通过所选电脑检查新版本。'),
                value: u.automatic,
                onChanged: enabled
                    ? (value) => u.preferences(check: value)
                    : null,
              ),
              SwitchListTile(
                title: const Text('自动下载'),
                subtitle: Text(
                  app?.channel == 'local'
                      ? '电脑预先下载，确认安装后签名并传到手机。'
                      : '通过私网下载到这台设备，安装仍需确认。',
                ),
                value: u.autoDownload,
                onChanged: enabled
                    ? (value) => u.preferences(download: value)
                    : null,
              ),
              ListTile(
                title: const Text('检查更新'),
                leading: const Icon(Icons.refresh_rounded),
                onTap: enabled ? () => u.check() : null,
              ),
              if (u.busy) ...[
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: LinearProgressIndicator(
                    value: u.progress,
                    semanticsLabel: '更新进度',
                  ),
                ),
                ListTile(
                  title: Text(
                    u.checking
                        ? '正在检查更新…'
                        : u.message.isEmpty
                        ? '正在核对安装条件…'
                        : u.message,
                  ),
                  trailing: u.progress == null
                      ? null
                      : Text('${(100 * u.progress!).floor()}%'),
                ),
                if (u.transferring)
                  TextButton(onPressed: u.cancel, child: const Text('暂停下载')),
              ] else if (u.failure.isNotEmpty || u.message.isNotEmpty)
                ListTile(
                  leading: Icon(
                    u.failure.isEmpty
                        ? Icons.info_outline
                        : Icons.error_outline,
                  ),
                  title: Text(u.failure.isNotEmpty ? u.failure : u.message),
                ),
              if (r != null) ...[
                const Divider(),
                ListTile(
                  title: Text(
                    '${u.newer ? '新版本' : '发行版本'} ${r.version}（${r.build}）',
                  ),
                  subtitle: Text(
                    '${sizeLabel(r.size)}${u.skipped ? ' · 已跳过提醒' : ''}',
                  ),
                ),
                if (u.newer && r.local && !r.authorized)
                  ListTile(
                    title: const Text('需要电脑授权'),
                    subtitle: SelectableText(
                      '首次使用请在电脑命令行授权设备 ${r.device} 的原签名。',
                    ),
                  ),
                if (u.pendingSignature)
                  TextButton(
                    onPressed: enabled
                        ? () async {
                            if (await confirm(
                                  context,
                                  '已核对电脑上的签名结果？',
                                  '将清除本机的待核对标记。再次签名仍需重新确认。',
                                  '已核对',
                                ) &&
                                context.mounted &&
                                w.connected &&
                                w.scope == scope) {
                              await u.retireSignature(r);
                            }
                          }
                        : null,
                    child: const Text('核对上次签名'),
                  ),
                if (u.newer && r.compatible && !u.pendingSignature) ...[
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: FilledButton(
                      onPressed: !enabled || u.downloaded && !installing
                          ? null
                          : () async {
                              if (!u.downloaded) {
                                await u.download();
                                return;
                              }
                              final allowed = await confirm(
                                context,
                                '安装 ${r.version}（${r.build}）？',
                                '${r.local ? '电脑会使用原密钥签名，并通过私网传回安装包。' : ''}安装会关闭应用，请先保存输入并完成当前操作。',
                                '继续安装',
                              );
                              bool visible() =>
                                  context.mounted &&
                                  ModalRoute.of(context)?.isCurrent == true &&
                                  w.connected &&
                                  w.scope == scope;
                              if (allowed && visible()) {
                                await u.install(r, visible);
                              }
                            },
                      child: Text(u.downloaded ? '安装更新' : '下载更新'),
                    ),
                  ),
                  TextButton(
                    onPressed: enabled
                        ? () => u.preferences(skip: !u.skipped)
                        : null,
                    child: Text(u.skipped ? '恢复此版本提醒' : '跳过当前版本'),
                  ),
                ],
                ListTile(
                  title: const Text('更新日志'),
                  subtitle: SelectableText(
                    r.notes.isEmpty ? '暂无更新说明' : r.notes,
                  ),
                ),
              ],
              const Divider(),
              ListTile(
                title: const Text('电脑网关'),
                subtitle: Text(
                  u.gatewayVersion.isEmpty
                      ? '安装须在电脑命令行确认。'
                      : '当前版本 ${u.gatewayVersion} · 安装须在电脑命令行确认。',
                ),
              ),
              TextButton(
                onPressed: enabled ? u.checkGateway : null,
                child: const Text('检查网关更新'),
              ),
              if (u.gateway case final g?) ...[
                ListTile(
                  title: Text(
                    !u.gatewayNewer
                        ? '网关已是最新版本'
                        : g.ready
                        ? '网关已下载，请在电脑上确认安装'
                        : '网关 ${g.version} · ${sizeLabel(g.size)}',
                  ),
                  subtitle: Text(g.compatible ? g.notes : '当前协议不兼容，请在电脑上更新。'),
                ),
                if (u.gatewayNewer && g.compatible && !g.ready)
                  TextButton(
                    onPressed: enabled ? u.downloadGateway : null,
                    child: const Text('下载网关到电脑'),
                  ),
              ],
            ],
          );
        },
      ),
    ),
  );
}
