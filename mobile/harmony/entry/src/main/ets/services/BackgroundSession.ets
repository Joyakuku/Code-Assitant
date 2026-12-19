import { backgroundTaskManager } from '@kit.BackgroundTasksKit';
import { ReaderSnapshot } from './OnlineReader';

// In-memory identity and version only. Never retain an editor, conversation
// body or write permission in a handoff.
export class BackgroundTarget {
  readonly binding: Object;
  readonly scope: string;
  readonly version: string;
  constructor(proof: ReaderSnapshot) {
    this.binding = proof.binding as Object;
    this.scope = JSON.stringify([proof.verifiedSession, proof.sideParent, proof.temporary, proof.directory,
      proof.draftGateway, proof.draftAccount, proof.parentAccount, proof.writerScope]);
    this.version = proof.sourceVersion;
  }
  same(other: BackgroundTarget): boolean {
    return this.binding === other.binding && this.scope === other.scope && this.version === other.version;
  }
  private static verified(proof: ReaderSnapshot): boolean {
    return !!proof.verifiedSession && !!proof.binding && !!proof.draftGateway && !!proof.draftAccount &&
      !proof.denied && !proof.identityRejected && proof.page?.session === proof.verifiedSession;
  }
  static capture(selected: string, root: ReaderSnapshot | null, side: ReaderSnapshot | null): BackgroundTarget[] {
    if (!root || !BackgroundTarget.verified(root) || root.sideParent || root.temporary ||
        root.verifiedSession !== selected) { return []; }
    const targets = [new BackgroundTarget(root)];
    if (side && BackgroundTarget.verified(side) && side.sideParent === selected &&
        side.verifiedSession !== selected && side.parentAccount === root.draftAccount &&
        side.binding === root.binding && side.draftGateway === root.draftGateway) {
      targets.push(new BackgroundTarget(side));
    }
    return targets;
  }
}

// A transient task may finish an existing local transaction. It does not
// authorize a network observer, a new read, or any foreground capability.
export class BackgroundSession {
  static decide(mode: string, granted: boolean, running: number, waiting: number, complete: boolean,
    stopped: boolean): string {
    if (stopped || mode === 'off') { return 'stop'; }
    if (mode === 'always') { return granted ? 'observe' : 'restricted'; }
    if (mode !== 'smart' || !Number.isSafeInteger(running) || !Number.isSafeInteger(waiting) ||
        running < 0 || waiting < 0) { return 'restricted'; }
    if (running > 0) { return granted ? 'observe' : 'restricted'; }
    if (!complete) { return 'restricted'; }
    if (waiting > 0) { return 'standby'; }
    return granted ? 'finish' : 'restricted';
  }
  private ticket: number = 0;
  private pending: BackgroundTarget | null = null;
  private valid: (() => boolean) | null = null;
  private request: number = -1;
  private timer: number = -1;
  private expires: number = 0;
  private hidden: boolean = false;
  private result: string = '';

  // Only the latest eligible foreground snapshot is worth committing.
  async save(proof: ReaderSnapshot, valid: () => boolean, visible: () => boolean,
    work: (current: () => boolean) => Promise<void>): Promise<void> {
    if (this.hidden || !visible() || !valid()) { return; }
    const ticket = ++this.ticket;
    this.pending = proof.binding ? new BackgroundTarget(proof) : null;
    this.valid = valid;
    const current = (): boolean => ticket === this.ticket && valid() &&
      (this.hidden ? this.request >= 0 && Date.now() < this.expires : visible());
    try { await work(current); }
    catch { if (this.hidden && ticket === this.ticket) { this.result = '系统限制，已暂停联网，本机保存未确认'; } }
    finally { if (ticket === this.ticket) { this.cancel(); } }
  }

  hide(mode: string, targets: BackgroundTarget[]): void {
    if (this.hidden) { return; }
    this.hidden = true;
    // No applicable continuous task type on the current API 21 profile.
    // Neither a remote job nor a short save grant changes that fact.
    const action = BackgroundSession.decide(mode, false, 0, 0, false, false);
    const enabled = mode === 'smart' || mode === 'always';
    this.result = action === 'stop' ? '已关闭' : !enabled ? '设置未核实，已暂停' : '系统限制，已暂停联网';
    if (!enabled || !this.pending || !targets.length || !this.pending.same(targets[0])) { this.cancel(); return; }
    const ticket = this.ticket;
    const expire = (): void => {
      if (ticket !== this.ticket) { return; }
      this.result = '系统限制，已暂停联网，本机保存未确认';
      this.cancel();
    };
    try {
      if (!this.valid || !this.valid()) { this.cancel(); return; }
      const grant = backgroundTaskManager.requestSuspendDelay('完成正在保存的本机阅读记录', expire);
      if (!Number.isSafeInteger(grant.requestId) || grant.requestId < 0) { expire(); return; }
      if (ticket !== this.ticket) { backgroundTaskManager.cancelSuspendDelay(grant.requestId); return; }
      this.request = grant.requestId;
      if (!Number.isFinite(grant.actualDelayTime) || grant.actualDelayTime <= 0) { expire(); return; }
      const budget = Math.min(4000, grant.actualDelayTime);
      this.expires = Date.now() + budget;
      this.timer = setTimeout(expire, budget);
    } catch { expire(); }
  }

  resume(): string {
    if (this.hidden) { this.cancel(); this.hidden = false; }
    return this.result;
  }

  cancel(): void {
    this.ticket++;
    this.pending = null; this.valid = null;
    if (this.timer >= 0) { clearTimeout(this.timer); this.timer = -1; }
    const request = this.request;
    this.request = -1; this.expires = 0;
    if (request >= 0) {
      try { backgroundTaskManager.cancelSuspendDelay(request); }
      catch { /* Already reclaimed. The local ticket is irrevocably closed. */ }
    }
  }
}
