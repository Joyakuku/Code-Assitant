import { ArchiveObject } from './OfflineArchive';
import { DirectorySnapshot, SessionTarget } from './OnlineReader';

function label(row: ArchiveObject, name: string): string {
  return typeof row[name] === 'string' ? row[name] as string : '';
}

export class DirectoryItem {
  key: string;
  title: string;
  path: string = '';
  subtitle: string = '';
  group: boolean;
  expanded: boolean = false;
  count: number = 0;
  pinned: boolean = false;
  unread: boolean = false;
  running: number = 0;
  awaiting: number = 0;
  activity(row: ArchiveObject, connected: boolean): void {
    const live = connected && row['connected'] !== false && row['readOnly'] !== true;
    this.awaiting = live && (row['awaitingResponse'] === true ||
      (Array.isArray(row['requests']) && (row['requests'] as ArchiveObject[]).length > 0)) ? 1 : 0;
    this.running = live && !this.awaiting && (row['status'] === 'active' ||
      (row['turnStatus'] === 'inProgress' && row['status'] !== 'idle')) ? 1 : 0;
  }
  signature(): string {
    return JSON.stringify([this.key, this.title, this.expanded, this.count, this.subtitle, this.pinned, this.unread,
      this.group, this.web, this.webProjects, this.archiveWeb, this.source, this.rename, this.fork,
      this.time, this.path, this.project, this.running, this.awaiting]);
  }
  web: boolean = false;
  webProjects: boolean = false;
  archiveWeb: boolean = false;
  rename: boolean = false;
  fork: boolean = false;
  time: number = 0;
  source: string = '';
  project: string = '';
  // Only list typography is compact. Keep the exact title for search, copying and rename.
  listTitle(): string {
    return this.group ? this.title : this.title.replace(/\s+/g, ' ').trim() || '未命名对话';
  }
  constructor(key: string, title: string, group: boolean) {
    this.key = key; this.title = title; this.group = group;
  }
}

class WorkspaceGroup {
  header: DirectoryItem;
  items: DirectoryItem[] = [];
  project: string;
  backend: string;
  constructor(header: DirectoryItem, project: string, backend: string) {
    this.header = header; this.project = project; this.backend = backend;
  }
}

// Local filters affect the projection only. The caller keeps the selection,
// feed membership and fold choices for the full authorized directory.
export class DirectoryFilter {
  pinned: boolean = false;
  unread: boolean = false;
  phase: string = '';
  source: string = '';
  active(): boolean { return this.pinned || this.unread || !!this.phase || !!this.source; }
  copy(): DirectoryFilter {
    const next = new DirectoryFilter();
    next.pinned = this.pinned; next.unread = this.unread;
    next.phase = this.phase; next.source = this.source;
    return next;
  }
  accepts(item: DirectoryItem, keys: Set<string>): boolean {
    return (!this.pinned || item.pinned) && (!this.unread || keys.has(item.key)) &&
      (!this.source || this.source === item.source) &&
      (!this.phase || (this.phase === 'running' && item.running > 0) ||
        (this.phase === 'awaiting' && item.awaiting > 0));
  }
}

