import { commandName } from './ComposerCommands';
import { util } from '@kit.ArkTS';
import { ArchiveAccount, ArchiveObject, OfflineArchive } from './OfflineArchive';
import { ProjectRequest } from './ProjectTools';
import { SessionTarget } from './OnlineReader';

function cloneDraft(value: ArchiveObject): ArchiveObject {
  return JSON.parse(JSON.stringify(value)) as ArchiveObject;
}

function draftArray(value: Object | null): ArchiveObject[] {
  if (value === undefined || value === null) { return []; }
  if (!Array.isArray(value)) { throw new Error('无法识别，请核对本机草稿'); }
  return value as ArchiveObject[];
}

export function effortName(effort: string): string {
  const names: Record<string, string> = { 'none': '无', 'minimal': '最低', 'low': '低', 'medium': '中',
    'high': '高', 'xhigh': '极高', 'persistent': '持续', 'max': 'Max', 'ultra': 'Ultra' };
  return Object.keys(names).includes(effort) ? names[effort] : '';
}

export class ModelOption {
  id: string;
  name: string;
  efforts: string[];
  preferred: string;
  constructor(row: ArchiveObject, web: boolean = false) {
    this.id = row['id'] as string; this.name = (row['displayName'] || row['name'] || this.id) as string;
    const efforts = (row['efforts'] ?? []) as string[];
    if (typeof this.id !== 'string' || !this.id || this.id.length > 200 || /[\s\x00-\x1f\x7f]/.test(this.id) ||
        typeof this.name !== 'string' || !this.name.trim() || !Array.isArray(efforts) ||
        efforts.some((item: string) => typeof item !== 'string' || ((item === 'persistent' || !effortName(item)) && !(web && /^[a-zA-Z0-9_.-]{1,64}$/.test(item))))) {
      throw new Error('无法识别模型，请重新读取目录');
    }
    this.efforts = Array.from(new Set(efforts));
    const preferred = row['defaultEffort'] as string;
    this.preferred = this.efforts.includes(preferred) ? preferred : this.efforts[0] || '';
  }
}

export function permissionLabel(mode: string): string {
  return mode === 'ask' ? '按需询问' : mode === 'auto-review' ? '自动审查' :
    mode === 'full-access' ? '完全访问' : '自定义权限';
}

export class PermissionOption {
  preset: string;
  available: boolean;
  reason: string;
  label: string = '';
  constructor(row: ArchiveObject, web: boolean = false) {
    if (web) {
      this.preset = row['value'] as string;
      this.label = row['label'] as string;
      if (typeof this.preset !== 'string' || !this.preset || typeof this.label !== 'string' || !this.label) {
        throw new Error('DSH 权限选项无效');
      }
      this.available = (row['disabled'] === undefined || row['disabled'] === false) &&
        (row['available'] === undefined || row['available'] === true);
      this.reason = typeof row['description'] === 'string' ? row['description'] as string : '';
      return;
    }
    this.preset = row['preset'] as string;
    if (!['ask', 'auto-review', 'full-access'].includes(this.preset) || typeof row['available'] !== 'boolean') {
      throw new Error('权限选项无效');
    }
    if (row['reason'] !== undefined && row['reason'] !== null && typeof row['reason'] !== 'string') {
      throw new Error('权限限制说明无效');
    }
    this.available = row['available'] === true;
    this.reason = typeof row['reason'] === 'string' ? (row['reason'] as string).slice(0, 256) : '';
    if (this.reason) { this.available = false; }
  }
}

export class PermissionCatalog {
  mode: string;
  options: PermissionOption[];
  constructor(wire: ArchiveObject, current: string, web: boolean = false) {
    const rows = wire['options'] as ArchiveObject[];
    if (!current || wire[web ? 'mode' : 'current'] !== current || !Array.isArray(rows) || !rows.length || rows.length > (web ? 64 : 3)) {
      throw new Error('权限设置已变化');
    }
    this.mode = current;
    this.options = rows.map((row: ArchiveObject) => new PermissionOption(row, web));
    if (new Set(this.options.map((row: PermissionOption) => row.preset)).size !== rows.length) {
      throw new Error('权限选项重复');
    }
  }
  allows(mode: string): boolean {
    return this.mode !== mode && this.options.some((row: PermissionOption) => row.preset === mode && row.available);
  }
  sameChoice(shown: PermissionCatalog, preset: string): boolean {
    const before = shown.options.find((row: PermissionOption) => row.preset === preset);
    const fresh = this.options.find((row: PermissionOption) => row.preset === preset);
    return this.mode === shown.mode && !!before && !!fresh && before.available && fresh.available &&
      before.label === fresh.label && before.reason === fresh.reason;
  }
}

