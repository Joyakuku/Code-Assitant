import { FrameCallback, UIContext } from '@kit.ArkUI';

// One display clock per mounted list. A new measurement changes the target
// of the same motion, retaining velocity and never enqueuing another scroll.
export class ReadingMotion extends FrameCallback {
  private last: number = 0;
  private velocity: number = 0;
  private posted: boolean = false;
  private draw: (() => number) | null = null;
  private advance: ((dy: number) => void) | null = null;
  private context: UIContext | null = null;
  private stalled: number = 0;
  private prior: number = 0;
  active(): boolean { return !!this.draw; }
  stop(): void {
    this.draw = null; this.advance = null; this.context = null;
    this.last = 0; this.velocity = 0; this.prior = 0; this.stalled = 0;
  }
  request(context: UIContext, draw: () => number, advance: (dy: number) => void): void {
    this.context = context; this.draw = draw; this.advance = advance;
    this.schedule();
  }
  private schedule(): void {
    if (!this.context || this.posted) { return; }
    this.posted = true;
    try { this.context.postFrameCallback(this); }
    catch { this.posted = false; this.stop(); }
  }
  onFrame(nanos: number): void {
    this.posted = false;
    if (!this.draw || !this.advance) { return; }
    try {
      const remaining = this.draw();
      if (!Number.isFinite(remaining) || remaining <= 0) { this.stop(); return; }
      // The framework can temporarily report an extent the list cannot
      // scroll to. Wait for a new layout signal instead of spinning forever.
      this.stalled = Math.abs(remaining - this.prior) < 0.01 ? this.stalled + 1 : 0;
      this.prior = remaining;
      if (this.stalled > 3) { this.stop(); return; }
      const dt = this.last ? Math.max(1, Math.min(34, (nanos - this.last) / 1000000)) : 1000 / 120;
      this.last = nanos;
      // Exact critically-damped step in vp/ms. The measured remaining
      // distance includes changes to the last paragraph and footer.
      const omega = 0.034, decay = Math.exp(-omega * dt);
      const slope = omega * remaining - this.velocity;
      const step = remaining - (remaining + slope * dt) * decay;
      this.velocity = Math.max(0, (this.velocity + omega * slope * dt) * decay);
      this.advance(remaining < 1 ? remaining : Math.min(remaining, Math.max(0.25, step)));
      if (remaining < 1) { this.stop(); } else { this.schedule(); }
    } catch { this.stop(); }
  }
}