// Only a display projection. No mutations of native membership, startup order,
// pin preferences, or working directories.
export class WorkspaceCatalog {
  private groups: WorkspaceGroup[] = [];
  private closed: Set<string> = new Set();
  private sessions: Map<string, DirectoryItem> = new Map();
  sources: string[] = [];
  detail(key: string): DirectoryItem | null { return this.sessions.get(key) || null; }
  contains(key: string): boolean { return this.sessions.has(key); }
  // SessionTarget.allowed already excluded archived, unreadable and child rows.
  // Neither display grouping, pin order nor the local reading clock is evidence
  // of activity. Keep server order for ties.
  mostRecent(): string {
    let key = '', time = -1;
    this.sessions.forEach((item: DirectoryItem) => {
      if (item.time > time) { key = item.key; time = item.time; }
    });
    return key;
  }
  ids(): string[] {
    return Array.from(this.sessions.keys()).map((key: string) => new SessionTarget(key).id);
  }
  clearActivity(): void {
    this.sessions.forEach((item: DirectoryItem) => { item.running = 0; item.awaiting = 0; });
  }
  updateActivity(host: string, ids: string[], rows: ArchiveObject[]): void {
    const allowed = new Set<string>(ids);
    for (const id of ids) { this.sessions.get(JSON.stringify(['codex', host, id]))?.activity({}, false); }
    for (const row of rows) {
      if (row && row['host'] === host && allowed.has(label(row, 'id'))) {
        this.sessions.get(JSON.stringify(['codex', host, row['id']]))?.activity(row, row['connected'] === true);
      }
    }
  }
  replace(data: DirectorySnapshot): void {
    const groups = new Map<string, WorkspaceGroup>(), names = new Map<string, number>();
    const paths = new Map<string, number>(), sources = new Set<string>();
    const codex = /^(codex$|codex:|wsl:)/.test(data.entry);
    const provider = codex ? 'codex' : data.entry;
    const sessions = new Map<string, DirectoryItem>();
    for (const row of data.sessions) {
      if (!row || !label(row, 'id')) { continue; }
      const session = JSON.stringify([provider, data.host, row['id']]);
      let target: SessionTarget;
      try { target = new SessionTarget(session); } catch { continue; }
      if (target.entry !== data.entry || !target.allowed(row)) { continue; }
      if (sessions.has(session)) { throw new Error('会话列表存在重复标识'); }
      const projectKey = label(row, 'projectKey');
      const project = label(row, 'projectId') || (projectKey === data.host + '|unassigned' ? '' : projectKey);
      const cwd = label(row, 'cwd').trim(), path = cwd.replace(/[\\/]+$/, '') || cwd;
      const backend = label(row, 'backend');
      const id = JSON.stringify([data.entry, data.host, backend, project ? 'project' : 'cwd', project || path]);
      let group = groups.get(id);
      if (!group) {
        const title = (project && label(row, 'projectName')) ||
          (projectKey === data.host + '|unassigned' || label(row, 'projectName') === '未归类' ? '未归类' : '') || path.split(/[\\/]/).pop() || path || '未分配';
        const header = new DirectoryItem(id, title, true);
        header.path = path;
        group = new WorkspaceGroup(header, project, backend);
        groups.set(id, group);
        names.set(title, (names.get(title) || 0) + 1);
        const pair = JSON.stringify([title, path]);
        paths.set(pair, (paths.get(pair) || 0) + 1);
      }
      const item = new DirectoryItem(session, label(row, 'title') || label(row, 'name') || '未命名对话', false);
      const time = Number(row['recency'] || row['updatedAt'] || row['lastUserInputAt'] || 0);
      item.time = Number.isFinite(time) && time > 0 && time < 8.64e15 ? (time < 1e12 ? time * 1000 : time) : 0;
      if (!codex) { item.activity(row, data.connected); }
      else {
        const previous = this.sessions.get(session);
        if (previous && data.connected && row['connected'] !== false && row['readOnly'] !== true) { item.running = previous.running; item.awaiting = previous.awaiting; }
      }
      item.pinned = row['bridgePinned'] === true;
      const access = row['access'] as ArchiveObject;
      item.rename = access?.['canConfigure'] === true;
      item.fork = access?.['canEditMessages'] === true;
      if (provider === 'deepseek' && row['webProfile'] === true) {
        const caps = row['capabilities'] as ArchiveObject;
        item.web = true; item.webProjects = caps?.['organization'] === true; item.rename = caps?.['rename'] === true; item.fork = caps?.['fork'] === true;
        item.archiveWeb = caps?.['archive'] === true;
      }
      item.path = cwd;
      // The display name must match the sidebar, not an opaque host/project id.
      item.project = group.header.title === '未分配' ? '独立对话' : group.header.title;
      item.source = label(row, 'source') || backend;
      if (item.source) { sources.add(item.source); }
      sessions.set(session, item);
      group.items.push(item); group.header.time = Math.max(group.header.time, item.time);
    }
    const sorted = Array.from(groups.values()).sort((a: WorkspaceGroup, b: WorkspaceGroup) =>
      b.header.time - a.header.time || a.header.key.localeCompare(b.header.key));
    for (const group of sorted) {
      const header = group.header;
      if ((group.project || header.title !== '未归类') && (names.get(header.title) || 0) > 1) {
        const same = (paths.get(JSON.stringify([header.title, header.path])) || 0) > 1;
        header.subtitle = [header.path, same ? group.project : '', same ? group.backend : ''].filter((part: string) => !!part).join(' · ');
      }
      group.items.sort((a: DirectoryItem, b: DirectoryItem) => Number(b.pinned) - Number(a.pinned) ||
        b.time - a.time || b.key.localeCompare(a.key));
    }
    this.groups = sorted; this.sessions = sessions; this.sources = Array.from(sources).sort();
  }
  toggle(key: string): void {
    if (this.closed.has(key)) { this.closed.delete(key); } else { this.closed.add(key); }
  }
  // Only loaded sessions, regardless of presentation filters and folded projects.
  offlineRows(): DirectoryItem[] { return Array.from(this.sessions.values()); }
  rows(search: string, filters: DirectoryFilter = new DirectoryFilter(), unread: Set<string> = new Set()): DirectoryItem[] {
    const query = search.trim().toLowerCase(), result: DirectoryItem[] = [];
    for (const group of this.groups) {
      const header = group.header;
      const match = !query || header.title.toLowerCase().includes(query) || header.path.toLowerCase().includes(query);
      const items = group.items.filter((item: DirectoryItem) => filters.accepts(item, unread) &&
        (match || item.title.toLowerCase().includes(query) ||
          item.path.toLowerCase().includes(query)));
      if (!items.length) { continue; }
      header.count = items.length;
      header.expanded = !!query || filters.active() || !this.closed.has(header.key);
      header.running = 0; header.awaiting = 0;
      if (!header.expanded) {
        for (const item of items) { header.running += item.running; header.awaiting += item.awaiting; }
      }
      result.push(header);
      if (header.expanded) {
        for (const item of items) { item.unread = unread.has(item.key); result.push(item); }
      }
    }
    return result;
  }
}
