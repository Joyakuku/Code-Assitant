import 'package:flutter/material.dart';
import 'offline.dart';
import 'dialogs.dart' show confirm;
import 'offline_page.dart';
import 'transport.dart';
import 'workbench.dart';

Future<bool?> removeComputerDialog(
  BuildContext context,
  Workbench w,
  String host,
) {
  final canKeep = w.io is DeviceVerification && w.library.supported;
  var keep = canKeep;
  return showDialog<bool>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, update) => AlertDialog(
        title: const Text('移除这台电脑？'),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('将从连接列表移除 $host，清除备注、私网身份和登录信息。电脑上的会话不受影响。'),
            if (canKeep)
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('保留离线副本'),
                value: keep,
                onChanged: (value) => update(() => keep = value == true),
              ),
            const SizedBox(height: 8),
            Text(
              keep
                  ? '离线记录会加密保留电脑地址。再次查看时需要验证屏幕锁，或重新连接原账号。登录失效后只能重新连接核验。草稿与待发消息会保留。'
                  : '将一并删除这台电脑所有账号的离线副本和附件。草稿与待发消息保留，重连原账号后可查看。',
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, keep),
            child: Text(keep ? '移除电脑' : '移除并删除副本'),
          ),
        ],
      ),
    ),
  );
}

class RetainedPage extends StatefulWidget {
  const RetainedPage(this.w, this.ticket, {super.key});
  final Workbench w;
  final int ticket;
  @override
  State<RetainedPage> createState() => _RetainedState();
}

class _RetainedState extends State<RetainedPage> with WidgetsBindingObserver {
  RetainedAccess? access;
  bool checking = false;
  String error = '';
  int revision = 0;
  bool background = false;
  bool get current =>
      mounted &&
      widget.ticket == widget.w.connection &&
      !widget.w.connected &&
      !widget.w.removingComputer &&
      widget.w.phase.isEmpty;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.w.addListener(changed);
  }

  void changed() {
    if (!current && mounted) lock();
  }

  void lock() {
    revision++;
    access?.close();
    setState(() {
      access = null;
      checking = false;
      error = '';
    });
    final route = ModalRoute.of(context);
    if (route != null && route.isActive && !route.isCurrent) {
      Navigator.of(context).popUntil((r) => r == route || r.isFirst);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // The system credential prompt itself may pause the app. Never retain an
    // already unlocked route (including its search or editor) on background.
    background =
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached;
    if (access != null && background) lock();
  }

  @override
  void dispose() {
    access?.close();
    widget.w.removeListener(changed);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Future<void> unlock() async {
    if (!current || checking) return;
    final route = ModalRoute.of(context);
    final ticket = ++revision;
    bool live() =>
        current && ticket == revision && route?.isActive == true && !background;
    setState(() {
      checking = true;
      error = '';
    });
    try {
      final result = await widget.w.library.unlockRetained(live);
      if (!live() || route?.isCurrent != true || result == null) {
        result?.close();
        error = '未完成验证。请确认设备已设置屏幕锁，或重新连接原账号。';
        return;
      }
      access = result;
    } catch (_) {
      error = '无法核验本机记录，请重试或重新连接原账号。';
    } finally {
      if (mounted && revision == ticket) setState(() => checking = false);
    }
  }

  Future<void> clearLocked(LockedCleanup item) async {
    final grant = access;
    if (checking || grant == null || !grant.active) return;
    final ticket = revision;
    bool live() =>
        current &&
        ticket == revision &&
        grant.active &&
        !background &&
        ModalRoute.of(context)?.isCurrent == true;
    setState(() {
      checking = true;
      error = '';
    });
    try {
      await item.prepare();
      if (!mounted || !live()) return;
      final agreed = await confirm(
        context,
        '清除已锁定账号的离线内容？',
        '${item.host} · 账号 ${item.label}\n\n此账号的访问已失效。将永久清除本机目录内的主会话副本、随附文件、草稿、暂存和待发。其他账号、侧聊、独立下载和电脑端内容会保留。清除后仍需重新登录。',
        '清除离线内容',
      );
      if (!agreed || !live()) return;
      await item.erase();
      if (mounted && live()) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('已清除锁定账号的离线内容')));
      }
    } on OfflineCleanupBlocked {
      if (live()) error = '有待核对的项目，请重新连接原账号后处理。';
    } catch (_) {
      if (live()) error = '未确认清理结果。请重新验证或连接原账号核对。';
    } finally {
      item.cancel();
      if (mounted && ticket == revision) setState(() => checking = false);
    }
  }

  Future<void> browse(RetainedAccount account) async {
    final grant = access;
    if (checking || grant == null || !grant.active) return;
    final ticket = revision;
    setState(() {
      checking = true;
      error = '';
    });
    try {
      final shelf = await grant.openAccount(account);
      if (!mounted ||
          !grant.active ||
          ModalRoute.of(context)?.isCurrent != true) {
        return;
      }
      await Navigator.push(
        context,
        MaterialPageRoute<void>(
          builder: (_) => OfflinePage(
            widget.w,
            account.host,
            null,
            widget.ticket,
            retained: shelf,
          ),
        ),
      );
    } catch (_) {
      if (mounted && ticket == revision) {
        lock();
        setState(() => error = '记录已变化，请重新验证。');
      }
    } finally {
      if (mounted && revision == ticket) setState(() => checking = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final grant = access;
    return Scaffold(
      appBar: AppBar(title: const Text('保留的离线记录')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            if (!current)
              const Text('连接已变化，请返回重新打开')
            else if (grant == null || !grant.active) ...[
              const Text('通过屏幕锁验证后，可以查看已移除电脑和先前登录账号的离线记录。退出此页或将应用切到后台后需要重新验证。'),
              const SizedBox(height: 20),
              FilledButton.icon(
                onPressed: checking ? null : unlock,
                icon: const Icon(Icons.lock_outline),
                label: const Text('验证屏幕锁'),
              ),
            ] else ...[
              for (final item in grant.locked)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.lock_outline),
                  title: Text(item.host),
                  subtitle: Text('账号 ${item.label} · 已锁定，查看需重新登录'),
                  trailing: IconButton(
                    tooltip: '清除锁定账号的离线内容',
                    icon: const Icon(Icons.delete_outline),
                    color: Theme.of(context).colorScheme.error,
                    onPressed: checking ? null : () => clearLocked(item),
                  ),
                ),
              if (grant.accounts.isEmpty && grant.locked.isEmpty)
                const Text('没有可查看的保留记录。登录已失效时，请重新连接原账号。'),
              for (final account in grant.accounts)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.computer_outlined),
                  title: Text(account.host),
                  subtitle: Text(account.label),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: checking ? null : () => browse(account),
                ),
              TextButton.icon(
                onPressed: lock,
                icon: const Icon(Icons.lock_outline),
                label: const Text('立即锁定'),
              ),
            ],
            if (error.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 16),
                child: Text(
                  error,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
