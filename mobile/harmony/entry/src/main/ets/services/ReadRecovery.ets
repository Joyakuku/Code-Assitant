// One foreground owner, one timer and a finite budget per outage. This
// scheduler knows nothing about transport, credentials, or command dispatch.
export class ReadRecovery {
  private timer: number = -1;
  private ticket: number = 0;
  private attempts: number = 0;
  private waiting: ((ready: boolean) => void) | null = null;

  get pending(): boolean { return this.timer !== -1; }
  reset(): void {
    this.ticket++;
    if (this.pending) { clearTimeout(this.timer); this.timer = -1; }
    this.attempts = 0;
    const wake = this.waiting; this.waiting = null;
    wake?.(false);
  }
  // The opener keeps the same page mounted through the wait. Cancellation
  // resolves its promise even when the foreground owner has disappeared.
  wait(current: () => boolean, busy: boolean): Promise<boolean> {
    return new Promise<boolean>(resolve => {
      if (this.pending || !this.schedule(current, () => { this.waiting = null; resolve(true); }, busy)) {
        resolve(false); return;
      }
      this.waiting = resolve;
    });
  }
  // A mounted reader or resumed workspace may see a longer same-route
  // outage with no network change. Space out further checks, without
  // extending pagination, a cold opening or a throttled server's budget.
  schedule(current: () => boolean, retry: () => void, busy: boolean = false, mounted: boolean = false): boolean {
    if (this.pending) { return true; }
    if (this.attempts >= (mounted && !busy ? 8 : 4) || !current()) { return false; }
    const ticket = ++this.ticket;
    const delay = busy ? [2000, 4000, 8000, 15000][this.attempts] : [250, 750, 2000, 5000, 5000, 15000, 30000, 60000][this.attempts];
    this.attempts++;
    this.timer = setTimeout(() => {
      if (this.ticket !== ticket) { return; }
      this.timer = -1;
      if (current()) { retry(); }
      else { this.reset(); }
    }, delay);
    return true;
  }
}
