// The type and UUID share the same local reservation. Nothing here grants a
// permission or makes an operation eligible for a delivery lookup.
String pendingMarker(String action, Object? command, String id) {
  final kind = action == 'composer-action'
      ? (command == 'compact' ? 'compact' : 'goal')
      : action;
  return '$kind:$id';
}

enum PendingAction {
  send('发送结果待确认', '请核对原发送记录。不会自动重新发送。'),
  approval('审批结果待核对', '请在原会话检查审批或问题的处理状态。'),
  approvalMismatch('审批回执不匹配，请核对原请求', '请对照原请求及处理结果，不要重复提交。'),
  permission('权限结果待核对', '请核对原会话实际应用的权限。'),
  model('模型设置待核对', '请核对原会话的模型和思考强度。'),
  goal('目标结果待核对', '请核对原会话中的目标与进度。'),
  compact('压缩结果待核对', '请核对原会话中的上下文压缩记录。'),
  stop('停止结果待确认', '请核对最新任务，确认原任务是否已经停止。'),
  queue('队列操作待核对', '请检查原队列的消息和顺序。'),
  attach('连接结果待核对', '请先在电脑上检查原会话是否已连接。'),
  other('操作结果待核对', '上次操作结果未知。请先在电脑上确认是否已执行。');

  const PendingAction(this.title, this.note);
  final String title, note;

  static final _pattern = RegExp(
    r'^([a-z-]+):[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$',
  );
  static PendingAction identify(String marker, {bool mismatch = false}) {
    if (marker.startsWith('attach:')) return attach;
    return switch (_pattern.firstMatch(marker)?.group(1)) {
      'send' || 'steer' || 'queue' => send,
      'respond' => mismatch ? approvalMismatch : approval,
      'permissions' => permission,
      'settings' => model,
      'goal' => goal,
      'compact' => compact,
      'stop' || 'stop-task' => stop,
      'change' => queue,
      _ => other,
    };
  }
}