export class ModelCatalog {
  rows: ModelOption[];
  stamp: string;
  fresh: boolean;
  model: string;
  effort: string;
  constructor(data: ArchiveObject, version: string, account: string, model: string, effort: string) {
    const rows = data['models'] as ArchiveObject[];
    this.model = model; this.effort = effort;
    this.stamp = data['catalog'] as string; this.fresh = data['fresh'] === true;
    if (typeof this.stamp !== 'string' || !/^[a-f0-9]{24}$/.test(this.stamp) ||
        !version || data['version'] !== version || data['account'] !== account ||
        (data['model'] ?? '') !== model || (data['effort'] ?? '') !== effort || !Array.isArray(rows) || rows.length > 2000) {
      throw new Error('模型目录已变化');
    }
    this.rows = rows.map((row: ArchiveObject) => new ModelOption(row, data['web'] === true));
    if (new Set(this.rows.map((row: ModelOption) => row.id)).size !== rows.length) { throw new Error('模型标识重复'); }
  }
  allows(model: string, effort: string): boolean {
    const row = this.rows.find((item: ModelOption) => item.id === model);
    return !!row && this.fresh && (row.efforts.length ? row.efforts.includes(effort) : effort === '') &&
      (this.model !== model || (!!effort && this.effort !== effort));
  }
}

export class DraftFile {
  // A transient preview never enters the persisted row or submission body.
  preview: ArrayBuffer | null = null;
  id: string;
  name: string;
  path: string = '';
  absolute: string = '';
  directory: boolean = false;
  detail: string;
  row: ArchiveObject;
  checking: boolean = false;
  constructor(row: ArchiveObject) {
    this.row = row; this.name = row['name'] as string; this.id = row['id'] as string;
    this.checking = row['status'] === 'checking' && !row['reference'] && typeof row['sha256'] === 'string' &&
      /^[a-f0-9]{64}$/.test(row['sha256'] as string);
    if (typeof this.id !== 'string' || !/^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/i.test(this.id) ||
        typeof this.name !== 'string' || !this.name || /[\\/\x00-\x1f\x7f]/.test(this.name) ||
        !this.checking && row['status'] !== 'ready') { throw new Error('请重新核对附件'); }
    const reference = row['reference'] as ArchiveObject | null;
    if (reference !== undefined && reference !== null) {
      this.path = reference['path'] as string; this.absolute = reference['absolutePath'] as string;
      this.directory = row['kind'] === 'directory';
      if (typeof this.path !== 'string' || typeof this.absolute !== 'string' || !this.absolute.startsWith('/') ||
          /[\x00-\x1f\x7f]/.test(this.absolute) ||
          !['file', 'directory'].includes(row['kind'] as string) || this.path.split('/').pop() !== this.name ||
          Object.keys(reference).some((key: string) => !['path', 'absolutePath'].includes(key))) {
        throw new Error('请重新核对文件引用');
      }
      new ProjectRequest('reference', this.path).parameters();
      this.detail = this.directory ? '项目文件夹' : '项目文件';
    } else {
      const size = row['size'] as number;
      if (row['kind'] === 'directory' || !Number.isSafeInteger(size) || size < 1 || size > 20971520) { throw new Error('请核对附件大小'); }
      this.detail = (this.checking ? '上传结果待确认' : row['image'] ? '图片' : '已上传') + ' · ' +
        (size >= 1048576 ? (size / 1048576).toFixed(1) + ' MB' : Math.ceil(size / 1024) + ' KB');
    }
  }
  static pending(name: string, size: number, digest: string): DraftFile {
    if (name === '.' || name === '..' || new util.TextEncoder().encodeInto(name).length > 200) {
      throw new Error('请核对文件名');
    }
    return new DraftFile({ 'id': util.generateRandomUUID().toLowerCase(), 'name': name, 'size': size,
      'status': 'checking', 'sha256': digest });
  }
  receipt(data: ArchiveObject): DraftFile {
    if (!this.checking || data['id'] !== this.id || data['name'] !== this.name ||
        data['size'] !== this.row['size'] || data['sha256'] !== this.row['sha256'] ||
        (data['image'] && !['image/png', 'image/jpeg', 'image/gif', 'image/webp'].includes(data['image'] as string))) {
      throw new Error('请核对附件回执');
    }
    return new DraftFile({ 'id': this.id, 'name': this.name, 'size': this.row['size'], 'image': data['image'] || null,
      'status': 'ready' });
  }
  static reference(path: string, directory: boolean, info: ArchiveObject): DraftFile {
    if (info['path'] !== path || info['kind'] !== (directory ? 'directory' : 'file') || info['scope'] === 'host') {
      throw new Error('项目内容已变化');
    }
    const reference: ArchiveObject = { 'path': path, 'absolutePath': info['absolutePath'] };
    return new DraftFile({ 'id': util.generateRandomUUID(), 'name': info['name'], 'size': info['size'],
      'kind': info['kind'], 'reference': reference, 'status': 'ready' });
  }
}

export class SkillChoice {
  selectable: boolean = true;
  id: string;
  name: string;
  description: string;
  constructor(row: ArchiveObject) {
    this.id = row['id'] as string;
    this.name = (row['displayName'] || row['name']) as string;
    this.selectable = row['selectable'] !== false;
    if (!this.selectable) { this.name += row['kind'] === 'plugin' ? ' · 已安装插件' : ' · 仅查看'; }
    this.description = typeof row['description'] === 'string' ? row['description'] as string : '';
    if (typeof this.id !== 'string' || !/^[a-f0-9]{64}$/.test(this.id) ||
        typeof this.name !== 'string' || !this.name.trim()) { throw new Error('无法识别技能'); }
  }
}

