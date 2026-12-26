import { GatewayHttp } from './GatewayHttp';
import { OnlineReader, ReaderSnapshot } from './OnlineReader';
import { SessionFrames } from './SessionFrames';

// Each visible read-only scope owns its connection and retry timer. The
// workspace cancels both before replacing the owner or leaving the page.
export class SessionSubscription {
  private reader: OnlineReader;
  private proof: ReaderSnapshot;
  private current: () => boolean;
  private hint: (valid: boolean) => void;
  private finish: (denied: boolean, identityRejected: boolean) => void;
  private observed: () => void;
  private progress: (stage: string) => void;
  private transport: GatewayHttp = new GatewayHttp(30 * 60 * 1000);
  private epoch: number = 0;
  private timer: number = -1;
  private stopped: boolean = false;
  private attempts: number = 0;
  private stale: boolean = false;
  private sideDirectory: boolean;

  constructor(reader: OnlineReader, proof: ReaderSnapshot, current: () => boolean,
    hint: (valid: boolean) => void, finish: (denied: boolean, identityRejected: boolean) => void, observed: () => void,
    progress: (stage: string) => void = () => {}, sideDirectory: boolean = false) {
    this.sideDirectory = sideDirectory;
    this.reader = reader.projectReader(); this.proof = proof; this.current = current;
    this.hint = hint; this.finish = finish; this.observed = observed; this.progress = progress;
  }
  start(): void {
    if (this.stopped || this.epoch !== 0) { return; }
    this.dial();
  }
  private reset(): void {
    this.epoch++; clearTimeout(this.timer); this.timer = -1;
    this.reader.cancel(); this.transport.cancel();
  }
  cancel(): void {
    if (!this.stopped) { this.stopped = true; this.reset(); }
  }
  private invalidate(): void {
    if (!this.stale) { this.stale = true; this.hint(false); }
  }
  private ended(epoch: number, status: number): void {
    if (epoch !== this.epoch || this.stopped) { return; }
    this.reset();
    if (!this.current()) { this.cancel(); return; }
    this.invalidate();
    if (this.stopped || !this.current()) { this.cancel(); return; }
    const denied = status === 401 || status === 403;
    const transient = [0, 200, 408, 429].includes(status) || (status >= 500 && status < 600 && status !== 501);
    if (!transient) {
      if (denied) { this.progress('原生订阅拒绝'); }
      this.cancel(); this.finish(denied, status === 401); return;
    }
    // Back off even when a peer sends just one frame before disconnecting.
    // A busy broker gets at least two seconds before a new scope check.
    const retry = this.epoch;
    if (status === 429) { this.attempts = Math.max(3, this.attempts); }
    const delay = Math.min(30000, 250 * Math.pow(2, this.attempts));
    this.attempts = Math.min(7, this.attempts + 1);
    this.timer = setTimeout(() => {
      if (this.epoch === retry && !this.stopped) { this.dial(); }
    }, delay);
  }
  private dial(): void {
    if (!this.current() || this.stopped) { this.cancel(); return; }
    if (this.attempts) { this.progress('原生订阅重连'); }
    const epoch = ++this.epoch;
    const active = (): boolean => !this.stopped && epoch === this.epoch && this.current();
    const watch = (ms: number): void => {
      clearTimeout(this.timer);
      this.timer = setTimeout(() => this.ended(epoch, 0), ms);
    };
    let received = false, invalid = false, first = 0;
    const frames = new SessionFrames(1, (changed: number[], unavailable: number[]) => {
      if (!active()) { return; }
      watch(18000);
      const recovered = this.stale;
      if (!received) { received = true; first = Date.now(); this.observed(); }
      else if (Date.now() - first >= 5000) { this.attempts = 0; }
      if (!active()) { return; }
      // An unavailable source can heal without replacing this connection.
      // Only the next healthy event asks for a verified refresh. A heartbeat
      // alone cannot restore permissions or change the mounted document.
      if (unavailable.length) { this.invalidate(); }
      else if (changed.length || recovered) { this.stale = false; this.hint(true); }
    });
    watch(15000);
    this.reader.watchSession(this.proof, this.transport, () => {
      if (!active()) { throw new Error('订阅已取消'); }
      this.progress('原生订阅开始连接');
      watch(this.attempts ? 18000 : 6000);
    }, (data: ArrayBuffer) => {
      if (!active()) { throw new Error('订阅已取消'); }
      // RCP delivers error bodies before the final status. Preserve a
      // definite 401/403 and never renew the watchdog for malformed bytes.
      if (invalid) { return; }
      try { frames.feed(data); } catch { invalid = true; if (active()) { this.invalidate(); } }
    }, this.sideDirectory).then((status: number) => this.ended(epoch, status)).catch(() => this.ended(epoch, 0));
  }
}
