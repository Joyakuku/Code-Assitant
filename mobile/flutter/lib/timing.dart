import 'ui_timing.dart';
import 'network_timing.dart';
import 'dart:collection';

enum Stage {
  connect('开始连接'),
  resume('恢复连接'),
  cacheFailure('本机阅读记录保存失败'),
  historyWait('等待历史就绪'),
  handoffDone('后台读取已交回'),
  sideResume('恢复侧聊'),
  localFrame('恢复布局'),
  displayed('本机首帧'),
  onlineFrame('在线接续'),
  sessionVerified('原会话核验完成'),
  targetVerified('接入实例已核验'),
  sendReady('允许发送'),
  layoutShift('输入区位置变化'),
  referenceFrame('本机文件引用首帧'),
  referenceShift('文件引用行内位置变化'),
  nodeStart('启动私网节点'),
  nodeWake('唤醒暂停节点'),
  probe('复核私网节点'),
  probeTimeout('复用探测超时'),
  routeChanged('节点或路由变化'),
  probeMissing('复核未找到目标'),
  probeOffline('复核目标不可达'),
  probeUnavailable('节点未能复用'),
  firstHttps('首个 HTTPS 请求'),
  identity('网关身份已核验'),
  localEditable('本机可编辑'),
  resumeRead('原会话恢复请求'),
  historyReady('阅读窗口已接续'),
  deltaHit('复用最近消息'),
  deltaRepair('完整补读最近页'),
  reused('已复用私网节点'),
  rebuild('重新建立私网'),
  authorize('等待授权'),
  dial('连接电脑'),
  ready('私网就绪'),
  authenticated('身份与接入已核对'),
  preferences('本机设置就绪'),
  directory('打开目录'),
  listed('目录已返回'),
  chat('切换会话'),
  recent('读取最近消息'),
  preview('本机预览已核对'),
  merged('在线消息已合并'),
  subscribed('开始监听更新'),
  firstEvent('收到首次更新'),
  older('读取更早消息'),
  history('历史页已返回'),
  window('打开只读窗口'),
  verified('只读会话已核对'),
  failed('操作失败'),
  cancelled('操作取消');

  const Stage(this.label);
  final String label;
}

// Only enumerated stages and relative, monotonic durations can enter the journal.
class TimingLog {
  TimingLog([NetworkTiming? network]) : network = network ?? NetworkTiming();
  final ui = UiTiming();
  final NetworkTiming network;
  final _alerts = Queue<String>();
  List<String> get alertEvents => _alerts.toList().reversed.toList();
  void alert(Map event, String action) {
    final trace = event['trace'];
    final code = trace is String && RegExp(r'^[0-9a-f]{16}$').hasMatch(trace)
        ? trace
        : '—';
    final kind = switch (event['kind']) {
      'completion' => '完成',
      'request' => '选择',
      _ => '异常',
    };
    _alerts.add('$kind · $action · $code');
    if (_alerts.length > 32) _alerts.removeFirst();
  }

  final _events = Queue<({int id, Stage stage, int ms})>();
  int _id = 0, _epoch = 0;
  List<({int id, Stage stage, int ms})> get events =>
      List.unmodifiable(_events);
  void clear() {
    network.clear();
    ui.clear();
    _events.clear();
    _alerts.clear();
    _epoch++;
  }

  void Function(Stage) start(Stage first) {
    final watch = Stopwatch()..start();
    final id = ++_id, epoch = _epoch;
    final seen = <Stage>{};
    void mark(Stage stage) {
      if (epoch != _epoch || !seen.add(stage)) return;
      _events.add((
        id: id,
        stage: stage,
        ms: stage == first ? 0 : watch.elapsedMilliseconds,
      ));
      if (_events.length > 96) _events.removeFirst();
    }

    mark(first);
    return mark;
  }
}