export class SkillPage {
  rows: SkillChoice[];
  selected: SkillChoice[];
  total: number;
  offset: number;
  cached: boolean;
  constructor(wire: ArchiveObject, offset: number, ids: string[]) {
    this.total = wire['total'] as number; this.offset = offset;
    const cache = wire['cache'] as ArchiveObject | null;
    this.cached = !!cache && cache['state'] !== 'fresh';
    const rows = wire['skills'] as ArchiveObject[], selected = wire['selectedSkills'] as ArchiveObject[];
    if (wire['kind'] !== 'skills' || wire['offset'] !== offset || wire['limit'] !== 20 ||
        !Array.isArray(rows) || rows.length > 20 || !Array.isArray(selected) || selected.length > ids.length ||
        !Number.isSafeInteger(this.total) || this.total < 0 || rows.length !== Math.min(20, Math.max(0, this.total - offset))) {
      throw new Error('技能目录不完整');
    }
    this.rows = rows.map((row: ArchiveObject) => new SkillChoice(row));
    this.selected = selected.map((row: ArchiveObject) => new SkillChoice(row));
    if (this.selected.some((row: SkillChoice) => !ids.includes(row.id)) ||
        new Set(this.rows.map((row: SkillChoice) => row.id)).size !== rows.length ||
        new Set(this.selected.map((row: SkillChoice) => row.id)).size !== selected.length) {
      throw new Error('技能目录已变化');
    }
  }
}

export class DraftFields {
  text: string = '';
  start: number = 0;
  end: number = 0;
  quotes: ArchiveObject[] = [];
  constructor(raw: ArchiveObject | null = null) {
    if (!raw) { return; }
    if (typeof raw['text'] !== 'string' || (raw['text'] as string).length > 100000) {
      throw new Error('无法识别，请核对本机草稿');
    }
    this.text = raw['text'] as string;
    this.select(Number(raw['selectionStart'] ?? this.text.length), Number(raw['selectionEnd'] ?? this.text.length));
    this.quotes = draftArray(raw['quotes']).slice();
    if (this.quotes.length > 8 || this.quotes.some((q: ArchiveObject) =>
      !q || typeof q['text'] !== 'string' || !(q['text'] as string).trim() || (q['text'] as string).length > 100000)) {
      throw new Error('无法识别，请核对本机引用');
    }
  }
  select(start: number, end: number): void {
    if (!Number.isInteger(start) || !Number.isInteger(end)) { return; }
    this.start = Math.max(0, Math.min(start, this.text.length));
    this.end = Math.max(0, Math.min(end, this.text.length));
  }
  value(): ArchiveObject {
    return { 'text': this.text, 'selectionStart': this.start, 'selectionEnd': this.end, 'quotes': this.quotes.slice() };
  }
  // Keep the original UTF-16 string, including indentation and line endings.
  // Never infer a quote from Markdown that someone typed in an older draft.
  addQuote(text: string, source: string, provider: string): void {
    if (!source || !provider || !text.trim()) { throw new Error('请重新选择引用内容'); }
    if (text.length > 100000) { throw new Error('每段不超过 100000 字符'); }
    if (this.quotes.some((row: ArchiveObject) => row['text'] === text)) {
      throw new Error('这段文字已在草稿中');
    }
    if (this.quotes.length >= 8) { throw new Error('最多引用 8 段'); }
    this.quotes.push({ 'text': text, 'source': source.slice(0, 500), 'provider': provider });
  }
  serialized(): string {
    const reply = this.quotes.map((q: ArchiveObject) => (q['text'] as string).split('\n')
      .map((line: string) => '> ' + line).join('\n')).join('\n\n');
    return reply ? reply + (this.text ? '\n\n' + this.text : '') : this.text;
  }
}

