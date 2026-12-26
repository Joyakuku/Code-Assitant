import 'package:flutter/material.dart';
import 'dialogs.dart';
import 'preferences.dart';
import 'release_controller.dart';
import 'release_package.dart';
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
  const ReleasePage(this.w, this.scope, {super.key, this.progressPage = false});
  final Workbench w;
  final String scope;
  final bool progressPage;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(progressPage ? '更新进度' : '版本更新')),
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
          final u = w.releases, r = u.latest, app = u.app, g = u.gateway;
          final ticket = w.connection;
          bool current() =>
              context.mounted &&
              ModalRoute.of(context)?.isCurrent == true &&
              w.connection == ticket &&
              w.connected &&
              w.scope == scope &&
              !w.recovering &&
              w.api.supportsReleases &&
              u.online;
          final enabled = !u.busy && u.online && app != null;
          final state = r == null ? null : u.step(r);
          final desktop = g == null ? null : u.step(g);
          return SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (app != null)
                  ListTile(
                    title: Text('当前版本 ${app.version}（${app.build}）'),
                    subtitle: Text(
                      app.official
                          ? '官方版 · 本机发行签名'
                          : app.channel == 'public'
                          ? '原公开发行签名'
                          : '本机签名 · 使用原密钥覆盖升级',
                    ),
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
                if (r != null && state != null) ...[
                  ListTile(
                    title: Text(switch (state) {
                      UpdateStep.current => '已是最新版本',
                      UpdateStep.incompatible => '更新不兼容',
                      UpdateStep.paused => '下载已暂停',
                      UpdateStep.interrupted => '下载中断',
                      UpdateStep.verifying => '下载结果待核对',
                      UpdateStep.preparing => '电脑正在下载更新',
                      UpdateStep.authorization => '需要电脑授权',
                      UpdateStep.signature => '签名待核对',
                      UpdateStep.installation => '请在系统安装器中确认',
                      UpdateStep.permission => '更新需要安装授权',
                      UpdateStep.downloaded => '已准备好安装包',
                      UpdateStep.available => '有新版本可用',
                    }, style: Theme.of(context).textTheme.titleMedium),
                    subtitle: Text(
                      '${r.version}（${r.build}）· ${sizeLabel(r.size)}${u.skipped ? ' · 已跳过提醒' : ''}',
                    ),
                  ),
                  if (!progressPage)
                    ExpansionTile(
                      title: const Text('更新日志'),
                      children: [
                        ListTile(
                          subtitle: SelectableText(
                            r.notes.isEmpty ? '暂无更新说明' : r.notes,
                          ),
                        ),
                      ],
                    ),
                  if (u.newer && r.local && !r.authorized)
                    ListTile(
                      subtitle: SelectableText(
                        '首次使用请在电脑命令行授权设备 ${r.device} 的原签名。',
                      ),
                    ),
                  if (!r.compatible)
                    const ListTile(
                      subtitle: Text('这台电脑的网关版本不支持本次更新，请在电脑上升级网关。'),
                    ),
                ],
                if (!progressPage || r == null && !u.installerPending)
                  ListTile(
                    title: const Text('检查更新'),
                    leading: const Icon(Icons.refresh_rounded),
                    onTap: enabled
                        ? () {
                            if (current()) u.check();
                          }
                        : null,
                  ),
                if (u.installerPending)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: FilledButton(
                      onPressed: enabled
                          ? () {
                              if (current()) u.reviewInstallation();
                            }
                          : null,
                      child: const Text('核对安装结果'),
                    ),
                  )
                else if (r != null && state != null && r.compatible && u.newer)
                  _UpdateAction(
                    u,
                    r,
                    state,
                    enabled: enabled,
                    current: () => current() && identical(u.latest, r),
                    progressPage: progressPage,
                  ),
                if (r != null && u.pendingSignature)
                  TextButton(
                    onPressed: !enabled
                        ? null
                        : () async {
                            if (await confirm(
                                  context,
                                  '已核对电脑上的签名结果？',
                                  '将清除本机的待核对标记。再次签名仍需重新确认。',
                                  '已核对',
                                ) &&
                                current() &&
                                identical(u.latest, r)) {
                              await u.retireSignature(r);
                            }
                          },
                    child: const Text('已在电脑核对，清除待核对标记'),
                  ),
                if (!progressPage) ...[
                  if (r != null &&
                      u.newer &&
                      r.compatible &&
                      !u.pendingSignature)
                    ListTile(
                      leading: const Icon(Icons.notifications_off_outlined),
                      title: Text(u.skipped ? '恢复此版本提醒' : '跳过当前版本'),
                      onTap: !enabled
                          ? null
                          : () {
                              if (current() && identical(u.latest, r)) {
                                u.preferences(skip: !u.skipped);
                              }
                            },
                    ),
                  ListTile(
                    leading: const Icon(Icons.downloading_outlined),
                    title: const Text('更新进度'),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => Navigator.push<void>(
                      context,
                      MaterialPageRoute(
                        builder: (_) =>
                            ReleasePage(w, scope, progressPage: true),
                      ),
                    ),
                  ),
                  ListTile(
                    leading: const Icon(Icons.desktop_windows_outlined),
                    title: const Text('检查网关更新'),
                    subtitle: Text(
                      u.gatewayVersion.isEmpty
                          ? '安装须在电脑命令行确认。'
                          : '当前版本 ${u.gatewayVersion} · 安装须在电脑命令行确认。',
                    ),
                    onTap: !enabled
                        ? null
                        : () {
                            if (current()) u.checkGateway();
                          },
                  ),
                ],
                if (g != null && desktop != null) ...[
                  ListTile(
                    title: Text(switch (desktop) {
                      UpdateStep.current => '网关已是最新版本',
                      UpdateStep.downloaded => '网关已下载，请在电脑上确认安装',
                      UpdateStep.paused => '电脑网关下载已暂停',
                      UpdateStep.verifying => '网关下载结果待核对',
                      UpdateStep.interrupted => '网关下载中断',
                      UpdateStep.preparing => '电脑正在下载网关',
                      _ => '网关 ${g.version} · ${sizeLabel(g.size)}',
                    }),
                    subtitle: Text(g.compatible ? g.notes : '当前协议不兼容，请在电脑上更新。'),
                  ),
                  if (u.gatewayNewer && g.compatible && !g.ready)
                    _UpdateAction(
                      u,
                      g,
                      desktop,
                      enabled: enabled,
                      current: () => current() && identical(u.gateway, g),
                      progressPage: progressPage,
                    ),
                ],
                if (!progressPage) ...[
                  SwitchListTile(
                    title: const Text('自动检查'),
                    subtitle: const Text('通过所选电脑检查新版本。'),
                    value: u.automatic,
                    onChanged: enabled
                        ? (v) {
                            if (current()) u.preferences(check: v);
                          }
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
                        ? (v) {
                            if (current()) u.preferences(download: v);
                          }
                        : null,
                  ),
                ],
              ],
            ),
          );
        },
      ),
    ),
  );
}

