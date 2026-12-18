import 'dart:async';
import 'ui_timing.dart';
import 'reading_position.dart';
import 'app_theme.dart';
import 'retained_page.dart';
export 'app_theme.dart' show theme;
import 'workspace_drawer.dart';
import 'timing_page.dart';
import 'task_alerts.dart';
import 'offline_page.dart';
import 'settings_page.dart';
import 'message_search.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'workbench.dart';
import 'transport.dart';
import 'sidebar.dart';
import 'status_dot.dart';
import 'conversation.dart';
import 'dialogs.dart';

void main() => runApp(const ProviderScope(child: AssistantApp()));

class AssistantApp extends ConsumerWidget {
  const AssistantApp({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) => MaterialApp(
    themeMode: switch (ref.watch(
      workbenchProvider.select(
        (w) => (w.launchReading?.prefs ?? w.preferences).theme,
      ),
    )) {
      'light' => ThemeMode.light,
      'dark' => ThemeMode.dark,
      _ => ThemeMode.system,
    },
    themeAnimationDuration: Duration.zero,
    title: 'Code Assitant',
    debugShowCheckedModeBanner: false,
    theme: theme(Brightness.light),
    darkTheme: theme(Brightness.dark),
    builder: (context, child) => Consumer(
      builder: (_, ref, _) => CodeLayout(
        wrap: ref.watch(
          workbenchProvider.select(
            (w) => (w.launchReading?.prefs ?? w.preferences).wrapCode,
          ),
        ),
        child: child!,
      ),
    ),
    home: const Home(),
  );
}

class Home extends ConsumerStatefulWidget {
  const Home({super.key});
  @override
  ConsumerState<Home> createState() => _HomeState();
}

class _HomeState extends ConsumerState<Home> with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final w = ref.read(workbenchProvider);
    port = w.alerts;
    port?.listen(() {
      // A real notification supersedes a pending automatic connection.
      // Duplicate lifecycle callbacks alone must not cancel the first read.
      notification++;
      w.dismissReading();
      resume();
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => resume());
  }

  void finishPreparation() {
    if (mounted && preparing) setState(() => preparing = false);
  }