// Keep the existing archive key and account token. A local row is never a
// grant to send. Only the live reader can supply the binding for a new draft.
export class NativeDraft {
  private archive: OfflineArchive;
  private account: ArchiveAccount;
  private session: string;
  private target: SessionTarget;
  private stamp: number = -1;
  modes: string[] = [];
  files: DraftFile[] = [];
  canAttach: boolean = false;
  canUpload: boolean = false;
  remainingBytes(): number {
    return 104857600 - this.files.reduce((sum: number, file: DraftFile) => sum + (file.path ? 0 : Number(file.row['size'])), 0);
  }
  confirmFile(file: DraftFile, result: ArchiveObject): void {
    if (!this.bound() || !this.canUpload || !this.files.includes(file)) { throw new Error('附件已变化'); }
    const confirmed = file.receipt(result);
    if (confirmed.row['image']) { confirmed.preview = file.preview; }
    this.files = this.files.map((item: DraftFile) => item.id === file.id ? confirmed : item);
  }
  configureFiles(): void {
    if (!this.bound() || !this.owner || (this.target.provider !== 'codex' && !this.webReady)) { return; }
    const draft = this.saved['draft'] as ArchiveObject | null;
    try {
      const rows = draftArray(draft?.['attachmentDrafts'] ?? null);
      if (rows.length > 10) { return; }
      const files = rows.map((row: ArchiveObject) => new DraftFile(row));
      if (new Set(files.map((file: DraftFile) => file.id)).size !== files.length ||
          files.reduce((sum: number, file: DraftFile) => sum + (file.path ? 0 : Number(file.row['size'])), 0) > 104857600) { return; }
      this.files = files; this.canAttach = true;
    } catch { /* Unknown formats stay with the original editor. */ }
  }
  attach(file: DraftFile): void {
    if (!this.canAttach || !this.bound() || this.pending().length) { throw new Error('请重新核对附件'); }
    if (this.files.some((item: DraftFile) => item.id === file.id || !!file.absolute && item.absolute === file.absolute)) {
      throw new Error('已经添加了此附件');
    }
    if (!file.path && (!this.canUpload || this.remainingBytes() < Number(file.row['size']))) {
      throw new Error('请核对附件大小');
    }
    if (this.files.length >= 10) { throw new Error('每条消息最多添加 10 个附件'); }
    this.files = this.files.concat([file]);
  }
  removeFile(id: string): void {
    if (!this.canAttach || !this.bound()) { return; }
    this.files = this.files.filter((item: DraftFile) => item.id !== id);
  }
  skillIds: string[] = [];
  plan: boolean = false;
  canPlan: boolean = false;
  composerVersion: string = '';
  canGoal: boolean = false;
  // Editor-local only. Never copy an uncertain command into another account's
  // draft or the message outbox. A fresh composer version resolves the block.
  unconfirmedGoal: string = '';
  canCompact: boolean = false;
  goalStatus: string = '';
  goalObjective: string = '';
  contextSummary: string = '';
  sessionSummary: string = '';
  displayedPermission: string = '';
  permissionMode: string = '';
  permissionTitle: string = '';
  webReady: boolean = false;
  readPermissions: (() => Promise<PermissionCatalog>) | null = null;
  // Display names belong to this editor only and never supply submit arguments.
  private modelNames: Map<string, string> = new Map();
  rememberNames(catalog: ModelCatalog | null): void {
    this.modelNames.clear();
    if (catalog?.fresh) {
      for (const row of catalog.rows) { this.modelNames.set(row.id, row.name); }
    }
  }
  get namedModel(): string { return this.modelNames.get(this.currentModel) || this.currentModel; }
  currentModel: string = '';
  currentEffort: string = '';
  readModels: ((refresh: boolean) => Promise<ModelCatalog>) | null = null;
  private configureSkills: ((query: string, offset: number, ids: string[]) => Promise<ArchiveObject>) | null = null;
  configure(plan: boolean, skills: ((query: string, offset: number, ids: string[]) => Promise<ArchiveObject>) | null): void {
    const draft = this.saved['draft'] as ArchiveObject | null;
    const mode = draft?.['workMode'];
    if (!this.bound() || (this.target.provider !== 'codex' && !this.webReady) || (mode && mode !== 'default' && mode !== 'plan')) { return; }
    const ids = (draft?.['skills'] ?? []) as string[];
    if (!Array.isArray(ids) || ids.length > 8 || new Set(ids).size !== ids.length ||
        ids.some((id: string) => typeof id !== 'string' || !/^[a-f0-9]{64}$/.test(id))) { return; }
    this.skillIds = ids.slice(); this.configureSkills = skills;
    this.plan = mode === 'plan'; this.canPlan = plan;
  }
  adoptMode(mode: string): void {
    if (this.canPlan && (mode === 'plan' || mode === 'default') && !this.fields.text && !this.fields.quotes.length &&
        !this.files.length && !this.skillIds.length && !this.pending().length && !this.needsReview()) {
      this.plan = mode === 'plan';
    }
  }
  online(): boolean { return !!this.owner; }
  skillsEnabled(): boolean { return !!this.configureSkills && this.bound(); }
  async skills(query: string, offset: number): Promise<SkillPage> {
    if (!this.configureSkills || !this.bound()) { throw new Error('请重新核对技能目录'); }
    const ids = this.skillIds.slice();
    const wire = await this.configureSkills(query, offset, ids);
    if (!this.bound() || JSON.stringify(this.skillIds) !== JSON.stringify(ids)) { throw new Error('选择已变化'); }
    return new SkillPage(wire, offset, ids);
  }
  toggleSkill(id: string, page: SkillPage): void {
    if (!this.skillsEnabled()) { throw new Error('操作已失效'); }
    if (this.skillIds.includes(id)) { this.skillIds = this.skillIds.filter((item: string) => item !== id); return; }
    if (!page.rows.some((row: SkillChoice) => row.id === id && row.selectable)) { throw new Error('请重新核对技能目录'); }
    if (this.skillIds.length >= 8) { throw new Error('最多选择 8 个技能'); }
    this.skillIds = this.skillIds.concat([id]);
  }
  onlineModes(): string[] {
    if (this.extras() || this.files.some((file: DraftFile) => file.checking) || this.pending().length || !this.bound()) { return []; }
    return this.modes.filter((mode: string) => !this.plan || mode !== 'steer');
  }
  revision(): number { return this.stamp; }
  allows(mode: string): boolean {
    if (this.fields.text === '/' || (this.fields.text.startsWith('/') && !!commandName(this.fields.text)) ||
        this.busy || !this.onlineModes().includes(mode) || (this.fields.quotes.length && !this.quotable())) { return false; }
    const body = this.fields.serialized();
    return (!!body.trim() || this.files.length > 0) && body.length <= 100000;
  }
  private token: string = '';
  private saved: ArchiveObject = {};
  private busy: boolean = false;
  private started: boolean = false;
  private sealed: boolean = false;
  private owner: (() => Promise<boolean>) | null = null;
  requireOwner(check: () => Promise<boolean>): void { this.owner = check; }
  private async checkOwner(): Promise<void> {
    if (this.owner && !await this.owner() || this.sealed) { throw new Error('请重新核对编辑权限'); }
  }
  private uncertain: boolean = false;
  private title: string;
  fields: DraftFields = new DraftFields();
  private copyOwner: string = '';
  private copySession: string = '';
  constructor(archive: OfflineArchive, account: ArchiveAccount, session: string, title: string, isolated: boolean = false,
    copyOwner: string = '') {
    this.archive = archive; this.account = account; this.title = title;
    // The server target and binding key stay unchanged. Only the local CAS
    // record is separate, so unknown web uploads and outbox entries stay sealed.
    this.copyOwner = copyOwner; this.copySession = session;
    this.session = copyOwner ? OfflineArchive.copyDraftPrefix + session :
      isolated ? OfflineArchive.onlineDraftPrefix + session : session;
    this.target = new SessionTarget(session);
  }
  private async current(): Promise<ArchiveObject> {
    const active = await this.archive.current(this.account);
    if (active.revision !== this.account.revision || this.account.status !== 'valid') { throw new Error('本机记录已变化'); }
    if (this.copyOwner) {
      if (this.owner || await this.archive.copyOwner(active, this.copySession) !== this.copyOwner) {
        throw new Error('本机副本已变化');
      }
      const row = await this.archive.composer(active, 'composerRead', { 'sessionId': this.session });
      const local = row['value'] as ArchiveObject | null;
      if (local && (local['binding'] !== this.copyOwner || local['canSend'] !== false ||
          !Array.isArray(local['outbox']) || (local['outbox'] as ArchiveObject[]).length)) {
        throw new Error('本机草稿归属待确认');
      }
      this.token = this.copyOwner;
      return row;
    }
    const key = 'binding:' + JSON.stringify([this.target.provider, this.target.host]);
    const binding = await this.archive.composer(active, 'composerRead', { 'sessionId': key });
    const bound = binding['value'] as ArchiveObject | null;
    const token = bound ? bound['token'] : '';
    const row = await this.archive.composer(active, 'composerRead', { 'sessionId': this.session });
    const value = row['value'] as ArchiveObject | null;
    if (typeof token !== 'string' || (bound && !token) || (value && (value['binding'] || '') !== token) ||
        (this.started && token !== this.token)) { throw new Error('账号已变化，请重新联网核对'); }
    this.token = token;
    return row;
  }
  private adopt(row: ArchiveObject): void {
    this.stamp = row['revision'] as number;
    this.saved = row['value'] as ArchiveObject || { 'account': '', 'gateway': '', 'canSend': false,
      'title': this.title, 'draft': null, 'outbox': [], 'context': {} as ArchiveObject, 'binding': this.token } as ArchiveObject;
  }
  async open(): Promise<void> {
    if (this.started || this.busy) { throw new Error('请重新打开草稿'); }
    this.busy = true;
    try {
      const row = await this.archive.serial(() => this.current()) as ArchiveObject;
      this.adopt(row);
      this.fields = new DraftFields(this.saved['draft'] as ArchiveObject | null);
      const ids = new Set<string>();
      const pending = this.saved['outbox'];
      if (pending !== undefined && pending !== null && !Array.isArray(pending)) { throw new Error('无法识别，请核对本机待发消息'); }
      for (const item of this.pending()) {
        const id = item?.['id'];
        if (typeof id !== 'string' || !id || ids.has(id) || !item['body'] || typeof item['body'] !== 'object' ||
            Array.isArray(item['body']) || typeof (item['body'] as ArchiveObject)['text'] !== 'string') {
          throw new Error('无法识别，请核对本机待发消息');
        }
        ids.add(id);
      }
      this.extras();
      this.started = true;
    } finally { this.busy = false; }
  }
  private writerScope: string = '';
  // Local draft ownership only. No outbox claims before a verified live read.
  private awaitingDesktop: boolean = false;
  // Presentation only. Keep the original CAS and never adopt a conflicting
  // draft. An outbox receipt alone is not evidence of another desktop draft.
  private detachedOrigin: boolean = false;
  desktopConflict: string = '';
  private inspectDesktopDraft(row: ArchiveObject): void {
    this.desktopConflict = '';
    if (!this.detachedOrigin || this.sealed || row['revision'] === this.stamp) { return; }
    const latest = row['value'] as ArchiveObject;
    if (!latest || latest['account'] !== this.saved['account'] || latest['gateway'] !== this.saved['gateway'] ||
        latest['writerScope'] !== this.writerScope || !this.writerScope ||
        JSON.stringify(latest['draft']) === JSON.stringify(this.saved['draft'])) { return; }
    const draft = latest['draft'] as ArchiveObject;
    this.desktopConflict = typeof draft?.['text'] === 'string' && (draft['text'] as string).trim() ?
      '已有桌面草稿' : '原桌面草稿已变化';
  }
  desktopReady(liveScope: string): void {
    if (!liveScope || liveScope !== this.writerScope) { throw new Error('原桌面草稿归属已变化'); }
    this.awaitingDesktop = false;
  }
  afterEdit: (() => void) | null = null;
  async bindOnline(gateway: string, account: string, passive: boolean = false, writerScope: string = '', awaitingDesktop: boolean = false): Promise<void> {
    if (this.copyOwner || !this.started || this.sealed || this.busy || !this.owner || !/^[a-f0-9]{64}$/.test(gateway) ||
        !/^[a-f0-9]{64}$/.test(account)) { throw new Error('请核对编辑权限'); }
    await this.checkOwner();
    const record = await this.archive.serial(async (): Promise<ArchiveObject> => {
      const row = await this.current();
      if (row['revision'] !== this.stamp) { throw new Error('草稿已变化'); }
      if (row['value'] && (this.saved['account'] !== account || this.saved['gateway'] !== gateway ||
          !Array.isArray(this.saved['outbox']))) { throw new Error('本机草稿归属待确认'); }
      // Old rows retain the original account and gateway checks. Stamp the
      // digest only on a user write, never as a side effect of passive reading.
      if (this.saved['writerScope'] !== undefined && this.saved['writerScope'] !== writerScope) {
        throw new Error('本机草稿归属待确认');
      }
      this.writerScope = writerScope;
      this.awaitingDesktop = awaitingDesktop; this.detachedOrigin = awaitingDesktop;
      if (this.saved['canSend'] === true) { return row; }
      const next = cloneDraft(this.saved);
      next['account'] = account; next['gateway'] = gateway; next['canSend'] = true;
      // Merely viewing a conversation must not create or promote a local draft.
      if (passive) { return { 'revision': row['revision'], 'value': next } as ArchiveObject; }
      return this.persistRecord(row, next, false);
    }) as ArchiveObject;
    this.adopt(record);
    if (!this.bound()) { throw new Error('草稿需要核对'); }
  }

