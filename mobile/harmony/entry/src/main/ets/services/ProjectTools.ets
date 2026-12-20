import { ArchiveObject } from './OfflineArchive';

function property(row: ArchiveObject, key: string): string {
  return typeof row[key] === 'string' ? row[key] as string : '';
}

function check(ok: boolean): void {
  if (!ok) { throw new Error('项目内容已变化，请刷新后重试'); }
}

function relative(path: string): boolean {
  return !!path && path.length <= 4096 && !/[\u0000-\u001f\u007f\\:]/.test(path) &&
    path.split('/').every((part: string) => !!part && part !== '.' && part !== '..');
}

export function projectDestination(directory: string, name: string): string {
  const path = directory ? directory + '/' + name : name;
  if (!relative(path) || !name.trim() || name.includes('/') || /[\u202a-\u202e\u2066-\u2069]/.test(name) ||
      path.split('/').some((part: string) => /^\.git[. ]*$|^\.bridge-upload-/i.test(part))) {
    throw new Error('请填写有效的文件名，不含路径或保留名称');
  }
  return path;
}

export const childId = /^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/i;

function taskLabel(status: string): string {
  switch (status) {
    case 'running': return '运行中';
    case 'stopping': return '正在停止';
    case 'completed': return '已完成';
    case 'resultPending': return '等待交付结果';
    case 'failed': return '失败';
    case 'cancelled': return '已取消';
    case 'interrupted': return '已中断';
    case 'killed': return '已停止';
    case 'idle': return '空闲';
    default: return '状态未知';
  }
}

const commitId = /^(?:[a-f0-9]{40}|[a-f0-9]{64})$/;
const fileOrders = ['name-asc', 'name-desc', 'modified-desc', 'modified-asc', 'size-desc', 'size-asc'];

// Only project-relative files, Git reads and session-scoped task records. No free-form endpoint, host filesystem scope,
// shell input or Git mutation can be represented by a request.
export class ProjectRequest {
  action: string;
  path: string;
  offset: number = 0;
  search: string = '';
  hidden: boolean = false;
  sort: number = 0;
  revision: string = '';
  section: string = '';
  version: string = '';
  limit: number = 40;
  currentBranch: boolean = false;
  first: number = 0;
  task: string = '';
  depth: number = 0;
  inset: number = 0;
  constructor(action: string = 'files', path: string = '') {
    this.action = action; this.path = path;
  }
  copy(): ProjectRequest {
    const next = new ProjectRequest(this.action, this.path);
    next.offset = this.offset; next.search = this.search; next.hidden = this.hidden; next.sort = this.sort;
    next.revision = this.revision; next.section = this.section; next.version = this.version;
    next.limit = this.limit; next.currentBranch = this.currentBranch; next.first = this.first;
    next.task = this.task; next.depth = this.depth; next.inset = this.inset;
    return next;
  }
  imageType(): string {
    if (this.action !== 'preview' || !relative(this.path)) { return ''; }
    if (/\.png$/i.test(this.path)) { return 'image/png'; }
    if (/\.jpe?g$/i.test(this.path)) { return 'image/jpeg'; }
    return /\.webp$/i.test(this.path) ? 'image/webp' : '';
  }
  suffix(): string {
    if (this.action === 'download-info' && relative(this.path)) { return '/download'; }
    if (this.action === 'reference' && relative(this.path)) { return '/info'; }
    check(['files', 'preview', 'git-status', 'git-history', 'git-branches', 'git-diff', 'git-commit',
      'git-history-diff'].includes(this.action));
    return this.action === 'files' ? '' : '/' + this.action;
  }
  parameters(): string {
    if (this.action === 'agents') {
      check(!this.path && this.task.length <= 512 && !/[\u0000-\u001f\u007f]/.test(this.task) &&
        (!this.task || this.task.trim() === this.task));
      return this.task ? '&id=' + encodeURIComponent(this.task) : '';
    }
    check(!this.path || relative(this.path));
    check(Number.isSafeInteger(this.offset) && this.offset >= 0 && this.offset % 200 === 0);
    const path = '&path=' + encodeURIComponent(this.path);
    if (this.action === 'files') {
      check(Number.isInteger(this.sort) && !!fileOrders[this.sort] && this.search.length <= 200);
      return path + '&offset=' + this.offset + '&hidden=' + this.hidden + '&sort=' + fileOrders[this.sort] +
        '&search=' + encodeURIComponent(this.search);
    }
    if (this.action === 'download-info' && this.path) { return path + '&info=1'; }
    if (['preview', 'reference'].includes(this.action) && this.path) { return path; }
    if (this.action === 'git-status') {
      check((!this.offset && !this.version) || /^[a-f0-9]{64}$/.test(this.version));
      check(!this.section || (this.section === 'staged' && !!this.version));
      return '&limit=200&offset=' + this.offset + (this.version ? '&version=' + this.version : '') +
        (this.section ? '&section=staged' : '');
    }
    if (this.action === 'git-diff' && /^[a-f0-9]{64}$/.test(this.version) && this.path && ['staged', 'unstaged', 'untracked', 'conflict'].includes(this.section)) {
      return path + '&section=' + this.section;
    }
    if (this.action === 'git-branches') { return ''; }
    if (this.action === 'git-history') {
      check(Number.isInteger(this.limit) && this.limit >= 1 && this.limit <= 1000);
      return '&limit=' + this.limit + '&ref=' + (this.currentBranch ? 'current' : 'all');
    }
    if (commitId.test(this.revision)) {
      if (this.action === 'git-commit') { return '&revision=' + this.revision; }
      if (this.action === 'git-history-diff' && this.path) { return path + '&revision=' + this.revision; }
    }
    throw new Error('工作区操作无效');
  }
}

