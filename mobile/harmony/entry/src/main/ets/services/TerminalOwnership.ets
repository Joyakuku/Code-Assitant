import { ArchiveObject } from './OfflineArchive';

class Lease {
  terminal: string;
  handle: string = '';
  uncertain: boolean = false;
  constructor(id: string) { this.terminal = id; }
}

// A hidden tab retains the terminal ID. Losing an acknowledgement locks
// input until the specific terminal is reconciled or explicitly closed.
export class TerminalOwnership {
  private slots: Map<string, Lease> = new Map();
  hasActivity(): boolean {
    for (const lease of this.slots.values()) {
      if (lease.handle || lease.uncertain) { return true; }
    }
    return false;
  }
  update(origin: string, route: ArchiveObject, active: boolean): string {
    const action = route['action'], handle = route['handle'] as string, terminal = route['terminal'] as string;
    const uuid = /^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/i;
    const provider = route['provider'] || 'codex';
    const validSession = provider === 'deepseek' ? route['host'] === 'local' &&
      typeof route['id'] === 'string' && /^[a-zA-Z0-9_.-]{1,256}$/.test(route['id'] as string) :
      provider === 'codex' && uuid.test(route['id'] as string);
    if (!origin || !uuid.test(handle) || !uuid.test(terminal) || !validSession ||
        !route['host'] || !route['cwd'] || !/^[a-f0-9]{64}$/.test(route['account'] as string) ||
        !/^[a-f0-9]{64}$/.test(route['gateway'] as string)) { return ''; }
    const key = JSON.stringify([origin, provider, route['gateway'], route['account'], route['host'], route['id'], route['cwd']]);
    let slot = this.slots.get(key);
    if (action === 'take' && active) {
      if (slot?.handle && slot.handle !== handle) { return ''; }
      const fresh = !slot;
      if (!slot) { slot = new Lease(terminal); this.slots.set(key, slot); }
      slot.handle = handle;
      return (fresh ? 'reserved:' : slot.uncertain ? 'uncertain:' : 'existing:') + slot.terminal;
    }
    if (!slot || slot.handle !== handle || slot.terminal !== terminal) { return ''; }
    if (action === 'release') { slot.handle = ''; return 'released'; }
    if (!active) { return ''; }
    if (action === 'check') { return 'owned'; }
    if (action === 'input' && !slot.uncertain) { slot.uncertain = true; return 'owned'; }
    if (action === 'settle') { slot.uncertain = false; return 'settled'; }
    if (action === 'forget') { this.slots.delete(key); return 'forgotten'; }
    return '';
  }
}
