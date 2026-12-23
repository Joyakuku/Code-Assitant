import 'dart:async';

import 'quota_page.dart';
import 'release_page.dart';
import 'ui_timing.dart';
import 'draft_usage.dart';
import 'offline.dart';
import 'application_status.dart';
import 'offline_page.dart';
import 'timing_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'dialogs.dart';
import 'delivery.dart';
import 'preferences.dart';
import 'background.dart';
import 'workbench.dart';

Future<void> notices(BuildContext context) async {
  final text = await rootBundle.loadString('THIRD_PARTY_NOTICES.md');
  if (context.mounted) {
    showLicensePage(
      context: context,
      applicationName: 'Code Assitant',
      applicationLegalese: text,
    );
  }
}

void settings(BuildContext context, Workbench w, {bool quota = false}) {
  w.timing.ui.start(Surface.settings);
  final ticket = w.connection;
  Navigator.push(
    context,
    MaterialPageRoute<void>(
      builder: (_) => SettingsPage(w, ticket, openQuota: quota),
    ),
  );
}

class StartupSwitch extends StatelessWidget {
  const StartupSwitch(this.w, {super.key});
  final Workbench w;
  @override
  Widget build(BuildContext context) => SwitchListTile(
    title: const Text('启动时连接上次的电脑'),
    subtitle: Text(
      w.startupIssue.isEmpty ? '仅在这台手机上生效。关闭后，打开应用可手动选择电脑。' : w.startupIssue,
    ),
    value: w.connectOnLaunch,
    onChanged: w.savingStartup ? null : w.setConnectOnLaunch,
  );
}

class _NetworkProbeTile extends StatefulWidget {
  const _NetworkProbeTile(this.w, {super.key});
  final Workbench w;
  @override
  State<_NetworkProbeTile> createState() => _NetworkProbeTileState();
}

class _NetworkProbeTileState extends State<_NetworkProbeTile> {
  late final probe = NetworkProbeController(widget.w);
  @override
  void dispose() {
    probe.dispose();
    super.dispose();
  }

  String milliseconds(double? value) =>
      value == null ? '—' : '${value.round()} ms';

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: probe,
    builder: (context, _) {
      final result = probe.result;
      const count = NetworkProbeResult.count;
      final theme = Theme.of(context);
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            OutlinedButton.icon(
              onPressed: probe.busy ? null : probe.start,
              icon: const Icon(Icons.speed_rounded),
              label: Text(
                probe.busy ? '测试中 · ${probe.completed}/$count' : '测试当前网络',
              ),
            ),
            const SizedBox(height: 6),
            Text(
              '测试手机到这台电脑的私网往返延迟，不代表 Wi-Fi 信号格数或带宽。',
              style: theme.textTheme.bodySmall,
            ),
            if (probe.busy)
              LinearProgressIndicator(
                value: probe.completed / count,
                semanticsLabel: '网络测试进度',
              ),
            if (result != null || probe.issue.isNotEmpty)
              Semantics(
                liveRegion: true,
                child: Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: result == null
                      ? Text(
                          probe.issue,
                          style: TextStyle(color: theme.colorScheme.error),
                        )
                      : Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              result.quality,
                              style: theme.textTheme.titleSmall,
                            ),
                            Wrap(
                              spacing: 16,
                              runSpacing: 4,
                              children: [
                                Text('平均延迟 ${milliseconds(result.average)}'),
                                Text('波动 ${milliseconds(result.variation)}'),
                                Text('成功 ${result.successes}/$count'),
                              ],
                            ),
                          ],
                        ),
                ),
              ),
          ],
        ),
      );
    },
  );
}

enum Section {
  general('通用', Icons.tune_rounded),
  appearance('外观', Icons.palette_outlined),
  computers('电脑与连接', Icons.computer_rounded),
  apps('应用管理', Icons.apps_rounded),
  notifications('通知', Icons.notifications_outlined),
  storage('数据与存储', Icons.storage_rounded),
  quota('服务商额度', Icons.donut_large_rounded),
  about('关于', Icons.info_outline);

