import 'release_page.dart';
import 'dialogs.dart' show newChat;
import 'session_menu.dart';
import 'settings_page.dart';
import 'quota_page.dart';
import 'preferences.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'gateway.dart';
import 'workbench.dart';
import 'catalog.dart';
import 'activity_feed.dart';
import 'transport.dart';
import 'package:flutter/foundation.dart' show listEquals, mapEquals;

class Sidebar extends StatefulWidget {
  const Sidebar(this.w, this.wide, {super.key});
  final Workbench w;
  final bool wide;
  @override
  State<Sidebar> createState() => _SidebarState();
}

class _SidebarState extends State<Sidebar> {
  String query = '', failure = '', source = '';
  bool onlyPinned = false,
      onlyUnread = false,
      onlyRunning = false,
      onlyAwaiting = false;
  bool get filtered =>
      source.isNotEmpty ||
      onlyPinned ||
      onlyUnread ||
      onlyRunning ||
      onlyAwaiting;
  Future<void> filters(List<String> sources) async {
    final w = widget.w, connection = w.connection, entry = w.entry;
    var pinned = onlyPinned,
        unread = onlyUnread,
        running = onlyRunning,
        awaiting = onlyAwaiting,
        selected = source;
    final applied = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: false,
      constraints: BoxConstraints.tightFor(
        width: MediaQuery.sizeOf(context).width,
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, change) => DraggableScrollableSheet(
          expand: false,
          minChildSize: .5,
          initialChildSize: .5,
          maxChildSize: .85,
          snap: true,
          builder: (context, scroll) => SafeArea(
            top: false,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Center(
                  child: Container(
                    margin: const EdgeInsets.symmetric(vertical: 12),
                    width: 36,
                    height: 4,
                    decoration: BoxDecoration(
                      color: Theme.of(ctx).colorScheme.outlineVariant,
                      borderRadius: BorderRadius.circular(4),
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          '筛选对话',
                          style: Theme.of(ctx).textTheme.titleLarge,
                        ),
                      ),
                      IconButton(
                        tooltip: '关闭筛选',
                        onPressed: () => Navigator.pop(ctx, false),
                        icon: const Icon(Icons.close_rounded, size: 20),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: ListView(
                    controller: scroll,
                    padding: const EdgeInsets.all(16),
                    children: [
                      Text('状态', style: Theme.of(ctx).textTheme.labelLarge),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        runSpacing: 4,
                        children: [
                          FilterChip(
                            label: const Text('仅置顶'),
                            selected: pinned,
                            onSelected: (v) => change(() => pinned = v),
                          ),
                          FilterChip(
                            label: const Text('仅未读'),
                            selected: unread,
                            onSelected: (v) => change(() => unread = v),
                          ),
                          FilterChip(
                            label: const Text('仅运行中'),
                            selected: running,
                            onSelected: (v) => change(() {
                              running = v;
                              if (v) awaiting = false;
                            }),
                          ),
                          FilterChip(
                            label: const Text('仅待回应'),
                            selected: awaiting,
                            onSelected: (v) => change(() {
                              awaiting = v;
                              if (v) running = false;
                            }),
                          ),
                        ],
                      ),
                      if (sources.isNotEmpty) ...[
                        const SizedBox(height: 12),
                        Text('来源', style: Theme.of(ctx).textTheme.labelLarge),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 8,
                          runSpacing: 4,
                          children: [
                            ChoiceChip(
                              label: const Text('全部'),
                              selected: selected.isEmpty,
                              onSelected: (_) => change(() => selected = ''),
                            ),
                            for (final name in sources)
                              ChoiceChip(
                                label: Text(name),
                                selected: selected == name,
                                onSelected: (yes) =>
                                    change(() => selected = yes ? name : ''),
                              ),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
                const Divider(height: 1),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                  child: Row(
                    children: [
                      Expanded(
                        child: OutlinedButton(
                          onPressed: () => change(() {
                            pinned = unread = running = awaiting = false;
                            selected = '';
                          }),
                          child: const Text('重置'),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        flex: 2,
                        child: FilledButton(
                          onPressed: () => Navigator.pop(ctx, true),
                          child: const Text('应用筛选'),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    if (applied == true &&
        mounted &&
        connection == w.connection &&
        entry == w.entry) {
      setState(() {
        onlyPinned = pinned;
        onlyUnread = unread;
        onlyRunning = running;
        onlyAwaiting = awaiting;
        source = selected;
      });
    }
  }

  final _rail = Object();
  Object? _catalogKey;
  // A drawer can first mount as a wide sidebar while the reader is local.
  List<CatalogGroup> _groups = const [];
  List<String> _sources = const [];
  List<Chat> remote = [];
  List<String> observed = [];
  ActivityFeed? feed;
  Map<String, Activity> states = {};
  int selection = -1;
  bool get online =>
      widget.w.connected &&
      !widget.w.suspended &&
      !widget.w.pickerPaused &&
      widget.w.error.isEmpty;
  Activity stateFor(Chat chat) {
    if (!online || !canObserve(chat.row)) return Activity.none;
    return chat.entry.deep
        ? activityOf(chat.row)
        : states[chat.id] ?? Activity.none;
  }

  void observe(List<String> ids, {bool force = false}) {
    final w = widget.w, entry = w.entry;
    if (!force && selection == w.generation && listEquals(ids, observed)) {
      return;
    }
    feed?.close();
    feed = null;
    selection = w.generation;
    observed = ids;
    states = {};
    if (ids.isEmpty || entry == null || entry.deep) return;
    feed = ActivityFeed(
      w.api,
      entry,
      ids,
      () => mounted && online && selection == w.generation && entry == w.entry,
      (next) {
        if (!mapEquals(states, next)) setState(() => states = next);
      },
    )..start();
  }

  Timer? delay;
  int revision = 0, offset = 0;
  bool loading = false, more = false;
  final search = TextEditingController();
  final collapsed = <String>{};

  @override
  void initState() {
    super.initState();
    widget.w.rail(_rail, true);
  }

  @override
  void didUpdateWidget(Sidebar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.w != widget.w) {
      oldWidget.w.rail(_rail, false);
      widget.w.rail(_rail, true);
    }
  }

  @override
  void dispose() {
    widget.w.rail(_rail, false);
    delay?.cancel();
    feed?.close();
    search.dispose();
    super.dispose();
  }

  void changeQuery(String input) {
    delay?.cancel();
    ++revision;
    setState(() {
      query = input.trim();
      remote = [];
      offset = 0;
      more = false;
      failure = '';
      loading = query.isNotEmpty && widget.w.entry?.deep == false;
    });
    if (loading) {
      delay = Timer(const Duration(milliseconds: 300), () => fetch(0));
    }
  }

  void _openCreation() {
    final w = widget.w, page = Scaffold.of(context);
    if (!w.canOpenCreation ||
        w.writePermit == null ||
        ModalRoute.isCurrentOf(page.context) != true) {
      return;
    }
    FocusScope.of(context).unfocus();
    if (!widget.wide && page.hasDrawer) {
      if (!page.isDrawerOpen) return;
      page.closeDrawer();
    }
    // A narrow drawer unmounts its contents while the project picker is
    // open. Its permission checks must be owned by the underlying page.
    unawaited(newChat(page.context, w));
  }

  Widget _conversationSearch(ColorScheme colors) => Padding(
    padding: const EdgeInsets.only(top: 6, bottom: 4),
    child: Material(
      key: const ValueKey('conversation-search'),
      color: colors.brightness == Brightness.dark
          ? colors.surfaceContainerHigh
          : colors.surface,
      shape: const StadiumBorder(),
      clipBehavior: Clip.antiAlias,
      child: Row(
        children: [
          Expanded(
            child: TextField(
              controller: search,
              maxLength: 200,
              onChanged: changeQuery,
              textInputAction: TextInputAction.search,
              decoration: InputDecoration(
                hintText: '搜索对话',
                hintMaxLines: 1,
                hintStyle: TextStyle(color: colors.onSurfaceVariant),
                counterText: '',
                border: InputBorder.none,
                isDense: true,
                contentPadding: const EdgeInsets.symmetric(vertical: 10),
                prefixIcon: const Icon(Icons.search_rounded, size: 21),
                prefixIconColor: colors.onSurfaceVariant,
                prefixIconConstraints: const BoxConstraints(
                  minWidth: 44,
                  minHeight: 48,
                ),
                suffixIcon: search.text.isEmpty
                    ? null
                    : IconButton(
                        tooltip: '清除搜索',
                        icon: const Icon(Icons.clear_rounded, size: 20),
                        onPressed: () {
                          search.clear();
                          changeQuery('');
                        },
                      ),
              ),
            ),
          ),
          SizedBox(
            height: 20,
            child: VerticalDivider(
              width: 1,
              thickness: 1,
              color: colors.outlineVariant,
            ),
          ),
          IconButton(
            tooltip: '新建对话',
            style: IconButton.styleFrom(
              minimumSize: const Size.square(48),
              foregroundColor: colors.primary,
            ),
            onPressed: widget.w.canOpenCreation ? _openCreation : null,
            icon: const Icon(Icons.edit_square, size: 22),
          ),
        ],
      ),
    ),
  );

  Widget applicationPicker(Workbench w) {
    final ticket = w.connection;
    bool available() =>
        mounted &&
        w.connected &&
        w.connection == ticket &&
        !w.busy &&
        !w.projectBusy &&
        !w.recovering &&
        !w.suspended &&
        !w.pickerPaused;
    final colors = Theme.of(context).colorScheme;
    Widget button(Entry app) {
      final selected = app == w.entry;
      final label = app.deep && app.name == 'DeepSeek Harness'
          ? 'DSH'
          : app.name;
      return Semantics(
        selected: selected,
        child: TextButton.icon(
          key: ValueKey('application-${app.id}'),
          onPressed: available()
              ? () {
                  if (available() &&
                      app != w.entry &&
                      w.visibleEntries.contains(app)) {
                    w.choose(app);
                  }
                }
              : null,
          style: TextButton.styleFrom(
            minimumSize: const Size(48, 48),
            padding: const EdgeInsets.symmetric(horizontal: 10),
            shape: const StadiumBorder(),
            backgroundColor: selected ? colors.surface : Colors.transparent,
            foregroundColor: selected ? colors.primary : colors.onSurface,
            side: selected
                ? BorderSide(color: colors.primary)
                : BorderSide.none,
          ),
          icon: app.wsl || app.name.contains('CLI')
              ? const Icon(Icons.terminal_rounded, size: 20)
              : Image.asset(
                  'assets/${app.family}.png',
                  width: 20,
                  height: 20,
                  excludeFromSemantics: true,
                ),
          label: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 196),
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontWeight: selected ? FontWeight.w600 : FontWeight.normal,
              ),
            ),
          ),
        ),
      );
    }

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(children: [for (final app in w.visibleEntries) button(app)]),
    );
  }

  Future<void> fetch(int next) async {
    final w = widget.w, e = w.entry;
    if (e == null || e.deep) return;
    final ticket = ++revision, connection = w.connection;
    bool valid() =>
        mounted &&
        ticket == revision &&
        connection == w.connection &&
        e == w.entry;
    setState(() {
      loading = true;
      failure = '';
    });
    try {
      final result = await w.api.directory(e, query: query, offset: next);
      if (!valid()) return;
      remote = result.chats;
      more = result.more;
      offset = next;
    } catch (_) {
      if (valid()) failure = '搜索失败，点此重试';
    } finally {
      if (valid()) setState(() => loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final w = widget.w, c = Theme.of(context).colorScheme;

    final visible =
        online &&
        w.entry?.deep == false &&
        ModalRoute.isCurrentOf(context) == true &&
        TickerMode.of(context);
    final unread = w.preferences.unread;
    Object cacheKey() => (
      w.chats,
      remote,
      query,
      source,
      onlyPinned,
      onlyUnread,
      onlyRunning,
      onlyAwaiting,
      unread,
      states,
      online,
      visible,
      w.generation,
      w.entry,
    );
    if (!w.recovering && _catalogKey != cacheKey()) {
      final needle = query.toLowerCase();
      final found = <String, Chat>{
        for (final chat in remote) chat.key: chat,
        for (final chat in w.chats)
          if (needle.isEmpty ||
              '${chat.title} ${chat.project} ${str(chat.row['cwd'])}'
                  .toLowerCase()
                  .contains(needle))
            chat.key: chat,
      };
      observe(
        visible
            ? [
                for (final c in found.values)
                  if (canObserve(c.row)) c.id,
              ]
            : const [],
      );
      _sources = {
        if (source.isNotEmpty) source,
        for (final chat in [...remote, ...w.chats]) chat.source,
      }.toList()..sort();
      found.removeWhere(
        (key, chat) =>
            onlyPinned && chat.row['bridgePinned'] != true ||
            onlyUnread && !unread.contains(key) ||
            onlyRunning && stateFor(chat) != Activity.running ||
            onlyAwaiting && stateFor(chat) != Activity.awaiting ||
            source.isNotEmpty && source != chat.source,
      );
      _groups = catalog(found.values, stateFor);
      _catalogKey = cacheKey();
    }
    final groups = _groups, sources = _sources;
    final searching = query.isNotEmpty;
    final expanded = searching || filtered;
    final waiting = searching ? loading : w.loadingChats;
    VoidCallback? menuFor(Chat chat) {
      if (w.busy || w.projectBusy) return null;
      return () async {
        final inDirectory = w.chats.any((c) => c.key == chat.key);
        final original = sessionMenuIdentity(chat);
        final wasUnread = w.preferences.unread.contains(chat.key);
        final menuRevision = revision;
        bool matches() {
          if (!mounted ||
              menuRevision != revision ||
              wasUnread != w.preferences.unread.contains(chat.key)) {
            return false;
          }
          final row =
              w.chats.where((c) => c.key == chat.key).singleOrNull ??
              (inDirectory
                  ? null
                  : remote.where((c) => c.key == chat.key).singleOrNull);
          return row != null && sessionMenuIdentity(row) == original;
        }

        final changed = await sessionMenu(
          context,
          w,
          chat,
          sourceValid: matches,
        );
        if (mounted && changed && query.isNotEmpty) changeQuery(search.text);
      };
    }

    final computer = ListTile(
      leading: const Icon(Icons.computer_rounded),
      title: Text(
        w.computerLabel(w.host),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: const Text('切换电脑'),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            tooltip: '设置',
            icon: ReleaseBadge(w.releases, Icons.settings_outlined),
            onPressed: () => settings(context, w),
          ),
          QuotaShortcut(w.quota, open: () => settings(context, w, quota: true)),
        ],
      ),
      onTap: w.disconnect,
    );
    return ColoredBox(
      color: c.surfaceContainerLow,
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final compact =
                  constraints.maxHeight < 480 ||
                  MediaQuery.viewInsetsOf(context).bottom > 0 ||
                  MediaQuery.textScalerOf(context).scale(16) > 23;
              final entries = <Object>[
                for (final group in groups) ...[
                  group,
                  if (expanded || !collapsed.contains(group.key))
                    ...group.chats,
                ],
              ];
              return Column(
                children: [
                  Expanded(
                    child: CustomScrollView(
                      cacheExtent: 80,
                      keyboardDismissBehavior:
                          ScrollViewKeyboardDismissBehavior.onDrag,
                      slivers: [
                        SliverList.list(
                          children: [
                            Row(
                              children: [
                                Icon(Icons.terminal, color: c.primary),
                                const SizedBox(width: 10),
                                const Expanded(
                                  child: Text(
                                    'Code Assitant',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 18,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                ),
                                IconButton(
                                  tooltip: filtered ? '筛选对话，已应用' : '筛选对话',
                                  onPressed: () => filters(sources),
                                  icon: Badge(
                                    isLabelVisible: filtered,
                                    child: const Icon(
                                      Icons.filter_list_rounded,
                                    ),
                                  ),
                                ),
                                IconButton(
                                  tooltip: '刷新列表',
                                  onPressed: () {
                                    setState(
                                      () => observe(observed, force: true),
                                    );
                                    unawaited(
                                      w.requestDirectory(refreshApps: true),
                                    );
                                    w.refreshOnline();
                                  },
                                  icon: const Icon(Icons.refresh_rounded),
                                ),
                              ],
                            ),
                            applicationPicker(w),
                            _conversationSearch(c),
                          ],
                        ),
                        SliverList.builder(
                          itemCount: entries.length,
                          itemBuilder: (context, index) {
                            final item = entries[index];
                            if (item is CatalogGroup) {
                              final group = item;
                              return ListTile(
                                leading: Icon(
                                  group.pinned
                                      ? Icons.push_pin_outlined
                                      : Icons.folder_outlined,
                                  size: 18,
                                ),
                                title: Text(
                                  group.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 13,
                                    color: c.onSurfaceVariant,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                subtitle:
                                    group
                                        .summary(
                                          !expanded &&
                                              collapsed.contains(group.key),
                                        )
                                        .isEmpty
                                    ? null
                                    : Text(
                                        group.summary(
                                          !expanded &&
                                              collapsed.contains(group.key),
                                        ),
                                        style: Theme.of(
                                          context,
                                        ).textTheme.labelSmall,
                                      ),
                                trailing: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Text(
                                      '${group.chats.length}',
                                      style: Theme.of(
                                        context,
                                      ).textTheme.labelSmall,
                                    ),
                                    if (!expanded)
                                      Icon(
                                        collapsed.contains(group.key)
                                            ? Icons.expand_more
                                            : Icons.expand_less,
                                        size: 18,
                                      ),
                                  ],
                                ),
                                onTap: expanded
                                    ? null
                                    : () => setState(() {
                                        if (!collapsed.remove(group.key)) {
                                          collapsed.add(group.key);
                                        }
                                      }),
                              );
                            }
                            final chat = item as Chat;
                            return DecoratedBox(
                              key: ValueKey(chat.key),
                              decoration: BoxDecoration(
                                color: chat.key == w.selected?.key
                                    ? c.primaryContainer.withValues(alpha: .56)
                                    : null,
                                borderRadius: BorderRadius.circular(12),
                              ),
                              child: ListTile(
                                contentPadding: const EdgeInsets.only(left: 12),
                                horizontalTitleGap: 8,
                                minTileHeight: 52,
                                onLongPress: menuFor(chat),
                                selected: chat.key == w.selected?.key,
                                selectedTileColor: c.primaryContainer
                                    .withValues(alpha: .56),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(12),
                                ),
                                title: Text(
                                  chat.title,
                                  overflow: TextOverflow.ellipsis,
                                  maxLines: 1,
                                  style: const TextStyle(fontSize: 15),
                                ),
                                trailing: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    if (unread.contains(chat.key))
                                      Semantics(
                                        label: '未读',
                                        child: DecoratedBox(
                                          decoration: BoxDecoration(
                                            shape: BoxShape.circle,
                                            color: c.primary,
                                          ),
                                          child: const SizedBox.square(
                                            dimension: 8,
                                          ),
                                        ),
                                      ),
                                    if (stateFor(chat) != Activity.none)
                                      Padding(
                                        padding: const EdgeInsets.only(left: 5),
                                        child:
                                            stateFor(chat) == Activity.awaiting
                                            ? Container(
                                                constraints:
                                                    const BoxConstraints(
                                                      maxWidth: 78,
                                                    ),
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                      vertical: 2,
                                                      horizontal: 6,
                                                    ),
                                                decoration: BoxDecoration(
                                                  color: c.tertiaryContainer
                                                      .withValues(alpha: .55),
                                                  borderRadius:
                                                      BorderRadius.circular(14),
                                                ),
                                                child: Text(
                                                  '待回应',
                                                  maxLines: 1,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                  style: TextStyle(
                                                    fontSize: 12,
                                                    color:
                                                        c.onTertiaryContainer,
                                                  ),
                                                ),
                                              )
                                            : Semantics(
                                                label: '运行中',
                                                excludeSemantics: true,
                                                child: SizedBox.square(
                                                  dimension: 15,
                                                  child: TweenAnimationBuilder<double>(
                                                    duration:
                                                        MediaQuery.disableAnimationsOf(
                                                          context,
                                                        )
                                                        ? Duration.zero
                                                        : const Duration(
                                                            milliseconds: 760,
                                                          ),
                                                    tween: Tween(
                                                      begin: 0,
                                                      end: 1,
                                                    ),
                                                    child:
                                                        CircularProgressIndicator(
                                                          value: .58,
                                                          strokeWidth: 2,
                                                          color: c.primary,
                                                          backgroundColor: c
                                                              .primary
                                                              .withValues(
                                                                alpha: .19,
                                                              ),
                                                        ),
                                                    builder: (_, turn, ring) =>
                                                        Transform.rotate(
                                                          angle:
                                                              turn * 6.283185,
                                                          child: ring,
                                                        ),
                                                  ),
                                                ),
                                              ),
                                      ),
                                    IconButton(
                                      tooltip: '会话操作 · ${chat.title}',
                                      onPressed: menuFor(chat),
                                      icon: const Icon(
                                        Icons.more_horiz,
                                        size: 20,
                                      ),
                                    ),
                                  ],
                                ),
                                onTap: () {
                                  if (!widget.wide) Navigator.pop(context);
                                  w.open(chat);
                                },
                              ),
                            );
                          },
                        ),
                        SliverList.list(
                          children: [
                            if (waiting) const LinearProgressIndicator(),
                            if (searching && failure.isNotEmpty)
                              TextButton(
                                onPressed: () =>
                                    fetch(more ? offset + 100 : offset),
                                child: Text(failure),
                              )
                            else if (searching ? more : w.moreChats)
                              TextButton(
                                onPressed: waiting
                                    ? null
                                    : searching
                                    ? () => fetch(offset + 100)
                                    : w.loadMoreChats,
                                child: Text(
                                  !searching && w.directoryError.isNotEmpty
                                      ? w.directoryError
                                      : '加载更多对话',
                                ),
                              ),
                            if (groups.isEmpty &&
                                !waiting &&
                                failure.isEmpty &&
                                w.directoryError.isEmpty)
                              Padding(
                                padding: const EdgeInsets.all(20),
                                child: Text(
                                  searching || filtered ? '没有匹配的对话' : '暂无对话',
                                ),
                              ),
                            if (!searching &&
                                (w.entry?.deep == true || w.entry?.codex == true))
                              ListTile(
                                key: const ValueKey('archived-directory'),
                                leading: const Icon(Icons.archive_outlined),
                                title: const Text('已归档对话'),
                                onTap: w.busy || w.projectBusy
                                    ? null
                                    : () => showArchived(context, w),
                              ),
                            if (compact) computer,
                          ],
                        ),
                      ],
                    ),
                  ),
                  if (!compact) computer,
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}
