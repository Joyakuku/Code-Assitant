import { ReadingRow } from './ArchiveReader';

export class AgentNotice {
  id: string;
  name: string;
  version: string;
  state: string;
  constructor(id: string, name: string, version: string, state: string) {
    this.id = id; this.name = name; this.version = version; this.state = state;
  }
  get failed(): boolean { return this.state === 'errored'; }
}

// Only feed the accepted recent page. Older pages, UI recomposition and
// notification delivery cursors cannot establish new foreground events.
export class AgentNoticeTracker {
  private owner: string = '';
  private tail: string = '';
  private previous: Map<string, number> = new Map<string, number>();
  private seen: Set<string> = new Set<string>();
  private interactions: Set<string> = new Set<string>();
  // An open generation points at its start row. An empty value is terminal.
  private tasks: Map<string, string> = new Map<string, string>();
  baseline: boolean = true;

  reset(): void {
    this.owner = ''; this.tail = ''; this.previous.clear();
    this.seen.clear(); this.interactions.clear(); this.tasks.clear(); this.baseline = true;
  }

  accept(owner: string, root: string, rows: ReadingRow[], silent: boolean = false): AgentNotice[] {
    if (!owner || !root || !rows.length || rows.length > 256) { this.reset(); return []; }
    const positions = new Map<string, number>();
    let ordered = true, prior = -1;
    for (let i = 0; i < rows.length; i++) {
      const key = rows[i].key;
      if (!key || positions.has(key)) { this.reset(); return []; }
      positions.set(key, i);
      const index = this.previous.get(key);
      if (index !== undefined) {
        if (index <= prior) { ordered = false; }
        prior = index;
      }
    }
    const boundary = positions.get(this.tail) ?? -1;
    if (this.owner !== owner || boundary < 0 || !ordered) { this.reset(); }
    this.baseline = silent || !this.owner;
    const notices: AgentNotice[] = [];
    const sent = new Set<string>();
    for (let i = 0; i < rows.length; i++) {
      const row = rows[i], signals = row.agentSignals;
      if (!signals || !row.version || !row.turn || row.turn === 'history') { continue; }
      const stamp = JSON.stringify([row.key, row.version]);
      if (this.seen.has(stamp)) { continue; }
      this.seen.add(stamp);
      if (this.seen.size > 512) { this.seen.delete(Array.from(this.seen)[0]); }
      const updated = this.previous.has(row.key);
      if (this.owner && i <= boundary && !updated) { continue; }
      for (const signal of signals) {
        const id = signal.id.toLowerCase();
        if (id === root.toLowerCase()) { continue; }
        const state = signal.state, start = this.tasks.get(id);
        if (start && (positions.get(start) ?? -1) > i) { continue; }
        let announce = '';
        // Old readers may receive only the operation in the recent page.
        // The receiver must be running and this specific input must have succeeded.
        const sentInput = state === 'running' && row.kind === 'collabAgentToolCall' &&
          ['sendInput', 'send_input'].includes(row.toolName) &&
          ['completed', 'success', 'succeeded'].includes(row.status) && !row.turnError &&
          row.turnStatus !== 'failed' && start !== '';
        if (sentInput || state === 'interacted') {
          const delivery = JSON.stringify([row.turn, row.key, id]), target = JSON.stringify([row.turn, id]);
          if (!this.interactions.has(delivery)) {
            this.interactions.add(delivery);
            if (!sent.has(target)) { announce = 'interacted'; sent.add(target); }
            if (this.interactions.size > 512) { this.interactions.delete(Array.from(this.interactions.keys())[0]); }
          }
        } else if (state === 'started' || state === 'running' || state === 'pendingInit') {
          if (updated && start !== undefined) { continue; }
          const spawn = state === 'started' || ['spawnAgent', 'spawn_agent'].includes(row.toolName);
          if (spawn && !start) { announce = 'started'; }
          if (!start || spawn) { this.tasks.set(id, row.key); }
        } else if (['completed', 'errored', 'interrupted', 'shutdown'].includes(state)) {
          if (start !== '') { announce = state === 'shutdown' ? 'interrupted' : state; }
          this.tasks.set(id, '');
        }
        if (announce && !this.baseline) {
          notices.push(new AgentNotice(id, signal.name, row.key + ':' + row.version, announce));
        }
        if (this.tasks.size > 512) { this.tasks.delete(Array.from(this.tasks.keys())[0]); }
      }
    }
    this.owner = owner; this.tail = rows[rows.length - 1].key; this.previous = positions;
    return notices;
  }
}
