import 'package:flutter/material.dart';

import 'dialogs.dart';
import 'offline_page.dart';
import 'retained_page.dart';
import 'timing_page.dart';
import 'transport.dart';
import 'workbench.dart';

class ConnectPage extends StatefulWidget {
  const ConnectPage(this.w, {super.key, this.onInteract});
  final VoidCallback? onInteract;
  final Workbench w;
  @override
  State<ConnectPage> createState() => _ConnectPageState();
}

class _ConnectPageState extends State<ConnectPage> {
  final address = TextEditingController();
  final addressFocus = FocusNode();
  _Panel? panel;
  String? addressIssue;
  void show(_Panel? next) {
    if (widget.w.savingRecovery || widget.w.phase.isNotEmpty) return;
    if (next != _Panel.add) addressFocus.unfocus();
    setState(() {
      panel = next;
      addressIssue = null;
    });
    if (next == _Panel.add) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && panel == _Panel.add) addressFocus.requestFocus();
      });
    }
  }

  void addressChanged() {
    widget.onInteract?.call();
    if (addressIssue != null) setState(() => addressIssue = null);
  }

  void connect(String text) {
    final w = widget.w;
    if (w.phase.isNotEmpty ||
        w.namingComputer ||
        w.removingComputer ||
        w.savingRecovery ||
        !WidgetsBindingState.foreground) {
      return;
    }
    try {
      serveHost(text);
    } on FormatException {
      setState(() => addressIssue = '请填写完整的 Tailscale HTTPS 根地址');
      addressFocus.requestFocus();
      return;
    }
    show(null);
    w.connect(text);
  }

  @override
  void dispose() {
    address.dispose();
    addressFocus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final w = widget.w, theme = Theme.of(context), c = theme.colorScheme;
    final recent = w.computers.firstOrNull;
    final busy = w.phase.isNotEmpty || w.removingComputer;
    final current = busy ? null : panel;
    return Listener(
      onPointerDown: (_) => widget.onInteract?.call(),
      child: PopScope(
        canPop: current == null,
        onPopInvokedWithResult: (popped, _) {
          if (!popped && current != null) show(null);
        },
        child: Scaffold(
          body: Stack(
            children: [
              Positioned.fill(
                child: ExcludeSemantics(
                  excluding: current != null,
                  child: ExcludeFocus(
                    excluding: current != null,
                    child: SafeArea(
                      child: Align(
                        alignment: Alignment.topCenter,
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 520),
                          child: CustomScrollView(
                            slivers: [
                              SliverPadding(
                                padding: const EdgeInsets.fromLTRB(
                                  20,
                                  12,
                                  20,
                                  0,
                                ),
                                sliver: SliverList.list(
                                  children: [
                                    if (w.removingComputer)
                                      const LinearProgressIndicator()
                                    else if (!busy) ...[
                                      Row(
                                        children: [
                                          ClipRRect(
                                            borderRadius: BorderRadius.circular(
                                              10,
                                            ),
                                            child: Image.asset(
                                              'assets/startIcon.png',
                                              width: 34,
                                              height: 34,
                                            ),
                                          ),
                                          const SizedBox(width: 10),
                                          Expanded(
                                            child: Text(
                                              'Code Assitant',
                                              style: theme.textTheme.titleMedium
                                                  ?.copyWith(
                                                    fontWeight: FontWeight.bold,
                                                  ),
                                            ),
                                          ),
                                          IconButton(
                                            tooltip: '故障排查',
                                            onPressed: w.namingComputer
                                                ? null
                                                : () => show(_Panel.recovery),
                                            icon: const Icon(
                                              Icons.tune_rounded,
                                              size: 21,
                                            ),
                                          ),
                                        ],
                                      ),
                                      const SizedBox(height: 28),
                                      if (w.error.isNotEmpty)
                                        Padding(
                                          padding: const EdgeInsets.only(
                                            bottom: 12,
                                          ),
                                          child: Semantics(
                                            liveRegion: true,
                                            child: Text(
                                              w.error,
                                              style: TextStyle(color: c.error),
                                            ),
                                          ),
                                        ),
                                      Row(
                                        children: [
                                          Expanded(
                                            child: Text(
                                              '选择电脑',
                                              style: theme
                                                  .textTheme
                                                  .headlineSmall
                                                  ?.copyWith(
                                                    fontSize: 27,
                                                    fontWeight: FontWeight.w700,
                                                    letterSpacing: -.6,
                                                  ),
                                            ),
                                          ),
                                          if (recent != null)
                                            Flexible(
                                              child: Align(
                                                alignment:
                                                    Alignment.centerRight,
                                                child: TextButton.icon(
                                                  onPressed: w.namingComputer
                                                      ? null
                                                      : () => show(_Panel.add),
                                                  icon: const Icon(
                                                    Icons.add_rounded,
                                                    size: 18,
                                                  ),
                                                  label: const Text('添加电脑'),
                                                  style: TextButton.styleFrom(
                                                    shape:
                                                        const StadiumBorder(),
                                                    backgroundColor:
                                                        c.primaryContainer,
                                                    foregroundColor: c.primary,
                                                  ),
                                                ),
                                              ),
                                            ),
                                        ],
                                      ),
                                      const SizedBox(height: 16),
                                      if (recent != null)
                                        _RecentComputer(w, recent)
                                      else
                                        _AddressForm(
                                          address,
                                          addressFocus,
                                          connect,
                                          error: addressIssue,
                                          onInteract: addressChanged,
                                        ),
                                      if (w.computers.length > 1) ...[
                                        const SizedBox(height: 24),
                                        Text(
                                          '其他电脑',
                                          style: theme.textTheme.labelLarge
                                              ?.copyWith(
                                                color: c.onSurfaceVariant,
                                              ),
                                        ),
                                        const SizedBox(height: 6),
                                        for (final name in w.computers.skip(
                                          1,
                                        )) ...[
                                          if (name != w.computers[1])
                                            const Divider(
                                              height: 1,
                                              indent: 60,
                                            ),
                                          ListTile(
                                            contentPadding: EdgeInsets.zero,
                                            minTileHeight: 80,
                                            onTap: w.namingComputer
                                                ? null
                                                : () => w.connect(
                                                    'https://$name',
                                                  ),
                                            leading: Container(
                                              width: 48,
                                              height: 48,
                                              decoration: BoxDecoration(
                                                color: c.surfaceContainerLow,
                                                borderRadius:
                                                    BorderRadius.circular(16),
                                              ),
                                              child: const Icon(
                                                Icons.computer_outlined,
                                                size: 21,
                                              ),
                                            ),
                                            title: Text(
                                              w.computerLabel(name),
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: const TextStyle(
                                                fontWeight: FontWeight.w600,
                                              ),
                                            ),
                                            subtitle: w.alias(name).isEmpty
                                                ? null
                                                : Text(
                                                    name,
                                                    maxLines: 1,
                                                    overflow:
                                                        TextOverflow.ellipsis,
                                                  ),
                                            trailing: _ComputerMenu(
                                              w,
                                              name,
                                              compact: true,
                                            ),
                                          ),
                                        ],
                                      ],
                                    ] else ...[
                                      const LinearProgressIndicator(),
                                      const SizedBox(height: 20),
                                      if (w.restoringComputer) ...[
                                        Text(
                                          '正在恢复上次连接',
                                          style: Theme.of(
                                            context,
                                          ).textTheme.titleMedium,
                                        ),
                                        const SizedBox(height: 8),
                                        Text(w.host),
                                        const SizedBox(height: 12),
                                      ],
                                      Text(w.phase),
                                      TextButton(
                                        onPressed: w.disconnect,
                                        child: const Text('取消连接'),
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                              if (!busy &&
                                  w.library.supported &&
                                  (recent != null ||
                                      w.io is DeviceVerification))
                                SliverFillRemaining(
                                  hasScrollBody: false,
                                  child: Align(
                                    alignment: Alignment.bottomCenter,
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(
                                        vertical: 14,
                                      ),
                                      child: TextButton.icon(
                                        onPressed: w.namingComputer
                                            ? null
                                            : () => recent != null
                                                  ? offlinePage(
                                                      context,
                                                      w,
                                                      recent,
                                                    )
                                                  : _retained(context, w),
                                        icon: const Icon(
                                          Icons.inventory_2_outlined,
                                          size: 18,
                                        ),
                                        label: const Text('离线记录'),
                                        style: TextButton.styleFrom(
                                          foregroundColor: c.onSurfaceVariant,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              if (current != null) ...[
                ModalBarrier(
                  color: c.scrim.withValues(alpha: .23),
                  dismissible: !w.savingRecovery,
                  semanticsLabel: MaterialLocalizations.of(
                    context,
                  ).modalBarrierDismissLabel,
                  onDismiss: () => show(null),
                ),
                Align(
                  alignment: MediaQuery.sizeOf(context).width >= 600
                      ? Alignment.center
                      : Alignment.bottomCenter,
                  child: SafeArea(
                    top: false,
                    child: TweenAnimationBuilder<double>(
                      tween: Tween(begin: 0, end: 1),
                      curve: Curves.easeOutCubic,
                      duration: MediaQuery.disableAnimationsOf(context)
                          ? Duration.zero
                          : const Duration(milliseconds: 220),
                      builder: (_, value, child) => FractionalTranslation(
                        translation: Offset(0, 1 - value),
                        child: child,
                      ),
                      child: Material(
                        clipBehavior: Clip.antiAlias,
                        color: c.surface,
                        borderRadius: MediaQuery.sizeOf(context).width >= 600
                            ? BorderRadius.circular(28)
                            : const BorderRadius.vertical(
                                top: Radius.circular(28),
                              ),
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 520),
                          child: SingleChildScrollView(
                            padding: const EdgeInsets.fromLTRB(20, 10, 20, 18),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Center(
                                  child: Container(
                                    width: 40,
                                    height: 4,
                                    decoration: BoxDecoration(
                                      color: c.outlineVariant,
                                      borderRadius: BorderRadius.circular(3),
                                    ),
                                  ),
                                ),
                                const SizedBox(height: 10),
                                Row(
                                  children: [
                                    Expanded(
                                      child: Text(
                                        current == _Panel.add ? '添加电脑' : '故障排查',
                                        style: theme.textTheme.titleLarge
                                            ?.copyWith(
                                              fontWeight: FontWeight.bold,
                                            ),
                                      ),
                                    ),
                                    IconButton(
                                      tooltip: '关闭',
                                      onPressed: w.savingRecovery
                                          ? null
                                          : () => show(null),
                                      icon: const Icon(
                                        Icons.close_rounded,
                                        size: 19,
                                      ),
                                    ),
                                  ],
                                ),
                                if (current == _Panel.add) ...[
                                  const SizedBox(height: 12),
                                  _AddressForm(
                                    address,
                                    addressFocus,
                                    connect,
                                    error: addressIssue,
                                    onInteract: addressChanged,
                                  ),
                                ] else
                                  RecoveryPanel(w),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

enum _Panel { add, recovery }

Future<void> _retained(BuildContext context, Workbench w) =>
    Navigator.push<void>(
      context,
      MaterialPageRoute<void>(builder: (_) => RetainedPage(w, w.connection)),
    );

class _AddressForm extends StatelessWidget {
  const _AddressForm(
    this.address,
    this.focus,
    this.connect, {
    this.onInteract,
    this.error,
  });
  final String? error;
  final TextEditingController address;
  final FocusNode focus;
  final ValueChanged<String> connect;
  final VoidCallback? onInteract;
  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        const Text('电脑的 Serve 地址'),
        const SizedBox(height: 10),
        TextField(
          controller: address,
          focusNode: focus,
          onChanged: (_) => onInteract?.call(),
          keyboardType: TextInputType.url,
          autocorrect: false,
          onSubmitted: connect,
          decoration: InputDecoration(
            hintText: 'https://studio.example.ts.net',
            errorText: error,
            errorMaxLines: 3,
            filled: true,
            fillColor: c.surfaceContainerLow,
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(15),
              borderSide: BorderSide.none,
            ),
          ),
        ),
        const SizedBox(height: 12),
        Text(
          '首次连接时，请在浏览器中授权，然后返回应用。',
          style: TextStyle(fontSize: 13, color: c.onSurfaceVariant),
        ),
        const SizedBox(height: 12),
        FilledButton(
          onPressed: () => connect(address.text),
          style: FilledButton.styleFrom(
            minimumSize: const Size(0, 48),
            shape: const StadiumBorder(),
          ),
          child: const Text('连接电脑'),
        ),
      ],
    );
  }
}

class _RecentComputer extends StatelessWidget {
  const _RecentComputer(this.w, this.name);
  final Workbench w;
  final String name;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final c = theme.colorScheme;
    final label = w.computerLabel(name);
    final connect = w.namingComputer ? null : () => w.connect('https://$name');
    return Material(
      clipBehavior: Clip.antiAlias,
      borderRadius: BorderRadius.circular(26),
      child: Ink(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: theme.brightness == Brightness.light
                ? const [Color(0xffedf4ff), Color(0xffccdeff)]
                : [c.surfaceContainerHigh, c.primaryContainer],
          ),
        ),
        child: InkWell(
          onTap: connect,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(18, 5, 8, 18),
            child: Column(
              children: [
                Row(
                  children: [
                    Icon(Icons.history_rounded, size: 16, color: c.primary),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        '上次连接',
                        style: theme.textTheme.labelMedium?.copyWith(
                          color: c.primary,
                        ),
                      ),
                    ),
                    _ComputerMenu(w, name, compact: true),
                  ],
                ),
                Row(
                  children: [
                    Expanded(
                      flex: 6,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            label,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.titleLarge?.copyWith(
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          if (label != name)
                            Padding(
                              padding: const EdgeInsets.only(top: 4),
                              child: Text(
                                name,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: c.onSurfaceVariant,
                                ),
                              ),
                            ),
                          const SizedBox(height: 22),
                          FilledButton.icon(
                            onPressed: connect,
                            iconAlignment: IconAlignment.end,
                            icon: const Icon(
                              Icons.arrow_outward_rounded,
                              size: 17,
                            ),
                            label: const Text('连接'),
                            style: FilledButton.styleFrom(
                              minimumSize: const Size(100, 48),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                              ),
                              shape: const StadiumBorder(),
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (MediaQuery.textScalerOf(context).scale(14) < 24)
                      Expanded(
                        flex: 5,
                        child: Image.asset(
                          'assets/desktop.png',
                          fit: BoxFit.contain,
                          excludeFromSemantics: true,
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ComputerMenu extends StatelessWidget {
  _ComputerMenu(this.w, this.name, {this.compact = false})
    : connection = w.connection;
  final int connection;
  final Workbench w;
  final String name;
  final bool compact;

  Future<void> select(BuildContext context, String action) async {
    if (!context.mounted ||
        w.namingComputer ||
        w.connection != connection ||
        w.phase.isNotEmpty ||
        w.connected ||
        !w.computers.contains(name) ||
        !WidgetsBindingState.foreground) {
      return;
    }
    if (action == 'rename') {
      await renameComputer(context, w, name);
      return;
    }
    if (action == 'offline') {
      await offlinePage(context, w, name);
      return;
    }
    if (action == 'remove') {
      final ticket = w.connection;
      final retain = await removeComputerDialog(context, w, name);
      if (retain == null ||
          !context.mounted ||
          ticket != w.connection ||
          !WidgetsBindingState.foreground) {
        return;
      }
      try {
        await w.remove(name, retain: retain);
      } catch (_) {
        if (context.mounted) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(const SnackBar(content: Text('移除未完成，请检查本机存储后重试')));
        }
      }
      return;
    }
    if (action == 'reset') {
      final ticket = w.connection;
      if (!await confirm(
            context,
            '重置私网授权？',
            '将清除 $name 在本机的私网身份和登录信息，保留电脑地址、备注、离线副本和草稿。下次连接时需要重新授权。旧节点需在 Tailscale 管理页撤销。',
            '重置授权',
          ) ||
          !context.mounted ||
          ticket != w.connection) {
        return;
      }
      String message;
      try {
        await w.resetAuthorization(name, ticket);
        message = '已重置，请点按电脑重新授权';
      } catch (_) {
        message = '授权重置未确认，请核对后重试';
      }
      if (context.mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(message)));
      }
    }
  }

  @override
  Widget build(BuildContext context) => PopupMenuButton<String>(
    tooltip: '电脑操作',
    enabled: !w.namingComputer,
    icon: Icon(compact ? Icons.more_horiz_rounded : Icons.more_vert_rounded),
    onSelected: (action) => select(context, action),
    itemBuilder: (_) => [
      const PopupMenuItem(value: 'rename', child: Text('重命名电脑')),
      const PopupMenuItem(value: 'reset', child: Text('重置授权')),
      if (w.library.supported)
        PopupMenuItem(
          value: 'offline',
          child: Text('离线记录 · ${w.computerLabel(name)}'),
        ),
      const PopupMenuDivider(),
      const PopupMenuItem(value: 'remove', child: Text('移除电脑')),
    ],
  );
}

class RecoveryPanel extends StatelessWidget {
  const RecoveryPanel(this.w, {super.key});
  final Workbench w;
  Future<void> _restore(BuildContext context) async {
    final ticket = w.connection,
        original = w.recovery.encoded,
        error = w.recoveryError;
    if (!await confirm(
      context,
      '恢复默认设置？',
      '仅重置本机的启动预览、增量读取和在线聊天操作。下次连接生效，保留电脑、授权、历史和草稿。',
      '恢复默认',
    )) {
      return;
    }
    if (!context.mounted ||
        w.connection != ticket ||
        !WidgetsBindingState.foreground ||
        w.connected ||
        w.recovery.encoded != original ||
        w.recoveryError != error ||
        w.savingRecovery) {
      return;
    }
    await w.setRecovery(const RecoverySettings());
  }

  @override
  Widget build(BuildContext context) {
    final r = w.recovery,
        disabled = w.savingRecovery || w.recoveryError.isNotEmpty;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _option(
          '启动时连接上次的电脑',
          '仅在这台手机上生效',
          w.connectOnLaunch,
          w.savingStartup ? null : w.setConnectOnLaunch,
        ),
        if (w.startupIssue.isNotEmpty)
          Text(
            w.startupIssue,
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        if (w.savingRecovery) const LinearProgressIndicator(),
        if (w.recoveryError.isNotEmpty) ...[
          Text(
            w.recoveryError,
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
          TextButton(
            onPressed: w.savingRecovery ? null : () => w.setRecovery(null),
            child: const Text('重新读取'),
          ),
        ],
        _option(
          '启动时预览本机记录',
          '核验身份和版本后先显示只读文字',
          r.preview,
          disabled ? null : (v) => w.setRecovery(r.change(preview: v)),
        ),
        _option(
          '允许增量读取对话',
          '关闭后每次读取完整的最近一页',
          r.delta,
          disabled ? null : (v) => w.setRecovery(r.change(delta: v)),
        ),
        _option(
          '在线聊天操作',
          '控制发送、审批、停止及项目终端，文件和 Git 不受影响',
          r.compose,
          disabled ? null : (v) => w.setRecovery(r.change(compose: v)),
        ),
        ExpansionTile(
          tilePadding: EdgeInsets.zero,
          title: const Text('后台保持'),
          leading: const Icon(Icons.dark_mode_outlined, size: 20),
          children: [
            Text(
              '连接并核验电脑后，在设置的「通用」中选择后台保持模式。',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ),
        ConnectionDiagnosticTile(w.timing),
        TimingTile(w.timing),
        if (w.io is DeviceVerification &&
            w.library.supported &&
            w.computers.isNotEmpty)
          ListTile(
            title: const Text('已移除电脑与旧账号的离线记录'),
            trailing: const Icon(Icons.lock_outline),
            onTap: () => _retained(context, w),
          ),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton(
            onPressed: w.savingRecovery ? null : () => _restore(context),
            child: const Text('恢复默认设置'),
          ),
        ),
      ],
    );
  }

  Widget _option(
    String label,
    String detail,
    bool value,
    ValueChanged<bool>? change,
  ) => Semantics(
    hint: detail,
    child: CheckboxListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(label),
      value: value,
      onChanged: change == null
          ? null
          : (next) {
              if (next != null) change(next);
            },
    ),
  );
}
