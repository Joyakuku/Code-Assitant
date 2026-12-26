import { ReadingProbe } from './ReadingProbe';
import { systemDateTime } from '@kit.BasicServicesKit';
import { util } from '@kit.ArkTS';

const stages: string[] = ['配置就绪', '归档就绪', '本机候选就绪', '展示本机候选', '候选正文可见', '通知就绪', '开始连接', '节点启动', '检查保留节点', '节点已复用', '节点启动超时', '节点重新建立', '等待授权', '尝试连接电脑',
  '发现节点就绪', '代理就绪', '通道可用', '原生身份核验', '恢复核验通过', '本机恢复可读', '恢复正文已合并', '恢复布局位移',
  '读取本机页', '本机页就绪', '可见正文', '读取在线页', '在线页已核对',
  '原生订阅开始连接', '原生订阅首帧', '原生订阅重连', '原生订阅拒绝', '编辑权已核对', '原生草稿允许发送', '取消', '失败', '网络变化'];

// A short in-memory journal, deliberately without an arbitrary payload,
// absolute clock, host, user, thread key or content. Nothing is uploaded.
export class ReadingMetrics {
  probe: ReadingProbe | null = null;
  private entries: string[] = [];
  private revision: number = 0;
  private attempt: string = '';
  private startTime: number = 0;
  private recorded: Set<string> = new Set();
  private now(): number { return systemDateTime.getUptime(systemDateTime.TimeType.STARTUP); }
  begin(kind: string): string {
    if (!['冷启动', '回前台', '切换连接', '本机阅读', '在线核对', '切换网络', '切换会话', '打开编辑器'].includes(kind)) { return ''; }
    this.startTime = this.now(); this.recorded.clear();
    this.attempt = util.generateRandomUUID().slice(0, 8);
    this.add(kind, 0);
    return this.attempt;
  }
  mark(stage: string, attempt: string = this.attempt): void {
    if (!attempt || attempt !== this.attempt || !stages.includes(stage) || this.recorded.has(stage)) { return; }
    this.recorded.add(stage); this.add(stage, Math.max(0, this.now() - this.startTime));
  }
  // Directory work overlaps an existing conversation. It must not reset
  // the origin of a pending recovery sample.
  directory(): (stage: string) => void {
    return this.sample('打开目录', ['目录身份已核对', '应用列表已返回', '等待应用状态', '应用状态已就绪', '应用偏好已返回',
      '会话列表已返回', '目录数据就绪', '目录读取失败', '目录取消']);
  }
  sideSubscription(): (stage: string) => void {
    return this.sample('侧聊更新', ['原生订阅开始连接', '原生订阅首帧', '原生订阅重连', '原生订阅拒绝']);
  }
  private sample(name: string, allowed: string[]): (stage: string) => void {
    const start = this.now(), id = util.generateRandomUUID().slice(0, 8), revision = this.revision;
    const seen = new Set<string>();
    this.record(id, name, 0);
    return (stage: string): void => {
      if (revision !== this.revision || seen.has(stage) || !allowed.includes(stage)) { return; }
      seen.add(stage);
      this.record(id, stage, Math.max(0, this.now() - start));
    };
  }
  private add(stage: string, elapsed: number): void {
    this.record(this.attempt, stage, elapsed);
  }
  private record(id: string, stage: string, elapsed: number): void {
    this.entries.push(id + '  +' + String(Math.round(elapsed)) + ' ms  ' + stage);
    if (this.entries.length > 96) { this.entries.shift(); }
  }
  clear(): void {
    this.revision++; this.entries = []; this.recorded.clear(); this.attempt = '';
  }
  // Do not combine a delayed stage from one attempt with another foreground
  // transition. Only labels that passed mark() and relative times can leave.
  recovery(): string {
    const rows: string[] = [];
    let attempt = '';
    for (const line of this.entries) {
      const fields = /^([0-9a-f]{8})  \+([0-9]{1,10}) ms  (.+)$/i.exec(line);
      if (!fields) { continue; }
      const stage = fields[3];
      if (['冷启动', '切换网络', '回前台', '切换连接'].includes(stage)) {
        attempt = fields[1]; rows.length = 0; rows.push(stage); continue;
      }
      if (fields[1] !== attempt || !stages.includes(stage)) { continue; }
      if (['本机恢复可读', '候选正文可见', '恢复核验通过', '原生身份核验', '恢复正文已合并', '在线页已核对',
           '可见正文', '原生草稿允许发送', '失败', '取消'].includes(stage)) {
        rows.push(stage + ' · ' + fields[2] + ' ms');
      }
    }
    return rows.join('\n');
  }
  report(): string { return this.entries.join('\n'); }
}
