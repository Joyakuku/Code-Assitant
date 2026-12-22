import 'release_page.dart';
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
import 'settings_page.dart' show StartupSwitch;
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
    runtime = w.runtime;
    port = w.alerts;
    port?.listen(() {
      // A real notification supersedes a pending automatic connection.
      // Duplicate lifecycle callbacks alone must not cancel the first read.
      runtime.notification++;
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
  late final SessionRuntime runtime;
  bool launch = true, preparing = true;
  int get intent => runtime.intent;
  int get notification => runtime.notification;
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
        if (!mounted ||
            !WidgetsBindingState.foreground ||
            ticket != intent ||
            alert != notification) {
          return;
        }
        final generation = w.generation;
        final route = await port!.take();
        if (!mounted ||
            !WidgetsBindingState.foreground ||
            ticket != intent ||
            alert != notification ||
            generation != w.generation) {
          return;
        }
        if (route != null) {
          launch = false;
          finishPreparation();
          if (w.restoringComputer || w.resumingScreen && w.view == null) {
            final original = w.connection;
            // Keep the current host for the existing cross-computer confirmation.
            await w.disconnect(pause: w.resumingScreen);
            if (!mounted ||
                !WidgetsBindingState.foreground ||
                ticket != intent ||
                alert != notification ||
                w.connection != original + 1) {
              return;
            }
          }
          final opened = await w.openAlert(
            route,
            foreground: () =>
                mounted &&
                ticket == intent &&
                alert == notification &&
                WidgetsBindingState.foreground,
            confirmSwitch: (target) => confirm(
              context,
              '切换电脑？',
              '通知来自 $target。切换会断开当前电脑，保留已保存的草稿和记录。临时侧聊的本机内容和未提交的回答会清除。',
              '切换电脑',
            ),
          );
          if (!mounted ||
              ticket != intent ||
              alert != notification ||
              !WidgetsBindingState.foreground) {
            return;
          }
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
      if (!mounted ||
          ticket != intent ||
          alert != notification ||
          !WidgetsBindingState.foreground) {
        return;
      }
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
      if (again) {
        again = false;
        unawaited(resume());
      } else if (mounted &&
          ticket == intent &&
          alert == notification &&
          WidgetsBindingState.foreground &&
          w.suspended) {
        unawaited(w.resumeSession());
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
    if (state == AppLifecycleState.inactive) return;
    if (state == AppLifecycleState.resumed) {
      if (w.showWindow()) unawaited(resume());
      return;
    }
    final detached = state == AppLifecycleState.detached;
    if (!detached && !runtime.hidden) {
      launch = false;
      finishPreparation();
    }
    w.hideWindow(detached: detached);
  }

  @override
  void didHaveMemoryPressure() => ref.read(workbenchProvider).trimMemory();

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
    final local = w.displayReading;
    if (w.view == null && local == null) {
      _conversation = null;
      _readingKey = null;
      _bar = null;
      _barKey = null;
      _barDisplay = null;
      if (!w.connected) {
        _side = null;
        _sideKey = null;
      }
    }
    if (local == null &&
        (w.pickerPaused ||
            w.view == null &&
                (w.restoringComputer ||
                    w.resumingScreen ||
                    w.awaitingResume ||
                    w.suspended ||
                    (preparing && w.connection == 0 && w.error.isEmpty)))) {
      return RecoverySurface(
        w,
        onCancel: () {
          launch = false;
          runtime.intent++;
          finishPreparation();
          unawaited(w.disconnect());
        },
      );
    }
    if (!w.connected && local == null) {
      return ConnectPage(
        w,
        onInteract: () {
          launch = false;
          runtime.intent++;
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
    if (local == null && _sideKey != sideKey) {
      _sideKey = sideKey;
      _side = Sidebar(w, wide, key: ValueKey(w.entry));
    }
    // Keep the drawer route while its contents change. The live Sidebar
    // owns subscriptions and actions that cannot be reused while parked.
    final side = local == null ? _side! : _ReadingSidebar(w, local);
    final target = local == null ? WorkspaceTarget(w) : null;
    final retained =
        local?.mountedRows != null && local?.editorKey == _barDisplay?.key
        ? _barDisplay
        : null;
    return Scaffold(
      drawerEdgeDragWidth: 56,
      onDrawerChanged: (open) => w.quota.drawer(open && local == null),
      endDrawer: target != null && target.current
          ? WorkspaceDrawer(target)
          : null,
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
                if (local != null)
                  AppBar(
                    automaticallyImplyLeading: false,
                    centerTitle: false,
                    titleSpacing: wide ? 18 : 0,
                    toolbarHeight: largeType ? 90 : 58,
                    leading: wide ? null : _drawerButton(w),
                    title: _heading(
                      retained?.title ?? local.title,
                      w.error.isNotEmpty
                          ? '暂时离线'
                          : retained?.subtitle ?? '正在恢复连接',
                      w.error.isNotEmpty ? StatusTone.warn : StatusTone.idle,
                      w.error.isNotEmpty ? '暂时离线' : '正在恢复连接',
                    ),
                    actions: [
                      if (retained?.files == true)
                        const IconButton(
                          onPressed: null,
                          icon: Icon(Icons.folder_outlined, size: 22),
                        ),
                      if (retained?.create == true)
                        const IconButton(
                          onPressed: null,
                          icon: Icon(Icons.edit_square, size: 21),
                        ),
                      if (retained != null) _searchButton(null),
                    ],
                  )
                else
                  topBar(w, target!, wide, largeType),
                if (w.error.isNotEmpty && local == null)
                  ListTile(
                    leading: const Icon(Icons.info_outline),
                    title: Text(w.error),
                    trailing: TextButton(
                      onPressed: w.reconnect,
                      child: const Text('重连'),
                    ),
                  ),
                Expanded(
                  child: local != null
                      ? conversation(w)
                      : w.previewRows.isNotEmpty && w.view == null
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
      w.displayReading,
      w.displayReading?.input,
      w.displayReading?.editable,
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
        key: ValueKey((
          w.displayReading?.editorKey ?? w.draftKey,
          w.navigation,
        )),
      );
    }
    return _conversation!;
  }

  Object? _sideKey;
  Widget? _side;
  Object? _barKey;
  Widget? _bar;
  // Keep only presentation values for the same mounted reader. Never reuse
  // a live menu, WorkspaceTarget or callback after the transport is parked.
  ({String key, String title, String subtitle, bool files, bool create})?
  _barDisplay;

  Widget _heading(
    String name,
    String subtitle,
    StatusTone tone,
    String status,
  ) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(
        name,
        style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 17),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      Row(
        children: [
          Semantics(
            label: status,
            child: StatusDot(tone: tone, size: 7),
          ),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              subtitle,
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

  Widget _drawerButton(Workbench w) => Builder(
    builder: (ctx) => IconButton(
      tooltip: '对话列表',
      onPressed: () {
        w.timing.ui.start(Surface.drawer);
        Scaffold.of(ctx).openDrawer();
      },
      icon: ReleaseBadge(w.releases, Icons.menu_rounded),
    ),
  );

  Widget _searchButton(WorkspaceTarget? target) => IconButton(
    tooltip: '搜索对话内容',
    icon: const Icon(Icons.search_rounded),
    onPressed: target == null || !target.current
        ? null
        : () {
            if (!target.current) return;
            target.w.timing.ui.start(Surface.search);
            Navigator.push(
              context,
              MaterialPageRoute<void>(
                builder: (_) => MessageSearch(target.w, target.ticket),
              ),
            );
          },
  );

  Widget topBar(
    Workbench w,
    WorkspaceTarget target,
    bool wide,
    bool largeType,
  ) {
    final chat = w.selected;
    final files = target.allows(WorkspaceTool.files);
    final create = w.recovery.compose && w.entry?.create == true;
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
            files,
            create,
            w.error,
          )
        : null;
    if (key != null && key == _barKey && _bar != null) {
      return _bar!;
    }
    _barKey = key;
    final name = chat?.title ?? 'Code Assitant';
    final subtitle = [
      w.entry?.name ?? '已连接',
      if (chat != null) chat.project,
    ].join('  ·  ');
    _barDisplay = target.current
        ? (
            key: w.draftKey,
            title: name,
            subtitle: subtitle,
            files: files,
            create: create,
          )
        : null;
    return _bar = AppBar(
      automaticallyImplyLeading: false,
      toolbarHeight: largeType ? 90 : 58,
      centerTitle: false,
      titleSpacing: wide ? 18 : 0,
      leading: wide ? null : _drawerButton(w),
      title: Builder(
        builder: (ctx) {
          final title = _heading(
            name,
            subtitle,
            w.error.isEmpty ? StatusTone.ok : StatusTone.warn,
            w.error.isEmpty ? '已连接' : '连接需要检查',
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
        if (files)
          IconButton(
            tooltip: '项目工作台',
            onPressed: () => target.launch(context, WorkspaceTool.files),
            icon: const Icon(Icons.folder_outlined, size: 22),
          ),
        if (create)
          IconButton(
            tooltip: '新建对话',
            onPressed: w.busy ? null : () => newChat(context, w),
            icon: const Icon(Icons.edit_square, size: 21),
          ),
        _searchButton(target),
      ],
    );
  }
}

// Only the current reader has a local disclosure grant. Rebuild the
// full directory from the verified connection when the handoff completes.
class _ReadingSidebar extends StatelessWidget {
  const _ReadingSidebar(this.w, this.local);
  final Workbench w;
  final LaunchReading local;

  Future<void> _switchComputer(BuildContext context) async {
    final ticket = w.connection;
    if (!identical(w.displayReading, local)) return;
    final leave = await confirm(
      context,
      '切换电脑？',
      '将退出当前对话并返回电脑列表。恢复期间新输入的文字可能会丢失。',
      '返回电脑列表',
    );
    if (!leave ||
        !context.mounted ||
        w.connection != ticket ||
        !identical(w.displayReading, local)) {
      return;
    }
    await w.disconnect();
  }

  @override
  Widget build(BuildContext context) {
    final offline = w.error.isNotEmpty && !w.connected && w.phase.isEmpty;
    final theme = Theme.of(context);
    return ColoredBox(
      color: theme.colorScheme.surfaceContainerLow,
      child: SafeArea(
        child: ListView(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 16),
          children: [
            ListTile(
              title: Text('对话列表', style: theme.textTheme.titleLarge),
              subtitle: Text(offline ? '暂时离线' : '正在恢复连接'),
            ),
            ListTile(
              selected: true,
              leading: const Icon(Icons.chat_bubble_outline_rounded),
              title: Text(
                local.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (offline)
              ListTile(
                leading: const Icon(Icons.refresh_rounded),
                title: const Text('重试连接'),
                onTap: w.retryReading,
              ),
            const Divider(),
            ListTile(
              leading: const Icon(Icons.computer_rounded),
              title: const Text('切换电脑'),
              onTap: () => _switchComputer(context),
            ),
          ],
        ),
      ),
    );
  }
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
  final editor = TextEditingController();
  final fieldKey = GlobalKey();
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
    editor.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final w = widget.w, c = Theme.of(context).colorScheme;
    final size = MediaQuery.sizeOf(context);
    final wide = size.width >= 760 && size.shortestSide >= 600;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) widget.onCancel();
      },
      child: Scaffold(
        body: Row(
          children: [
            if (wide) ...[
              const SizedBox(width: 306),
              const VerticalDivider(width: 1),
            ],
            Expanded(
              child: Column(
                children: [
                  AppBar(
                    automaticallyImplyLeading: false,
                    centerTitle: false,
                    toolbarHeight:
                        MediaQuery.textScalerOf(context).scale(16) > 23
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
                          'Code Assitant',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        Text(
                          slow && w.host.isNotEmpty ? w.host : ' ',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 13,
                            color: c.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Expanded(
                    child: SafeArea(
                      top: false,
                      child: LayoutBuilder(
                        builder: (context, room) => Column(
                          children: [
                            Expanded(
                              child: Center(
                                child: w.awaitingResume
                                    ? const Text('暂时离线，请重试连接')
                                    : slow
                                    ? TextButton(
                                        onPressed: widget.onCancel,
                                        child: const Text('取消连接'),
                                      )
                                    : null,
                              ),
                            ),
                            ConstrainedBox(
                              constraints: BoxConstraints(
                                maxHeight: room.maxHeight * .82,
                              ),
                              child: RestoringComposer(
                                w,
                                null,
                                editor,
                                fieldKey,
                                null,
                                showStatus: slow,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
