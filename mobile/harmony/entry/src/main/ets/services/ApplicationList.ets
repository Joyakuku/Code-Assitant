import { ArchiveObject } from './OfflineArchive';

function textField(row: ArchiveObject, field: string): string {
  const value = row[field];
  if (typeof value !== 'string' || value.length > 256 || /[\u0000-\u001f\u007f]/.test(value)) { return ''; }
  return value;
}

function status(row: ArchiveObject, enabled: boolean, family: string): string {
  const setup = textField(row, 'setupStatus'), stage = textField(row, 'connectionState');
  if (!enabled && family === 'deepseek' && (setup === 'failed' || stage === 'error' || stage === 'failed')) {
    return '连接失败，尚未启用。请在电脑网关点「连接 DSH」，再刷新状态。';
  }
  if (!enabled) { return '未启用'; }
  if (setup === 'recovery-required') { return '需要恢复连接'; }
  if (setup === 'history-only') { return '仅可读取本机历史'; }
  if (row['connected'] === true || row['pipeReady'] === true || setup === 'session-access') { return '已连接'; }
  if (['starting', 'connecting'].includes(stage || setup)) { return '连接中'; }
  if (stage === 'error' || setup === 'failed') { return '连接失败'; }
  if (stage === 'timeout') { return '连接超时'; }
  if (stage === 'needs-initialization' || setup === 'needs-initialization') { return '需要初始化连接'; }
  if (setup === 'needs-permission') { return '等待授权'; }
  if (row['connected'] === false) { return '已启用，尚未连接'; }
  return '已启用，连接状态待核对';
}

export class ApplicationEntry {
  id: string;
  name: string;
  detail: string;
  constructor(row: ArchiveObject, family: string, top: boolean) {
    const raw = textField(row, 'id');
    const desktop = !top && family === 'codex' && raw === 'desktop';
    const validChild = family === 'codex' ? /^(codex|wsl):[0-9a-f]{32}$/.test(raw) :
      family === 'claude' && /^(claude|wsl-claude):[0-9a-f]{32}$/.test(raw);
    if (!top && !desktop && !validChild) { throw new Error('实例标识无效'); }
    const enabled = top && family === 'claude' ? (row['nativeEnabled'] ?? row['enabled']) : row['enabled'];
    if (typeof enabled !== 'boolean') { throw new Error('接入状态无效'); }
    this.id = desktop ? 'codex' : raw;
    this.name = desktop ? 'App / CLI' : textField(row, 'name') || textField(row, 'label') || '未命名实例';
    this.detail = status(row, enabled, family);
  }
}

export class ApplicationGroup {
  id: string;
  family: string;
  name: string;
  visible: boolean | null = null;
  entries: ApplicationEntry[] = [];
  summary(): string {
    const entry = this.entries[0];
    return entry.id === this.id ? entry.detail : entry.name + ' · ' + entry.detail;
  }
  constructor(row: ArchiveObject) {
    this.id = textField(row, 'id');
    this.name = textField(row, 'name');
    if (!/^(?:(?:codex|claude|deepseek)(?::[0-9a-f]{32})?|zcode|antigravity)$/.test(this.id) ||
        !this.name.trim()) { throw new Error('无法核对应用标识'); }
    this.family = this.id.split(':')[0];
    const children = (row['entries'] ?? []) as ArchiveObject[];
    if (!Array.isArray(children) || children.length > 128) { throw new Error('实例列表无效'); }
    if (this.id !== 'codex' || !children.length) { this.entries.push(new ApplicationEntry(row, this.family, true)); }
    for (const entry of children) { this.entries.push(new ApplicationEntry(entry, this.id, false)); }
  }
}

// Keep only names, aggregate state and local presentation choices. The
// management projection is never used for session authorization.
export class ApplicationList {
  groups: ApplicationGroup[] = [];
  constructor(rows: ArchiveObject[]) {
    if (rows.length > 128) { throw new Error('应用列表过长'); }
    const ids = new Set<string>(), instances = new Set<string>();
    for (const row of rows) {
      const group = new ApplicationGroup(row);
      if (ids.has(group.id)) { throw new Error('应用重复'); }
      ids.add(group.id);
      for (const item of group.entries) {
        if (instances.has(item.id)) { throw new Error('实例重复'); }
        instances.add(item.id);
      }
      this.groups.push(group);
    }
  }
  icons(raw: string): boolean {
    for (const group of this.groups) { group.visible = null; }
    if (!raw || raw.length > 65536) { return false; }
    try {
      const decoded = JSON.parse(raw) as Object;
      const icons = (typeof decoded === 'string' ? JSON.parse(decoded) : decoded) as ArchiveObject[];
      if (!Array.isArray(icons) || icons.length !== this.groups.length) { return false; }
      const choices = new Map<string, boolean>();
      for (const icon of icons) {
        const id = textField(icon, 'id'), name = textField(icon, 'name');
        const visible = icon['visible'];
        if (choices.has(id) || typeof visible !== 'boolean' ||
            !this.groups.some((group: ApplicationGroup) => group.id === id && group.name === name)) { return false; }
        choices.set(id, visible);
      }
      for (const group of this.groups) { group.visible = choices.get(group.id)!; }
      return true;
    } catch { return false; }
  }
}