// Metadata comes from workspace/download?info=1. No caller can supply a URL,
// absolute path, archive mode for a regular file, or a host filesystem scope.
export class ProjectDownload {
  path: string;
  name: string;
  directory: boolean;
  size: number;
  large: boolean;
  constructor(request: ProjectRequest, data: ArchiveObject) {
    const name = request.path.split('/').pop() || '';
    this.directory = request.action === 'files';
    this.path = request.path;
    this.name = name + (this.directory ? '.zip' : '');
    const limit = data['clickDownloadMiB'] as number;
    check((this.directory || request.action === 'preview') && relative(this.path) && data['name'] === name &&
      data['path'] === this.path && data['kind'] === (this.directory ? 'directory' : 'file') &&
      Number.isSafeInteger(limit) && limit > 0 && limit <= 1048576);
    this.size = this.directory ? -1 : data['size'] as number;
    check(this.directory ? data['size'] === null :
      Number.isSafeInteger(this.size) && this.size >= 0 && this.size <= 1073741824);
    this.large = this.size > limit * 1048576;
  }
  matches(other: ProjectDownload): boolean {
    return this.path === other.path && this.name === other.name && this.directory === other.directory &&
      this.size === other.size && this.large === other.large;
  }
}

export class ProjectImage {
  mime: string;
  data: Uint8Array;
  constructor(mime: string, data: Uint8Array) { this.mime = mime; this.data = data; }
}

export class ProjectResponse {
  image: ProjectImage | null = null;
  data: ArchiveObject | null = null;
  tasks: ProjectView | null = null;
  denied: boolean = false;
  identityRejected: boolean = false;
  message: string = '暂时无法读取项目，请重试';
}

export class ProjectItem {
  stoppable: string = '';
  title: string;
  detail: string;
  next: ProjectRequest | null;
  style: string;
  constructor(title: string, detail: string = '', next: ProjectRequest | null = null, style: string = '') {
    this.title = title; this.detail = detail; this.next = next; this.style = style;
  }
}

function sizeText(size: number): string {
  if (size < 1024) { return String(size) + ' B'; }
  if (size < 1048576) { return (size / 1024).toFixed(1) + ' KB'; }
  return (size / 1048576).toFixed(1) + ' MB';
}