  const Section(this.label, this.icon);
  final String label;
  final IconData icon;
}

class SettingsPage extends StatefulWidget {
  const SettingsPage(this.w, this.ticket, {super.key, this.openQuota = false});
  final bool openQuota;
  final Workbench w;
  final int ticket;
  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  Workbench get w => widget.w;
  late int connectionTicket = widget.ticket;
  late final String originalScope;
  bool returning = false;
  bool get valid =>
      connectionTicket == w.connection && w.connected && !w.recovering;
  @override
  void initState() {
    super.initState();
    originalScope = w.scope;
    w.addListener(resumeSettings);
    if (widget.openQuota) section = Section.quota;
  }

  void resumeSettings() {
    if (w.suspended && !returning) {
      returning = true;
      revision++;
      deliveryRevision++;
    } else if (returning && w.connected && !w.recovering) {
      returning = false;
      if (w.scope != originalScope) return;
      connectionTicket = w.connection;
      reading = checkingArchive = checkingDrafts = deliveryBusy = false;
    } else if (!w.connected && !w.recovering) {
      returning = false;
    }
  }

  @override
  void dispose() {
    w.removeListener(resumeSettings);
    super.dispose();
  }

  Section? section;
  TransferUsage? totals;
  ArchiveUsage? archive;
  DraftUsage? drafts;
  bool reading = false, checkingArchive = false, checkingDrafts = false;
  bool get checking => reading || checkingArchive || checkingDrafts;
  void clearUsage() {
    revision++;
    archive = null;
    drafts = null;
    totals = null;
    usageIssue = '';
    reading = checkingArchive = checkingDrafts = false;
  }

