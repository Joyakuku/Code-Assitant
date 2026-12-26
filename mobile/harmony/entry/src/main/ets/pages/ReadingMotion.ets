import { FrameCallback, UIContext } from '@kit.ArkUI';

// The window admits a single measured Markdown block at a time. The actual
// body stays in ReadingRow and never waits on these display acknowledgements.
// A ticket belongs to one mounted cell; recycling cannot finish its successor.
class ParagraphPlayback extends FrameCallback {
  changed: (active: boolean) => void = () => {};
  private ticket: number = 0;
  private context: UIContext | null = null;
  private state: (() => number) | null = null;
  private done: ((skip: boolean) => void) | null = null;
  private visible: (() => void) | null = null;
  private draw: ((alpha: number) => void) | null = null;
  private posted: boolean = false;
  private measured: boolean = false;
  private reported: boolean = false;
  private stable: number = 0;
  private stalled: number = 0;
  private elapsed: number = 0;
  private duration: number = 165000000;
  private last: number = 0;
  active(): boolean { return this.done !== null; }
  stage(context: UIContext, state: () => number, visible: () => void, done: (skip: boolean) => void,
    backlog: boolean = false): number {
    this.skip();
    this.ticket++;
    // A block keeps its own duration even if the network catches up mid-fade.
    this.duration = backlog ? 90000000 : 165000000;
    this.state = state; this.context = context; this.done = done; this.visible = visible;
    this.measured = false; this.stable = 0; this.elapsed = 0; this.last = 0; this.stalled = 0;
    return this.ticket;
  }
  // Start only after the row has published the staged block. Even a failed
  // post can now safely fall back to its complete, already received body.
  start(ticket: number): void {
    if (ticket !== this.ticket || !this.context || this.posted) { return; }
    this.posted = true;
    try { this.context.postFrameCallback(this); }
    catch { this.posted = false; this.skip(); }
  }
  connect(ticket: number, draw: (alpha: number) => void): void {
    if (!this.done || ticket !== this.ticket) { draw(1); return; }
    this.draw = draw;
  }
  layout(ticket: number): void {
    if (ticket !== this.ticket || !this.done) { return; }
    this.measured = true; this.stable = 0; this.last = 0;
  }
  detach(ticket: number): void {
    if (this.done && ticket === this.ticket) { this.finish(true, false); }
  }
  skip(): void { if (this.done) { this.finish(true, true); } }
  private finish(skip: boolean, mounted: boolean): void {
    const done = this.done, draw = this.draw;
    this.done = null; this.draw = null; this.context = null; this.state = null; this.visible = null;
    if (mounted) { draw?.(1); done?.(skip); }
    // A synchronous handoff to the next block keeps the action in place.
    if (!this.done && !this.posted) { this.report(false); }
  }
  private report(active: boolean): void {
    // Avoid writing parent state while a LazyForEach cell is being built.
    if (active !== this.reported) { this.reported = active; this.changed(active); }
  }
  onFrame(nanos: number): void {
    this.posted = false;
    if (!this.state || !this.done) { this.report(false); return; }
    this.report(true);
    const readiness = this.state();
    if (!readiness) { this.skip(); return; }
    if (readiness !== 2 || !this.draw || !this.measured) {
      this.stable = 0; this.last = 0;
      // A detached lazy list can stop issuing layout callbacks altogether.
      if (++this.stalled > 120) { this.skip(); return; }
    } else if (++this.stable >= 2) {
      this.stalled = 0;
      if (this.last) { this.elapsed += Math.max(0, nanos - this.last); }
      this.last = nanos;
      const t = Math.min(1, this.elapsed / this.duration);
      if (t > 0 && this.visible) { this.visible(); this.visible = null; }
      if (t >= 1) { this.finish(false, true); return; }
      this.draw(1 - (1 - t) * (1 - t));
    }
    this.start(this.ticket);
  }
}

// One display clock per mounted list. A new measurement changes the target
// of the same motion, retaining velocity and never enqueuing another scroll.
export class ReadingMotion extends FrameCallback {
  readonly paragraphs: ParagraphPlayback = new ParagraphPlayback();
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
