import { util } from '@kit.ArkTS';

interface ComputerRow {
  id: string;
  name: string;
  current: boolean;
}

// Keys are ephemeral. A web document never receives the other Serve addresses.
export class AssistantNavigation {
  private keys: Map<string, string> = new Map();
  private revision: number = -1;
  private started: boolean = false;

  startup(saved: string[], last: string): string {
    if (this.started) { return ''; }
    this.started = true;
    return saved.includes(last) ? last : saved[0] || '';
  }

  computers(saved: string[], current: string, name: (base: string) => string, revision: number): ComputerRow[] {
    if (this.revision !== revision) { this.keys.clear(); this.revision = revision; }
    const rows: ComputerRow[] = [];
    for (const base of saved) {
      if (!this.keys.has(base)) { this.keys.set(base, util.generateRandomUUID()); }
      rows.push({ id: this.keys.get(base)!, name: name(base), current: base === current });
    }
    return rows;
  }

  resolve(key: string, saved: string[], revision: number): string {
    if (!key || revision !== this.revision) { return ''; }
    return saved.find(base => this.keys.get(base) === key) || '';
  }
}