  int revision = 0;
  String usageIssue = '';
  DeliverySettings? delivery;
  Future<void> screenAction(
    Future<void> Function() call, {
    bool cleared = false,
  }) async {
    try {
      await call();
      if (!cleared) return;
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('启动预览设置未确认，请重试')));
      }
      return;
    }
    if (mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('已清除启动预览')));
    }
  }

  bool alertBusy = false;
  String alertIssue = '';
  Future<void> changeAlerts(bool value) async {
    setState(() {
      alertBusy = true;
      alertIssue = '';
    });
    try {
      await w.toggleAlerts(connectionTicket, value);
    } catch (e) {
      if (mounted && valid) {
        alertIssue = e is StateError ? e.message : '请重新核对本机通知设置';
      }
    } finally {
      if (mounted) setState(() => alertBusy = false);
    }
  }

  List<ApplicationStatus>? apps;
  int appsRevision = 0;
  bool appsBusy = false;
  String appsIssue = '';
  Future<void> loadApps() async {
    if (!valid || appsBusy || section != Section.apps || w.savingPreferences) {
      return;
    }
    final token = ++appsRevision;
    bool visible() =>
        mounted && valid && section == Section.apps && token == appsRevision;
    setState(() {
      appsBusy = true;
      appsIssue = '';
      apps = null;
    });
    try {
      final next = await ApplicationStatus.read(w, connectionTicket, visible);
      if (visible()) setState(() => apps = next);
    } catch (e) {
      if (visible()) {
        setState(
          () => appsIssue = e is StateError ? e.message : '暂时无法读取接入状态，请刷新',
        );
      }
    } finally {
      if (visible()) setState(() => appsBusy = false);
    }
  }

  void selectSection(Section? next) {
    if (section == next) return;
    setState(() {
      clearUsage();
      section = next;
      appsRevision++;
      appsBusy = false;
      apps = null;
      appsIssue = '';
    });
    if (next == Section.apps) loadApps();
    if (next == Section.storage) refresh();
    if (next == Section.notifications) loadDelivery();
  }

  bool deliveryBusy = false;
  int deliveryRevision = 0;
  String deliveryIssue = '', deliveryChanging = '';
  bool? deliveryTarget;

  Future<void> loadDelivery({String? key, bool? enabled}) async {
    if (!valid || deliveryBusy) return;
    final previous = delivery;
    if (key != null &&
        (previous == null ||
            enabled == null ||
            previous.state(key) != !enabled)) {
      return;
    }
    final token = ++deliveryRevision;
    setState(() {
      deliveryBusy = true;
      deliveryIssue = '';
      deliveryChanging = key ?? '';
      deliveryTarget = enabled;
      if (key == null) delivery = null;
    });
    try {
      final next = key == null
          ? await w.deliverySettings(connectionTicket)
          : await w.projectMutation(
              () => w.deliverySettings(
                connectionTicket,
                previous: previous,
                id: key,
                enabled: enabled,
              ),
            );
      if (!mounted || !valid || token != deliveryRevision) return;
      setState(() {
        delivery = next;
        deliveryIssue = '';
      });
    } catch (error) {
      if (!mounted || !valid || token != deliveryRevision) return;
      final message = error is StateError ? error.message : '$error';
      setState(() {
        delivery = null;
        deliveryIssue =
            key != null &&
                !message.contains('通知设置已变化') &&
                !message.contains('保存结果待核对')
            ? '保存结果待核对，请刷新通知设置后确认'
            : message.contains('(404)') ||
                  message.contains('(405)') ||
                  message.contains('(501)')
            ? '当前网关未提供通知渠道设置'
            : message.isNotEmpty
            ? message
            : '暂时无法读取通知设置，请刷新重试';
      });
    } finally {
      if (mounted && valid && token == deliveryRevision) {
        setState(() {
          deliveryBusy = false;
          deliveryChanging = '';
          deliveryTarget = null;
        });
      }
    }
  }

  bool get deliveryControlsEnabled =>
      valid &&
      !deliveryBusy &&
      !w.busy &&
      !w.projectBusy &&
      w.pending.isEmpty &&
      !w.savingPreferences;

  Widget deliveryToggle(String key, String title, {String subtitle = ''}) {
    final data = delivery;
    final value = data?.state(key);
    if (value == null) return const SizedBox.shrink();
    return SwitchListTile(
      title: Text(title),
      subtitle: subtitle.isEmpty ? null : Text(subtitle),
      value: deliveryChanging == key ? deliveryTarget! : value,
      onChanged: deliveryControlsEnabled
          ? (enabled) => loadDelivery(key: key, enabled: enabled)
          : null,
    );
  }

  String channelState(DeliveryChannel channel) {
    if (!channel.configured) return '未配置';
    if (!channel.enabled) return '已关闭';
    return delivery?.flags['thirdPartyEnabled'] == true ? '已开启' : '已开启，网关已暂停投递';
  }

  List<Widget> deliveryContent() {
    final data = delivery;
    return [
      if (w.alerts != null) ...[
        heading('这台手机'),
        SwitchListTile(
          title: const Text('任务提醒'),
          subtitle: Text(
            alertIssue.isNotEmpty
                ? alertIssue
                : w.alertStatus.isNotEmpty
                ? w.alertStatus
                : '连接期间按后台保持设置接收，点按通知可打开原对话。',
          ),
          value: w.preferences.alerts,
          onChanged: alertBusy || w.preferencesInvalid || w.savingPreferences
              ? null
              : changeAlerts,
        ),
      ],
      if (data != null) ...[
        heading('全会话默认提醒'),
        deliveryToggle('requests', '请求处理'),
        deliveryToggle('completion', '运行完毕'),
        const ListTile(dense: true, subtitle: Text('单独设置过的会话沿用各自的选择。')),
        heading('第三方通知'),
        deliveryToggle(
          'thirdPartyEnabled',
          '网关自动投递',
          subtitle: '关闭后保留渠道配置，本机提醒不受影响。',
        ),
        for (final channel in data.channels)
          ExpansionTile(
            key: ValueKey('notification-channel-${channel.id}'),
            title: Text(channel.displayTitle),
            subtitle: Text(channelState(channel)),
            children: [
              if (channel.configured)
                deliveryToggle(
                  channel.id,
                  '启用此渠道',
                  subtitle: channel.displayTitle,
                )
              else
                const ListTile(
                  dense: true,
                  title: Text('尚未配置'),
                  subtitle: Text('渠道地址和密钥需在电脑上配置。'),
                ),
              if (channel.configured)
                const ListTile(dense: true, subtitle: Text('渠道地址和密钥需在电脑上配置。')),
            ],
          ),
        heading('通知内容'),
        deliveryToggle('includeTitle', '包含聊天标题'),
        deliveryToggle(
          'includeAnswer',
          '显示回答预览',
          subtitle: '回答片段可能出现在锁屏和第三方服务中。',
        ),
        deliveryToggle('securityEnabled', '安全提醒'),
        deliveryToggle('addressEnabled', '入口通知'),
      ],
      if (deliveryIssue.isNotEmpty)
        ListTile(
          leading: const Icon(Icons.info_outline),
          title: Text(deliveryIssue),
        ),
      if (deliveryBusy) const LinearProgressIndicator(),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: OutlinedButton.icon(
          onPressed: deliveryControlsEnabled ? () => loadDelivery() : null,
          icon: const Icon(Icons.refresh),
          label: const Text('刷新通知设置'),
        ),
      ),
    ];
  }

  Future<void> refresh() async {
    if (checking || !valid || section != Section.storage) return;
    final token = ++revision, scope = w.scope, io = w.io;
    bool current() =>
        mounted &&
        valid &&
        section == Section.storage &&
        revision == token &&
        w.scope == scope &&
        !w.suspended &&
        !w.pickerPaused;
    setState(() {
      checkingArchive = w.archiveAvailable;
      checkingDrafts = io is DraftUsagePort;
      reading = true;
      usageIssue = '';
      archive = null;
      drafts = null;
      totals = null;
    });
    Future<void> read<T>(
      Future<T> Function() action,
      void Function(T?) publish,
    ) async {
      T? value;
      try {
        value = await action().timeout(const Duration(seconds: 12));
      } catch (_) {
        // Each source remains usable if another one fails.
      }
      if (current()) setState(() => publish(value));
    }

    await Future.wait([
      if (checkingArchive)
        read<ArchiveUsage>(
          () async {
            final shelf = await w.library.shelf(w.host, scope: scope);
            if (shelf == null || !current()) throw StateError('归档已变化');
            return shelf.usage(scope);
          },
          (value) {
            archive = value;
            checkingArchive = false;
          },
        ),
      if (io is DraftUsagePort)
        read<DraftUsage>(() => (io as DraftUsagePort).draftUsage(scope), (
          value,
        ) {
          drafts = value;
          checkingDrafts = false;
        }),
      read<TransferUsage>(
        () => w.usage(connectionTicket, visible: () => current() && reading),
        (value) {
          totals = value;
          if (value == null) usageIssue = '暂时无法读取传输统计';
          reading = false;
        },
      ),
    ]);
  }

  Future<void> manageOffline() async {
    if (!valid || !w.archiveAvailable || section != Section.storage) return;
    setState(clearUsage);
    await offlinePage(context, w, w.host);
    if (mounted && valid && section == Section.storage) await refresh();
  }

  String get archiveLabel {
    if (checkingArchive) return '正在统计离线副本';
    final item = archive;
    if (item == null) return '暂时无法统计离线副本';
    return '已保存 ${item.history} 个会话 · ${sizeLabel(item.bytes)}'
        '${item.damaged == 0 ? '' : '\n另有 ${item.damaged} 份无法读取，已计入占用'}';
  }

  String get draftLabel {
    if (checkingDrafts) return '正在统计草稿和待发内容';
    final item = drafts;
    if (item == null) return '暂时无法统计草稿和待发内容';
    if (item.active == 0) return '已统计 0 个会话';
    return '${item.active} 个会话有草稿或待发内容，其中 ${item.pending} 个有待发内容';
  }

  Future<void> save(
    DisplayPreferences p,
    DisplayPreferences next, {
    bool reset = false,
  }) async {
    if (!valid) return;
    try {
      await w.savePreferences(connectionTicket, p, next, reset: reset);
    } catch (_) {
      if (mounted && valid) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('设置未确认，请重新读取')));
      }
    }
  }

  Widget heading(String text) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 20, 16, 6),
    child: Text(
      text,
      style: Theme.of(context).textTheme.titleSmall?.copyWith(
        color: Theme.of(context).colorScheme.primary,
      ),
    ),
  );
  Widget options<T>(
    String label,
    Map<T, String> choices,
    T current,
    void Function(T value) choose,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        heading(label),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              for (final option in choices.entries)
                ChoiceChip(
                  label: Text(option.value),
                  selected: current == option.key,
                  onSelected: w.savingPreferences
                      ? null
                      : (yes) {
                          if (yes) choose(option.key);
                        },
                ),
            ],
          ),
        ),
      ],
    );
  }

  List<Widget> content(Section page) {
    final p = w.preferences;
    if (w.preferencesInvalid &&
        [Section.general, Section.appearance, Section.apps].contains(page)) {
      return [
        const ListTile(
          title: Text('设置不可用'),
          subtitle: Text('请先重新读取。本机原有值会保留，启动时默认显示空白页。'),
        ),
        TextButton(
          onPressed: w.savingPreferences
              ? null
              : () => w.reloadPreferences(connectionTicket),
          child: const Text('重新读取'),
        ),
        if (w.canResetPreferences)
          TextButton(
            onPressed: w.savingPreferences
                ? null
                : () async {
                    if (await confirm(
                          context,
                          '重置本机偏好？',
                          '将重置当前身份的主题、字号、启动偏好、后台保持、任务提醒、离线更新、应用显示和未读标记。草稿与发送回执不会清除。',
                          '重置',
                        ) &&
                        mounted &&
                        valid) {
                      await save(p, DisplayPreferences.fallback, reset: true);
                    }
                  },
            child: const Text('重置本机偏好'),
          ),
      ];
    }
    switch (page) {
      case Section.general:
        return [
          StartupSwitch(w),
          options(
            '后台保持',
            backgroundModes,
            p.background,
            (value) => save(p, p.change(background: value)),
          ),
          ListTile(
            subtitle: Text(
              [
                switch (p.background) {
                  'off' => '离开应用后暂停连接，回来时同步。',
                  'always' => '空闲时也尽量保持连接，耗电可能增加。',
                  _ => '这台电脑有任务运行时保持连接。结束或仅等待处理时进入待机。',
                },
                if (p.background != 'off')
                  !w.api.supportsBackground
                      ? '当前网关不支持后台同步。'
                      : w.backgroundStatus.isNotEmpty
                      ? w.backgroundStatus
                      : '后台运行受系统限制。划掉应用即停止。',
              ].join('\n'),
            ),
          ),
          SwitchListTile(
            title: const Text('启动时显示最近一屏'),
            subtitle: const Text(
              '每台电脑仅保留上次主聊的加密正文和阅读位置，最多 8 MiB，总计最多 32 MiB。发送前需要联网核验。关闭后清除。',
            ),
            value: w.localLaunchEnabled,
            onChanged: w.savingScreen || w.recoveryError.isNotEmpty
                ? null
                : (v) => screenAction(() => w.setLaunchReading(v)),
          ),
          ListTile(
            title: const Text('清除当前电脑的启动预览'),
            trailing: const Icon(Icons.delete_outline),
            onTap: w.savingScreen
                ? null
                : () =>
                      screenAction(() => w.clearLaunchReading(), cleared: true),
          ),

          options(
            '启动时',
            startupNames,
            p.startup,
            (v) => save(p, p.change(startup: v)),
          ),
          const ListTile(subtitle: Text('重新连接这台电脑时生效。返回前台会优先恢复刚才的对话。')),
        ];
      case Section.appearance:
        return [
          options(
            '主题',
            themeNames,
            p.theme,
            (v) => save(p, p.change(theme: v)),
          ),
          options(
            '对话字号',
            sizeNames,
            p.fontSize,
            (v) => save(p, p.change(fontSize: v)),
          ),
          SwitchListTile(
            title: const Text('代码块自动换行'),
            subtitle: const Text('关闭后可横向滚动查看长行'),
            value: p.wrapCode,
            onChanged: w.savingPreferences
                ? null
                : (v) => save(p, p.change(wrapCode: v)),
          ),
          SwitchListTile(
            title: const Text('默认展开连续操作'),
            subtitle: const Text('在执行过程里展开相邻的命令、查找和思考记录'),
            value: p.expandGroups,
            onChanged: w.savingPreferences
                ? null
                : (v) => save(p, p.change(expandGroups: v)),
          ),
          SwitchListTile(
            title: const Text('默认展开工具输入'),
            value: p.expandInput,
            onChanged: w.savingPreferences
                ? null
                : (v) => save(p, p.change(expandInput: v)),
          ),
          SwitchListTile(
            title: const Text('默认展开工具输出'),
            value: p.expandOutput,
            onChanged: w.savingPreferences
                ? null
                : (v) => save(p, p.change(expandOutput: v)),
          ),
          heading('阅读预览'),
          Card(
            margin: const EdgeInsets.symmetric(horizontal: 16),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '切换分支时，保留当前的滚动位置。',
                    style: TextStyle(
                      height: 1.6,
                      fontSize: p.fontSize.toDouble(),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    'final index = 42;',
                    style: TextStyle(
                      fontFamily: 'monospace',
                      fontSize: p.fontSize - 2.0,
                    ),
                  ),
                ],
              ),
            ),
          ),
          const ListTile(subtitle: Text('字号会继续跟随 Android 系统的字体缩放。')),
        ];
      case Section.computers:
        return [
          heading('当前电脑'),
          ListTile(
            leading: const Icon(Icons.lock_outline_rounded),
            title: SelectableText(w.host),
            subtitle: const Text('内嵌 Tailscale · HTTPS 443'),
          ),
          _NetworkProbeTile(w, key: ValueKey((w, connectionTicket))),
          heading('已保存的电脑'),
          for (final name in w.computers)
            ListTile(
              title: Text(w.alias(name).isEmpty ? name : w.alias(name)),
              subtitle: w.alias(name).isEmpty ? null : Text(name),
              trailing: IconButton(
                tooltip: '重命名电脑',
                onPressed: w.namingComputer
                    ? null
                    : () => renameComputer(context, w, name),
                icon: const Icon(Icons.edit_outlined),
              ),
              leading: Icon(
                name == w.host
                    ? Icons.check_circle_outline
                    : Icons.computer_outlined,
              ),
            ),
          ListTile(
            leading: const Icon(Icons.swap_horiz),
            title: const Text('切换或管理电脑'),
            subtitle: const Text('断开当前连接，返回连接页添加或移除电脑。'),
            enabled: !w.busy && !w.projectBusy && !w.savingPreferences,
            onTap: () async {
              if (await confirm(
                    context,
                    '断开当前电脑？',
                    '草稿会保留，电脑上的任务将继续运行。',
                    '断开',
                  ) &&
                  mounted &&
                  valid &&
                  !w.busy &&
                  !w.projectBusy) {
                if (!mounted) return;
                Navigator.of(context).popUntil((r) => r.isFirst);
                await w.disconnect();
              }
            },
          ),
        ];
      case Section.apps:
        return [
          const ListTile(subtitle: Text('开关只控制本机侧栏。接入和实例请在电脑上管理。')),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: appsBusy || w.savingPreferences ? null : loadApps,
              icon: const Icon(Icons.refresh),
              label: const Text('刷新接入状态'),
            ),
          ),
          if (appsBusy) const LinearProgressIndicator(),
          if (appsIssue.isNotEmpty) ListTile(title: Text(appsIssue)),
          if (apps != null && apps!.isEmpty)
            const ListTile(title: Text('未发现受支持的接入')),
          for (final deep in [false, true])
            if (w.api.entries.any((e) => e.deep == deep) ||
                apps?.any((r) => r.deep == deep) == true) ...[
              heading(deep ? 'DeepSeek' : 'Codex'),
              for (final entry in w.api.entries.where((e) => e.deep == deep))
                SwitchListTile(
                  title: Text(entry.name),
                  subtitle: Text(
                    [
                      if (entry == w.entry) '正在使用',
                      if (apps != null)
                        apps!
                                .where((row) => row.id == entry.id)
                                .firstOrNull
                                ?.detail ??
                            '当前列表中未找到'
                      else if (!appsBusy)
                        '状态待核对'
                      else
                        '正在核对',
                    ].join(' · '),
                  ),
                  value: !p.hidden.contains(entry.id),
                  onChanged: w.savingPreferences || entry == w.entry
                      ? null
                      : (visible) async {
                          final hidden = {...p.hidden};
                          if (visible) {
                            hidden.remove(entry.id);
                          } else {
                            hidden.add(entry.id);
                          }
                          await save(p, p.change(hidden: hidden));
                          if (valid &&
                              w.entry == null &&
                              w.visibleEntries.isNotEmpty) {
                            await w.showDirectory(w.visibleEntries.first);
                          }
                        },
                ),
              for (final row in apps ?? const <ApplicationStatus>[])
                if (row.deep == deep &&
                    !w.api.entries.any((e) => e.id == row.id))
                  ListTile(title: Text(row.name), subtitle: Text(row.detail)),
            ],
        ];
      case Section.notifications:
        return deliveryContent();
      case Section.storage:
        return [
          heading('本机数据'),
          if (w.archiveAvailable)
            ListTile(title: const Text('本机加密归档'), subtitle: Text(archiveLabel)),
          if (w.io is DraftUsagePort)
            ListTile(title: const Text('草稿与本机待发'), subtitle: Text(draftLabel)),
          if (w.archiveAvailable)
            SwitchListTile(
              title: const Text('自动更新已保存的对话'),
              subtitle: Text(
                w.syncIssue.isNotEmpty
                    ? w.syncIssue
                    : '仅在前台为当前对话的已有副本追加新消息。历史不连续时保留原副本。',
              ),
              value: p.syncSaved,
              onChanged: w.preferencesInvalid || w.savingPreferences
                  ? null
                  : (value) => save(p, p.change(syncSaved: value)),
            ),
          if (w.library.supported)
            ListTile(
              title: const Text('管理离线记录'),
              subtitle: Text(
                w.archiveAvailable ? '查看加密副本、本机草稿、待发消息和清理选项' : '本机归档不可用，请重新连接',
              ),
              trailing: const Icon(Icons.chevron_right),
              enabled: w.archiveAvailable,
              onTap: manageOffline,
            ),
          ListTile(
            title: const Text('显示偏好与未读标记'),
            subtitle: Text(
              w.preferencesInvalid
                  ? '暂时无法统计'
                  : '${sizeLabel(w.preferenceBytes)} · 加密前的内容大小',
            ),
          ),
          heading('网关传输'),
          SwitchListTile(
            title: const Text('增量读取对话'),
            subtitle: Text(
              w.recovery.delta
                  ? '刷新时复用网关已核对的消息。若显示异常，可关闭后刷新。'
                  : '已在连接页的故障排查中关闭。',
            ),
            value: w.useDelta,
            onChanged:
                !w.recovery.delta || w.preferencesInvalid || w.savingPreferences
                ? null
                : (value) => save(p, p.change(delta: value)),
          ),
          if (reading)
            const LinearProgressIndicator()
          else if (totals case final data?) ...[
            ListTile(
              title: const Text('本次登录涉及的会话'),
              trailing: Text('${data.count}'),
            ),
            ListTile(
              title: const Text('已传输'),
              subtitle: Text(sizeLabel(data.bytes)),
            ),
            ListTile(
              title: const Text('复用数据'),
              subtitle: Text(sizeLabel(data.reused)),
            ),
          ] else if (usageIssue.isNotEmpty)
            ListTile(title: Text(usageIssue)),
          TextButton.icon(
            onPressed: checking ? null : refresh,
            icon: const Icon(Icons.refresh),
            label: const Text('刷新统计'),
          ),
        ];
      case Section.quota:
        return [QuotaDetails(w.quota)];
      case Section.about:
        return [
          ListenableBuilder(
            listenable: w.releases,
            builder: (context, child) {
              final app = w.releases.app;
              return ListTile(
                leading: const Icon(Icons.terminal_rounded),
                title: const Text('Code Assitant'),
                subtitle: Text(
                  app == null
                      ? 'Android · 0.5.2+9'
                      : 'Android · ${app.version}+${app.build}',
                ),
              );
            },
          ),
          ReleaseTile(w),
          const ListTile(
            title: Text('私网连接'),
            subtitle: Text('仅通过选定电脑的 Tailscale Serve 访问会话。'),
          ),
          TimingTile(w.timing),
          ListTile(
            title: const Text('开源许可'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => notices(context),
          ),
        ];
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: w,
    builder: (context, _) {
      if (!valid && !(returning && w.recovering)) {
        return Scaffold(
          appBar: AppBar(title: const Text('设置')),
          body: const Center(child: Text('连接已变化，请返回后重新打开')),
        );
      }
      final size = MediaQuery.sizeOf(context);
      final wide =
          size.shortestSide >= 600 &&
          size.width >= 760 &&
          MediaQuery.textScalerOf(context).scale(16) <= 23;
      final current = section ?? (wide ? Section.general : null);
      final p = w.preferences;
      final categories = ListView(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
        children: [
          for (final page in Section.values)
            ListTile(
              leading: page == Section.about
                  ? ReleaseBadge(w.releases, page.icon)
                  : Icon(page.icon),
              title: Text(page.label),
              subtitle: switch (page) {
                Section.general => Text(startupNames[p.startup]!),
                Section.appearance => Text(
                  '${themeNames[p.theme]} · ${sizeNames[p.fontSize]}',
                ),
                Section.computers => Text(
                  w.computerLabel(w.host),
                  overflow: TextOverflow.ellipsis,
                ),
                Section.apps => Text('显示 ${w.visibleEntries.length} 个接入'),
                Section.notifications =>
                  delivery == null
                      ? const Text('网关通知渠道')
                      : Text('${delivery!.channels.length} 个渠道'),
                _ => null,
              },
              selected: page == current,
              selectedTileColor: Theme.of(
                context,
              ).colorScheme.secondaryContainer,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
              trailing: wide ? null : const Icon(Icons.chevron_right),
              onTap: () => selectSection(page),
            ),
          if (w.preferencesInvalid)
            const ListTile(
              title: Text('本机偏好需要重新读取'),
              subtitle: Text('请进入通用设置核对。'),
            ),
        ],
      );
      final detail = current == null
          ? null
          : ListView(
              key: ValueKey(current),
              padding: const EdgeInsets.only(bottom: 28),
              children: [
                if (wide) heading(current.label),
                if (w.savingPreferences) const LinearProgressIndicator(),
                ...content(current),
              ],
            );
      final nested =
          !wide &&
          current != null &&
          !(widget.openQuota && current == Section.quota);
      return PopScope(
        canPop: !nested,
        onPopInvokedWithResult: (didPop, result) {
          if (!didPop && nested) selectSection(null);
        },
        child: Scaffold(
          appBar: AppBar(
            title: Text(!wide && current != null ? current.label : '设置'),
            leading: nested
                ? BackButton(onPressed: () => selectSection(null))
                : null,
          ),
          body: AbsorbPointer(
            absorbing: !valid,
            child: SafeArea(
              child: wide
                  ? Row(
                      children: [
                        SizedBox(width: 248, child: categories),
                        const VerticalDivider(width: 1),
                        Expanded(child: detail!),
                      ],
                    )
                  : detail ?? categories,
            ),
          ),
        ),
      );
    },
  );
}
