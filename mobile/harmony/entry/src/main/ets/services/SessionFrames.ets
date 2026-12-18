// The POST stream in bridge/api/updates.py carries invalidations only.
// The indexes are scoped to one subscription, never to a later reconnect.
export class SessionFrames {
  private count: number;
  private receive: (changed: number[], unavailable: number[]) => void;
  private line: string = '';
  private carriage: boolean = false;
  private waitingBlank: boolean = false;
  private failed: boolean = false;

  constructor(count: number, receive: (changed: number[], unavailable: number[]) => void) {
    if (!Number.isInteger(count) || count < 1 || count > 16) { throw new Error('订阅数量无效'); }
    this.count = count;
    this.receive = receive;
  }

  private indexes(raw: string, seen: Set<number>): number[] {
    const values: number[] = [];
    if (!raw) { return values; }
    for (const token of raw.split(',')) {
      if (!/^(0|[1-9][0-9]?)$/.test(token)) { throw new Error('订阅索引无效'); }
      const index = Number(token);
      if (index >= this.count || seen.has(index)) { throw new Error('订阅索引越界或重复'); }
      seen.add(index);
      values.push(index);
    }
    return values;
  }

  private dispatch(line: string): void {
    if (line === ': heartbeat') { this.receive([], []); return; }
    // Match the gateway's compact encoding. JSON.parse would silently
    // discard duplicate keys and coerce a rounded fraction into an integer.
    const match = /^data: \{"changed":\[([0-9,]*)\],"unavailable":\[([0-9,]*)\]\}$/.exec(line);
    if (!match) { throw new Error('订阅事件格式无效'); }
    const seen = new Set<number>();
    const changed = this.indexes(match[1], seen);
    const unavailable = this.indexes(match[2], seen);
    if (!seen.size) { throw new Error('订阅事件为空'); }
    this.receive(changed, unavailable);
  }

  feed(data: ArrayBuffer): void {
    if (this.failed) { throw new Error('订阅流已失效'); }
    // Leave this instance closed if validation or the receiver throws.
    this.failed = true;
    const bytes = new Uint8Array(data);
    for (let i = 0; i < bytes.length; i++) {
      const byte = bytes[i];
      if (this.carriage && byte !== 10) { throw new Error('订阅换行无效'); }
      if (byte === 13) { this.carriage = true; continue; }
      if (byte === 10) {
        this.carriage = false;
        if (!this.line) { throw new Error('订阅事件缺失'); }
        if (this.waitingBlank) {
          this.dispatch(this.line);
          this.line = '';
        }
        this.waitingBlank = !this.waitingBlank;
        continue;
      }
      // Even all 16 indexes fit in 74 ASCII bytes. Bound each pending
      // frame independently of transport chunk boundaries.
      if (this.waitingBlank || byte < 32 || byte > 126 || this.line.length >= 128) {
        throw new Error('订阅事件无效或过长');
      }
      this.line += String.fromCharCode(byte);
    }
    this.failed = false;
  }
}
