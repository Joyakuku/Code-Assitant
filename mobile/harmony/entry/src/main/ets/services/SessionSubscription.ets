import { GatewayHttp } from './GatewayHttp';
import { OnlineReader, ReaderSnapshot } from './OnlineReader';
import { SessionFrames } from './SessionFrames';

// Each read-only root or side session owns its own connection and retry
// budget. The workspace cancels a stream before replacing its owner.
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
  private ended(epoch: number, status: number): void {
    if (epoch !== this.epoch || this.stopped) { return; }
    this.reset();
    if (!this.current()) { this.cancel(); return; }
    this.hint(false);
    const denied = status === 401 || status === 403;
    if (denied || [400, 404, 405, 410, 422, 429, 501].includes(status) || ++this.attempts > 1) {
      if (denied) { this.progress('原生订阅拒绝'); }
      this.cancel(); this.finish(denied, status === 401); return;
    }
    const retry = this.epoch;
    this.timer = setTimeout(() => {
      if (this.epoch === retry && !this.stopped) { this.dial(); }
    }, 250);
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
    let received = false, invalid = false;
    const frames = new SessionFrames(1, (changed: number[], unavailable: number[]) => {
      if (!active()) { return; }
      watch(18000);
      if (!received) { received = true; this.observed(); }
      // A single initial event followed by immediate EOF is not a stable
      // connection. Reset the retry budget only after another valid frame.
      else { this.attempts = 0; }
      if (unavailable.length) { this.hint(false); }
      else if (changed.length) { this.hint(true); }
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
      try { frames.feed(data); } catch { invalid = true; this.hint(false); }
    }, this.sideDirectory).then((status: number) => this.ended(epoch, status)).catch(() => this.ended(epoch, 0));
  }
}