class _UpdateAction extends StatelessWidget {
  const _UpdateAction(
    this.u,
    this.r,
    this.state, {
    required this.enabled,
    required this.current,
    required this.progressPage,
  });
  final ReleaseController u;
  final Release r;
  final UpdateStep state;
  final bool enabled, progressPage;
  final bool Function() current;

  @override
  Widget build(BuildContext context) {
    final desktop = r.platform == 'gateway';
    final checking = switch (state) {
      UpdateStep.authorization ||
      UpdateStep.signature ||
      UpdateStep.verifying ||
      UpdateStep.preparing => true,
      _ => false,
    };
    final label = switch (state) {
      UpdateStep.verifying || UpdateStep.preparing => '核对下载结果',
      UpdateStep.authorization => '核对授权结果',
      UpdateStep.signature => '核对上次签名',
      UpdateStep.paused when !desktop => '继续下载',
      UpdateStep.interrupted when !desktop => '重新下载',
      UpdateStep.downloaded => '安装更新',
      _ =>
        desktop
            ? '下载网关到电脑'
            : progressPage
            ? '下载更新'
            : '下载到电脑',
    };
    Future<void> run() async {
      if (!current() || u.busy || u.step(r) != state) return;
      if (checking) return u.review(r);
      if (desktop) return u.downloadGateway();
      if (!u.downloaded) return u.download();
      if (await confirm(
            context,
            '安装 ${r.version}（${r.build}）？',
            '${r.local && r.state != 'installed' ? '电脑会使用原密钥签名，并通过私网传回安装包。' : ''}安装会关闭应用，请先保存输入并完成当前操作。',
            '继续安装',
          ) &&
          current()) {
        await u.install(r, current);
      }
    }

    final available =
        enabled && (state != UpdateStep.signature || u.canReviewSignature);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (progressPage)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: FilledButton(
              onPressed: available ? run : null,
              child: Text(label),
            ),
          )
        else
          ListTile(
            title: Text(label),
            leading: Icon(
              checking ? Icons.refresh_rounded : Icons.download_outlined,
            ),
            enabled: available,
            onTap: available ? run : null,
          ),
        if (progressPage && !desktop && state == UpdateStep.paused)
          TextButton(
            onPressed: enabled
                ? () {
                    if (current()) u.cancelPaused(r);
                  }
                : null,
            child: const Text('取消下载'),
          ),
      ],
    );
  }
}