export class ProjectView {
  heading: string = '';
  note: string = '';
  items: ProjectItem[] = [];
  next: ProjectRequest | null = null;
  previous: ProjectRequest | null = null;
  source: string = '';
  imageMime: string = '';
  imageSize: number = 0;
  imageData: string = '';
  private page(request: ProjectRequest, data: ArchiveObject, count: number, version: string = ''): void {
    const total = Number(data['total']), end = request.offset + count;
    check(Number.isSafeInteger(data['total']) && total >= 0 && count <= 200 && end <= total && (!request.offset || count > 0) &&
      (end === total ? data['nextOffset'] === null : count === 200 && data['nextOffset'] === end));
    this.note = total ? String(request.offset + 1) + '–' + end + ' / ' + total : '';
    if (end < total) {
      this.next = request.copy(); this.next.offset = end; this.next.version = version; this.next.first = 0; this.next.inset = 0;
    }
    if (request.offset) {
      this.previous = request.copy(); this.previous.offset -= 200; this.previous.version = version; this.previous.first = 0; this.previous.inset = 0;
    }
  }
  private directory(request: ProjectRequest, data: ArchiveObject): void {
    const entries = data['entries'] as ArchiveObject[];
    check(data['path'] === request.path && data['sort'] === fileOrders[request.sort] && Array.isArray(entries));
    this.heading = request.path || property(data, 'project') || '项目目录';
    this.page(request, data, entries.length);
    const seen = new Set<string>();
    for (const entry of entries) {
      const kind = property(entry, 'kind'), name = property(entry, 'name'), path = property(entry, 'path');
      check(!!name && !name.includes('/') && !seen.has(name) && ['directory', 'file', 'blocked'].includes(kind) &&
        path === (request.path ? request.path + '/' : '') + name);
      seen.add(name);
      if (kind === 'blocked' || !relative(path)) {
        this.items.push(new ProjectItem(name, '链接或特殊文件')); continue;
      }
      if (kind === 'directory') {
        const next = new ProjectRequest('files', path);
        next.hidden = request.hidden; next.sort = request.sort;
        this.items.push(new ProjectItem(name, '文件夹', next, 'directory'));
      } else {
        check(Number.isSafeInteger(entry['size']) && Number(entry['size']) >= 0);
        this.items.push(new ProjectItem(name, sizeText(Number(entry['size'])), new ProjectRequest('preview', path)));
      }
    }
    if (!entries.length) { this.note = request.search ? '本目录没有匹配的文件' : '此目录为空'; }
  }
  private changes(request: ProjectRequest, data: ArchiveObject): void {
    this.heading = '变更';
    if (data['available'] === false) { this.note = '此项目没有可用的 Git 仓库'; return; }
    const version = property(data, 'version'), entries = data['entries'] as ArchiveObject[];
    check(data['available'] === true && /^[a-f0-9]{64}$/.test(version) && (!request.version || version === request.version) &&
      data['offset'] === request.offset && Array.isArray(entries));
    this.page(request, data, entries.length, version);
    this.heading = property(data, 'branch') || '变更';
    if (!entries.length) { this.note = '当前项目没有未提交的改动'; }
    for (const entry of entries) {
      const path = property(entry, 'path');
      const before = property(entry, 'oldPath');
      const append = (section: string, label: string): void => {
        const next = new ProjectRequest('git-diff', path);
        next.section = section; next.version = version; next.offset = request.offset;
        this.items.push(new ProjectItem(path, label + (before ? ' · 原路径 ' + before : ''), relative(path) ? next : null));
      };
      if (entry['conflict']) { append('conflict', '冲突'); }
      else if (entry['untracked']) { append('untracked', '未跟踪'); }
      else {
        const index = property(entry, 'index'), worktree = property(entry, 'worktree');
        check(!!index && !!worktree && (index !== '.' || worktree !== '.'));
        if (index !== '.') { append('staged', '已暂存 · ' + index); }
        if (worktree !== '.') { append('unstaged', '未暂存 · ' + worktree); }
      }
    }
  }
  private history(request: ProjectRequest, data: ArchiveObject): void {
    const commits = data['commits'] as ArchiveObject[];
    check(Array.isArray(commits) && commits.length <= request.limit);
    this.heading = request.currentBranch ? '当前分支历史' : '全部提交';
    const seen = new Set<string>();
    for (const commit of commits) {
      const id = property(commit, 'id');
      check(commitId.test(id) && !seen.has(id)); seen.add(id);
      const next = new ProjectRequest('git-commit'); next.revision = id;
      const labels = [id.slice(0, 8), property(commit, 'author'), property(commit, 'date').slice(0, 10), property(commit, 'refs')];
      this.items.push(new ProjectItem(property(commit, 'subject') || '无标题提交',
        labels.filter((item: string) => !!item).join(' · '), next));
    }
    if (data['hasMore'] === true && request.limit < 1000) {
      this.next = request.copy(); this.next.limit = Math.min(1000, request.limit + 40);
    } else if (data['hasMore']) { this.note = '已显示最近 1000 条提交'; }
    if (!commits.length) { this.note = '暂无提交'; }
  }
  private commit(request: ProjectRequest, data: ArchiveObject): void {
    const entries = data['entries'] as ArchiveObject[];
    check(data['id'] === request.revision && Array.isArray(entries));
    this.heading = request.revision.slice(0, 12) + ' · ' + property(data, 'author');
    this.items.push(new ProjectItem(property(data, 'message') || '无提交说明', request.revision));
    for (const entry of entries) {
      const path = property(entry, 'path'), next = new ProjectRequest('git-history-diff', path);
      next.revision = request.revision;
      const old = property(entry, 'oldPath');
      this.items.push(new ProjectItem(path, property(entry, 'change') + (old ? ' · 原路径 ' + old : ''), relative(path) ? next : null));
    }
  }
  private branches(data: ArchiveObject): void {
    const entries = data['branches'] as ArchiveObject[];
    check(Array.isArray(entries)); this.heading = '本地分支';
    for (const entry of entries) {
      const id = property(entry, 'id'), name = property(entry, 'name'), next = new ProjectRequest('git-commit');
      check(commitId.test(id) && !!name); next.revision = id;
      this.items.push(new ProjectItem(name, (entry['current'] ? '当前分支 · ' : '') +
        id.slice(0, 8) + ' ' + property(entry, 'upstream'), next, entry['current'] ? 'current' : 'branch'));
    }
    if (!entries.length) { this.note = '暂无本地分支'; }
  }
  private document(request: ProjectRequest, data: ArchiveObject): void {
    check(data['path'] === request.path);
    const kind = property(data, 'kind'), file = request.action === 'preview';
    if (file) { check(data['name'] === request.path.split('/').pop()); }
    if (request.action === 'git-diff') { check(request.section === data['section']); }
    this.heading = request.path;
    if (!file && kind === 'large') { this.note = '差异过大，请在电脑上查看'; return; }
    if (file && kind === 'image') {
      const mime = property(data, 'mime'), size = Number(data['size']);
      if (!['image/png', 'image/jpeg', 'image/webp'].includes(mime)) {
        this.note = '暂不支持预览此格式，可下载后查看'; return;
      }
      check(relative(request.path) && Number.isSafeInteger(data['size']) && size > 0 && size <= 1536 * 1024 &&
        property(data, 'data').length === Math.ceil(size / 3) * 4);
      this.imageMime = mime; this.imageSize = size; this.imageData = property(data, 'data');
      this.note = sizeText(size);
      return;
    }
    if (kind === 'binary' || (!file && kind === 'submodule')) {
      this.note = kind === 'submodule' ? '子模块变更' : '此文件暂不支持差异预览'; return;
    }
    check((file ? kind === 'text' : kind === 'diff' || kind === 'conflict') && typeof data['text'] === 'string');
    this.source = property(data, 'text');
    if (!this.source) { this.note = file ? '空文件' : '没有文本差异'; return; }
    if (kind === 'conflict') { this.note = '冲突文件 · 当前工作区内容'; }
    // Group adjacent lines with the same semantics. Bound each text layout
    // even for minified files and avoid an element for every individual line.
    let chunk = '', style = '';
    const flush = (): void => {
      if (chunk) { this.items.push(new ProjectItem(chunk, '', null, style)); chunk = ''; }
    };
    let start = 0;
    while (start < this.source.length) {
      const line = this.source.indexOf('\n', start);
      const end = line < 0 ? this.source.length : line + 1;
      const type = kind !== 'diff' ? 'code' : this.source[start] === '+' ? 'add' : this.source[start] === '-' ? 'remove' :
        this.source.startsWith('@@', start) ? 'hunk' : 'code';
      if (style !== type || chunk.length + end - start > 2048) { flush(); }
      style = type;
      while (end - start > 2048) {
        let stop = start + 2048;
        const last = this.source.charCodeAt(stop - 1);
        if (last >= 0xd800 && last <= 0xdbff) { stop--; }
        chunk = this.source.slice(start, stop); flush(); start = stop;
      }
      chunk += this.source.slice(start, end); start = end;
    }
    flush();
  }
  private taskList(data: ArchiveObject, root: string, codex: boolean): void {
    const rows = data[codex ? 'agents' : 'tasks'] as ArchiveObject[];
    check(Array.isArray(rows) && rows.length <= (codex ? 128 : 4096));
    this.heading = codex ? '子智能体' : '后台任务';
    this.note = codex ? (data['limited'] ? '已保存记录 · 仅显示前 128 项' : '已保存记录') : '上次读取的任务状态';
    if (!rows.length) { this.note = codex ? '还没有已保存的子智能体任务' : '此会话没有后台任务'; return; }
    const seen = new Set<string>();
    const children = new Map<string, ArchiveObject[]>();
    for (const row of rows) {
      const id = property(row, 'id');
      check(!!id && id.length <= 512 && id.trim() === id && !/[\u0000-\u001f\u007f]/.test(id) && !seen.has(id));
      seen.add(id);
      const next = new ProjectRequest('agents'); next.task = id;
      if (codex) {
        const parent = property(row, 'parentId');
        check(id !== root && childId.test(id) && !!parent && parent !== id);
        const group = children.get(parent) || [];
        group.push(row); children.set(parent, group);
      } else {
        const label = taskLabel(property(row, 'status')), subtitle = property(row, 'subtitle');
        const item = new ProjectItem(property(row, 'title') || id, label + (subtitle ? ' · ' + subtitle : ''),
          row['expandable'] === true || row['kind'] === 'swarm' ? next : null, 'task');
        if (row['cancellable'] === true) { item.stoppable = id; }
        this.items.push(item);
      }
    }
    if (!codex) { return; }
    // Only traverse descendants of this exact root. Unique IDs and the
    // item count reject cycles, missing ancestors and unrelated forests.
    const visit = (parent: string, depth: number): void => {
      const siblings = children.get(parent);
      if (!siblings) { return; }
      for (const row of siblings) {
        const next = new ProjectRequest('agents');
        next.task = property(row, 'id'); next.depth = depth;
        const nickname = property(row, 'nickname'), title = property(row, 'title');
        const label = row['archived'] ? '已归档' : '已保存';
        this.items.push(new ProjectItem(nickname || title || '未命名任务',
          nickname && title && nickname !== title ? title + ' · ' + label : label,
          depth < 32 ? next : null, 'task'));
        visit(next.task, depth + 1);
      }
    };
    visit(root, 0);
    check(this.items.length === rows.length);
  }
  private record(label: string, body: string, style: string): void {
    if (!body) { return; }
    let start = 0;
    while (start < body.length) {
      let end = Math.min(start + 8192, body.length);
      const last = body.charCodeAt(end - 1);
      if (end < body.length && last >= 0xd800 && last <= 0xdbff) { end--; }
      this.items.push(new ProjectItem(body.slice(start, end), start ? label + ' · 续' : label, null, style));
      start = end;
    }
  }
  detail(id: string, data: ArchiveObject, list: ArchiveObject, codex: boolean): void {
    const selected = this.items.find((item: ProjectItem) => item.next?.task === id);
    check(!!id && !!selected);
    this.heading = selected!.title;
    this.items = [];
    if (codex) {
      check(data['id'] === id && data['saved'] === true && Array.isArray(data['turns']));
      const turns = data['turns'] as ArchiveObject[];
      const agent = (list['agents'] as ArchiveObject[]).find((row: ArchiveObject) => row['id'] === id)!;
      const status = turns.length ? property(turns[turns.length - 1], 'status') : '';
      this.note = '最近记录 · ' + (status === 'inProgress' ? '当时正在运行，未实时确认' : taskLabel(status)) +
        (data['historyComplete'] === true ? '' : ' · 仅最近 10 轮');
      for (const turn of turns) {
        const messages = turn['messages'] as ArchiveObject[];
        check(Array.isArray(messages));
        for (const message of messages) {
          const role = property(message, 'role');
          if (role === 'assistant' || role === 'user') {
            this.record(role === 'assistant' ? '回复' : '任务输入', property(message, 'text'), role);
          } else {
            this.record(property(message, 'name') || property(message, 'kind') || '工具记录',
              property(message, 'output') || property(message, 'text'), 'output');
          }
        }
      }
      if (!this.items.length) { this.note += ' · 尚无正文'; }
      this.items.push(new ProjectItem([property(agent, 'role'), property(agent, 'path'), id]
        .filter((part: string) => !!part).join(' · '), '任务信息', null, 'info'));
      return;
    }
    const task = data['task'] as ArchiveObject, detail = data['detail'] as ArchiveObject;
    check(!!task && task['id'] === id && !!detail);
    this.note = '读取时 · ' + taskLabel(property(task, 'status')) + (detail['truncated'] ? ' · 仅最新部分' : '');
    this.record('任务详情', property(detail, 'text'), task['kind'] === 'background' ? 'output' : 'assistant');
    const entries = detail['entries'] as ArchiveObject[];
    check(!entries || Array.isArray(entries));
    if (entries) {
      for (const row of entries) {
        this.record(property(row, 'agent') || property(row, 'sender') || property(row, 'role') || '任务记录',
          property(row, 'text') || property(row, 'message') || property(row, 'content'), 'assistant');
      }
    }
    if (!this.items.length) { this.note += ' · 暂无详情'; }
  }
  constructor(request: ProjectRequest, data: ArchiveObject, root: string = '', codex: boolean = false) {
    request.parameters();
    if (request.action === 'agents') { check(!!root); this.taskList(data, root, codex); }
    else if (request.action === 'files') { this.directory(request, data); }
    else if (request.action === 'git-status') { this.changes(request, data); }
    else if (request.action === 'git-history') { this.history(request, data); }
    else if (request.action === 'git-commit') { this.commit(request, data); }
    else if (request.action === 'git-branches') { this.branches(data); }
    else { this.document(request, data); }
  }
}

