import { GatewayHttp } from './GatewayHttp';
import { ArchiveObject } from './OfflineArchive';

// The first reply counts. Restarting a stale cursor must not renew the
// deadline, and no token may survive an operation or enter saved state.
export class HistoryScan {
  private seen: Set<string> = new Set();
  private restarted: boolean = false;
  private started: number;
  private reads: number;

  constructor(started: number, reads: number) {
    this.started = started;
    this.reads = reads;
  }

  private stopped(): ArchiveObject {
    const state: ArchiveObject = {};
    state['pending'] = true; state['scanExhausted'] = true;
    return state;
  }

  private remaining(): number {
    const elapsed = Date.now() - this.started;
    return elapsed < 0 ? 0 : Math.max(0, 45000 - elapsed);
  }

  get advanced(): boolean { return this.restarted || this.seen.size > 0; }

  // DSH /sync consumes the cursor before fetching its native page. An
  // interrupted response cannot establish whether the cursor survived.
  // Permit one delayed fresh read under the same reset, time and count limits.
  private async step(token: string, current: () => boolean,
    next: (token: string, remaining: number) => Promise<ArchiveObject>,
    pause?: (ms: number) => Promise<void>): Promise<ArchiveObject> {
    if (!current()) { throw new Error('已取消'); }
    const remaining = this.remaining();
    if (!remaining || this.reads >= 32) { return this.stopped(); }
    this.reads++;
    const delay = 250;
    try {
      const page = await next(token, remaining);
      if (!current()) { throw new Error('已取消'); }
      if (page['readable'] === false) { return page; }
      if (!this.remaining() || page['scanExhausted']) { return this.stopped(); }
      const meta = (page['session'] || page['meta']) as ArchiveObject;
      if (!pause || !this.advanced || page['scan'] !== undefined || page['scanReset'] || page['reset'] ||
          (!page['pending'] && !page['loadingHistory'] && !meta?.['loadingHistory'])) { return page; }
    } catch (error) {
      const failure = error as Error;
      if (!current() || !pause || !GatewayHttp.retryRead(failure)) { throw failure; }
      // No Retry-After is available on this transport. Never guess a delay.
      if (/ 429$/.test(failure.message)) { return this.stopped(); }
      if (!this.advanced) { throw failure; }
    }
    if (!pause || this.restarted || this.reads >= 32 || this.remaining() <= delay) { return this.stopped(); }
    await pause(delay);
    const reset: ArchiveObject = {};
    reset['pending'] = true; reset['scanReset'] = true;
    return reset;
  }

  async read(current: () => boolean, next: (token: string, remaining: number) => Promise<ArchiveObject>,
    pause?: (ms: number) => Promise<void>): Promise<ArchiveObject> {
    return this.finish(await this.step('', current, next, pause), current, next, pause);
  }

  async finish(first: ArchiveObject, current: () => boolean,
    next: (token: string, remaining: number) => Promise<ArchiveObject>,
    pause?: (ms: number) => Promise<void>): Promise<ArchiveObject> {
    let wire = first;
    while (wire['pending'] && current()) {
      if (wire['readable'] === false || wire['scanExhausted']) { break; }
      const reset = wire['scanReset'] === true, scan = wire['scan'];
      if (!reset && scan === undefined) { break; }
      let token = '';
      if (reset) {
        if (this.restarted || scan !== undefined) { return this.stopped(); }
        this.restarted = true;
      } else {
        if (typeof scan !== 'string' || !/^[a-f0-9]{32}$/.test(scan) || this.seen.has(scan)) {
          return this.stopped();
        }
        token = scan;
        this.seen.add(token);
      }
      wire = await this.step(token, current, next, pause);
    }
    if (!current()) { throw new Error('已取消'); }
    if (wire['readable'] === false) { return wire; }
    if (!wire['pending'] && (wire['scan'] !== undefined || wire['scanReset'])) {
      return this.stopped();
    }
    return wire;
  }
}