  // Persist an intent before starting network I/O. Only first-time delivery
  // may claim a pending entry. Neither an error nor a restart resets checking.
  async claim(id: string, body: ArchiveObject, revision: number, queued: boolean): Promise<boolean> {
    if (this.awaitingDesktop || !this.owner || !this.bound() || this.busy || revision !== this.stamp) { return false; }
    this.busy = true;
    try {
      await this.checkOwner();
      const result = await this.archive.serial(async (): Promise<ArchiveObject> => {
        const row = await this.current();
        this.inspectDesktopDraft(row);
        if (row['revision'] !== revision || this.sealed) { throw new Error('输入已变化'); }
        const next = cloneDraft(this.saved);
        const outbox = draftArray(next['outbox']);
        if (queued) {
          if (outbox[0]?.['id'] !== id || outbox[0]['state'] !== 'pending' ||
              JSON.stringify(outbox[0]['body']) !== JSON.stringify(body)) { throw new Error('待发记录已变化'); }
          outbox[0]['state'] = 'checking';
        } else {
          if (outbox.length || this.fields.serialized() !== body['text'] ||
              new DraftFields(next['draft'] as ArchiveObject | null).serialized() !== body['text']) {
            throw new Error('提交内容已变化');
          }
          outbox.push({ 'id': id, 'state': 'checking', 'body': body, 'createdAt': Date.now() });
          next['draft'] = new DraftFields().value();
        }
        next['outbox'] = outbox;
        return this.persistRecord(row, next, true);
      }) as ArchiveObject;
      this.adopt(result);
      return true;
    } finally { this.busy = false; }
  }
  async settle(id: string, status: string): Promise<boolean> {
    if (!this.owner || !this.bound() || !['confirmed', 'failed'].includes(status)) { return false; }
    await this.checkOwner();
    const result = await this.archive.serial(async (): Promise<ArchiveObject> => {
      const row = await this.current(), latest = row['value'] as ArchiveObject;
      if (!latest || latest['account'] !== this.saved['account'] || latest['gateway'] !== this.saved['gateway']) {
        throw new Error('会话已变化');
      }
      const next = cloneDraft(latest), outbox = draftArray(next['outbox']);
      if (outbox[0]?.['id'] !== id || !['checking', 'pending'].includes(outbox[0]['state'] as string) ||
          JSON.stringify(outbox[0]) !== JSON.stringify(this.pending()[0])) { throw new Error('待发记录已变化'); }
      if (status === 'confirmed') { outbox.shift(); }
      else { outbox[0]['state'] = 'failed'; }
      next['outbox'] = outbox;
      return this.persistRecord(row, next, true);
    }) as ArchiveObject;
    this.adopt(result);
    return true;
  }
  matches(revision: number, gateway: string, account: string): boolean {
    return this.bound() && this.stamp === revision && this.saved['gateway'] === gateway &&
      this.saved['account'] === account && !this.pending().length;
  }
  async seal(): Promise<void> {
    this.sealed = true; this.afterEdit = null;
    // Drain the write already accepted before handing storage back.
    await this.archive.serial(async () => null);
  }
  async unchanged(): Promise<boolean> {
    await this.checkOwner();
    const row = await this.archive.serial(() => this.current()) as ArchiveObject;
    this.inspectDesktopDraft(row);
    return this.started && !this.sealed && row['revision'] === this.stamp;
  }
  pending(): ArchiveObject[] { return draftArray(this.saved['outbox']); }
  extras(): string {
    const draft = this.saved['draft'] as ArchiveObject | null;
    if (!draft) { return ''; }
    const notes: string[] = [];
    const files = (this.canAttach ? 0 : draftArray(draft['attachmentDrafts']).length) + draftArray(draft['attachments']).length +
      draftArray(draft['references']).length;
    if (files) { notes.push('附件或文件引用 ' + files); }
    const skills = (this.configureSkills ? 0 : draftArray(draft['skills']).length) + draftArray(draft['plugins']).length;
    if (skills) { notes.push('技能 ' + skills); }
    if (!this.canPlan && draft['workMode'] && draft['workMode'] !== 'default') { notes.push('特殊工作模式'); }
    return notes.join(' · ');
  }
  needsReview(): boolean { return this.uncertain; }
  copyOnly(): boolean { return !!this.copyOwner; }
  private bound(): boolean {
    const account = this.saved['account'], gateway = this.saved['gateway'];
    return !this.copyOwner && this.started && !this.sealed && !this.uncertain && this.saved['canSend'] === true &&
      (this.saved['binding'] ?? '') === this.token && Array.isArray(this.saved['outbox']) &&
      typeof account === 'string' && /^[a-f0-9]{64}$/.test(account) &&
      typeof gateway === 'string' && /^[a-f0-9]{64}$/.test(gateway);
  }
  quotable(): boolean {
    if (this.copyOwner) {
      return !this.owner && this.started && !this.sealed && !this.uncertain && this.token === this.copyOwner;
    }
    return this.bound() && ((this.target.deepseek && this.online()) || ['codex', 'claude'].includes(this.target.provider.split(':')[0]));
  }
  addQuote(text: string, source: string): void {
    if (!this.quotable()) { throw new Error('请先核对当前草稿'); }
    this.fields.addQuote(text, source, this.target.provider);
  }
  canQueue(): boolean {
    if (this.fields.text === '/' || (this.fields.text.startsWith('/') && !!commandName(this.fields.text))) { return false; }
    return !this.awaitingDesktop && this.bound() && !this.plan && !this.files.length && !this.skillIds.length && !this.extras() &&
      (!this.fields.quotes.length || this.quotable()) &&
      this.pending().every((item: ArchiveObject) => item['state'] === 'pending' &&
        typeof (item['body'] as ArchiveObject)['text'] === 'string' && !!item['createdAt']);
  }
  private async commit(fields: ArchiveObject, message: string, id: string): Promise<ArchiveObject> {
    const row = await this.current();
    const latest = row['value'] as ArchiveObject | null;
    this.inspectDesktopDraft(row);
    if (row['revision'] !== this.stamp) {
      // A receipt may have changed the outbox while a draft was being
      // edited. Preserve it only if this edit still owns the exact draft.
      if (!latest || id || latest['account'] !== this.saved['account'] || latest['gateway'] !== this.saved['gateway'] ||
          JSON.stringify(latest['draft']) !== JSON.stringify(this.saved['draft'])) {
        throw new Error('草稿已在其他页面变化，请先复制未保存的内容');
      }
    }
    const record = cloneDraft(latest || this.saved);
    if (this.online() && this.bound()) { record['canSend'] = true; }
    const draft = (record['draft'] as ArchiveObject | null) || { 'skills': [], 'attachmentDrafts': [], 'workMode': 'default' } as ArchiveObject;
    for (const name of Object.keys(fields)) { draft[name] = fields[name]; }
    record['draft'] = draft;
    if (!record['title']) { record['title'] = this.title; }
    if (id) {
      const body: ArchiveObject = { 'text': message, 'mode': 'send' };
      if (this.target.provider === 'codex') {
        body['workMode'] = 'default'; body['attachments'] = []; body['skills'] = []; body['uiLocale'] = 'zh-CN';
      }
      const items = draftArray(record['outbox']);
      items.push({ 'id': id, 'body': body, 'state': 'pending', 'createdAt': Date.now() });
      record['outbox'] = items;
      record['draft'] = new DraftFields().value();
    }
    return this.persistRecord(row, record, !!id);
  }
  private async persistRecord(row: ArchiveObject, record: ArchiveObject, intent: boolean): Promise<ArchiveObject> {
    if (this.writerScope) {
      if (record['writerScope'] !== undefined && record['writerScope'] !== this.writerScope) {
        throw new Error('本机草稿归属待确认');
      }
      record['writerScope'] = this.writerScope;
    }
    let result: ArchiveObject;
    try {
      result = await this.archive.composer(this.account, 'composerWrite',
        { 'sessionId': this.session, 'revision': row['revision'], 'value': record });
    } catch {
      // A lost result is not a failed write. Inspect this transaction once,
      // inside the same serial section. Never retry an enqueue from here.
      this.uncertain = intent;
      const check = await this.current();
      if (check['revision'] === (row['revision'] as number) + 1 && JSON.stringify(check['value']) === JSON.stringify(record)) {
        this.uncertain = false;
        return check;
      }
      if (check['revision'] === row['revision']) { this.uncertain = false; }
      throw new Error('请核对本机记录');
    }
    if (result['applied'] !== true) { throw new Error('草稿已变化，请核对本机记录'); }
    return result;
  }
  editable(item: ArchiveObject): boolean {
    return this.bound() && this.pending().some((row: ArchiveObject) => row['id'] === item['id'] &&
      row['state'] === item['state'] && JSON.stringify(row['body']) === JSON.stringify(item['body']) &&
      (row['state'] === 'pending' || row['state'] === 'failed' &&
        ((row['body'] as ArchiveObject)?.['mode'] ?? 'send') === 'send'));
  }
  // A transfer is one local CAS, never a delivery attempt. Only a plain pending
  // message fits in an empty draft without discarding non-text instructions.
  canReturnPending(item: ArchiveObject): boolean {
    if (!item || item['state'] !== 'pending' || !this.editable(item) || this.awaitingDesktop ||
        this.plan || this.files.length || this.skillIds.length || this.extras() ||
        this.fields.text || this.fields.quotes.length) { return false; }
    const body = item['body'] as ArchiveObject, text = body?.['text'];
    if (!body || typeof text !== 'string' || !text.trim() || text.length > 100000 ||
        body['mode'] !== 'send' || (body['workMode'] !== undefined && body['workMode'] !== 'default')) { return false; }
    for (const key of Object.keys(body)) {
      if (['mode', 'text', 'workMode', 'uiLocale'].includes(key)) { continue; }
      const value = body[key] as ArchiveObject[];
      if (!['skills', 'references', 'attachments'].includes(key) || !Array.isArray(value) || value.length) { return false; }
    }
    return true;
  }
  async takePending(item: ArchiveObject): Promise<void> {
    if (this.busy || !this.canReturnPending(item)) { throw new Error('请先保留当前草稿'); }
    const expected = JSON.stringify(item);
    this.busy = true;
    try {
      await this.checkOwner();
      const result = await this.archive.serial(async (): Promise<ArchiveObject> => {
        const row = await this.current();
        if (row['revision'] !== this.stamp || !row['value'] || !this.canReturnPending(item) ||
            expected !== JSON.stringify(item)) { throw new Error('待发记录已变化'); }
        const record = cloneDraft(row['value'] as ArchiveObject);
        const items = draftArray(record['outbox']);
        const index = items.findIndex((entry: ArchiveObject) => JSON.stringify(entry) === expected);
        const draft = record['draft'] as ArchiveObject | null;
        if (index < 0 || JSON.stringify(draft) !== JSON.stringify(this.saved['draft']) ||
            draft?.['text'] || draftArray(draft?.['quotes'] || null).length) { throw new Error('草稿已变化'); }
        const next = draft || new DraftFields().value();
        const text = (items[index]['body'] as ArchiveObject)['text'] as string;
        next['text'] = text; next['selectionStart'] = text.length; next['selectionEnd'] = text.length;
        record['draft'] = next; items.splice(index, 1);
        return this.persistRecord(row, record, true);
      }) as ArchiveObject;
      this.adopt(result);
      this.fields = new DraftFields(this.saved['draft'] as ArchiveObject);
      this.afterEdit?.();
    } finally { this.busy = false; }
  }
  private async amend(id: string, text: string | null): Promise<ArchiveObject> {
    const row = await this.current();
    if (row['revision'] !== this.stamp) { throw new Error('待发记录已变化'); }
    const record = cloneDraft(row['value'] as ArchiveObject);
    const items = draftArray(record['outbox']);
    const index = items.findIndex((item: ArchiveObject) => item['id'] === id);
    if (index < 0 || !this.editable(items[index])) { throw new Error('待发记录不可修改'); }
    if (text === null) {
      items.splice(index, 1);
    } else {
      const item = items[index], body = item['body'] as ArchiveObject;
      if (text.length > 100000 || (!text.trim() && !draftArray(body['attachments']).length && !draftArray(body['references']).length)) {
        throw new Error('请核对消息长度');
      }
      body['text'] = text;
      if (item['state'] === 'failed') {
        item['id'] = util.generateRandomUUID(); item['state'] = 'pending';
        const replacement: ArchiveObject = {};
        for (const name of Object.keys(item)) { if (name !== 'error') { replacement[name] = item[name]; } }
        items[index] = replacement;
      }
    }
    return this.persistRecord(row, record, true);
  }
  async changePending(id: string, text: string | null): Promise<void> {
    if (this.busy || !this.bound()) { throw new Error('无法修改待发记录'); }
    this.busy = true;
    try {
      await this.checkOwner();
      const result = await this.archive.serial(() => this.amend(id, text)) as ArchiveObject;
      this.adopt(result);
    } finally { this.busy = false; }
  }
  async store(queue: boolean = false): Promise<void> {
    if (this.busy || !this.started || this.sealed || this.uncertain) { throw new Error('正在保存，请稍后再试'); }
    if (this.fields.text.length > 100000) { throw new Error('正文超过 100000 字符，请缩短后保存'); }
    const message = queue ? this.fields.serialized() : '';
    if (queue && (!this.canQueue() || !message.trim() || message.length > 100000)) {
      throw new Error('无法存入待发，请核对正文、引用及待发状态');
    }
    const id = queue ? util.generateRandomUUID() : '';
    const fields = this.fields.value();
    const submitted = queue ? JSON.stringify(fields) : '';
    if (this.canAttach) { fields['attachmentDrafts'] = this.files.map((item: DraftFile) => item.row); }
    if (this.configureSkills) { fields['skills'] = this.skillIds.slice(); }
    if (this.canPlan) { fields['workMode'] = this.plan ? 'plan' : 'default'; }
    this.busy = true;
    try {
      await this.checkOwner();
      const result = await this.archive.serial(() => this.commit(fields, message, id)) as ArchiveObject;
      this.adopt(result);
      if (queue && JSON.stringify(this.fields.value()) === submitted) { this.fields = new DraftFields(this.saved['draft'] as ArchiveObject); }
      this.afterEdit?.();
    } finally { this.busy = false; }
  }
}