  AlertPort? port;
  bool checking = false, again = false;
  bool launch = true, preparing = true;
  int intent = 0, notification = 0;
  bool canStart(int ticket) =>
      mounted &&
      ticket == intent &&
      WidgetsBindingState.foreground &&
      ModalRoute.of(context)?.isCurrent == true;
  Future<void> resume() async {
    if (!mounted || !WidgetsBindingState.foreground) return;
    final ticket = intent, alert = notification;
    if (checking) {
      again = true;
      return;
    }
    checking = true;
    final w = ref.read(workbenchProvider);
    try {
      if (port != null) {
        await w.initialized;
        if (!mounted || !WidgetsBindingState.foreground) return;
        final generation = w.generation;
        final route = await port!.take();
        if (!mounted ||
            !WidgetsBindingState.foreground ||
            ticket != intent ||
            generation != w.generation) {
          return;
        }
        if (route != null) {
          launch = false;
          finishPreparation();
          if (w.restoringComputer) {
            final original = w.connection;
            await w.disconnect();
            if (!mounted ||
                !WidgetsBindingState.foreground ||
                w.connection != original + 1) {
              return;
            }
          }
          final opened = await w.openAlert(
            route,
            foreground: () => mounted && WidgetsBindingState.foreground,
            confirmSwitch: (target) => confirm(
              context,
              '切换电脑？',
              '通知来自 $target。切换会断开当前电脑，保留已保存的草稿和记录。临时侧聊的本机内容和未提交的回答会清除。',
              '切换电脑',
            ),
          );
          if (!mounted) return;
          if (opened) {
            Navigator.of(context).popUntil((page) => page.isFirst);
          } else {
            ScaffoldMessenger.of(
              context,
            ).showSnackBar(const SnackBar(content: Text('通知已失效或当前操作尚未完成')));
          }
        }
      }
      if (launch && !again && canStart(ticket)) {
        launch = false;
        unawaited(
          w
              .startSavedComputer(
                () => alert == notification && canStart(ticket),
              )
              .whenComplete(finishPreparation),
        );
      }
    } catch (_) {
      launch = false;
      finishPreparation();
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('无法核对原对话，请重新连接')));
      }
    } finally {
      checking = false;
      if (w.connection != 0 ||
          !WidgetsBindingState.foreground ||
          !w.connectOnLaunch) {
        finishPreparation();
      }
      if (mounted && WidgetsBindingState.foreground && w.suspended) {
        w.suspended = false;
        w.connect('https://${w.host}', resuming: true);
      }
      if (again) {
        again = false;
        resume();
      }
    }
  }

  @override
  void dispose() {
    port?.listen(null);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final w = ref.read(workbenchProvider);
    if (state != AppLifecycleState.resumed) w.flushEdits();
    WidgetsBindingState.foreground = state == AppLifecycleState.resumed;
    if (state == AppLifecycleState.paused) {
      launch = false;
      finishPreparation();
      intent++;
    }
    if (w.picking && w.connected) {
      if (state == AppLifecycleState.paused) w.pausePicker();
      if (state == AppLifecycleState.resumed && w.pickerPaused) {
        w.resumePicker();
      }
      return;
    }
    if (state == AppLifecycleState.paused &&
        (w.connected || w.phase.isNotEmpty && !w.phase.contains('浏览器'))) {
      w.disconnect(pause: !w.restoringComputer);
    }
    if (state == AppLifecycleState.resumed) resume();
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(workbenchProvider.select((w) => w.accessRevision), (
      previous,
      next,
    ) {
      if (previous != next && mounted) {
        Navigator.of(context).popUntil((route) => route.isFirst);
      }
    });
    final w = ref.watch(workbenchProvider);
    if (w.view == null) {
      _conversation = null;
      _readingKey = null;
      _bar = null;
      _barKey = null;
      if (!w.connected) {
        _side = null;
        _sideKey = null;
      }
    }
    if (w.view == null &&
        (w.launchReading != null ||
            w.restoringComputer ||
            w.resumingScreen ||
            w.suspended ||
            (preparing && w.connection == 0 && w.error.isEmpty))) {
      return RecoverySurface(
        w,
        onCancel: () {
          launch = false;
          intent++;
          finishPreparation();
          unawaited(w.disconnect());
        },
      );
    }
    if (!w.connected) {
      return ConnectPage(
        w,
        onInteract: () {
          launch = false;
          intent++;
        },
      );
    }
    final size = MediaQuery.sizeOf(context);
    final largeType = MediaQuery.textScalerOf(context).scale(16) > 23;
    final wide = size.width >= 760 && size.shortestSide >= 600;
    final sideKey = (
      w.connection,
      w.generation,
      w.entry,
      w.chats,
      w.preferences,
      w.loadingChats,
      w.directoryError,
      w.moreChats,
      w.error,
      w.busy,
      w.selected,
      w.pickerPaused,
      wide,
      w.namingComputer,
      w.savingPreferences,
    );
    if (_sideKey != sideKey) {
      _sideKey = sideKey;
      _side = Sidebar(w, wide, key: ValueKey(w.entry));
    }
    final side = _side!;
    final target = WorkspaceTarget(w);
    return Scaffold(
      drawerEdgeDragWidth: 56,
      endDrawer: target.current ? WorkspaceDrawer(target) : null,
      drawer: wide
          ? null
          : Drawer(
              width: (size.width * .88).clamp(0, 380).toDouble(),
              child: side,
            ),
      body: Row(
        children: [
          if (wide) ...[
            SizedBox(width: 306, child: side),
            const VerticalDivider(width: 1),
          ],
          Expanded(
            child: Column(
              children: [
                topBar(w, target, wide, largeType),
                if (w.error.isNotEmpty)
                  ListTile(
                    leading: const Icon(Icons.info_outline),
                    title: Text(w.error),
                    trailing: TextButton(
                      onPressed: w.reconnect,
                      child: const Text('重连'),
                    ),
                  ),
                Expanded(
                  child: w.previewRows.isNotEmpty && w.view == null
                      ? StartupPreview(w)
                      : w.view == null
                      ? Center(
                          child: w.reading
                              ? const CircularProgressIndicator()
                              : Text(
                                  w.visibleEntries.isEmpty &&
                                          w.api.entries.isNotEmpty
                                      ? '请在设置中显示接入'
                                      : w.error.isEmpty
                                      ? '从列表选择对话，或新建对话'
                                      : '暂时无法读取对话',
                                ),
                        )
                      : conversation(w),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Object? _readingKey;
  Widget? _conversation;
  Widget conversation(Workbench w) {
    final key = (
      w.generation,
      w.navigation,
      w.view,
      w.messages,
      w.answers,
      w.location,
      w.preferences,
      w.pickerPaused,
      w.picking,
      w.pending,
      w.busy,
      w.projectBusy,
      w.reading,
      w.error,
      w.seeking,
      w.before,
      w.composition,
      w.quotes,
      w.files,
      w.outbox,
      w.recovery,
      w.cursor,
      w.draft,
      w.editorRevision.value,
      w.archiveAvailable,
    );
    if (_readingKey != key) {
      _readingKey = key;
      _conversation = Conversation(
        w,
        key: ValueKey((w.generation, w.draftKey, w.navigation)),
      );
    }
    return _conversation!;
  }

  Object? _sideKey;
  Widget? _side;
  Object? _barKey;
  Widget? _bar;
  Widget topBar(
    Workbench w,
    WorkspaceTarget target,
    bool wide,
    bool largeType,
  ) {
    final chat = w.selected;
    final key = w.view != null
        ? (
            target.ticket,
            target.binding,
            target.current,
            wide,
            largeType,
            chat?.title,
            chat?.project,
            w.entry,
            w.busy,
            w.view?.active,
            w.view?.proof,
            w.view?.writable,
            w.pickerPaused,
            w.recovery.compose,
            w.error,
            w.archiveAvailable,
            w.messages.isEmpty,
            toolMask(target),
          )
        : null;
    if (key != null && key == _barKey && _bar != null) {
      return _bar!;
    }
    _barKey = key;
    return _bar = AppBar(
      automaticallyImplyLeading: false,
      toolbarHeight: largeType ? 90 : 58,
      centerTitle: false,
      titleSpacing: wide ? 18 : 0,
      leading: wide
          ? null
          : Builder(
              builder: (ctx) => IconButton(
                tooltip: '对话列表',
                onPressed: () {
                  w.timing.ui.start(Surface.drawer);
                  Scaffold.of(ctx).openDrawer();
                },
                icon: const Icon(Icons.menu_rounded),
              ),
            ),
      title: Builder(
        builder: (ctx) {
          final title = Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                chat?.title ?? 'Code Assitant',
                style: const TextStyle(
                  fontWeight: FontWeight.w600,
                  fontSize: 17,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              Row(
                children: [
                  Semantics(
                    label: w.error.isEmpty ? '已连接' : '连接需要检查',
                    child: StatusDot(
                      tone: w.error.isEmpty ? StatusTone.ok : StatusTone.warn,
                      size: 7,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      [
                        w.entry?.name ?? '已连接',
                        if (chat != null) chat.project,
                      ].join('  ·  '),
                      style: TextStyle(
                        fontSize: 13,
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ],
          );
          if (!target.current) return title;
          return Tooltip(
            message: '会话详情与工作区',
            child: InkWell(
              borderRadius: BorderRadius.circular(10),
              onTap: () {
                if (target.current) {
                  w.timing.ui.start(Surface.workspace);
                  Scaffold.of(ctx).openEndDrawer();
                }
              },
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 48),
                child: Align(alignment: Alignment.centerLeft, child: title),
              ),
            ),
          );
        },
      ),
      actions: [
        if (target.allows(WorkspaceTool.files))
          IconButton(
            tooltip: '项目工作台',
            onPressed: () => target.launch(context, WorkspaceTool.files),
            icon: const Icon(Icons.folder_outlined, size: 22),
          ),
        if (w.recovery.compose && w.entry?.create == true)
          IconButton(
            tooltip: '新建对话',
            onPressed: w.busy ? null : () => newChat(context, w),
            icon: const Icon(Icons.edit_square, size: 21),
          ),
        PopupMenuButton<String>(
          key: ValueKey((target.ticket, target.binding)),
          tooltip: '更多操作',
          onOpened: () => w.timing.ui.start(Surface.menu),
          onSelected: (v) {
            if (v == 'search' && w.view != null) {
              final ticket = w.generation;
              Navigator.push(
                context,
                MaterialPageRoute<void>(
                  builder: (_) => MessageSearch(w, ticket),
                ),
              );
            }
            for (final tool in WorkspaceTool.values) {
              if (v == tool.name) target.launch(context, tool);
            }
            if (v == 'save') saveOffline(context, w);
            if (v == 'offline') offlinePage(context, w, w.host);
            if (v == 'refresh') {
              w.entry == null ? w.reconnect() : w.refreshOnline();
            }
            if (v == 'exit') w.disconnect();
            if (v == 'settings') settings(context, w);
          },
          itemBuilder: (_) => [
            if (w.view != null)
              const PopupMenuItem(value: 'search', child: Text('搜索对话内容')),
            for (final tool in const [
              WorkspaceTool.side,
              WorkspaceTool.terminal,
              WorkspaceTool.tasks,
            ])
              if (target.allows(tool))
                PopupMenuItem(
                  value: tool.name,
                  child: Text(target.label(tool)),
                ),
            if (w.archiveAvailable && w.view != null && w.messages.isNotEmpty)
              const PopupMenuItem(value: 'save', child: Text('保存离线记录')),
            if (w.archiveAvailable)
              const PopupMenuItem(value: 'offline', child: Text('离线记录')),
            const PopupMenuItem(value: 'refresh', child: Text('刷新')),
            const PopupMenuItem(value: 'settings', child: Text('设置')),
            const PopupMenuItem(value: 'exit', child: Text('切换电脑')),
          ],
        ),
      ],
    );
  }

  int toolMask(WorkspaceTarget target) => WorkspaceTool.values.fold(
    0,
    (mask, tool) => target.allows(tool) ? mask | (1 << tool.index) : mask,
  );
}

class ConnectPage extends StatefulWidget {
  const ConnectPage(this.w, {super.key, this.onInteract});
  final VoidCallback? onInteract;
  final Workbench w;
  @override
  State<ConnectPage> createState() => _ConnectPageState();
}

class _ConnectPageState extends State<ConnectPage> {
  final address = TextEditingController();
  @override
  void dispose() {
    address.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final w = widget.w, c = Theme.of(context).colorScheme;
    final working = w.phase.isNotEmpty;
    return Listener(
      onPointerDown: (_) => widget.onInteract?.call(),
      child: Scaffold(
        body: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(26),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 440),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Align(
                      alignment: Alignment.centerLeft,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: c.primary,
                          borderRadius: BorderRadius.circular(17),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.all(13),
                          child: Icon(
                            Icons.terminal_rounded,
                            size: 34,
                            color: c.onPrimary,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 24),
                    const Text(
                      'Code Assitant',
                      style: TextStyle(
                        fontSize: 30,
                        fontWeight: FontWeight.w700,
                        letterSpacing: -1,
                      ),
                    ),
                    const SizedBox(height: 10),
                    Text(
                      '通过 Tailscale 私网继续电脑上的编程对话。',
                      style: TextStyle(
                        fontSize: 16,
                        height: 1.55,
                        color: c.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 32),
                    if (w.removingComputer)
                      const LinearProgressIndicator()
                    else if (!working) ...[
                      if (w.error.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 12),
                          child: Semantics(
                            liveRegion: true,
                            child: Text(
                              w.error,
                              style: TextStyle(color: c.error),
                            ),
                          ),
                        ),
                      for (final name in w.computers) ...[
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: const Icon(Icons.computer_outlined),
                          title: Text(
                            w.alias(name).isEmpty ? name : w.alias(name),
                          ),
                          subtitle: w.alias(name).isEmpty ? null : Text(name),
                          onTap: w.namingComputer
                              ? null
                              : () => w.connect('https://$name'),
                          trailing: IconButton(
                            tooltip: '移除电脑',
                            icon: const Icon(Icons.remove_circle_outline),
                            onPressed: () async {
                              final ticket = w.connection;
                              final retain = await removeComputerDialog(
                                context,
                                w,
                                name,
                              );
                              if (retain != null &&
                                  context.mounted &&
                                  ticket == w.connection &&
                                  WidgetsBindingState.foreground) {
                                try {
                                  await w.remove(name, retain: retain);
                                } catch (_) {
                                  if (context.mounted) {
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      const SnackBar(
                                        content: Text('移除未完成，请检查本机存储后重试'),
                                      ),
                                    );
                                  }
                                }
                              }
                            },
                          ),
                        ),
                        Wrap(
                          children: [
                            TextButton.icon(
                              onPressed: w.namingComputer
                                  ? null
                                  : () => renameComputer(context, w, name),
                              icon: const Icon(Icons.edit_outlined),
                              label: const Text('重命名电脑'),
                            ),
                            TextButton.icon(
                              onPressed: w.namingComputer
                                  ? null
                                  : () async {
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
                                        await w.resetAuthorization(
                                          name,
                                          ticket,
                                        );
                                        message = '已重置，请点按电脑重新授权';
                                      } catch (_) {
                                        message = '授权重置未确认，请核对后重试';
                                      }
                                      if (context.mounted) {
                                        ScaffoldMessenger.of(
                                          context,
                                        ).showSnackBar(
                                          SnackBar(content: Text(message)),
                                        );
                                      }
                                    },
                              icon: const Icon(Icons.key_off_outlined),
                              label: const Text('重置授权'),
                            ),
                            if (w.library.supported)
                              Align(
                                alignment: Alignment.centerLeft,
                                child: TextButton.icon(
                                  onPressed: () =>
                                      offlinePage(context, w, name),
                                  icon: const Icon(Icons.offline_pin_outlined),
                                  label: Text(
                                    '离线记录 · ${w.computerLabel(name)}',
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ],
                      TextField(
                        controller: address,
                        onChanged: (_) => widget.onInteract?.call(),
                        autocorrect: false,
                        keyboardType: TextInputType.url,
                        onSubmitted: w.connect,
                        decoration: InputDecoration(
                          labelText: '电脑的 Serve 地址',
                          hintText: 'https://computer.example.ts.net',
                          filled: true,
                          fillColor: c.surfaceContainerLow,
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(16),
                            borderSide: BorderSide.none,
                          ),
                        ),
                      ),
                      const SizedBox(height: 16),
                      FilledButton.icon(
                        onPressed: () => w.connect(address.text),
                        icon: const Icon(Icons.arrow_forward_rounded),
                        label: const Text('连接电脑'),
                        style: FilledButton.styleFrom(
                          minimumSize: const Size(0, 52),
                        ),
                      ),
                      const SizedBox(height: 14),
                      Text(
                        '首次连接时，请在浏览器中授权，然后返回应用。',
                        style: TextStyle(
                          fontSize: 13,
                          color: c.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 12),
                      if (w.io is DeviceVerification && w.library.supported)
                        TextButton.icon(
                          onPressed: w.namingComputer
                              ? null
                              : () => Navigator.push(
                                  context,
                                  MaterialPageRoute<void>(
                                    builder: (_) =>
                                        RetainedPage(w, w.connection),
                                  ),
                                ),
                          icon: const Icon(Icons.lock_outline),
                          label: const Text('已移除电脑与旧账号的离线记录'),
                        ),
                      RecoveryPanel(w),
                    ] else ...[
                      const LinearProgressIndicator(),
                      const SizedBox(height: 20),
                      if (w.restoringComputer) ...[
                        Text(
                          '正在恢复上次连接',
                          style: Theme.of(context).textTheme.titleMedium,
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
            ),
          ),
        ),
      ),
    );
  }
}

class RecoveryPanel extends StatelessWidget {
  const RecoveryPanel(this.w, {super.key});
  final Workbench w;
  @override
  Widget build(BuildContext context) {
    final r = w.recovery;
    final disabled = w.savingRecovery || w.recoveryError.isNotEmpty;
    return ExpansionTile(
      tilePadding: EdgeInsets.zero,
      leading: const Icon(Icons.tune),
      title: const Text('故障排查'),
      subtitle: w.recoveryError.isEmpty ? null : Text(w.recoveryError),
      children: [
        StartupSwitch(w),
        TimingTile(w.timing),
        const Text('只影响本机，下次连接生效。已保存的历史、草稿和私网授权会保留。'),
        if (w.savingRecovery) const LinearProgressIndicator(),
        if (w.recoveryError.isNotEmpty)
          Wrap(
            children: [
              TextButton(
                onPressed: w.savingRecovery ? null : () => w.setRecovery(null),
                child: const Text('重新读取'),
              ),
              TextButton(
                onPressed: w.savingRecovery
                    ? null
                    : () => w.setRecovery(const RecoverySettings()),
                child: const Text('恢复默认设置'),
              ),
            ],
          ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('启动时预览本机记录'),
          subtitle: const Text('打开上次对话时，核验身份和消息版本后先显示已保存的只读文字。'),
          value: r.preview,
          onChanged: disabled
              ? null
              : (v) => w.setRecovery(r.change(preview: v)),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('允许增量读取对话'),
          subtitle: const Text('关闭后，每次刷新都读取完整的最近一页。'),
          value: r.delta,
          onChanged: disabled ? null : (v) => w.setRecovery(r.change(delta: v)),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('在线聊天操作'),
          subtitle: const Text('关闭后暂停主聊和侧聊的发送、审批、停止及项目终端，仍可使用项目文件和 Git。'),
          value: r.compose,
          onChanged: disabled
              ? null
              : (v) => w.setRecovery(r.change(compose: v)),
        ),
      ],
    );
  }
}

class StartupPreview extends StatelessWidget {
  const StartupPreview(this.w, {super.key});
  final Workbench w;
  @override
  Widget build(BuildContext context) => SafeArea(
    top: false,
    child: Column(
      children: [
        const LinearProgressIndicator(),
        const ListTile(
          leading: Icon(Icons.offline_pin_outlined),
          title: Text('本机预览 · 只读'),
          subtitle: Text('正在读取在线对话…'),
        ),
        Expanded(
          child: ListView.builder(
            reverse: true,
            padding: const EdgeInsets.all(18),
            itemCount: w.previewRows.length,
            itemBuilder: (context, i) {
              final row = w.previewRows[i];
              return Padding(
                padding: const EdgeInsets.only(bottom: 18),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      row['role'] == 'user' ? inputAuthor(row) : '回复',
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.primary,
                      ),
                    ),
                    Text(
                      str(row['text']),
                      style: TextStyle(
                        height: 1.55,
                        fontSize: w.preferences.fontSize.toDouble(),
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        ),
      ],
    ),
  );
}

// The local surface has no live controls, file resolver or gateway cursor.
class RecoverySurface extends StatefulWidget {
  const RecoverySurface(this.w, {required this.onCancel, super.key});
  final Workbench w;
  final VoidCallback onCancel;
  @override
  State<RecoverySurface> createState() => _RecoverySurfaceState();
}

class _RecoverySurfaceState extends State<RecoverySurface> {
  Timer? timer;
  bool slow = false;
  @override
  void initState() {
    super.initState();
    timer = Timer(const Duration(milliseconds: 800), () {
      if (mounted) setState(() => slow = true);
    });
  }

  @override
  void dispose() {
    timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final w = widget.w,
        local = w.launchReading,
        c = Theme.of(context).colorScheme;
    final failed = w.error.isNotEmpty && w.phase.isEmpty && !w.connected;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) widget.onCancel();
      },
      child: Scaffold(
        appBar: AppBar(
          toolbarHeight: MediaQuery.textScalerOf(context).scale(16) > 23
              ? 90
              : 58,
          leading: IconButton(
            tooltip: '返回连接页',
            onPressed: widget.onCancel,
            icon: const Icon(Icons.arrow_back_rounded),
          ),
          titleSpacing: 0,
          title: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                local?.title ?? 'Code Assitant',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w600,
                ),
              ),
              if (local == null && slow && w.host.isNotEmpty)
                Text(
                  w.host,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 13, color: c.onSurfaceVariant),
                ),
              if (local != null)
                Text(
                  failed ? '离线 · 只读' : '本机预览 · 只读',
                  style: TextStyle(fontSize: 13, color: c.onSurfaceVariant),
                ),
            ],
          ),
        ),
        body: SafeArea(
          top: false,
          child: Column(
            children: [
              Expanded(
                child: local == null
                    ? const SizedBox.expand()
                    : _LocalMessages(local, key: ObjectKey(local)),
              ),
              Container(
                margin: const EdgeInsets.fromLTRB(12, 4, 12, 8),
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 8,
                ),
                constraints: const BoxConstraints(minHeight: 110),
                decoration: BoxDecoration(
                  color: c.surfaceContainerLow,
                  borderRadius: BorderRadius.circular(24),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        failed
                            ? '暂时离线'
                            : slow
                            ? '正在恢复上次连接'
                            : '',
                        style: TextStyle(color: c.onSurfaceVariant),
                      ),
                    ),
                    if (failed)
                      TextButton(
                        onPressed: w.retryReading,
                        child: const Text('重试'),
                      )
                    else if (slow)
                      TextButton(
                        onPressed: widget.onCancel,
                        child: const Text('取消连接'),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _LocalMessages extends StatefulWidget {
  const _LocalMessages(this.local, {super.key});
  final LaunchReading local;
  @override
  State<_LocalMessages> createState() => _LocalMessagesState();
}

class _LocalMessagesState extends State<_LocalMessages> {
  late final scroll = ScrollController(
    initialScrollOffset: widget.local.mark?.offset ?? 0,
    keepScrollOffset: false,
  );
  @override
  void dispose() {
    scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final local = widget.local, c = Theme.of(context).colorScheme;
    final size = local.prefs.fontSize.toDouble();
    final bottom = local.mark == null && local.rows.length == 10;
    return ListView.builder(
      controller: scroll,
      padding: EdgeInsets.zero,
      reverse: bottom,
      itemCount: local.rows.length,
      itemBuilder: (context, i) {
        final index = bottom ? local.rows.length - 1 - i : i;
        final row = local.rows[index], user = row['role'] == 'user';
        return Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
          child: Column(
            crossAxisAlignment: user
                ? CrossAxisAlignment.end
                : CrossAxisAlignment.start,
            children: [
              if (user)
                LayoutBuilder(
                  builder: (_, limits) => Container(
                    constraints: BoxConstraints(
                      maxWidth: limits.maxWidth * .84,
                    ),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 12,
                    ),
                    decoration: BoxDecoration(
                      color: c.primaryContainer.withValues(alpha: .58),
                      borderRadius: BorderRadius.circular(18),
                    ),
                    child: SelectableText(
                      str(row['text']),
                      style: TextStyle(fontSize: size, height: 1.55),
                    ),
                  ),
                )
              else
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: markdown(
                    context,
                    str(row['text']),
                    fontSize: size,
                    localOnly: true,
                  ).toList(),
                ),
              if (str(row['summary']).isNotEmpty)
                Align(
                  alignment: Alignment.centerLeft,
                  child: Padding(
                    padding: const EdgeInsets.only(
                      top: 16,
                      bottom: 16,
                      left: 8,
                    ),
                    child: Text(
                      str(row['summary']),
                      style: TextStyle(color: c.onSurfaceVariant, fontSize: 14),
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}