// Width preferences stay independent of the temporary space available to a tool.
export class ProjectLayout {
  static dock(width: number, height: number): boolean { return width >= 932 && width > height && height > 0; }
  static panel(width: number, height: number): number {
    return ProjectLayout.dock(width, height) ? Math.min(width - 572, 420) :
      Math.max(0, Math.min(640, width * 0.9));
  }
  static sidebar(width: number, height: number, open: boolean): number {
    if (width < 840 || width <= height) { return 0; }
    const free = width - 560 - (open ? ProjectLayout.panel(width, height) + 12 : 0);
    return free < 280 ? 0 : Math.min(336, free);
  }
}


// Retain navigation only, never repository responses, image data or file
// contents. Every re-entry reads the current target and scope again.
export class SidePosition {
  writerScope: string = '';
  session: string = '';
  directory: string = '';
  temporary: boolean = false;
  account: string = '';
  anchor: string = '';
  neighbor: string = '';
  offset: number = 0;
}

export class ProjectBookmark {
  terminalId: string = '';
  terminalDraft: string = '';
  terminalDirect: boolean = true;
  terminalFont: number = 14;
  terminalUncertain: boolean = false;
  side: SidePosition = new SidePosition();
  active: string = 'files';
  compact: boolean = false;
  selectedTool: boolean = false;
  tabs: Map<string, ProjectRequest[]> = new Map();
  remember(tool: string, trail: ProjectRequest[], route: ProjectRequest): void {
    const history = trail.slice(-31).map((item: ProjectRequest) => item.copy());
    history.push(route.copy());
    this.tabs.set(tool, history);
  }
  restore(tool: string): ProjectRequest[] {
    const history = this.tabs.get(tool);
    return history ? history.map((item: ProjectRequest) => item.copy()) : [];
  }
}

export class ProjectBookmarks {
  private saved: Map<string, ProjectBookmark> = new Map();
  select(session: string, directory: string, gateway: string = '', account: string = '', writerScope: string = ''): ProjectBookmark {
    const key = JSON.stringify([session, directory, gateway, account, writerScope]);
    const bookmark = this.saved.get(key) || new ProjectBookmark();
    this.saved.delete(key); this.saved.set(key, bookmark);
    if (this.saved.size > 12) { this.saved.delete(Array.from(this.saved.keys())[0]); }
    return bookmark;
  }
}
