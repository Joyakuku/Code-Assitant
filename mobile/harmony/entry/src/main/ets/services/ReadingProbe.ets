import { FrameCallback, UIContext } from '@kit.ArkUI';
import { systemDateTime } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { GatewayHttp } from './GatewayHttp';

// Debug HAP only. No URLs, message/session identifiers, text, user input,
// command output or upstream status messages can enter this numeric schema.
export class ReadingProbe {
  private static sequence: number = 0;
  private serial: number = 0;
  private active: boolean = true;
  private readonly network = (kind: number, ms: number, status: number, bytes: number): void => {
    this.event(20 + kind, ms, status, bytes);
  };
  static attach(debug: boolean, provision: string): ReadingProbe | null {
    if (!debug || provision !== 'debug') { return null; }
    const probe = new ReadingProbe();
    GatewayHttp.readSample = probe.network;
    probe.event(1);
    return probe;
  }
  close(): void {
    if (GatewayHttp.readSample === this.network) { GatewayHttp.readSample = null; }
    this.active = false;
  }
  open(): void { this.serial = ++ReadingProbe.sequence; this.event(2); }
  event(code: number, x: number = 0, y: number = 0, z: number = 0, w: number = 0): void {
    if (!this.active) { return; }
    try {
      const fields = [systemDateTime.getUptime(systemDateTime.TimeType.STARTUP), this.serial, code, x, y, z, w];
      if (!fields.every((n: number) => Number.isFinite(n) && Math.abs(n) < 1e13)) { return; }
      hilog.info(0x019a, 'ReadingProbe', 'RL1,%{public}s', fields.map((v: number) => Math.round(v)).join(','));
    } catch { /* The probe cannot alter a read or request another layout. */ }
  }
  frames(): ReadingFrames { return new ReadingFrames(); }
}

// Observe a burst of layouts after a change. No polling while the text is still.
export class ReadingFrames extends FrameCallback {
  private left: number = 0;
  private sample: (() => void) | null = null;
  private context: UIContext | null = null;
  request(context: UIContext, sample: () => void): void {
    const waiting = this.left > 0;
    this.left = 4; this.context = context; this.sample = sample;
    if (!waiting) { this.post(); }
  }
  private post(): void {
    try { this.context?.postFrameCallback(this); }
    catch { this.stop(); }
  }
  stop(): void { this.left = 0; this.sample = null; this.context = null; }
  onFrame(_nanos: number): void {
    if (!this.sample || this.left <= 0) { return; }
    try { this.sample(); } catch { this.stop(); return; }
    if (--this.left > 0) { this.post(); } else { this.stop(); }
  }
}
