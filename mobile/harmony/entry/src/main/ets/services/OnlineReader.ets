import { HistoryScan } from './HistoryScan';
import { HistoryTransfer } from './HistoryTransfer';
import { QuotaView } from './ProviderQuota';
import { ArchiveValue } from './ArchiveDatabase';
import { SessionAction, BranchPoint, deletionMatches, ArchivedSession, ArchivedDirectory } from './SessionAction';
import { util } from '@kit.ArkTS';
import { WindowLink } from './WindowLink';
import { Digest } from './Digest';
import { DeliverySettings } from './DeliverySettings';
import { Approval, liveApprovals } from './Approval';
import { PicturePreview } from './PicturePreview';
import { OriginalImage } from './OriginalImage';
import { childId, ProjectImage, ProjectDownload, ProjectRequest, ProjectResponse, ProjectView } from './ProjectTools';
import { DeviceBinding } from './DeviceBinding';
import { GatewayAuthGroup, GatewayHttp, GatewayOperation, GatewayReadBatch, GatewayResponse } from './GatewayHttp';
import { NetworkProbe } from './NetworkProbe';
import { OfflineArchive, ArchiveAccount, ArchiveObject } from './OfflineArchive';
import { readingPoints, completeReadingBody, eventSummary, readingDestination, readingPath, ReadingBlock, ReadingFile, ReadingPage, ReadingRoute, ReadingRow } from './ArchiveReader';

// A positive hint only requests a fresh read. Interruptions revoke actions
// immediately. 'hidden' suspends presentation, 'denied' withdraws the page.
export type ReadingHint = (valid: boolean, reason?: string) => void;

function value(row: ArchiveObject, key: string): string {
  return typeof row[key] === 'string' ? row[key] as string : '';
}

// Only the same keys as SessionCache.scope are reversible. A provider family
// cannot stand in for a separately configured entry.
export class SessionTarget {
  provider: string;
  host: string;
  id: string;
  entry: string;
  constructor(session: string) {
    const parts = JSON.parse(session) as string[];
    if (!Array.isArray(parts) || parts.length !== 3 || JSON.stringify(parts) !== session ||
      parts.some((part: string) => typeof part !== 'string' || !part || /[\u0000-\u001f\u007f]/.test(part))) {
      throw new Error('无法确认会话来源');
    }
    this.provider = parts[0]; this.host = parts[1]; this.id = parts[2]; this.entry = this.provider;
    if (this.id.length > 512 || this.host.length > 256) { throw new Error('会话标识无效'); }
    if (this.provider === 'codex') {
      if (!/^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/i.test(this.id) || this.host.startsWith('desktop:')) {
        throw new Error('无法确认当前会话');
      }
      if (/^(codex|wsl):/.test(this.host)) {
        if (!/^(codex|wsl):[a-f0-9]{32}$/.test(this.host)) { throw new Error('应用实例无效'); }
        this.entry = this.host;
      }
    } else if (this.host !== 'local' || !/^(?:(?:claude|deepseek)(?::[a-f0-9]{32})?|zcode|antigravity)$/.test(this.provider)) {
      throw new Error('此来源请检查电脑端状态');
    }
  }
  get deepseek(): boolean { return this.provider.split(':')[0] === 'deepseek'; }
  list(host: string = this.host, offset: number = 0): string {
    return listPath(this.entry, host, offset);
  }
  endpoint(action: string): string {
    return this.provider === 'codex' ? '/api/sessions/' + this.id + '/' + action + '?host=' + encodeURIComponent(this.host) :
      '/api/desktop-sessions/' + this.provider.split(':')[0] + '/' + action + '?sessionId=' + encodeURIComponent(this.id) +
      (this.provider.includes(':') ? '&entry=' + encodeURIComponent(this.provider) : '');
  }
  imagePath(ref: ArchiveObject): string {
    const upload = value(ref, 'uploadId'), desktop = value(ref, 'desktopId');
    if (this.provider === 'deepseek' && !upload && /^[a-f0-9]{64}$/.test(desktop)) {
      return this.endpoint('images/' + desktop);
    }
    if (this.provider !== 'codex' || !!upload === !!desktop) { return ''; }
    if (upload && /^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/.test(upload)) {
      return this.endpoint('uploads/' + upload + '/preview');
    }
    return /^[a-f0-9]{64}$/.test(desktop) ? this.endpoint('desktop-images/' + desktop) : '';
  }
  artifact(id: string): string {
    return this.provider === 'codex' && /^[a-f0-9]{64}$/.test(id) ? this.endpoint('files/' + id) : '';
  }
  uploadPath(version: string, id: string, name: string = '', account: string = ''): string {
    if (this.provider === 'deepseek' && digestPattern.test(version) && childId.test(id) && queueDigest.test(account)) {
      return this.endpoint('uploads') + '&webVersion=' + version + '&account=' + account + '&id=' + id +
        (name ? '&name=' + encodeURIComponent(name) : '');
    }
    if (this.provider !== 'codex' || !(this.host === 'local' || this.host.startsWith('codex:')) ||
        !digestPattern.test(version) || !childId.test(id)) { throw new Error('请重新核对上传目标'); }
    return this.endpoint('draft-upload') + '&version=' + version + '&id=' + id +
      (name ? '&name=' + encodeURIComponent(name) : '');
  }
  sideUploadPath(child: SessionTarget, temporary: boolean, version: string, id: string, name: string): string {
    this.sideList();
    if (child.provider !== this.provider || child.host !== this.host || !childId.test(child.id) || child.id === this.id) {
      throw new Error('侧聊附件目标已变化');
    }
    return this.uploadPath(version, id, name) + '&child=' + child.id + '&temporary=' + String(temporary);
  }
  modelPath(version: string, refresh: boolean): string {
    if (this.provider === 'deepseek' && digestPattern.test(version)) { return this.endpoint('catalog') + '&section=web-models'; }
    if (this.provider !== 'codex' || !/^[a-f0-9]{24}$/.test(version)) { throw new Error('请重新核对模型'); }
    return this.endpoint('model-choice') + '&version=' + version + (refresh ? '&refresh=true' : '');
  }
  skillPath(query: string, offset: number, ids: string[]): string {
    if (this.provider !== 'codex' || query.length > 200 || offset < 0 || !Number.isSafeInteger(offset) ||
        offset % 20 || ids.length > 8 || ids.some((id: string) => !/^[a-f0-9]{64}$/.test(id))) {
      throw new Error('技能目录参数无效');
    }
    return this.endpoint('catalog') + '&kind=skills&q=' + encodeURIComponent(query) +
      '&offset=' + offset + '&limit=20' + ids.map((id: string) => '&id=' + id).join('');
  }
  sync(query: string = 'mode=recent&limit=40'): string {
    return this.endpoint('sync') + '&' + query;
  }
  sideModels(child: SessionTarget, temporary: boolean, version: string, refresh: boolean): string {
    this.sideList();
    if (child.provider !== this.provider || child.host !== this.host || child.id === this.id ||
        !childId.test(child.id) || !digestPattern.test(version)) { throw new Error('请核对侧聊来源'); }
    return this.endpoint('side-chat') + '&view=models&id=' + child.id + '&temporary=' + String(temporary) +
      '&version=' + version + (refresh ? '&refresh=true' : '');
  }
  sideList(): string {
    if (this.provider !== 'codex' || !(this.host === 'local' || this.host.startsWith('codex:'))) {
      throw new Error('当前来源不支持侧聊');
    }
    return this.endpoint('side-chat') + '&view=native';
  }
  projectReceipt(path: string): string {
    return this.endpoint('workspace/download') + new ProjectRequest('preview', path).parameters();
  }
  managementPath(receipt: string = ''): string {
    if (this.provider !== 'codex' || !(this.host === 'local' || this.host.startsWith('codex:')) ||
        (receipt && !childId.test(receipt))) { throw new Error('当前来源不支持消息管理'); }
    return this.endpoint('message-management') + (receipt ? '&id=' + receipt : '');
  }
  sideQueue(child: SessionTarget, temporary: boolean, version: string, receipt: string, write: boolean): string {
    this.managementPath(receipt);
    if (child.host !== this.host || child.provider !== this.provider || child.id === this.id ||
        !childId.test(child.id) || !digestPattern.test(version) || (write && receipt)) { throw new Error('侧聊来源已变化'); }
    return this.endpoint('side-chat') + (write ? '' : '&view=queue&id=' + child.id +
      '&temporary=' + String(temporary) + '&version=' + version + (receipt ? '&receipt=' + receipt : ''));
  }
  terminalPath(): string {
    if (this.provider === 'deepseek') { return this.endpoint('terminal') + '&mode=pty'; }
    if (this.provider !== 'codex' || !(this.host === 'local' || this.host.startsWith('codex:'))) {
      throw new Error('当前来源不支持项目终端');
    }
    return this.endpoint('terminal') + '&mode=pty';
  }
  gitAction(): string { return this.endpoint('workspace/git-action'); }
  projectUpload(): string { return this.endpoint('workspace/upload'); }
  download(file: ProjectDownload): string {
    const path = new ProjectRequest('preview', file.path).parameters();
    return this.endpoint('workspace/download') + path +
      (file.directory ? '&explicit=1&archive=1' : file.large ? '&explicit=1' : '');
  }
  project(request: ProjectRequest): string {
    if (request.action === 'reference' && this.provider !== 'codex' && this.provider !== 'deepseek') { throw new Error('当前来源不支持项目引用'); }
    if (request.action === 'agents') {
      if (this.provider === 'codex' && request.task && (!childId.test(request.task) || request.task === this.id)) {
        throw new Error('任务标识无效');
      }
      return this.endpoint(this.provider === 'codex' ? 'subagents' : 'tasks') + request.parameters();
    }
    return this.endpoint('workspace' + request.suffix()) + request.parameters();
  }
  allowed(row: ArchiveObject): boolean {
    const access = row['access'] as ArchiveObject | null;
    return row['id'] === this.id && (row['host'] === this.host || (this.provider !== 'codex' && !row['host'])) &&
      !row['archived'] && !row['temporary'] && !row['attachedParent'] && !row['attachedParentId'] && !row['parentId'] && !row['sideChat'] && !row['orphanedSideChat'] &&
      row['available'] !== false && row['readable'] !== false && access?.['readable'] !== false;
  }
}

function listPath(entry: string, host: string, offset: number, archived: boolean = false): string {
  if (!Number.isSafeInteger(offset) || offset < 0 || offset % 100 || offset > 9900) {
    throw new Error('会话范围无效');
  }
  if (entry === 'codex' || /^(codex|wsl):[a-f0-9]{32}$/.test(entry)) {
    return '/api/sessions?scope=host&host=' + encodeURIComponent(host) + '&source=all&archived=' + String(archived) + '&offset=' + offset;
  }
  if (offset || host !== 'local' || !/^(?:(?:claude|deepseek)(?::[a-f0-9]{32})?|zcode|antigravity)$/.test(entry)) {
    throw new Error('来源无效');
  }
  return '/api/desktop-sessions/' + entry.split(':')[0] + '/list' +
    (entry.includes(':') ? '?entry=' + encodeURIComponent(entry) : '');
}

function completeCatalog(data: ArchiveObject, codex: boolean): boolean {
  return Array.isArray(data['sessions']) && !data['pending'] && data['complete'] !== false &&
    (!codex || data['complete'] === true) && (data['connected'] !== false || data['readOnly'] === true) &&
    !(data['unavailableHosts'] as string[])?.length;
}

export class DirectorySnapshot {
  // For the tablet shortcut only. Opening a stream still authenticates again.
  windowStream: boolean = false;
  windowReason: string = '';
  connected: boolean = false;
  authorized: ArchiveObject[] = [];
  excluded: string[] = [];
  filterIcons(): ArchiveObject[] {
    return this.authorized.filter((app: ArchiveObject) => {
      const id = app['id'] as string;
      return !this.excluded.includes(id) && !(id.startsWith('wsl:') && this.excluded.includes('codex'));
    });
  }
  showIcon(id: string, visible: boolean): void {
    if (visible === !this.excluded.includes(id)) { return; }
    this.excluded = visible ? this.excluded.filter((key: string) => key !== id) : this.excluded.concat(id);
    this.clients = this.filterIcons();
  }
  clients: ArchiveObject[] = [];
  hosts: string[] = [];
  sessions: ArchiveObject[] = [];
  entry: string = '';
  locatedSession: string = '';
  host: string = '';
  offset: number = 0;
  more: boolean = false;
  denied: boolean = false;
  identityRejected: boolean = false;
  retryRead: boolean = false;
  retryBusy: boolean = false;
  message: string = '暂时无法读取会话，请重试';
}

// The gateway counts primary messages. Its byte-limited response can
// include more rows (process summaries, images, and the start of a cut
// turn). Bound validation separately from the number of retained rows.
const pageRows = 40;
const maxProjectionRows = 512;
const cursorPattern = /^(?:[0-9a-f]{24}-(?:[0-9]+|error)|process-[0-9a-f]{24})$/;
const queueDigest = /^[0-9a-f]{64}$/;
const digestPattern = /^[0-9a-f]{24}$/;

function queryFor(route: ReadingRoute): string {
  if (route.mode === 'recent' && route.rangeStart) {
    if (!cursorPattern.test(route.rangeStart) || !cursorPattern.test(route.rangeEnd) ||
        !cursorPattern.test(route.key) || !digestPattern.test(route.version)) { throw new Error('无效的阅读范围'); }
    return 'mode=range&start=' + route.rangeStart + '&end=' + route.rangeEnd +
      '&limit=3&known=' + route.key + ':' + route.version;
  }
  if (route.mode === 'recent') {
    if (!route.cursor) { return 'mode=recent&limit=40'; }
    if (cursorPattern.test(route.cursor)) { return 'mode=older&limit=20&before=' + route.cursor; }
  }
  if (route.mode === 'process' && /^process-[0-9a-f]{24}$/.test(route.key)) {
    const query = 'mode=process&limit=' + (route.inlineProcess ? '100' : '20') + '&key=' + route.key;
    if (!route.cursor) { return query; }
    const key = route.cursor.slice(1);
    if (cursorPattern.test(key) && /^[<>]/.test(route.cursor)) {
      return query + (route.cursor[0] === '<' ? '&before=' : '&after=') + key;
    }
  }
  if (route.mode === 'body' && cursorPattern.test(route.key) && digestPattern.test(route.version) &&
      /^(0|[1-9][0-9]{0,8})$/.test(route.cursor || '0')) {
    return 'mode=body&key=' + route.key + '&version=' + route.version + '&offset=' + (route.cursor || '0') +
      (route.wideChunk ? '&wide=1' : '');
  }
  throw new Error('在线记录位置无效');
}

export class ReferenceContent {
  // Local object identity survives a private 304 only. Never persisted.
  imageIdentity?: Object;
  bytes: Uint8Array | null = null;
  // Raw UTF-8 may contain a BOM. Only the verified artifact path supplies
  // these bytes. Consumers must not re-encode or save a project preview.
  artifactBytes: Uint8Array | null = null;
  artifactDigest: string = '';
  artifactSize: number = 0;
  previewNote: string = '';
  mime: string = '';
  text: string = '';
  project: ProjectView | null = null;

  // A ranged 206 may be the entire file. Never mistake its first 512 KiB
  // for a complete document, or offer a partial file to the system picker.
  async artifact(response: GatewayResponse, download: boolean): Promise<boolean> {
    const header = (field: string): string => {
      const key = Object.keys(response.headers).find((name: string) => name.toLowerCase() === field);
      return key ? String(response.headers[key]) : '';
    };
    const data = response.data, limit = 512 * 1024;
    if (header('content-type').toLowerCase() !== 'application/octet-stream' ||
        !['', 'identity'].includes(header('content-encoding').toLowerCase()) ||
        data.length > (download ? 20 * 1024 * 1024 : limit)) { return false; }
    const tag = /^"sha256-([a-f0-9]{64})"$/.exec(header('etag'));
    const declared = header('content-length'), range = header('content-range');
    if (response.status === 206 || download) {
      if (!tag || declared !== String(data.length) || !/^attachment;/i.test(header('content-disposition'))) { return false; }
    }
    if (response.status === 206 && !download && tag) {
      const window = /^bytes 0-([0-9]+)\/([1-9][0-9]*)$/.exec(range);
      if (!window || !Number.isSafeInteger(Number(window[2])) || Number(window[1]) + 1 !== data.length ||
          data.length !== Math.min(limit, Number(window[2]))) { return false; }
      if (Number(window[2]) > limit) {
        this.artifactSize = Number(window[2]);
        this.artifactDigest = tag[1];
        this.previewNote = '文件超过预览限制';
        data.fill(0);
        return true;
      }
    } else if (response.status !== 200 || range || (declared && declared !== String(data.length))) { return false; }
    if (tag && !download && await Digest.sha256(data) !== tag[1]) { return false; }
    if (tag) { this.artifactDigest = tag[1]; }
    this.artifactBytes = data;
    if (!download) {
      try {
        this.text = util.TextDecoder.create('utf-8', { fatal: true }).decodeToString(data);
        if (this.text.includes('\x00')) { throw new Error('binary'); }
      } catch { this.text = ''; this.previewNote = '此文件无法按文字显示'; }
    }
    return true;
  }
}

// Only live sync descriptors can supply an artifact ID. Host descriptors
// never authorize automatic reads. On tap the existing project preview can
// accept their exact project-relative suffix, with no host scope.
function readingFileIndex(session: string, wire: ArchiveObject, version: string, directory: string): Map<string, ReadingFile | null> | null {
  const files = wire['files'] as ArchiveObject[];
  if (!digestPattern.test(version) || !Array.isArray(files) || !files.length || files.length > 512) { return null; }
  const index = new Map<string, ReadingFile | null>();
  const root = directory.replace(/\\/g, '/').replace(/\/+$/, '') + '/';
  let count = 0;
  for (const file of files) {
    if (!file || file['visualization'] || typeof file['image'] !== 'boolean') { continue; }
    const id = value(file, 'id'), name = value(file, 'name');
    if (!name || name.length > 512 || /[\u0000-\u001f\u007f\\/\u202a-\u202e\u2066-\u2069]/.test(name)) { continue; }
    let project = '';
    if (file['scope'] === 'host' && /^host-[a-f0-9]{64}$/.test(id) && file['image'] === false) {
      const absolute = value(file, 'path');
      if (!directory || !absolute.startsWith(root) || !/^(?:\/[^/]|[a-zA-Z]:\/)/.test(absolute)) { continue; }
      project = absolute.slice(root.length);
      if (project.split('/').pop() !== name) { continue; }
      try { new ProjectRequest('preview', project).parameters(); } catch { continue; }
    } else if (file['scope'] !== undefined || !/^[a-f0-9]{64}$/.test(id)) { continue; }
    if (!project && directory && /\.md$/i.test(name) && file['image'] === false) {
      const base = value(file, 'projectPath');
      if (base && base.split('/').pop() === name) {
        try { new ProjectRequest('preview', base).parameters(); project = base; } catch { /* No link base. */ }
      }
    }
    const aliases = file['references'] as string[];
    if (aliases !== undefined && (!Array.isArray(aliases) || aliases.length > 512)) { continue; }
    const references = [value(file, 'reference')].concat(aliases || []);
    count += references.length;
    if (count > 2048) { return null; }
    for (const raw of references) {
      if (typeof raw !== 'string' || raw.length > 4096) { continue; }
      const reference = readingDestination(raw);
      if (!readingPath(reference)) { continue; }
      const prior = index.get(reference);
      if (prior === null || (prior && (prior.id !== id || prior.name !== name || prior.project !== project ||
          prior.image !== file['image']))) { index.set(reference, null); continue; }
      index.set(reference, new ReadingFile(reference, name, id, file['image'] as boolean, session, version, project));
    }
  }
  return index;
}

export function bindReadingFiles(page: ReadingPage, wire: ArchiveObject, version: string, directory: string): void {
  const index = readingFileIndex(page.session, wire, version, directory);
  if (!index) { return; }
  for (const row of page.rows) {
    if (!row.turn || row.response || !['assistant', 'user'].includes(row.bodyRole || row.role) ||
        !row.key || !row.version || (!row.text.includes('](') && !row.text.includes(':codex-file-citation{'))) { continue; }
    const collect = (block: ReadingBlock): void => {
      for (const span of block.spans) {
        const file = index.get(span.reference);
        if (file && !row.file(file.reference)) { row.files.push(file); }
      }
    };
    for (const block of row.presentation()) {
      collect(block);
      for (const cells of block.cellBlocks) { cells.forEach(collect); }
    }
  }
}

function transientBodyFailure(message: string): boolean {
  // An explicit status takes precedence over any transport wording.
  if (/ [1-5][0-9]{2}$/.test(message)) { return / (408|502|503|504)$/.test(message); }
  return /timeout|timed out|connection reset|network (?:error|unavailable)/i.test(message);
}

// Owned by one ordinary submit. Neither the ID nor a receipt is persisted
// in the reading model or shared with a concurrent refresh.
export interface SendLookup {
  id: string;
  account: string;
  cookie: string;
  receipt?: ArchiveObject;
  requested?: boolean;
}

export class ReaderSnapshot {
  // Local numeric diagnostic only. Never read from the wire.
  validationEvent: number = 0;
  removedKey: string = '';
  recentDelivery: boolean = false;
  continuitySupported: boolean = false;
  proseSupported: boolean = false;
  walletQuota: boolean = false;
  keyQuota: boolean = false;
  continuity: string = '';
  windowStream: boolean = false;
  windowCapabilities?: ArchiveObject;
  bodyInterrupted: boolean = false;
  retryRecent: boolean = false;
  retryBusy: boolean = false;
  cursorChanged: boolean = false;
  sourceAdvanced: boolean = false;
  commandInvalid: boolean = false;
  bodyWindow: number = 0;
  // In-memory proof of the original archive binding, shared only by readers
  // created from this workspace. It never enters a URL or the archive.
  binding: Object | null = null;
  writerScope: string = '';
  // Comparison only. It cannot replace the live writer identity or grant actions.
  desktopComparison: string = '';
  liveDesktop: boolean = false;
  // A versioned, detached local root may edit text. This is not a command grant.
  get prepareDesktop(): boolean {
    return this.canConnectDesktop && !this.canCompose && !this.denied && !this.sideParent && !this.temporary &&
      !!this.binding && !!this.verifiedSession && this.page?.session === this.verifiedSession &&
      !!this.directory && !!this.draftAccount && !!this.draftGateway && !!this.desktopComparison &&
      /^[a-f0-9]{64}$/.test(this.attachEpoch);
  }
  acceptsDesktop(other: ReaderSnapshot): boolean {
    return !this.canCompose && !this.denied && !other.denied && other.canCompose && other.liveDesktop &&
      !!this.desktopComparison && this.desktopComparison === other.writerScope &&
      !!this.binding && this.binding === other.binding && !this.sideParent && !other.sideParent &&
      !this.temporary && !other.temporary && !!this.directory && this.directory === other.directory &&
      !!this.draftAccount && this.draftAccount === other.draftAccount &&
      !!this.draftGateway && this.draftGateway === other.draftGateway &&
      !!this.verifiedSession && this.verifiedSession === other.verifiedSession &&
      this.page?.session === this.verifiedSession && other.page?.session === this.verifiedSession;
  }
  sourceVersion: string = '';
  listOffset: number = 0;
  verifiedSession: string = '';
  draftGateway: string = '';
  draftAccount: string = '';
  canCompose: boolean = false;
  canConnectDesktop: boolean = false;
  attachEpoch: string = '';
  desktopLink: string = '';
  sameAttachment(other: ReaderSnapshot | null): boolean {
    return !!other && this.attachEpoch === other.attachEpoch && this.sameAttachmentOwner(other);
  }
  // A restarted gateway may issue a new activation generation. Only an
  // already verified local draft can stay mounted. No action crosses epochs.
  sameDetachedEditor(other: ReaderSnapshot): boolean {
    return this.prepareDesktop && other.prepareDesktop && this.sameAttachmentOwner(other) &&
      !!this.writerScope && this.desktopComparison === other.desktopComparison &&
      !this.webVersion && !this.liveDesktop && !other.liveDesktop;
  }
  private sameAttachmentOwner(other: ReaderSnapshot): boolean {
    return !this.denied && !other.denied && !!this.binding && this.binding === other.binding &&
      this.canConnectDesktop && other.canConnectDesktop && !!this.verifiedSession &&
      this.verifiedSession === other.verifiedSession && other.page?.session === this.verifiedSession &&
      this.page?.session === this.verifiedSession && this.directory === other.directory &&
      this.draftGateway === other.draftGateway && this.draftAccount === other.draftAccount &&
      this.writerScope === other.writerScope &&
      this.webVersion === other.webVersion && !other.sideParent && !other.temporary;
  }
  webVersion: string = '';
  webQueue: ArchiveObject[] = [];
  webGoal: ArchiveObject | null = null;
  webContinue: boolean = false;
  webQueueActions: boolean = false;
  // Verified display metadata can outlive a configuration grant. Only
  // modelVersion and permissionMode below can open an editable catalog.
  modelDisplayProvided: boolean = false;
  permissionDisplayProvided: boolean = false;
  displayedPermission: string = '';
  permissionTitle: string = '';
  canSelectSkills: boolean = false;
  canPlan: boolean = false;
  workMode: string = '';
  composerVersion: string = '';
  canGoal: boolean = false;
  canCompact: boolean = false;
  goalStatus: string = '';
  goalObjective: string = '';
  contextSummary: string = '';
  sessionSummary: string = '';
  permissionMode: string = '';
  permissionRuntime: string = '';
  modes: string[] = [];
  activeTurn: string = '';
  stopVersion: string = '';
  terminal: boolean = false;
  modelVersion: string = '';
  uploadVersion: string = '';
  model: string = '';
  effort: string = '';
  approvals: Approval[] = [];
  // Local, visible-turn display only. Never serialized or treated as a request.
  confirmedReviews: ArchiveObject[] = [];
  // Visibility comes from the current session, submission from a separate grant.
  questionCount: number = 0;
  patch: ArchiveObject | null = null;
  tasks: boolean = false;
  sideChats: boolean = false;
  sideVersion: string = '';
  sideParent: string = '';
  sideEditable: boolean = false;
  queueVersion: string = '';
  sideModes: string[] = [];
  sideTurn: string = '';
  parentAccount: string = '';
  temporary: boolean = false;
  liveLabel: string = '';
  // Single-use, in-memory timestamp of the sync response. A remount must
  // never revive an observation from before an interruption.
  liveObservedAt: number = 0;
  originals: ArchiveObject[] = [];
  directory: string = '';
  previous: string = '';
  page: ReadingPage | null = null;
  denied: boolean = false;
  identityRejected: boolean = false;
  message: string = '暂时无法核对，请检查电脑端状态';
  bindDeepSeek(meta: ArchiveObject, wire: ArchiveObject, member: ArchiveObject, terminal: boolean): void {
    // Older desktop replies put the account, connection and capability grants
    // on the envelope. A conflicting denial always wins over a grant.
    const local = meta['capabilities'] as ArchiveObject, outer = wire['capabilities'] as ArchiveObject;
    const caps = outer === undefined ? local : outer;
    const connected = meta['connected'] === undefined ? wire['connected'] : meta['connected'];
    const access = meta['access'] as ArchiveObject;
    if (!this.binding || !this.page || this.page.session !== this.verifiedSession ||
        !this.directory || meta['cwd'] !== this.directory || !queueDigest.test(this.draftGateway) ||
        !queueDigest.test(this.draftAccount) || wire['session'] !== meta ||
        (wire['draftAccountIdentity'] !== undefined && wire['draftAccountIdentity'] !== this.draftAccount) ||
        connected !== true || (wire['connected'] !== undefined && wire['connected'] !== true) ||
        member['readOnly'] || member['connected'] === false || wire['readOnly'] || meta['readOnly'] || access?.['readOnly'] ||
        meta['archived'] || meta['preview'] || meta['loadingHistory'] || meta['activating'] ||
        !Array.isArray(meta['requests']) || !caps || typeof caps !== 'object' || Array.isArray(caps)) { return; }
    for (const source of [local, outer]) {
      if (source === undefined) { continue; }
      if (!source || typeof source !== 'object' || Array.isArray(source) ||
          (source['optimisticLock'] !== undefined && typeof source['optimisticLock'] !== 'boolean')) { return; }
    }
    const send = caps['send'] === true && (local?.['send'] === undefined || local['send'] === true) &&
      access?.['canSend'] !== false && (meta['actions'] as ArchiveObject)?.['send'] !== false;
    const state = meta['web'] as ArchiveObject;
    if (state === undefined) {
      if (local?.['optimisticLock'] === true || outer?.['optimisticLock'] === true || member['webProfile'] === true ||
          (member['capabilities'] as ArchiveObject)?.['optimisticLock'] === true || !send ||
          meta['connectionState'] !== 'ready' || meta['runtimeKnown'] === false ||
          !['idle', 'active'].includes(value(meta, 'status'))) { return; }
      this.canCompose = true;
      const clear = [meta['requests'], wire['requests'], meta['queued'], wire['queued']].every((items: Object | null) =>
        items === undefined || (Array.isArray(items) && !(items as ArchiveObject[]).length));
      if (meta['status'] === 'idle' && !meta['notFullyIdle'] && clear &&
          (caps['sendModes'] as ArchiveObject)?.['send'] !== false) { this.modes.push('send'); }
      return;
    }
    // A legacy web object also requires an intact lock, even without a flag.
    if (!state || typeof state !== 'object' || Array.isArray(state)) { return; }
    const version = value(state, 'version');
    if (!digestPattern.test(version)) { return; }
    this.canCompose = state['live'] === true && send && meta['connectionState'] === 'ready';
    this.canConnectDesktop = caps['resume'] === true && meta['connectionState'] === 'detached';
    this.webVersion = version;
    if (!this.canCompose) { return; }
    this.model = value(meta, 'model'); this.effort = value(meta, 'effort');
    this.permissionTitle = value(meta, 'permissionLabel');
    this.approvals = liveApprovals(meta);
    this.webQueue = Array.isArray(state['queue']) ? state['queue'] as ArchiveObject[] : [];
    this.webQueueActions = state['canUpdateQueue'] === true;
    this.webContinue = state['canContinue'] === true;
    this.terminal = terminal && caps['terminal'] !== false;
    this.canSelectSkills = caps['skills'] === true;
    this.workMode = value(meta, 'collaborationMode');
    this.composerVersion = version;
    this.canGoal = caps['goal'] === true && !(meta['requests'] as ArchiveObject[]).length;
    const goal = meta['goal'] as ArchiveObject;
    let rounds = '';
    if (goal) {
      this.webGoal = goal; this.goalObjective = value(goal, 'objective');
      this.goalStatus = value(goal, 'status') === 'completed' ? 'complete' : value(goal, 'status');
      if (typeof goal['roundsStarted'] === 'number') {
        rounds = '目标轮数 ' + String(goal['roundsStarted']) + (goal['maxGoalRounds'] ? ' / ' + String(goal['maxGoalRounds']) : '');
      }
    }
    const usage = meta['contextUsage'] as ArchiveObject;
    if (usage && typeof usage['usedTokens'] === 'number' && typeof usage['contextWindow'] === 'number') {
      this.contextSummary = '估算 ' + String(usage['usedTokens']) + ' / ' + String(usage['contextWindow']) + ' tokens';
    }
    this.sessionSummary = ['DSH Web · 已连接', this.model, this.effort, this.permissionTitle, this.workMode, rounds,
      this.contextSummary, this.directory].filter((part: string) => !!part).join('\n');
    if (state['idle'] === true && meta['status'] === 'idle') {
      this.modes.push('send');
      this.canCompact = caps['compact'] === true; this.canPlan = caps['plan'] === true;
      if (caps['models'] === true) { this.modelVersion = version; }
      if (caps['permissions'] === true) { this.permissionMode = value(meta, 'permissionMode'); this.permissionRuntime = 'dsh'; }
    } else if (meta['status'] === 'active') {
      const turn = value(state, 'turn');
      this.activeTurn = digestPattern.test(turn) ? turn : version;
      if (state['canStop'] === true) { this.stopVersion = this.activeTurn; }
      if (!(meta['requests'] as ArchiveObject[]).length) {
        for (const mode of ['queue', 'steer']) { if (caps[mode] === true) { this.modes.push(mode); } }
      }
    }
    if (caps['attachments'] === true && this.modes.length) { this.uploadVersion = version; }
  }
  deny(identity: boolean = false, reason: number = 1): ReaderSnapshot {
    this.validationEvent = identity ? 2 : reason;
    this.liveLabel = ''; this.liveObservedAt = 0; this.questionCount = 0; this.approvals = []; this.patch = null;
    this.identityRejected = identity;
    this.denied = true; this.canConnectDesktop = false; this.canCompose = false; this.page = null; this.message = '当前记录需要重新验证'; return this;
  }
}

// The current index owns order and turn state. Only reuse a body from the
// exact preceding page after the gateway confirms both stable key and version.
export function recentDelta(wire: ArchiveObject, prior: ReaderSnapshot): boolean {
  const index = wire['index'] as ArchiveObject[], changed = wire['rows'] as ArchiveObject[];
  const unchanged = wire['unchanged'] as string[];
  if (!Array.isArray(index) || !Array.isArray(changed) || !Array.isArray(unchanged) ||
      !index.length || index.length > maxProjectionRows || index.length !== changed.length + unchanged.length ||
      wire['reset'] || wire['notModified'] || wire['indexOnly']) { return false; }
  const held = new Map<string, ArchiveObject>();
  for (const row of prior.originals) { held.set(value(row, 'key'), row); }
  const confirmed = new Set<string>(unchanged), seen = new Set<string>();
  if (confirmed.size !== unchanged.length) { return false; }
  const rows: ArchiveObject[] = [];
  let i = 0;
  for (const item of index) {
    const key = value(item, 'key');
    if (!cursorPattern.test(key) || seen.has(key) || !digestPattern.test(value(item, 'version'))) { return false; }
    seen.add(key);
    if (confirmed.has(key)) {
      const old = held.get(key);
      if (!old || old['version'] !== item['version'] || old['turnId'] !== item['turnId'] ||
          old['role'] !== item['role'] || old['kind'] !== item['kind'] || old['phase'] !== item['phase'] ||
          old['processCursor'] !== item['processCursor'] || old['detailCursor'] !== item['detailCursor'] ||
          old['interaction'] !== item['interaction']) { return false; }
      const copy: ArchiveObject = {};
      for (const field of Object.keys(old)) { copy[field] = old[field]; }
      // Older gateways omit message status. A new index can seal one
      // message without changing the text version or finishing the turn.
      if (item['status'] !== undefined) { copy['status'] = item['status']; }
      if (item['kind'] === 'processPage') { copy['planRevision'] = item['planRevision']; }
      // Body versions do not cover changes in turn state or answer eligibility.
      for (const field of ['order', 'turnStatus', 'turnCompletionKnown', 'turnStartedAt', 'turnCompletedAt', 'timestamp',
        'activityType', 'commandActions', 'originalQuestion', 'forkable']) {
        if ((field === 'originalQuestion' || field === 'forkable') &&
            old[field] !== undefined && item[field] === undefined) { return false; }
        copy[field] = item[field];
      }
      rows.push(copy);
    } else {
      const row = changed[i++];
      if (!row || row['key'] !== key || row['version'] !== item['version']) { return false; }
      rows.push(row);
    }
  }
  if (i !== changed.length) { return false; }
  wire['rows'] = rows;
  return true;
}

// The desktop may send an async prompt twice, as a request and as a
// final_answer agentMessage. Match the gateway's exact first-occurrence key.
// This flag affects presentation only. Keep the original row for cursor,
// delta and watch verification, including when the question is answered.
async function markQuestionMirrors(page: ReadingPage, meta: ArchiveObject, prior: ReaderSnapshot | null): Promise<void> {
  const previous = prior?.page?.session === page.session ? prior.page.rows : [];
  for (const row of page.rows) {
    if (row.role !== 'assistant' || row.kind !== 'agentMessage' || row.phase !== 'final_answer' ||
        row.truncated || row.attachments.length || !row.turn || !/^[a-f0-9]{24}-0$/.test(row.key)) { continue; }
    row.questionMirror = previous.some((old: ReadingRow) => old.questionMirror && old.key === row.key &&
      old.turn === row.turn && old.version === row.version && old.text === row.text);
  }
  if (!Array.isArray(meta['requests'])) { return; }
  for (const request of meta['requests'] as ArchiveObject[]) {
    if (!request || request['method'] !== 'bridge/requestUserInputAsync' || request['supported'] !== true) { continue; }
    const id = value(request, 'id'), params = request['params'] as ArchiveObject;
    const questions = params?.['questions'] as ArchiveObject[];
    if (id.length > 512 || !Array.isArray(questions) || !questions.length || questions.length > 32) { continue; }
    const split = id.lastIndexOf(':'), turn = id.slice(6, split), item = id.slice(split + 1);
    if (!id.startsWith('async:') || split < 7 || !item || !questions.every((q: ArchiveObject, i: number) =>
        !!q && !!value(q, 'question').trim() && q['id'] === JSON.stringify(['request_user_input_async', item, i]))) { continue; }
    const candidates = page.rows.filter((row: ReadingRow) => row.turn === turn && row.role === 'assistant' &&
      row.kind === 'agentMessage' && row.phase === 'final_answer' && !row.truncated && !row.attachments.length &&
      !row.questionMirror && /^[a-f0-9]{24}-0$/.test(row.key));
    if (!candidates.length) { continue; }
    const encoded = new util.TextEncoder().encodeInto(JSON.stringify([turn, item, 'agentMessage']));
    const key = (await Digest.sha256(encoded)).slice(0, 24) + '-0';
    const match = candidates.find((row: ReadingRow) => row.key === key);
    if (match) { match.questionMirror = true; }
  }
}

export function pendingQuestions(meta: ArchiveObject): number {
  if (meta['loadingHistory'] || !Array.isArray(meta['requests'])) { return 0; }
  return (meta['requests'] as ArchiveObject[]).filter((request: ArchiveObject) => !!request &&
    ['bridge/requestUserInputAsync', 'item/tool/requestUserInput', 'tool/requestUserInput']
      .includes(value(request, 'method'))).length;
}

export function activityLabel(meta: ArchiveObject, rows: ReadingPage): string {
  if (meta['connected'] !== true || meta['loadingHistory']) { return ''; }
  if (Array.isArray(meta['requests']) && (meta['requests'] as Object[]).length) { return '等待你的确认'; }
  if (meta['readOnly'] || !rows.rows.length) { return ''; }
  const activity = meta['liveActivity'] as ArchiveObject;
  const last = rows.rows[rows.rows.length - 1];
  if (meta['status'] !== 'active' || (meta['turnStatus'] && meta['turnStatus'] !== 'inProgress') ||
      !activity || !last.turn || last.turn === 'history' || last.turn !== activity['turnId'] ||
      rows.rows.some((row: ReadingRow) => row.turn === last.turn && (row.turnError ||
        (!!row.turnStatus && row.turnStatus !== 'inProgress' && row.turnStatus !== 'active')))) { return ''; }
  switch (activity['phase']) {
    case 'thinking': return '思考中';
    case 'tool': return '正在执行工具';
    case 'output': return '正在输出';
    case 'running': return '执行中';
    default: return '';
  }
}

// Side chat records are not roots. Their membership is checked against the
// original parent's own list, then against the child's independent metadata.
export class SideThread {
  session: string;
  parent: string;
  title: string;
  temporary: boolean;
  archived: boolean;
  closeVersion: string = '';
  directory: string;
  constructor(parent: string, row: ArchiveObject) {
    const root = new SessionTarget(parent), id = value(row, 'id');
    root.sideList();
    const temporary = row['temporary'] === true;
    if (!childId.test(id) || id === root.id || row['host'] !== root.host ||
        (row['temporary'] !== undefined && typeof row['temporary'] !== 'boolean') ||
        row[temporary ? 'parentId' : 'attachedParentId'] !== root.id ||
        ['parentId', 'attachedParentId', 'attached_thread_parent_id'].some((key: string) =>
          row[key] !== undefined && row[key] !== root.id) || row['orphanedSideChat'] ||
        row['available'] === false || row['readable'] === false) { throw new Error('无法确认侧聊来源'); }
    this.session = JSON.stringify([root.provider, root.host, id]);
    if (temporary && digestPattern.test(value(row, 'closeVersion'))) { this.closeVersion = value(row, 'closeVersion'); }
    this.parent = parent; this.temporary = temporary; this.archived = !!row['archived'];
    this.title = value(row, 'title') || (temporary ? '临时侧聊' : '未命名侧聊');
    this.directory = value(row, 'cwd');
  }
  static list(parent: string, data: ArchiveObject): SideThread[] {
    const root = new SessionTarget(parent);
    if (data['parentId'] !== root.id || !Array.isArray(data['chats'])) { throw new Error('侧聊目录已变化'); }
    const items: SideThread[] = [], seen = new Set<string>();
    const main = data['chats'] as ArchiveObject[];
    const extra = data['additionalTemporary'];
    if (extra !== undefined && (data['multipleTemporary'] !== true || !Array.isArray(extra) ||
        (extra as ArchiveObject[]).length > 7)) { throw new Error('临时侧聊目录无效'); }
    const all = main.concat((extra || []) as ArchiveObject[]);
    let temporary = false;
    for (let index = 0; index < all.length; index++) {
      const row = all[index];
      const thread = new SideThread(parent, row);
      if (seen.has(thread.session) || (index < main.length ? temporary && thread.temporary :
          !temporary || !thread.temporary || thread.archived)) { throw new Error('侧聊目录有重复项或来源不符'); }
      seen.add(thread.session); temporary = temporary || thread.temporary; items.push(thread);
    }
    return items;
  }
  matches(other: SideThread): boolean {
    return this.session === other.session && this.parent === other.parent && this.temporary === other.temporary &&
      this.directory === other.directory && this.archived === other.archived;
  }
  accepts(meta: ArchiveObject): boolean {
    const target = new SessionTarget(this.session), parent = new SessionTarget(this.parent);
    const link = meta['attachedParent'] as ArchiveObject;
    return meta['id'] === target.id && meta['host'] === target.host && target.host === parent.host &&
      link?.['id'] === parent.id && link['available'] === true && link['host'] === parent.host &&
      (meta['parentId'] === undefined || meta['parentId'] === parent.id) &&
      (meta['attachedParentId'] === undefined || meta['attachedParentId'] === parent.id) &&
      (meta['attached_thread_parent_id'] === undefined || meta['attached_thread_parent_id'] === parent.id) &&
      (this.temporary ? meta['temporary'] === true : !meta['temporary']) && !meta['orphanedSideChat'] &&
      !meta['archived'] && !this.archived && meta['available'] !== false && meta['readable'] !== false &&
      (meta['access'] as ArchiveObject)?.['readable'] !== false &&
      (!this.directory || !meta['cwd'] || meta['cwd'] === this.directory);
  }
}

export class SideDirectory {
  multipleTemporary: boolean = false;
  items: SideThread[] = [];
  denied: boolean = false;
  identityRejected: boolean = false;
  message: string = '暂时无法核对侧聊，请刷新后重试';
}

// Ephemeral. Never persist credentials or attach them to a display snapshot.
export interface ProjectAccess {
  base: string;
  cookie: string;
  csrf: string;
  limit: number;
  current: () => boolean;
  valid: () => Promise<boolean>;
}

// The stream only invalidates a selection. Content, access and activity
// always come from authenticated GETs, including after a reconnection.
// Start the local projection only after live authentication and an exact
// root lookup. The observer cannot turn a local page into a ReaderSnapshot.
export interface StartupPreview {
  verified(archive: OfflineArchive, account: ArchiveAccount, base: string, session: string, client: string,
    current: () => boolean): void;
}

interface PreviewBytes {
  identity?: Object;
  mime: string;
  tag: string;
  data: Uint8Array;
}

interface HistoryPicture {
  preview: Uint8Array | null;
  original: OriginalImage | null;
}

interface PreviewTransfer {
  thumbnail: boolean;
  current: () => boolean;
  result: Promise<PreviewBytes | null>;
}

interface BodyFetch {
  path: string;
  data?: ArchiveObject;
  error?: Error;
}

interface ActionWindow { revision: number; }

// A capture receives only a checked account and the exact transfer endpoints.
// No cookies, CSRF values or online writer grants enter an offline page.
export class OfflineAccess {
  archive: OfflineArchive;
  account: ArchiveAccount;
  owner: string;
  current: () => boolean;
  request: (path: string, source?: string) => Promise<ArchiveObject>;
  fetch: (transfer: HistoryTransfer, event: ArchiveObject) => Promise<Object | null>;
  constructor(archive: OfflineArchive, account: ArchiveAccount, owner: string, current: () => boolean,
    request: (path: string, source?: string) => Promise<ArchiveObject>,
    fetch: (transfer: HistoryTransfer, event: ArchiveObject) => Promise<Object | null>) {
    this.archive = archive; this.account = account; this.owner = owner; this.current = current;
    this.request = request; this.fetch = fetch;
  }
}

export class OnlineReader {
  // A route or login can disappear and return with the same cookie. Child
  // readers share the workspace generation, with an extra local generation
  // for a side conversation so its loss cannot cancel an unrelated root.
  private actions: ActionWindow = { revision: 0 };
  private sideActions: ActionWindow | null = null;
  get actionEpoch(): string {
    return JSON.stringify([DeviceBinding.revision, this.actions.revision, this.sideActions?.revision]);
  }
  interruptActions(): void {
    if (this.sideActions) { this.sideActions.revision++; } else { this.actions.revision++; }
  }
  private readingImages: Map<string, PreviewTransfer> = new Map();
  private previews: Map<string, PreviewBytes> = new Map();
  private clearRootAnswers: (() => void) | null = null;
  private memoryListeners: Set<() => void> = new Set();
  onPressure(listener: () => void): () => void {
    this.memoryListeners.add(listener);
    return () => { this.memoryListeners.delete(listener); };
  }
  trimMemory(): void {
    // All child readers share this bounded cache. Mounted images and rows
    // have their own references and never depend on a cache hit.
    this.previews.clear(); this.reopened.clear(); this.clearRootAnswers?.();
    this.memoryListeners.forEach((listener: () => void) => listener());
  }
  private http: GatewayHttp = new GatewayHttp(10000);
  private readAuth: GatewayAuthGroup = {};
  private readMember: GatewayAuthGroup = {};
  private passiveChecks(proof: ReaderSnapshot): GatewayReadBatch {
    return { auth: this.readAuth, member: this.readMember, memberScope: JSON.stringify([
      proof.verifiedSession, proof.directory, proof.writerScope, proof.draftGateway, proof.draftAccount,
      proof.sideParent, proof.parentAccount, proof.temporary, this.account.epoch, this.account.revision
    ]) };
  }
  private generation: number = 0;
  private archive: OfflineArchive;
  private account: ArchiveAccount;
  private base: string;
  private selected: () => boolean;
  private binding: Object = new Object();
  private side: SideThread | null = null;
  private sideRoot: ReaderSnapshot | null = null;
  private deltaEnabled: boolean;
  private composeEnabled: boolean;
  readonly isolatedDrafts: boolean;
  allowsEditor(): boolean { return this.composeEnabled; }
  allowsStream(proof: ReaderSnapshot): boolean {
    return this.deltaEnabled && this.ownsReading(proof);
  }
  // A retained read can be restored without a connection. This grants no
  // access to new content or actions, both of which require a live check.
  ownsReading(proof: ReaderSnapshot): boolean {
    if (this.account.status !== 'valid' || proof.denied || proof.binding !== this.binding ||
        !proof.verifiedSession || proof.page?.session !== proof.verifiedSession) { return false; }
    const thread = this.side, parent = this.sideRoot;
    if (!thread) { return !proof.sideParent && !proof.temporary; }
    return !!parent && this.permitsSide(parent) && !thread.archived &&
      thread.parent === parent.verifiedSession && proof.sideParent === thread.parent &&
      proof.verifiedSession === thread.session && proof.temporary === thread.temporary &&
      (!thread.directory || proof.directory === thread.directory) && proof.parentAccount === parent.draftAccount &&
      proof.draftGateway === parent.draftGateway && (!thread.temporary ||
        proof.draftAccount === 'temporary:' + new SessionTarget(thread.session).id);
  }
  // Called on an independent child reader only after the document has
  // reserved this exact scope. Recheck the binding and catalog on each dial.
  async watchSession(proof: ReaderSnapshot, stream: GatewayHttp, ready: () => void,
    consume: (data: ArrayBuffer) => void, sideDirectory: boolean = false): Promise<number> {
    const topic = sideDirectory ? 'side-directory' : 'session';
    if (sideDirectory && (this.side || !this.permitsSide(proof))) { return 403; }
    const ticket = this.generation, login = DeviceBinding.revision, cookie = DeviceBinding.cookies(this.base);
    const current = (): boolean => this.generation === ticket && login === DeviceBinding.revision &&
      this.selected() && this.account.status === 'valid' &&
      !!cookie && DeviceBinding.cookies(this.base) === cookie && this.allowsStream(proof);
    if (!current()) { return 403; }
    const target = new SessionTarget(proof.verifiedSession), identity = new ReaderSnapshot();
    const operation = GatewayHttp.begin('stream');
    const reads = this.passiveChecks(proof);
    let csrf = '', supported = false;
    const get = async (path: string): Promise<ArchiveObject> => {
      if (!current()) { throw new Error('已取消'); }
      const data = await this.http.json(this.base, path, cookie, undefined, {}, operation, reads) as ArchiveObject;
      if (!current()) { throw new Error('已取消'); }
      if (path === '/api/auth') {
        csrf = value(data, 'csrf');
        supported = data['online'] !== false && Array.isArray(data['updateTopics']) &&
          (data['updateTopics'] as string[]).includes(topic);
      }
      return data;
    };
    try {
      const enabled = await this.authenticate(cookie, get, identity);
      if (login !== DeviceBinding.revision) { return 0; }
      if (current() && identity.identityRejected) { return 401; }
      if (!enabled?.includes(target.entry) || identity.draftGateway !== proof.draftGateway || !current()) { return 403; }
      if (!supported || !/^[a-zA-Z0-9_-]{32,128}$/.test(csrf)) { return 501; }
      identity.listOffset = proof.listOffset;
      if (!await this.scope(target, identity, get, true)) {
        // A temporarily incomplete catalog cannot confirm or revoke membership.
        // Back off and recheck the full scope before opening a new stream.
        return current() && identity.retryRecent && !identity.denied ? 0 : 403;
      }
      if (identity.sideParent !== proof.sideParent || identity.temporary !== proof.temporary ||
          identity.parentAccount !== proof.parentAccount) { return 403; }
      // Some temporary listings omit cwd. Never substitute the root's path
      // or infer that an unknown child path still matches its earlier page.
      if (this.side && !this.side.directory) {
        const wire = await get(target.sync('mode=recent&turnLimit=1&indexOnly=1'));
        if (wire['pending'] || wire['reset']) { return 0; }
        const meta = (wire['session'] || wire['meta']) as ArchiveObject;
        if (!meta || wire['readable'] === false || !this.side.accepts(meta) ||
            value(meta, 'draftAccountIdentity') !== proof.draftAccount) { return 403; }
        identity.directory = value(meta, 'cwd');
      }
      if (identity.directory !== proof.directory || !await this.bound() || !current()) { return 403; }
      const family = target.provider.split(':')[0];
      const spec: ArchiveObject = { 'kind': topic, 'provider': family,
        'entry': target.entry === family ? '' : target.entry, 'host': target.host, 'id': target.id };
      if (!sideDirectory && !this.side && identity.continuitySupported && target.entry === 'codex' &&
          target.host === 'local' && /^[a-f0-9]{32}$/.test(proof.continuity)) {
        spec['continuity'] = proof.continuity;
      }
      // Release the short-lived checks before opening the independent SSE transport.
      reads.finish?.();
      ready(); operation?.mark('subscribeStart');
      const response = await stream.request(this.base, '/api/updates', cookie, 1024 * 1024, (data: ArrayBuffer) => {
        if (!current()) { throw new Error('会话已变化'); }
        consume(data);
      }, JSON.stringify({ 'specs': [spec] } as ArchiveObject), { 'X-CSRF-Token': csrf }, operation);
      if (login !== DeviceBinding.revision) { return 0; }
      if (!current()) { return 403; }
      if (response.reason === 'revoked' || (response.status === 403 && !this.side && !sideDirectory &&
          response.reason !== 'session_denied')) { return 401; }
      if (response.reason === 'desktop_unavailable' || response.reason === 'background_unavailable') { return 0; }
      return response.status;
    } catch (error) {
      if (login !== DeviceBinding.revision) { return 0; }
      if (!current()) { return 403; }
      const message = (error as Error).message;
      if (message === GatewayHttp.UPGRADE) { return 426; }
      const reason = GatewayHttp.reason(error as Error);
      if (reason === 'revoked' || (/ 403$/.test(message) && !this.side && !sideDirectory && reason !== 'session_denied')) { return 401; }
      if (this.side && / (400|404|410)$/.test(message)) { return 403; }
      if (reason === 'desktop_unavailable' || reason === 'background_unavailable') { return 0; }
      const status = / ([45]\d\d)$/.exec(message);
      return status ? Number(status[1]) : 0;
    } finally { reads.finish?.(); }
  }
  constructor(archive: OfflineArchive, account: ArchiveAccount, base: string, selected: () => boolean,
    deltaEnabled: boolean = true, composeEnabled: boolean = true, isolatedDrafts: boolean = false) {
    this.isolatedDrafts = isolatedDrafts;
    this.archive = archive; this.account = account; this.base = base; this.selected = selected;
    this.deltaEnabled = deltaEnabled; this.composeEnabled = composeEnabled;
  }
  private checkingParent: OnlineReader | null = null;
  private pendingCatalog: (() => void) | null = null;
  private waitForCatalog(ms: number): Promise<void> {
    return new Promise<void>((resolve) => {
      const timer = setTimeout(() => { this.pendingCatalog = null; resolve(); }, ms);
      this.pendingCatalog = () => { clearTimeout(timer); this.pendingCatalog = null; resolve(); };
    });
  }
  cancel(): void {
    this.catalogStream?.cancel(); this.catalogStream = null;
    this.pendingCatalog?.();
    this.refreshing = null; this.refreshSource = null; this.refreshCookie = ''; this.refreshKey = '';
    this.generation++; this.http.cancel(); this.checkingParent?.cancel(); this.checkingParent = null;
  }
  private async bound(): Promise<boolean> {
    const bound = await this.archive.serial(() => this.archive.forAddress(this.base)) as ArchiveAccount | null;
    return !!bound && bound.status === 'valid' && bound.id === this.account.id && bound.epoch === this.account.epoch &&
      bound.gateway === this.account.gateway && bound.identity === this.account.identity && bound.revision === this.account.revision;
  }
  private async authenticate(cookie: string, get: (path: string) => Promise<ArchiveObject>,
    result: ReaderSnapshot): Promise<string[] | null> {
    if (!cookie || !await this.bound()) { result.deny(); return null; }
    const saved = await DeviceBinding.load(this.base);
    if (!saved || DeviceBinding.credential(cookie, saved.name)?.token !== saved.token) { result.deny(); return null; }
    // A 403 on the identity endpoint revokes the whole login. A 403 on a
    // later read must be classified according to its endpoint and reason.
    const generation = this.generation;
    let auth: ArchiveObject;
    try { auth = await get('/api/auth'); }
    catch (error) {
      if (!/ (401|403)$/.test((error as Error).message)) { throw error as Error; }
      result.deny(generation === this.generation && this.selected() && DeviceBinding.cookies(this.base) === cookie);
      return null;
    }
    const sync = auth['sessionSync'] as ArchiveObject, clients = auth['enabledClients'] as string[];
    if (auth['authStatus'] === 'revoked' || auth['authenticated'] !== true || sync?.['version'] !== 1 ||
        sync['gatewayId'] !== this.account.gateway ||
        sync['identity'] !== this.account.identity || !Array.isArray(clients) ||
        clients.some((id: string) => typeof id !== 'string' || !id)) { result.deny(true); return null; }
    result.recentDelivery = auth['recentDelivery'] === 1;
    result.continuitySupported = auth['sessionContinuity'] === 1;
    result.proseSupported = auth['sessionProse'] === 1;
    result.walletQuota = auth['accountQuota'] === 1 && auth['walletQuota'] === 1;
    result.keyQuota = result.walletQuota && auth['keyQuota'] === 1;
    result.windowStream = auth['windowStream'] === 1 && auth['trustedDevice'] === true;
    result.windowCapabilities = auth['trustedDevice'] === true ? auth['windowStreamCapabilities'] as ArchiveObject : undefined;
    if (auth['online'] !== false && /^[a-f0-9]{64}$/.test(value(auth, 'draftIdentity'))) {
      result.draftGateway = value(auth, 'draftIdentity');
    }
    return clients;
  }
  releaseScope(): string {
    if (this.side || !this.selected() || this.account.status !== 'valid') { return ''; }
    return this.account.gateway + ':' + this.account.identity;
  }
  async quota(entry: string, visible: () => boolean, reject: () => void, refresh: boolean = false): Promise<QuotaView> {
    const ticket = this.generation, cookie = DeviceBinding.cookies(this.base), proof = new ReaderSnapshot();
    const current = (): boolean => ticket === this.generation && !!this.releaseScope() && !!cookie &&
      DeviceBinding.cookies(this.base) === cookie && visible();
    if (!current()) { return new QuotaView(); }
    const enabled = await this.authenticate(cookie, async (path: string): Promise<ArchiveObject> => {
      if (!current()) { throw new Error('expired'); }
      return await this.http.json(this.base, path, cookie) as ArchiveObject;
    }, proof);
    if (!current()) { return new QuotaView(); }
    if (proof.identityRejected) { reject(); return new QuotaView(); }
    if (!enabled?.includes(entry) || !proof.draftGateway) { return new QuotaView('当前接入暂不可用'); }
    const suffix = proof.walletQuota ? '&wallet=1' + (proof.keyQuota ? '&keyQuota=1' : '') +
      (refresh ? '&refresh=1' : '') : '';
    const raw = await this.http.json(this.base, '/api/account/quota?client=' + encodeURIComponent(entry) + suffix, cookie) as ArchiveObject;
    if (!await this.bound() || !current()) { return new QuotaView(); }
    return QuotaView.read(raw, entry, proof.walletQuota, proof.keyQuota);
  }
  async releaseRequest(action: string, fields: ArchiveObject, permitted: () => boolean,
    reject: () => void): Promise<ArchiveObject> {
    const ticket = this.generation, cookie = DeviceBinding.cookies(this.base), proof = new ReaderSnapshot();
    const current = (): boolean => ticket === this.generation && !!this.releaseScope() && !!cookie &&
      DeviceBinding.cookies(this.base) === cookie && permitted();
    if (!current() || !['check', 'status', 'download', 'cancel', 'install'].includes(action)) { throw new Error('expired'); }
    let csrf = '', enabled = false;
    const clients = await this.authenticate(cookie, async (path: string): Promise<ArchiveObject> => {
      if (!current()) { throw new Error('expired'); }
      const auth = await this.http.json(this.base, path, cookie) as ArchiveObject;
      csrf = value(auth, 'csrf'); enabled = auth['releases'] === 1;
      return auth;
    }, proof);
    if (!clients || !current()) {
      if (current() && proof.identityRejected) { reject(); }
      throw new Error('expired');
    }
    if (!enabled) { throw new Error('no-release-service'); }
    if (!/^[a-zA-Z0-9_-]{32,128}$/.test(csrf) || !await this.bound() || !current()) { throw new Error('expired'); }
    const raw = await this.http.json(this.base, '/api/releases/' + action, cookie,
      JSON.stringify(fields), { 'X-CSRF-Token': csrf }) as ArchiveObject;
    if (!current()) { throw new Error('expired'); }
    return raw;
  }
  async windowLink(visible: () => boolean): Promise<WindowLink> {
    const epoch = this.generation, cookie = DeviceBinding.cookies(this.base);
    const sameDevice = (): boolean => epoch === this.generation && this.selected() &&
      this.account.status === 'valid' && !!cookie && DeviceBinding.cookies(this.base) === cookie;
    const valid = (): boolean => visible() && sameDevice();
    const proof = new ReaderSnapshot();
    let csrf = '';
    const clients = await this.authenticate(cookie, async (path: string): Promise<ArchiveObject> => {
      const auth = await this.http.json(this.base, path, cookie) as ArchiveObject;
      csrf = value(auth, 'csrf'); return auth;
    }, proof);
    const saved = await DeviceBinding.load(this.base);
    if (!clients || !saved || DeviceBinding.credential(cookie, saved.name)?.token !== saved.token ||
        !/^[a-zA-Z0-9_-]{32,128}$/.test(csrf) || !await this.bound() || !valid()) { throw new Error('expired'); }
    if (!proof.windowStream) {
      throw new Error(proof.windowCapabilities?.['reason'] === 'hostUnsupported' ? 'stream-host' :
        proof.windowCapabilities?.['reason'] === 'hostUnavailable' ? 'stream-components' : 'stream-version');
    }
    const owner = await Digest.sha256(new util.TextEncoder().encodeInto(saved.token));
    const link = new WindowLink(this.base, cookie, this.account.gateway, owner, csrf, valid, sameDevice);
    link.negotiate(proof.windowCapabilities);
    link.draftGateway = proof.draftGateway;
    return link;
  }
  async testNetwork(probe: NetworkProbe, visible: () => boolean, progress: (step: number) => void): Promise<string> {
    const ticket = this.generation, revision = DeviceBinding.revision, cookie = DeviceBinding.cookies(this.base);
    const current = (): boolean => ticket === this.generation && revision === DeviceBinding.revision &&
      visible() && !this.side && this.selected() && this.account.status === 'valid' &&
      probe.sameRoute() && DeviceBinding.cookies(this.base) === cookie;
    if (!current()) { return ''; }
    const saved = await DeviceBinding.load(this.base);
    if (!current()) { return ''; }
    if (!saved || DeviceBinding.credential(cookie, saved.name)?.token !== saved.token || !await this.bound()) {
      return current() ? '请重新连接电脑后再测试' : '';
    }
    const result = await probe.run(this.base, cookie, current, progress);
    return current() && await this.bound() && current() ? result : '';
  }
  async archiveUsage(): Promise<ArchiveObject | null> {
    const ticket = this.generation, cookie = DeviceBinding.cookies(this.base);
    const current = (): boolean => ticket === this.generation && this.selected() && !!cookie && DeviceBinding.cookies(this.base) === cookie;
    if (!current() || this.side) { return null; }
    const saved = await DeviceBinding.load(this.base);
    if (!saved || !current() || DeviceBinding.credential(cookie, saved.name)?.token !== saved.token) { return null; }
    const counts = await this.archive.serial(async () => current() ? await this.archive.usage(this.account, this.base) : null);
    return current() ? counts as ArchiveObject | null : null;
  }
  offlineReader(): OnlineReader {
    const child = this.projectReader();
    child.composeEnabled = false; child.deltaEnabled = false;
    return child;
  }
  async offlineSaved(): Promise<string[]> {
    if (this.side || !this.selected() || !await this.bound()) { return []; }
    const sessions = await this.archive.serial(async () => {
      const account = await this.archive.current(this.account);
      const rows = await this.archive.db.rows('SELECT s.id FROM sessions s WHERE s.account=? AND ' +
        'EXISTS(SELECT 1 FROM records r WHERE r.account=s.account AND r.session=s.id)', [account.id]);
      return rows.map(row => String(row[0]));
    }) as string[];
    return this.selected() && await this.bound() ? sessions : [];
  }
  async offlineOwner(proof: ReaderSnapshot): Promise<string> {
    if (this.side || !this.ownsReading(proof) || !this.selected() || !digestPattern.test(proof.sourceVersion) ||
        !queueDigest.test(proof.writerScope) || proof.parentAccount || proof.sideParent || proof.temporary) {
      throw new Error('请重新核对会话归属');
    }
    return Digest.sha256(new util.TextEncoder().encodeInto(JSON.stringify([
      this.account.gateway, this.account.identity, proof.verifiedSession, proof.writerScope,
      proof.draftGateway, proof.draftAccount, proof.directory])));
  }
  async offlineAccess(proof: ReaderSnapshot, active: () => boolean, reject: () => void): Promise<OfflineAccess> {
    const cookie = DeviceBinding.cookies(this.base), login = DeviceBinding.revision;
    const current = (): boolean => !!cookie && active() && !this.side && !this.composeEnabled && this.selected() &&
      DeviceBinding.revision === login && DeviceBinding.cookies(this.base) === cookie && this.ownsReading(proof);
    const owner = await this.offlineOwner(proof);
    if (!current() || !await this.bound() || !current()) { throw new Error('离线保存来源已变化'); }
    const request = async (path: string, source: string = ''): Promise<ArchiveObject> => {
      const check = (): void => { if (!current()) { throw new Error('已停止读取'); } };
      check();
      const url = '/api/history-transfer/' + path;
      if (!source) {
        if (!/^(?:catalog\?cursor=[0-9]{1,15}|manifest\?id=[0-9a-f]{32}&cursor=a[0-9]{1,15}|chunk\?id=[0-9a-f]{32}&item=[0-9a-f]{64}&index=[0-9]{1,15})$/.test(path)) {
          throw new Error('附件清单参数无效');
        }
        const data = await this.http.json(this.base, url, cookie) as ArchiveObject;
        check(); return data;
      }
      if (path !== 'manifest' || !queueDigest.test(source)) { throw new Error('无法核对附件来源'); }
      const target = new SessionTarget(proof.verifiedSession), identity = new ReaderSnapshot();
      let csrf = '';
      const get = async (query: string): Promise<ArchiveObject> => {
        check();
        const data = await this.http.json(this.base, query, cookie) as ArchiveObject;
        check();
        if (query === '/api/auth') { csrf = value(data, 'csrf'); }
        return data;
      };
      const enabled = await this.authenticate(cookie, get, identity);
      if (identity.identityRejected && current()) { reject(); }
      identity.listOffset = proof.listOffset;
      if (!enabled?.includes(target.entry) || !/^[a-zA-Z0-9_-]{32,128}$/.test(csrf) ||
          identity.draftGateway !== proof.draftGateway || !await this.scope(target, identity, get, true) ||
          (identity.directory && identity.directory !== proof.directory) ||
          (await get(target.sync('mode=watch&waitMs=0')))['version'] !== proof.sourceVersion ||
          !await this.bound() || !current()) { throw new Error('附件归属已变化'); }
      const response = await this.http.json(this.base, url, cookie,
        JSON.stringify({ 'ids': [source] } as ArchiveObject), { 'X-CSRF-Token': csrf }) as ArchiveObject;
      check(); return response;
    };
    return new OfflineAccess(this.archive, this.account, owner, current, request,
      (transfer: HistoryTransfer, event: ArchiveObject) => transfer.fetch(this.account, event, this.base, cookie, current));
  }
  // Expose only a fixed, actionable reason. Never render server error bodies,
  // routes, or credentials in a settings page.
  settingsIssue: string = '';
  private async settingsRead(path: string, reject: () => void): Promise<ArchiveObject | null> {
    if (path !== '/api/clients' && path !== '/api/desktop-sessions/deepseek/projects' && path !== '/api/session-transfers/summary' &&
        !/^\/api\/projects(?:\?entry=(?:wsl|codex)%3A[a-f0-9]{32})?$/.test(path)) { return null; }
    this.settingsIssue = '连接状态已变化，请重新连接';
    const ticket = this.generation, cookie = DeviceBinding.cookies(this.base);
    const current = (): boolean => ticket === this.generation && this.selected() && DeviceBinding.cookies(this.base) === cookie;
    const get = async (path: string): Promise<ArchiveObject> => {
      if (!current()) { throw new Error('已取消'); }
      const data = await this.http.json(this.base, path, cookie) as ArchiveObject;
      if (!current()) { throw new Error('已取消'); }
      return data;
    };
    try {
      if (!current() || this.side || this.account.status !== 'valid') { return null; }
      this.settingsIssue = '暂时无法核对当前设备，请刷新';
      const proof = new ReaderSnapshot();
      if (!await this.authenticate(cookie, get, proof)) {
        if (current() && proof.identityRejected) { reject(); }
        return null;
      }
      this.settingsIssue = '暂时无法读取网关数据，请刷新';
      let data = await get(path);
      if (path === '/api/clients' && data['pending'] === true && !data['refreshError'] && Array.isArray(data['clients'])) {
        await this.waitForCatalog(250);
        if (!current() || !await this.bound() || !current()) { return null; }
        data = await get(path);
      }
      if (!await this.bound() || !current()) { return null; }
      this.settingsIssue = '';
      return data;
    } catch (error) {
      const message = (error as Error).message;
      if (/ (404|405|501)$/.test(message)) { this.settingsIssue = '当前网关未提供此项数据'; }
      if (current() && / (401|403)$/.test((error as Error).message)) { reject(); }
      return null;
    }
  }
  async transferUsage(reject: () => void): Promise<ArchiveObject | null> {
    const data = await this.settingsRead('/api/session-transfers/summary', reject);
    if (!data) { return null; }
    const totals: ArchiveObject = {};
    for (const key of ['sessionCount', 'totalBytes', 'totalReusedBytes']) {
      const count = data[key];
      if (typeof count !== 'number' || !Number.isSafeInteger(count) || count < 0) {
        this.settingsIssue = '网关统计不完整，请刷新'; return null;
      }
      totals[key] = count;
    }
    return totals;
  }
  private deepSeekCreation(row: ArchiveObject): boolean {
    return row['id'] === 'deepseek' && (row['nativeEnabled'] ?? row['enabled']) === true &&
      row['connected'] !== false && !row['readOnly'] && (row['capabilities'] as ArchiveObject)?.['create'] === true;
  }
  private creationQuery(entry: string, host: string): string {
    if (this.side || !this.selected()) { throw new Error('接入已变化'); }
    if ((entry === 'codex' || entry === 'deepseek') && host === 'local') { return ''; }
    if (/^(codex|wsl):[a-f0-9]{32}$/.test(entry) && entry === host) { return '?entry=' + encodeURIComponent(entry); }
    throw new Error('当前接入的创建流程不可用');
  }
  async creationProjects(entry: string, host: string): Promise<ArchiveObject[]> {
    const query = this.creationQuery(entry, host);
    const data = await this.settingsRead(entry === 'deepseek' ? '/api/desktop-sessions/deepseek/projects' : '/api/projects' + query, () => {});
    const items = data?.['projects'] as ArchiveObject[];
    if (!Array.isArray(items) || items.length > 2000) { throw new Error('无法读取项目'); }
    if (entry === 'deepseek') {
      return items.filter((item: ArchiveObject) => !!value(item, 'key') && !!value(item, 'name') && !!value(item, 'cwd') &&
        (!item['host'] || item['host'] === 'local') && !item['disabled'] && item['trusted'] !== false);
    }
    const kind = entry === 'codex' ? 'desktop' : 'cli';
    const result: ArchiveObject[] = [{ 'key': host + '|independent', 'name': '不选择项目', 'host': host }];
    const seen = new Set<string>([host + '|independent']);
    for (const item of items) {
      const key = value(item, 'key');
      if (!key || seen.has(key) || item['host'] !== host || (item['type'] || 'desktop') !== kind ||
          item['disabled'] === true || item['trusted'] === false || !value(item, 'name').trim()) { continue; }
      seen.add(key); result.push(item);
    }
    return result;
  }
  // Only an opaque attempt is retained. A missing reply never authorizes
  // another POST, including after process death and reopening this sheet.
  async creationReceipt(entry: string, host: string, expected: string = '', reserve: boolean = false): Promise<string> {
    this.creationQuery(entry, host);
    const ticket = this.generation, cookie = DeviceBinding.cookies(this.base);
    const current = (): boolean => !!cookie && this.selected() && this.generation === ticket && DeviceBinding.cookies(this.base) === cookie;
    if (!current() || !await this.bound() || !current()) { throw new Error('连接已变化'); }
    return await this.archive.serial(async () => {
      const account = await this.archive.forAddress(this.base);
      if (!current() || account?.id !== this.account.id || account.epoch !== this.account.epoch ||
          account.identity !== this.account.identity || account.gateway !== this.account.gateway ||
          account.status !== 'valid' || account.revision !== this.account.revision) { throw new Error('身份已变化'); }
      const db = this.archive.db;
      const rows = await db.rows('SELECT attempt FROM creation_receipts WHERE account=? AND entry=? AND host=?',
        [account.id, entry, host]);
      if (!current()) { throw new Error('连接已变化'); }
      const pending = rows.length ? rows[0][0] as string : '';
      if (rows.length && !childId.test(pending)) { throw new Error('待确认记录无效'); }
      if (!expected) { return pending; }
      if (!childId.test(expected)) { throw new Error('请求无效'); }
      if (reserve) {
        if (pending) { throw new Error('unknown'); }
        await db.run('INSERT INTO creation_receipts(account,entry,host,attempt) VALUES(?,?,?,?)',
          [account.id, entry, host, expected]);
        return expected;
      }
      if (pending !== expected) { throw new Error('待确认记录已变化'); }
      await db.run('DELETE FROM creation_receipts WHERE account=? AND entry=? AND host=? AND attempt=?',
        [account.id, entry, host, expected]);
      return '';
    }) as string;
  }
  async createConversation(entry: string, host: string, project: string, title: string): Promise<string> {
    const actionEpoch = this.actionEpoch;
    const ticket = this.generation, cookie = DeviceBinding.cookies(this.base), proof = new ReaderSnapshot();
    const query = this.creationQuery(entry, host);
    const valid = (): boolean => actionEpoch === this.actionEpoch && ticket === this.generation && this.selected() && DeviceBinding.cookies(this.base) === cookie;
    if (!project || Array.from(title).length > 120 || !valid() ||
        !(await this.creationProjects(entry, host)).some((item: ArchiveObject) => item['key'] === project) || !valid()) {
      throw new Error('项目已变化');
    }
    let csrf = '';
    const clients = await this.authenticate(cookie, async (path: string): Promise<ArchiveObject> => {
      const auth = await this.http.json(this.base, path, cookie) as ArchiveObject;
      csrf = value(auth, 'csrf'); return auth;
    }, proof);
    if (!clients?.includes(entry) || !valid() || !/^[a-zA-Z0-9_-]{32,128}$/.test(csrf) || !proof.draftGateway || !await this.bound() || !valid()) { throw new Error('登录已变化'); }
    const headers: Record<string, string> = { 'X-CSRF-Token': csrf };
    if (entry === 'deepseek') {
      const apps = await this.http.json(this.base, '/api/clients', cookie) as ArchiveObject;
      const rows = apps['clients'] as ArchiveObject[];
      if (!valid() || apps['pending'] || apps['refreshError'] || !Array.isArray(rows) ||
          !rows.some((row: ArchiveObject) => this.deepSeekCreation(row))) { throw new Error('应用创建权限已变化'); }
    } else if (!query && project !== 'local|independent') {
      const trust = await this.http.json(this.base, '/api/projects/trust', cookie,
        JSON.stringify({ key: project, confirmed: false }), headers) as ArchiveObject;
      if (trust['required'] !== false || !valid()) { throw new Error('需要确认目录'); }
    }
    if (!valid() || !await this.bound() || !valid()) { throw new Error('连接已变化'); }
    const attempt = util.generateRandomUUID().toLowerCase();
    const body: ArchiveObject = { 'id': attempt, 'project': project, 'title': title };
    if (!query) { body['kind'] = 'desktop'; }
    await this.creationReceipt(entry, host, attempt, true);
    try {
      if (!valid()) { throw new Error('连接已变化'); }
      if (entry === 'deepseek') {
        const created = await this.http.json(this.base, '/api/desktop-sessions/deepseek/create', cookie,
          JSON.stringify({ 'id': attempt, 'projectKey': project, 'title': title }), headers) as ArchiveObject;
        const id = value(created['result'] as ArchiveObject, 'id');
        if (!valid() || created['status'] !== 'ready' || id !== 'session-' + attempt) { throw new Error('unknown'); }
        await this.creationReceipt(entry, host, attempt);
        if (!valid()) { throw new Error('unknown'); }
        return JSON.stringify([entry, host, id]);
      }
      const result = await this.http.json(this.base, '/api/sessions' + query, cookie, JSON.stringify(body), headers) as ArchiveObject;
      if (!valid() || !childId.test(value(result, 'id')) || result['host'] !== host) { throw new Error('结果待核对'); }
      await this.creationReceipt(entry, host, attempt);
      if (!valid()) { throw new Error('连接已变化'); }
      return JSON.stringify(['codex', host, result['id']]);
    } catch { throw new Error('unknown'); }
  }
  async applications(reject: () => void): Promise<ArchiveObject[] | null> {
    const data = await this.settingsRead('/api/clients', reject);
    if (!data) { return null; }
    if (data['pending'] || data['refreshError'] || data['instanceError'] || !Array.isArray(data['clients'])) {
      this.settingsIssue = data['pending'] ? '应用状态仍在更新，请稍后刷新' : '应用列表不完整，请刷新';
      return null;
    }
    return data['clients'] as ArchiveObject[];
  }
  // Notification credentials and destinations stay with the gateway. A
  // single explicit edit uses the saved revision and a fresh CSRF proof.
  async delivery(reject: () => void, idle: () => Promise<boolean>, prior: DeliverySettings | null = null,
    key: string = '', enabled: boolean = false): Promise<DeliverySettings> {
    const actionEpoch = this.actionEpoch;
    const ticket = this.generation, cookie = DeviceBinding.cookies(this.base), proof = new ReaderSnapshot();
    const current = (): boolean => actionEpoch === this.actionEpoch && ticket === this.generation && this.selected() && this.account.status === 'valid' &&
      !!cookie && DeviceBinding.cookies(this.base) === cookie;
    const path = '/api/notifications/channels/overview';
    let csrf = '', available = false, issued = false;
    this.settingsIssue = '暂时无法核对通知权限，请刷新';
    try {
      if (!current() || this.side || (prior && prior.state(key) !== !enabled)) { throw new Error('已取消'); }
      const authenticated = await this.authenticate(cookie, async (url: string): Promise<ArchiveObject> => {
        if (!current()) { throw new Error('已取消'); }
        const auth = await this.http.json(this.base, url, cookie) as ArchiveObject;
        csrf = value(auth, 'csrf'); available = auth['notifications'] === true && auth['online'] !== false;
        return auth;
      }, proof);
      if (authenticated && !available) { this.settingsIssue = '当前网关未启用通知服务'; }
      if (!authenticated || !available || !current()) { throw new Error('不可用'); }
      this.settingsIssue = '无法读取通知设置，请刷新';
      let raw: ArchiveObject;
      if (prior) {
        if (!/^[a-zA-Z0-9_-]{32,128}$/.test(csrf) || !await idle() || !current() || !await this.bound() || !current()) {
          throw new Error('已取消');
        }
        issued = true;
        raw = await this.http.json(this.base, path, cookie, JSON.stringify({ id: key, enabled: enabled, revision: prior.revision }),
          { 'X-CSRF-Token': csrf }) as ArchiveObject;
      } else { raw = await this.http.json(this.base, path, cookie) as ArchiveObject; }
      if (!current() || !await this.bound() || !current()) { throw new Error('已取消'); }
      this.settingsIssue = '通知渠道信息不完整，请刷新';
      const settings = new DeliverySettings(raw);
      this.settingsIssue = '';
      if (prior && (settings.state(key) !== enabled || settings.revision === prior.revision)) { throw new Error('回执不符'); }
      return settings;
    } catch (error) {
      const message = (error as Error).message;
      if (current() && (proof.identityRejected || / (401|403)$/.test(message))) { reject(); }
      if (issued && message.endsWith(' 409')) { throw new Error('通知设置已变化，请刷新后再选择'); }
      if (issued && !/ (400|401|403|404)$/.test(message)) { throw new Error('保存结果待确认，请刷新核对'); }
      if (!prior && / (404|405|501)$/.test(message)) { this.settingsIssue = '当前网关未提供通知渠道设置'; }
      throw new Error(prior ? '未能保存，请刷新后再选择' : '无法读取通知设置，请刷新');
    }
  }
  // The host listing returns the first offset + 101 rows, never a disjoint page.
  // Keep one validated prefix. A refresh replaces it, including removals.
  // The stream and the activity snapshots share one validated binding. A
  // cancelled directory must never cancel the open conversation's reader.
  async watchDirectory(entry: string, specs: ArchiveObject[], consume: (data: ArrayBuffer) => void,
    ready: (read: (hosts: ArchiveObject) => Promise<ArchiveObject[]>) => void): Promise<number> {
    const ticket = this.generation, login = DeviceBinding.revision, cookie = DeviceBinding.cookies(this.base);
    const current = (): boolean => ticket === this.generation && login === DeviceBinding.revision && this.selected() && !this.side &&
      this.account.status === 'valid' && !!cookie && DeviceBinding.cookies(this.base) === cookie;
    const identity = new ReaderSnapshot(), reads: GatewayReadBatch = { auth: this.readAuth };
    let csrf = '';
    const get = async (path: string): Promise<ArchiveObject> => {
      if (!current()) { throw new Error('已取消'); }
      const data = await this.http.json(this.base, path, cookie, undefined, {}, undefined, reads) as ArchiveObject;
      if (path === '/api/auth' && data['online'] !== false) { csrf = value(data, 'csrf'); }
      return data;
    };
    const enabled = await this.authenticate(cookie, get, identity).finally(() => { reads.finish?.(); });
    if (login !== DeviceBinding.revision) { return 0; }
    if (!current() || !enabled?.includes(entry) || !/^[a-zA-Z0-9_-]{32,128}$/.test(csrf)) {
      return identity.identityRejected ? 401 : 403;
    }
    const headers: Record<string, string> = { 'X-CSRF-Token': csrf };
    ready(async (hosts: ArchiveObject): Promise<ArchiveObject[]> => {
      if (!current()) { throw new Error('已取消'); }
      const data = await this.http.json(this.base, '/api/activity', cookie,
        JSON.stringify({ 'hosts': hosts } as ArchiveObject), headers) as ArchiveObject;
      if (!Array.isArray(data['sessions']) || !current() || !await this.bound() || !current()) { throw new Error('连接已变化'); }
      return data['sessions'] as ArchiveObject[];
    });
    const stream = new GatewayHttp(1800000);
    this.catalogStream = stream;
    try {
      const response = await stream.request(this.base, '/api/updates', cookie, 1048576, (data: ArrayBuffer) => {
        if (!current()) { throw new Error('已取消'); }
        consume(data);
      }, JSON.stringify({ 'specs': specs } as ArchiveObject), headers);
      if (!current()) { return 0; }
      return response.reason === 'revoked' ? 401 : response.status;
    } finally { if (this.catalogStream === stream) { this.catalogStream = null; } }
  }
  private catalogStream: GatewayHttp | null = null;
  // Only an explicit empty key proves that there is no saved route. A
  // timeout, rejection or cancellation must not select a different chat.
  private async locateDirectory(locate: (current: () => boolean) => Promise<string | null>,
    current: () => boolean): Promise<string | null> {
    let active = true;
    const until = Date.now() + 200;
    const eligible = (): boolean => active && Date.now() < until && current() && this.account.status === 'valid';
    const deadline = this.waitForCatalog(200).then((): string | null => { active = false; return null; });
    const stop = this.pendingCatalog;
    try {
      const key = await Promise.race([locate(eligible), deadline]);
      return eligible() && typeof key === 'string' ? key : null;
    } catch { return null; }
    finally {
      active = false;
      if (this.pendingCatalog === stop) { stop?.(); }
    }
  }
  private locatedEntry(key: string, visible: ArchiveObject[]): string {
    try {
      const target = new SessionTarget(key);
      return target.host === 'local' && ['codex', 'deepseek'].includes(target.entry) &&
        visible.some((app: ArchiveObject) => app['id'] === target.entry && app['family'] === target.provider) ? target.entry : '';
    } catch { return ''; }
  }
  async directory(entry: string = '', host: string = '', offset: number = 0,
    hidden?: () => Promise<string[]>, mark?: (stage: string) => void,
    locate?: (current: () => boolean) => Promise<string | null>): Promise<DirectorySnapshot | null> {
    this.cancel();
    const automatic = entry === '' && host === '' && offset === 0;
    const ticket = this.generation, result = new DirectorySnapshot(), proof = new ReaderSnapshot();
    const reads: GatewayReadBatch = { auth: this.readAuth };
    const login = DeviceBinding.revision, cookie = DeviceBinding.cookies(this.base);
    const current = (): boolean => ticket === this.generation && login === DeviceBinding.revision &&
      this.selected() && DeviceBinding.cookies(this.base) === cookie;
    const get = async (path: string): Promise<ArchiveObject> => {
      if (!current()) { throw new Error('已取消'); }
      const data = await this.http.json(this.base, path, cookie, undefined, {}, undefined, reads) as ArchiveObject;
      if (!current()) { throw new Error('已取消'); }
      return data;
    };
    try {
      if (!current() || this.account.status !== 'valid') { result.denied = true; return result; }
      const enabled = await this.authenticate(cookie, get, proof);
      if (!enabled || (entry && !enabled.includes(entry))) {
        result.denied = true; result.identityRejected = proof.identityRejected;
        return current() ? result : null;
      }
      // Start a display-only lookup after authentication. Never use it to
      // add an instance or authorize a host. Handle rejection even on early exit.
      mark?.('目录身份已核对');
      const visibility = hidden ? hidden().then((items: string[]) => {
        if (current()) { mark?.('应用偏好已返回'); }
        return items;
      }).catch((): string[] | null => null) : null;
      let apps = await get('/api/clients');
      mark?.('应用列表已返回');
      // Some gateways return a pending snapshot immediately while scanning.
      // Match Android's bounded foreground wait. Never use an unconfirmed target.
      for (const delay of [100, 250, 450]) {
        if (apps['pending'] !== true || apps['refreshError'] || !Array.isArray(apps['clients'])) { break; }
        if (delay === 100) { mark?.('等待应用状态'); }
        await this.waitForCatalog(delay);
        if (!current() || this.account.status !== 'valid') { return null; }
        apps = await get('/api/clients');
        if (!apps['pending'] && !apps['refreshError'] && Array.isArray(apps['clients'])) {
          mark?.('应用状态已就绪');
        }
      }
      if (apps['pending'] || apps['refreshError'] || !Array.isArray(apps['clients'])) {
        result.message = apps['refreshError'] ? '无法刷新应用状态，请重试' :
          apps['pending'] === true ? '应用仍在刷新，请稍后重试' : '未收到完整的应用列表，请重试';
        return result;
      }
      const choices: ArchiveObject[] = [], seen = new Set<string>();
      const collect = (row: ArchiveObject, family: string, active: boolean): void => {
        const raw = value(row, 'id'), id = family === 'codex' && raw === 'desktop' ? 'codex' : raw;
        if (!active || !enabled.includes(id) || !id || seen.has(id) ||
            !['codex', 'claude', 'deepseek', 'zcode', 'antigravity'].includes(family) ||
            !(id === family || id.startsWith(family + ':') || (family === 'codex' && id.startsWith('wsl:')))) { return; }
        try { listPath(id, 'local', 0); } catch { return; }
        seen.add(id);
        const create = family === 'codex' ? (row['capabilities'] as ArchiveObject)?.['create'] !== false : this.deepSeekCreation(row);
        choices.push({ 'id': id, 'name': value(row, 'name') || value(row, 'label') || id,
          'family': family, 'create': create } as ArchiveObject);
      };
      for (const row of apps['clients'] as ArchiveObject[]) {
        const id = value(row, 'id'), family = id.split(':')[0];
        const entries = Array.isArray(row['entries']) ? row['entries'] as ArchiveObject[] : [];
        if (id !== 'codex' || !entries.length) {
          collect(row, family, (row['nativeEnabled'] ?? row['enabled']) === true);
        }
        for (const child of entries) { collect(child, family, child['enabled'] === true); }
      }
      if (entry && !seen.has(entry)) { result.denied = true; return result; }
      const catalog = new DirectorySnapshot();
      result.windowStream = proof.windowStream;
      result.windowReason = proof.windowCapabilities ? value(proof.windowCapabilities, 'reason') : '';
      catalog.windowStream = result.windowStream; catalog.windowReason = result.windowReason;
      catalog.authorized = choices;
      let filtered = choices;
      if (visibility) {
        const excluded = await visibility;
        if (!current()) { return null; }
        if (!excluded) { result.message = '暂时无法核对应用显示设置，请重试'; return result; }
        catalog.excluded = excluded.slice();
        filtered = catalog.filterIcons();
        if (entry && !filtered.some((choice: ArchiveObject) => choice['id'] === entry)) { entry = ''; }
        if (automatic && !locate && filtered.length === 1) { entry = value(filtered[0], 'id'); }
      }
      let locatedSession = '';
      if (locate && automatic && visibility && filtered.length > 0) {
        // Finish the empty directory first. An optional lookup that outlives
        // its budget may still be holding the same archive queue as bound().
        const bound = await this.bound();
        if (!current()) { return null; }
        if (!bound || this.account.status !== 'valid') { result.denied = true; return result; }
        const key = await this.locateDirectory(locate, current);
        if (!current()) { return null; }
        if (this.account.status !== 'valid') { result.denied = true; return result; }
        if (key === '' && filtered.length === 1) { entry = value(filtered[0], 'id'); }
        else if (key) { entry = this.locatedEntry(key, filtered); }
        if (!entry) { catalog.clients = filtered; catalog.message = ''; return catalog; }
        locatedSession = key || '';
      }
      if (entry) {
        const instance = /^(codex|wsl):/.test(entry);
        const source = host || (instance ? entry : 'local');
        if (instance && source !== entry) { result.denied = true; return result; }
        result.hosts = [instance ? entry : 'local'];
        let data: ArchiveObject | null = null;
        if (entry === 'codex') {
          const local = await get(listPath(entry, 'local', source === 'local' ? offset : 0));
          if (!completeCatalog(local, true) || !Array.isArray(local['remoteHosts'])) { return result; }
          for (const remote of local['remoteHosts'] as string[]) {
            if (typeof remote === 'string' && remote && remote.length <= 256 && !/^(wsl|desktop|codex):/.test(remote) &&
              !/[\u0000-\u001f\u007f]/.test(remote) && !result.hosts.includes(remote)) { result.hosts.push(remote); }
          }
          if (!result.hosts.includes(source)) { result.denied = true; return result; }
          if (source === 'local') { data = local; }
        }
        if (!data) { data = await get(listPath(entry, source, offset)); }
        mark?.('会话列表已返回');
        const codex = instance || entry === 'codex';
        if (!completeCatalog(data, codex)) { return result; }
        const rows = data['sessions'] as ArchiveObject[];
        result.connected = data['connected'] !== false && data['readOnly'] !== true;
        result.more = codex && rows.length > offset + 100 && offset < 9900;
        result.sessions = codex ? rows.slice(0, offset + 100) : rows;
        result.entry = entry; result.host = source; result.offset = offset;
      }
      if (!await this.bound()) { result.denied = true; result.sessions = []; return result; }
      if (!current()) { return null; }
      result.locatedSession = locatedSession;
      result.authorized = choices; result.excluded = catalog.excluded;
      result.clients = filtered; result.message = '';
      return result;
    } catch (error) {
      if (ticket !== this.generation || login !== DeviceBinding.revision) { return null; }
      result.sessions = [];
      const failure = error as Error;
      result.identityRejected = current() && (/ (401|403)$/.test(failure.message) || GatewayHttp.reason(failure) === 'revoked');
      result.denied = !current() || result.identityRejected;
      result.retryRead = !result.denied && GatewayHttp.retryRead(failure);
      result.retryBusy = / 429$/.test(failure.message);
      return result;
    } finally { reads.finish?.(); }
  }
  private visibleRow(row: ArchiveObject, target: SessionTarget, route: ReadingRoute, result: ReaderSnapshot): ArchiveObject | null {
    const files = row['attachments'] as ArchiveObject[] | undefined;
    if (files !== undefined && files !== null && (!Array.isArray(files) || files.length > 20 || files.some((file: ArchiveObject) =>
        !file || !['image', 'localImage', 'toolImage', 'file'].includes(value(file, 'type')) ||
        (!value(file, 'name') && !value(file, 'path') && !target.imagePath(file))))) {
      result.message = '无法核对此页附件格式'; return null;
    }
    if (files?.length) {
      // Restrict the presentation to a label and, if supported, exactly
      // one opaque image id. Never turn a path, URL or offline alias into
      // a request. The original network row remains available for deltas.
      const visible: ArchiveObject = {};
      for (const field of Object.keys(row)) { visible[field] = row[field]; }
      visible['attachments'] = files.map((file: ArchiveObject): ArchiveObject => {
        const title = (value(file, 'name') || value(file, 'path').split('/').pop() || '附件')
          .replace(/[\u0000-\u001f\u007f]/g, '').slice(0, 300) || '附件';
        const item: ArchiveObject = { 'name': title, 'type': value(file, 'type'), 'onlineLabel': true };
        const turn = route.mode === 'body' ? route.bodyTurn : value(row, 'turnId');
        if (turn && row['interaction'] !== 'response' && target.imagePath(file) && digestPattern.test(result.sourceVersion) &&
            (value(file, 'type') !== 'file' || !!file['desktopId'])) {
          item['uploadId'] = value(file, 'uploadId'); item['desktopId'] = value(file, 'desktopId');
          item['session'] = route.session;
        }
        return item;
      });
      return visible;
    }
    return row;
  }
  private allows(target: SessionTarget, meta: ArchiveObject): boolean {
    return this.side ? this.side.accepts(meta) : target.allowed(meta);
  }
  private page(route: ReadingRoute, target: SessionTarget, wire: ArchiveObject, result: ReaderSnapshot,
    synced: number, wide: boolean = false): ReaderSnapshot {
    const meta = (wire['session'] || wire['meta']) as ArchiveObject;
    if (wire['pending'] || wire['reset'] || wire['loadingHistory'] || meta?.['loadingHistory']) {
      result.retryRecent = route.mode === 'recent' && !wire['scan'] && !wire['scanReset'] && !wire['scanExhausted'] && !wire['reset'];
      result.message = '电脑仍在读取历史，请稍后核对'; return result;
    }
    if ((route.mode === 'recent' && !meta) || (meta && !this.allows(target, meta)) ||
        wire['temporary'] || wire['attachedParent'] || wire['readable'] === false) { return result.deny(); }
    if (route.mode === 'body') {
      const text = value(wire, 'text'), size = readingPoints(text);
      const body = this.visibleRow(wire, target, route, result);
      if (!body || typeof wire['text'] !== 'string' || (!text && (!Array.isArray(body['attachments']) ||
          !(body['attachments'] as ArchiveObject[]).length || !!route.cursor || wire['next'] !== null)) ||
          size < 0 || size > (wide ? 65536 : 16000) || (wide && typeof wire['bodyLength'] !== 'number') || wire['fileIndex'] !== undefined ||
          (wire['next'] !== null && wire['next'] !== Number(route.cursor) + size)) { return result; }
      result.page = new ReadingPage(route, body);
      result.page.synced = synced;
      result.message = ''; return result;
    }
    const index = wire['index'] as ArchiveObject[], rows = wire['rows'] as ArchiveObject[];
    // A newly created main thread has no first turn yet. An empty
    // recent page is only meaningful when the entire history is accounted for.
    const emptyMain = !this.side && (target.provider === 'codex' || target.deepseek) && !meta?.['savedHistoryMore'] &&
      !wire['previous'] && !wire['hasEarlier'] && !wire['scan'] && !wire['scanReset'] &&
      (wire['unchanged'] === undefined || (Array.isArray(wire['unchanged']) && !(wire['unchanged'] as string[]).length)) &&
      (wire['turns'] === undefined || (Array.isArray(wire['turns']) && !(wire['turns'] as ArchiveObject[]).length));
    if (!Array.isArray(index) || !Array.isArray(rows) || index.length !== rows.length ||
        (!rows.length && ((!this.side && !emptyMain && !pendingQuestions(meta)) || route.mode !== 'recent' || !!route.cursor || wire['hasMore'] !== false ||
          meta['historyComplete'] !== true || meta['historyWindowMore'] || !digestPattern.test(result.sourceVersion) ||
          !digestPattern.test(value(wire, 'version')) || !!wire['before'] || !!wire['next'])) ||
        rows.length > (route.mode === 'process' ? (route.inlineProcess ? 100 : pageRows) : maxProjectionRows) || !value(wire, 'version') || wire['indexOnly'] || wire['notModified']) {
      result.message = rows?.length > pageRows ? '此页超出阅读窗口，请检查电脑端状态' :
        '暂时无法核对消息列表，请检查电脑端状态'; return result;
    }
    result.message = '消息与索引不一致，请刷新核对';
    const seen = new Set<string>();
    const process = route.mode === 'process';
    const projected: ArchiveObject[] = [];
    for (let i = 0; i < rows.length; i++) {
      const item = index[i], row = rows[i], key = value(row, 'key');
      if (!key || seen.has(key) || item['key'] !== key || !value(row, 'version') || item['version'] !== row['version'] ||
          !value(row, 'turnId') || row['textRef'] || (row['id'] && row['id'] !== key)) { return result; }
      for (const name of ['role', 'turnId', 'kind', 'phase', 'turnStatus', 'turnCompletionKnown',
        'turnStartedAt', 'turnCompletedAt', 'activityType',
        'interaction', 'detailCursor', 'processCursor', 'processCount', 'reasoningCount', 'planRevision', 'processAlert', 'order']) {
        if (row[name] !== item[name]) { return result; }
      }
      if (item['status'] !== undefined && item['status'] !== row['status']) { return result; }
      if (JSON.stringify(row['commandActions']) !== JSON.stringify(item['commandActions']) ||
          JSON.stringify(row['processStats']) !== JSON.stringify(item['processStats'])) { return result; }
      for (const flag of ['originalQuestion', 'forkable']) {
        if ((row[flag] !== undefined && typeof row[flag] !== 'boolean') ||
            (item[flag] !== undefined && item[flag] !== row[flag])) { return result; }
      }
      if (row['order'] !== undefined && (!Number.isFinite(row['order']) ||
          (i > 0 && Number(row['order']) <= Number(rows[i - 1]['order'])))) { return result; }
      seen.add(key);
      if (row['kind'] === 'processPage') {
        if (process || row['role'] !== 'activity' || row['processCursor'] !== key ||
            !/^process-[0-9a-f]{24}$/.test(key)) { return result; }
        projected.push({ 'key': key, 'version': row['version'], 'turnId': row['turnId'], 'order': row['order'],
          'role': 'process', 'title': '执行过程', 'stepsOnly': wire['separateProse'] === 1, 'processStats': row['processStats'],
          'planRevision': row['planRevision'], 'processCount': row['processCount'], 'reasoningCount': row['reasoningCount'], 'turnStatus': row['turnStatus'],
          'turnStartedAt': row['turnStartedAt'], 'turnCompletedAt': row['turnCompletedAt'],
          'turnError': row['turnError'], 'turnCompletionKnown': row['turnCompletionKnown'],
          'processAlert': row['processAlert'] || (row['turnStatus'] === 'failed' ? 'failed' : '') } as ArchiveObject);
        continue;
      }
      if (!process && (row['role'] === 'fileChanges' || (row['role'] === 'activity' &&
          (row['kind'] === 'contextCompaction' || row['agentEvent'])))) {
        if (!eventSummary(row) || row['processCursor'] || row['attachments'] ||
            (row['truncated'] && (row['detailCursor'] !== key || !cursorPattern.test(key) ||
              !digestPattern.test(value(row, 'version'))))) {
          result.message = '无法核对本轮活动记录，请检查电脑端状态'; return result;
        }
        projected.push(row); continue;
      }
      const visible = this.visibleRow(row, target, route, result);
      if (!visible) { return result; }
      const files = visible['attachments'] as ArchiveObject[] | undefined;
      // Codex projects questions into meta.requests. Their agentMessage keeps
      // its empty body even after the desktop answers and removes the request.
      // Preserve the key for deltas and cursors. It never authorizes an action.
      const envelope = target.provider === 'codex' && row['role'] === 'assistant' && row['kind'] === 'agentMessage' &&
        row['text'] === '' && row['id'] === key && /^[0-9a-f]{24}-[0-9]+$/.test(key) &&
        digestPattern.test(value(row, 'version')) && !row['interaction'] && !row['truncated'];
      if (row['processCursor'] || (row['truncated'] && (row['detailCursor'] !== key ||
          !cursorPattern.test(key) || !digestPattern.test(value(row, 'version')))) ||
          (!process && !['assistant', 'user', 'error'].includes(value(row, 'role')) &&
            !(row['role'] === 'activity' && row['kind'] === 'imageGeneration' && files?.length)) ||
          (!value(row, 'text') && !value(row, 'title') && !row['truncated'] &&
            !files?.length && !envelope && !(process && row['role'] === 'reasoning' && row['kind'] === 'reasoning'))) {
        result.message = row['processCursor'] || row['truncated'] ? '无法核对正文游标，请检查电脑端状态' :
          !['assistant', 'user', 'error'].includes(value(row, 'role')) ? '此页含未支持的活动，请检查电脑端状态' :
          '消息缺少可显示的内容，请检查电脑端状态'; return result;
      }
      projected.push(visible);
    }
    result.message = '无法核对前后页位置，请刷新核对';
    const previous = value(wire, 'previous');
    let next = value(wire, process ? 'next' : 'before');
    if (!!next !== (wire['hasMore'] === true) || (next && !cursorPattern.test(next))) { return result; }
    if (process) {
      if ((previous && (!cursorPattern.test(previous) || previous !== rows[0]['key'])) ||
          (!!previous !== (wire['hasEarlier'] === true)) || (next && next !== rows[rows.length - 1]['key']) ||
          (route.cursor && seen.has(route.cursor.slice(1)))) { return result; }
      result.previous = previous ? '<' + previous : '';
    } else if (next) {
      // Recent can prepend the question and summaries of a cut turn. They
      // precede the actual cursor and will arrive on a contiguous older page.
      const start = projected.findIndex((row: ArchiveObject) => row['key'] === next);
      if (start < 0 || (route.cursor && (start !== 0 || seen.has(route.cursor)))) { return result; }
      projected.splice(0, start);
    }
    // Validate the entire response, then retain a contiguous suffix only.
    // The first retained row is itself a valid exclusive older-page anchor.
    // Never claim the cut turn is complete or carry omitted bodies as known.
    if (!process && route.cursor && seen.has(route.cursor)) { return result; }
    if (!process && projected.length > pageRows) {
      const start = projected.length - pageRows;
      const boundary = value(projected[start], 'key');
      if (!cursorPattern.test(boundary)) { return result; }
      projected.splice(0, start); next = boundary;
    }
    if (!digestPattern.test(result.sourceVersion) && (next || projected.some((r: ArchiveObject) =>
        r['role'] === 'process' || r['truncated'] === true))) {
      result.message = '无法核对分页版本，请刷新后再试'; return result;
    }
    result.page = new ReadingPage(route, { 'id': route.session, 'title': process ? '执行详情' : value(meta, 'title') || '在线对话',
      'syncedAt': synced, 'rows': projected, 'turns': [], 'before': next, 'next': next ? '>' + next : '' } as ArchiveObject);
    if (!process && !route.cursor && wire['separateProse'] === 1 && result.page.rows.length) {
      const end = result.page.rows[result.page.rows.length - 1];
      if (end.turnStatus === 'inProgress' && end.turn && end.turn !== 'history' && end.turn === wire['partialTurn']) {
        result.page.partialTurn = end.turn;
      }
    }
    result.message = ''; return result;
  }
  // A workspace reader can reopen an already validated plain answer.
  // Never share its text with command readers, child readers or storage.
  private reopened: Map<string, string> = new Map();
  private retainAnswer(key: string, text: string): void {
    if (!key || !text || text.length > 1048576) { return; }
    this.reopened.delete(key);
    let length = text.length;
    this.reopened.forEach((value: string) => { length += value.length; });
    for (const oldest of this.reopened.keys()) {
      if (length <= 2097152 && this.reopened.size < 8) { break; }
      length -= this.reopened.get(oldest)!.length; this.reopened.delete(oldest);
    }
    this.reopened.set(key, text);
  }
  private answerScope(session: string, result: ReaderSnapshot, meta: ArchiveObject): string {
    const owner = value(meta, 'draftAccountIdentity');
    if (!this.deltaEnabled || !queueDigest.test(owner) || !queueDigest.test(result.draftGateway) ||
        !result.directory || result.directory !== value(meta, 'cwd') || meta['temporary'] || meta['attachedParent'] ||
        meta['preview'] || meta['loadingHistory'] || !digestPattern.test(result.sourceVersion)) { return ''; }
    const scope = JSON.stringify([this.account.id, this.account.epoch, this.account.revision, result.draftGateway,
      owner, session, result.directory, result.sourceVersion]);
    return scope.length <= 8192 ? scope : '';
  }
  private answerKey(scope: string, row: ReadingRow): string {
    if (!scope || row.role !== 'assistant' || !row.completed || row.phase !== 'final_answer' ||
        row.kind !== 'agentMessage' || !row.turn || row.turn.length > 512 || !row.truncated || !row.text ||
        row.files.length || row.attachments.length || row.attachmentRefs.length) { return ''; }
    return JSON.stringify([scope, row.turn, row.key, row.version]);
  }
  // Keep this separate from the mutable snapshot. The reader can display
  // a bounded suffix while details arrive, but never use it as a proof.
  private previewBody(page: ReadingPage, show: (page: ReadingPage) => void): void {
    const rows: ArchiveObject[] = [];
    let length = 0;
    for (let i = page.rows.length - 1; i >= 0 && rows.length < 10; i--) {
      const row = page.rows[i];
      // A process header can be the newest row. It must not block the
      // preceding public question or reply while another body is fetched.
      if (row.role === 'process' || row.role === 'event') { continue; }
      if (!['assistant', 'user', 'error'].includes(row.role) || row.response || !row.text.trim() ||
          length + row.text.length > 24000) { break; }
      length += row.text.length;
      rows.unshift({ 'key': row.key, 'role': row.role, 'text': row.text, 'truncated': row.truncated, 'order': i } as ArchiveObject);
    }
    if (!rows.length) { return; }
    show(new ReadingPage(new ReadingRoute('recent', page.session), { 'id': page.session, 'title': page.title,
      'syncedAt': page.synced, 'rows': rows, 'turns': [] } as ArchiveObject));
  }
  async recent(session: string, offset: number = 0, preview?: StartupPreview,
    forSend: boolean = false, showBody?: (page: ReadingPage) => void, operation?: GatewayOperation,
    checks?: GatewayReadBatch, prior?: ReaderSnapshot, lookup?: SendLookup): Promise<ReaderSnapshot | null> {
    // A send still authenticates independently. Only use the matching
    // reader's versioned rows as delta hints, never as a writer grant.
    const delta = forSend && !this.side && this.deltaEnabled && prior && !prior.denied &&
      prior.binding === this.binding && prior.verifiedSession === session && prior.listOffset === offset &&
      prior.page?.session === session && prior.originals.length ? prior : null;
    const pending = this.readVerified(new ReadingRoute('recent', session), null, false, offset, delta, preview, -1, forSend, showBody, operation, checks, lookup);
    if (!showBody) { return pending; }
    const result = await pending;
    if (result?.denied || !this.deltaEnabled) { this.reopened.clear(); }
    return result;
  }
  // Return only the CSRF value for this immediate operation. It never enters
  // a snapshot, archive, script or log.
  async uploadAccess(proof: ReaderSnapshot, cookie: string): Promise<string> {
    if (!proof.uploadVersion) { throw new Error('附件授权已变化'); }
    return this.commandAccess(proof, cookie);
  }
  // Only an explicit tap may ask the original local desktop to open this
  // conversation. The acknowledgement is never an editor or send grant.
  async connectDesktop(proof: ReaderSnapshot, visible: () => boolean): Promise<boolean> {
    const actionEpoch = this.actionEpoch;
    const session = proof.verifiedSession;
    if (!visible() || this.side || !this.composeEnabled || proof.sideParent || proof.temporary || proof.denied ||
        !proof.canConnectDesktop || proof.binding !== this.binding || proof.page?.session !== session) { return false; }
    const target = new SessionTarget(session);
    if (!['codex', 'deepseek'].includes(target.provider) || target.host !== 'local') { return false; }
    const fresh = await this.recent(session, proof.listOffset);
    if (actionEpoch !== this.actionEpoch || !visible() || !fresh?.page || fresh.denied || fresh.binding !== proof.binding || fresh.verifiedSession !== session ||
        fresh.draftGateway !== proof.draftGateway || fresh.draftAccount !== proof.draftAccount ||
        fresh.directory !== proof.directory || fresh.sideParent || fresh.temporary) { return false; }
    if (fresh.canCompose) { return fresh.writerScope === proof.writerScope || proof.acceptsDesktop(fresh); }
    if (!proof.sameAttachment(fresh)) { return false; }
    const ticket = this.generation, cookie = DeviceBinding.cookies(this.base), identity = new ReaderSnapshot();
    const current = (): boolean => actionEpoch === this.actionEpoch && visible() && this.selected() && ticket === this.generation &&
      !!cookie && cookie === DeviceBinding.cookies(this.base);
    let csrf = '';
    const enabled = await this.authenticate(cookie, async (path: string): Promise<ArchiveObject> => {
      if (!current()) { throw new Error('会话已切换'); }
      const auth = await this.http.json(this.base, path, cookie) as ArchiveObject;
      csrf = value(auth, 'csrf'); return auth;
    }, identity);
    if (!enabled?.includes(target.entry) || identity.draftGateway !== fresh.draftGateway ||
        !/^[a-zA-Z0-9_-]{32,128}$/.test(csrf) || !await this.bound() || !current()) { return false; }
    if (target.provider === 'deepseek') {
      if (!fresh.webVersion || fresh.webVersion !== proof.webVersion) { return false; }
      const id = util.generateRandomUUID();
      const response = await this.http.json(this.base, target.endpoint('resume'), cookie,
        JSON.stringify({ 'id': id, 'sessionId': target.id, 'webVersion': fresh.webVersion, 'webAccount': fresh.draftAccount }),
        { 'X-CSRF-Token': csrf }) as ArchiveObject;
      return current() && response['id'] === id && response['status'] === 'ready';
    }
    const result = await this.http.json(this.base, '/api/sessions/' + target.id + '/reconnect?host=local',
      cookie, JSON.stringify(fresh.attachEpoch ? { 'activate': true, 'epoch': fresh.attachEpoch } as ArchiveObject : { 'activate': true } as ArchiveObject), { 'X-CSRF-Token': csrf }) as ArchiveObject;
    return current() && result['ok'] === true && result['connected'] === true;
  }
  async commandAccess(proof: ReaderSnapshot, cookie: string, operation?: GatewayOperation,
    checks?: GatewayReadBatch): Promise<string> {
    const actionEpoch = this.actionEpoch;
    const ticket = this.generation, identity = new ReaderSnapshot();
    const current = (): boolean => actionEpoch === this.actionEpoch && this.generation === ticket && this.selected() && DeviceBinding.cookies(this.base) === cookie;
    let csrf = '';
    const enabled = await this.authenticate(cookie, async (path: string): Promise<ArchiveObject> => {
      if (!current()) { throw new Error('已取消'); }
      const auth = await (operation || checks ? this.http.json(this.base, path, cookie, undefined, {}, operation, checks) :
        this.http.json(this.base, path, cookie)) as ArchiveObject;
      csrf = value(auth, 'csrf');
      return auth;
    }, identity);
    const target = new SessionTarget(proof.verifiedSession);
    const editable = this.side ? proof.sideEditable && proof.sideParent === this.side.parent &&
      proof.temporary === this.side.temporary && proof.verifiedSession === this.side.session &&
      proof.parentAccount === this.sideRoot?.draftAccount && proof.binding === this.binding :
      proof.canCompose && !proof.sideParent;
    if (!enabled?.includes(target.entry) || proof.binding !== this.binding || !editable || proof.denied ||
        !identity.draftGateway || identity.draftGateway !== proof.draftGateway ||
        !/^[a-zA-Z0-9_-]{32,128}$/.test(csrf) || !await this.bound() || !current()) { throw new Error('无法核对账号'); }
    return csrf;
  }
  // Queue membership is independent of the project directory. The ledger
  // version and expected account are rechecked by the gateway under its lock.
  async messageQueue(proof: ReaderSnapshot, current: () => boolean, receipt: string = '',
    change: ArchiveObject | null = null): Promise<ArchiveObject> {
    const actionEpoch = this.actionEpoch;
    const session = proof.verifiedSession, cookie = DeviceBinding.cookies(this.base);
    const target = new SessionTarget(session), parent = proof.sideParent ? new SessionTarget(proof.sideParent) : null;
    const path = parent ? parent.sideQueue(target, proof.temporary, proof.queueVersion, receipt, !!change) :
      target.managementPath(receipt);
    const permitted = parent ? this.side?.parent === proof.sideParent && this.side.session === session &&
      this.side.temporary === proof.temporary && proof.sideEditable && this.sideRoot?.draftAccount === proof.parentAccount &&
      queueDigest.test(proof.parentAccount) && (proof.temporary ? proof.draftAccount === 'temporary:' + target.id :
      queueDigest.test(proof.draftAccount)) : !this.side && proof.canCompose && queueDigest.test(proof.draftAccount);
    if (!permitted || proof.denied || !cookie || !current() || proof.binding !== this.binding ||
        proof.page?.session !== session || !queueDigest.test(proof.draftGateway)) { throw new Error('无法核对会话'); }
    const fresh = parent ? await this.sideWriteProof(proof) : await this.recent(session, proof.listOffset);
    const ticket = this.generation;
    const valid = (): boolean => actionEpoch === this.actionEpoch && current() && this.selected() && this.generation === ticket &&
      DeviceBinding.cookies(this.base) === cookie && !proof.denied && this.account.status === 'valid';
    if (!valid() || !fresh || fresh.denied || fresh.page?.session !== session ||
        (parent ? !fresh.sideEditable || fresh.sideParent !== proof.sideParent ||
          fresh.temporary !== proof.temporary || fresh.queueVersion !== proof.queueVersion ||
          fresh.parentAccount !== proof.parentAccount : !fresh.canCompose || !!fresh.sideParent) ||
        fresh.verifiedSession !== session || fresh.draftAccount !== proof.draftAccount ||
        fresh.writerScope !== proof.writerScope || fresh.directory !== proof.directory || fresh.draftGateway !== proof.draftGateway || fresh.binding !== proof.binding) {
      throw new Error('账号或会话已变化');
    }
    let csrf = '';
    if (change) {
      if (receipt || change['expectedAccount'] !== proof.draftAccount || !queueDigest.test(value(change, 'version')) ||
          !['reorder', 'withdraw', 'edit', 'ignore'].includes(value(change, 'action'))) { throw new Error('无效的队列操作'); }
      const identity = new ReaderSnapshot();
      const enabled = await this.authenticate(cookie, async (authPath: string): Promise<ArchiveObject> => {
        if (!valid()) { throw new Error('会话已切换'); }
        const auth = await this.http.json(this.base, authPath, cookie) as ArchiveObject;
        csrf = value(auth, 'csrf'); return auth;
      }, identity);
      if (!enabled?.includes(target.entry) || identity.draftGateway !== proof.draftGateway ||
          !/^[a-zA-Z0-9_-]{32,128}$/.test(csrf)) { throw new Error('授权已变化'); }
    }
    if (!valid() || !await this.bound() || !valid()) { throw new Error('会话已切换'); }
    const body: ArchiveObject | null = parent && change ? { 'action': 'queue-change', 'id': target.id,
      'temporary': proof.temporary, 'version': proof.queueVersion, 'account': proof.draftAccount,
      'parentAccount': proof.parentAccount, 'change': change } : change;
    const wire = await this.http.json(this.base, path, cookie, body ? JSON.stringify(body) : undefined,
      change ? { 'X-CSRF-Token': csrf } : {}) as ArchiveObject;
    if (parent && (wire['host'] !== parent.host || wire['id'] !== target.id || wire['parentId'] !== parent.id ||
        wire['temporary'] !== proof.temporary || wire['parentAccount'] !== proof.parentAccount ||
        wire['version'] !== proof.queueVersion)) { throw new Error('侧聊队列已变化'); }
    const response = parent ? wire['page'] as ArchiveObject : wire;
    if (!valid() || !await this.bound() || !valid() || !response || response['draftAccountIdentity'] !== proof.draftAccount ||
        !queueDigest.test(value(response, 'version'))) { throw new Error('无法确认队列归属'); }
    return response;
  }
  async projectAccess(proof: ReaderSnapshot, transfer: boolean = true): Promise<ProjectAccess> {
    const actionEpoch = this.actionEpoch;
    if (this.side || proof.sideParent) { throw new Error('请从主聊打开项目'); }
    const ticket = this.generation, identity = new ReaderSnapshot(), cookie = DeviceBinding.cookies(this.base);
    const session = proof.verifiedSession, directory = proof.directory, gateway = proof.draftGateway;
    const current = (): boolean => actionEpoch === this.actionEpoch && ticket === this.generation && this.selected() && !!cookie &&
      this.account.status === 'valid' && DeviceBinding.cookies(this.base) === cookie && proof.binding === this.binding &&
      !proof.denied && !!directory && directory === proof.directory && !!gateway && gateway === proof.draftGateway &&
      session === proof.verifiedSession && session === proof.page?.session;
    const valid = async (): Promise<boolean> => current() && await this.bound() && current();
    const get = async (path: string): Promise<ArchiveObject> => {
      if (!current()) { throw new Error('项目已切换'); }
      const result = await this.http.json(this.base, path, cookie) as ArchiveObject;
      if (!current()) { throw new Error('项目已切换'); }
      return result;
    };
    const target = new SessionTarget(session);
    let csrf = '';
    identity.listOffset = proof.listOffset;
    const enabled = await this.authenticate(cookie, async (path: string): Promise<ArchiveObject> => {
      const auth = await get(path);
      csrf = value(auth, 'csrf');
      return auth;
    }, identity);
    if (!enabled?.includes(target.entry) || identity.draftGateway !== gateway || !/^[a-zA-Z0-9_-]{32,128}$/.test(csrf) ||
        !await this.root(target, identity, get) || identity.directory !== directory) { throw new Error('请重新核对项目'); }
    if (!transfer) {
      if (!await valid()) { throw new Error('项目已切换'); }
      return { base: this.base, cookie, csrf, limit: 0, current, valid };
    }
    const policy = await get('/api/file-transfer');
    const limit = policy['clickDownloadMiB'] as number;
    if (!Number.isInteger(limit) || limit < 1 || limit > 1048576 || !await valid()) {
      throw new Error('无法核对传输设置');
    }
    return { base: this.base, cookie, csrf, limit, current, valid };
  }
  async skills(proof: ReaderSnapshot, query: string, offset: number, ids: string[]): Promise<ArchiveObject> {
    const target = new SessionTarget(proof.verifiedSession);
    if (target.provider === 'deepseek' && proof.webVersion) {
      const data = await this.readCatalog(proof, target.endpoint('catalog') + '&section=web-skills', false);
      const all = data['skills'] as ArchiveObject[];
      const matches = all.filter((row: ArchiveObject) => value(row, 'name').toLowerCase().includes(query.toLowerCase()));
      return { 'kind': 'skills', 'total': matches.length, 'offset': offset, 'limit': 20, 'skills': matches.slice(offset, offset + 20),
        'selectedSkills': all.filter((row: ArchiveObject) => row['selectable'] === true && ids.includes(value(row, 'id'))) };
    }
    const path = target.skillPath(query, offset, ids);
    return this.readCatalog(proof, path, false);
  }
  async models(proof: ReaderSnapshot, refresh: boolean): Promise<ArchiveObject> {
    const target = new SessionTarget(proof.verifiedSession);
    return this.readCatalog(proof, target.modelPath(proof.modelVersion, refresh), true);
  }
  private async readCatalog(proof: ReaderSnapshot, path: string, models: boolean): Promise<ArchiveObject> {
    const cookie = DeviceBinding.cookies(this.base);
    const pending = this.recent(proof.verifiedSession, proof.listOffset), ticket = this.generation;
    const current = (): boolean => ticket === this.generation && this.selected() && DeviceBinding.cookies(this.base) === cookie;
    const fresh = await pending;
    if (!current() || !fresh?.page || fresh.denied || !fresh.canCompose ||
        (models ? !proof.modelVersion || fresh.modelVersion !== proof.modelVersion :
          !proof.canSelectSkills || !fresh.canSelectSkills) ||
        fresh.verifiedSession !== proof.verifiedSession || fresh.draftGateway !== proof.draftGateway ||
        fresh.writerScope !== proof.writerScope || fresh.draftAccount !== proof.draftAccount || fresh.directory !== proof.directory) {
      throw new Error('请重新核对目录');
    }
    const data = await this.http.json(this.base, path, cookie) as ArchiveObject;
    if (!await this.bound() || !current()) { throw new Error('目录已失效'); }
    return data;
  }
  private refreshing: Promise<ReaderSnapshot | null> | null = null;
  private refreshSource: ReaderSnapshot | null = null;
  private refreshCookie: string = '';
  private refreshKey: string = '';
  async refresh(prior: ReaderSnapshot): Promise<ReaderSnapshot | null> {
    if (prior.denied || !prior.verifiedSession || prior.page?.session !== prior.verifiedSession) {
      return new ReaderSnapshot().deny();
    }
    const cookie = DeviceBinding.cookies(this.base);
    const key = JSON.stringify([prior.verifiedSession, prior.sourceVersion, prior.listOffset, prior.directory,
      prior.draftAccount, prior.draftGateway, prior.sideParent, prior.parentAccount, prior.temporary, prior.writerScope,
      this.account.revision, this.account.epoch, DeviceBinding.revision]);
    if (this.refreshing && prior === this.refreshSource && prior.binding === this.binding &&
        this.refreshKey === key && this.refreshCookie === cookie && this.selected() && this.account.status === 'valid') {
      return this.refreshing;
    }
    const job = this.read(new ReadingRoute('recent', prior.verifiedSession), null, false, prior.listOffset, prior);
    this.refreshing = job; this.refreshSource = prior; this.refreshCookie = cookie; this.refreshKey = key;
    try { return await job; }
    finally {
      if (this.refreshing === job) {
        this.refreshing = null; this.refreshSource = null; this.refreshCookie = ''; this.refreshKey = '';
      }
    }
  }
  async candidate(session: string, client: string): Promise<boolean> {
    const target = new SessionTarget(session);
    if (target.entry !== client || !this.selected()) { return false; }
    const pending = this.read(new ReadingRoute('recent', session), null, true);
    const generation = this.generation;
    const proof = await pending;
    return this.saveStartupAnchor(session, proof, () => this.generation === generation && this.selected());
  }
  private async saveStartupAnchor(session: string, proof: ReaderSnapshot | null, current: () => boolean): Promise<boolean> {
    if (!current() || !proof?.page || proof.denied || proof.sideParent || proof.temporary ||
        proof.verifiedSession !== session || proof.page.session !== session) { return false; }
    const rows = proof.page.rows;
    const anchor = rows.slice().reverse().find((row) =>
      ['user', 'assistant'].includes(row.role) && !!row.text.trim() && !row.truncated);
    if (!anchor || !cursorPattern.test(anchor.key) || !digestPattern.test(anchor.version)) { return false; }
    return await this.archive.serial(() => this.archive.saveCandidate(this.account, this.base, session, anchor.key,
      anchor.version, current)) === true;
  }
  private collectBranchPoints: boolean = false;
  async branchPoints(key: string, offset: number,
    accepts: ((proof: ReaderSnapshot) => boolean) | null = null): Promise<BranchPoint[]> {
    this.collectBranchPoints = true;
    try {
      const proof = await this.recent(key, offset);
      if (!proof?.page || proof.denied || proof.verifiedSession !== key || proof.page.session !== key ||
          (accepts && !accepts(proof))) {
        throw new Error('无法读取此会话，请刷新后再试');
      }
      return BranchPoint.list(proof.originals, !!proof.webVersion);
    } finally { this.collectBranchPoints = false; }
  }
  private async archivedScope(entry: string, host: string, offset: number, proof: ReaderSnapshot,
    get: (path: string) => Promise<ArchiveObject>): Promise<ArchivedDirectory> {
    const deep = /^(deepseek|deepseek:[a-f0-9]{32})$/.test(entry);
    const codex = entry === 'codex' || /^(codex|wsl):[a-f0-9]{32}$/.test(entry);
    const issue = '无法核对归档来源，请刷新';
    if ((!deep && !codex) || !host || (entry !== 'codex' && host !== (deep ? 'local' : entry))) {
      throw new Error(issue);
    }
    if (entry === 'codex' && host !== 'local') {
      const inventory = await get(listPath(entry, 'local', 0));
      if (!completeCatalog(inventory, true) || !Array.isArray(inventory['remoteHosts']) ||
          /^(wsl|desktop|codex):/.test(host) || !(inventory['remoteHosts'] as string[]).includes(host)) {
        throw new Error(issue);
      }
    }
    // DSH lists both live and archived rows on one authenticated endpoint.
    const data = await get(listPath(entry, host, offset, true));
    if (!completeCatalog(data, codex)) { throw new Error(issue); }
    const result = new ArchivedDirectory(), rows = data['sessions'] as ArchiveObject[], seen = new Set<string>();
    for (const row of rows) {
      const id = row ? value(row, 'id') : '';
      if (!id || seen.has(id)) { throw new Error(issue); }
      seen.add(id);
      if (!ArchivedSession.visible(row, host, codex) || (codex && seen.size > offset + 100)) { continue; }
      const session = JSON.stringify([codex ? 'codex' : entry, host, id]);
      const target = new SessionTarget(session);
      if (target.entry !== entry) { throw new Error(issue); }
      const writable = this.composeEnabled && data['readOnly'] !== true && data['connected'] !== false &&
        ArchivedSession.restorable(row, codex);
      const owner = JSON.stringify([proof.draftGateway, DeviceBinding.revision, this.account.revision, this.account.epoch]);
      result.items.push(new ArchivedSession(session, offset, row, writable, this.binding, owner));
    }
    result.more = codex && rows.length > offset + 100 && offset < 9900;
    return result;
  }
  async archived(entry: string, host: string, offset: number, current: () => boolean): Promise<ArchivedDirectory> {
    const ticket = this.generation, login = DeviceBinding.revision, cookie = DeviceBinding.cookies(this.base);
    const active = (): boolean => !this.side && ticket === this.generation && login === DeviceBinding.revision &&
      !!cookie && DeviceBinding.cookies(this.base) === cookie && this.account.status === 'valid' && this.selected() && current();
    const check = (): void => { if (!active()) { throw new Error('接入已变化'); } };
    const get = async (path: string): Promise<ArchiveObject> => {
      check();
      const data = await this.http.json(this.base, path, cookie) as ArchiveObject;
      check(); return data;
    };
    check();
    const proof = new ReaderSnapshot(), clients = await this.authenticate(cookie, get, proof);
    if (proof.identityRejected) {
      const rejected = new ArchivedDirectory(); rejected.rejected = true; return rejected;
    }
    if (!clients?.includes(entry)) { throw new Error('接入已变化'); }
    const listing = await this.archivedScope(entry, host, offset, proof, get);
    if (!await this.bound() || !active()) { throw new Error('接入已变化'); }
    return listing;
  }
  private menuWriting: boolean = false;
  async sessionAction(action: SessionAction, current: () => boolean): Promise<ArchiveObject> {
    const actionEpoch = this.actionEpoch, login = DeviceBinding.revision;
    const target = new SessionTarget(action.session), cookie = DeviceBinding.cookies(this.base), ticket = this.generation;
    const active = (): boolean => actionEpoch === this.actionEpoch && login === DeviceBinding.revision &&
      ticket === this.generation && current() && this.selected() &&
      this.account.status === 'valid' && !!cookie && cookie === DeviceBinding.cookies(this.base);
    const blocked = '会话或权限已变化，请刷新列表后再试';
    if (this.menuWriting || this.side || !this.composeEnabled || !active() ||
        (!['codex', 'deepseek'].includes(target.provider) && !(action.kind === 'unarchive' && target.deepseek)) ||
        (action.kind === 'delete' && target.host !== 'local' && !target.host.startsWith('codex:'))) { throw new Error(blocked); }
    this.menuWriting = true;
    let sent = false;
    try {
      const proof = new ReaderSnapshot();
      proof.listOffset = action.offset;
      const get = async (path: string): Promise<ArchiveObject> => {
        if (!active()) { throw new Error(blocked); }
        const data = await this.http.json(this.base, path, cookie) as ArchiveObject;
        if (!active()) { throw new Error(blocked); }
        return data;
      };
      let csrf = '';
      const clients = await this.authenticate(cookie, async (path: string): Promise<ArchiveObject> => {
        const auth = await get(path);
        if (auth['online'] !== false) { csrf = value(auth, 'csrf'); }
        return auth;
      }, proof);
      if (!clients?.includes(target.entry) || !/^[a-zA-Z0-9_-]{32,128}$/.test(csrf)) { throw new Error(blocked); }
      if (action.kind === 'unarchive') {
        if (!(action instanceof ArchivedSession) || !action.writable) { throw new Error(blocked); }
        const listing = await this.archivedScope(target.entry, target.host, action.offset, proof, get);
        const member = listing.items.find((item: ArchivedSession) => item.session === action.session);
        if (!member || !action.matches(member) || !await this.bound() || !active()) { throw new Error(blocked); }
        const payload: ArchiveObject = { 'id': util.generateRandomUUID(), 'archived': false };
        if (target.deepseek) { payload['sessionId'] = target.id; }
        sent = true;
        const response = await this.http.json(this.base, target.endpoint('archive'), cookie,
          JSON.stringify(payload), { 'X-CSRF-Token': csrf }) as ArchiveObject;
        if (!active() || response['status'] !== 'confirmed' || response['id'] !== target.id ||
            response['archived'] !== false || (!target.deepseek && response['host'] !== target.host)) {
          throw new Error('unknown');
        }
        return response;
      }
      const catalog = await this.root(target, proof, get);
      const row = (catalog?.['sessions'] as ArchiveObject[])?.find((item: ArchiveObject) => item['id'] === target.id);
      if (target.provider === 'deepseek' && row?.['webProfile'] === true && !catalog?.['readOnly']) {
        const caps = row['capabilities'] as ArchiveObject, kind = action.kind;
        const fork = kind === 'message-action';
        if (kind === 'organization' && caps?.['organization'] === true && !row['readOnly'] && value(row, 'cwd') === action.cwd) {
          const path = target.endpoint(kind), fresh = await get(path);
          const identity = fresh['identity'] as ArchiveObject;
          if (fresh['projectScope'] !== 'native' || identity?.['id'] !== target.id || identity['cwd'] !== action.cwd ||
              !Array.isArray(fresh['projects']) || !await this.bound() || !active()) { throw new Error(blocked); }
          fresh['id'] = target.id;
          if (!action.preview) { return fresh; }
          const change = action.payload(target.id, fresh);
          change['sessionId'] = target.id;
          sent = true;
          const applied = await this.http.json(this.base, path, cookie, JSON.stringify(change),
            { 'X-CSRF-Token': csrf }) as ArchiveObject;
          if (!active() || (applied['identity'] as ArchiveObject)?.['id'] !== target.id ||
              applied['projectId'] !== (action.input || null)) { throw new Error('unknown'); }
          return applied;
        }
        if (!['pin', 'rename', 'archive', 'message-action'].includes(kind) || row['readOnly'] ||
            value(row, 'cwd') !== action.cwd || (kind === 'pin' && row['bridgePinned'] !== action.pinned) ||
            (kind === 'rename' && (caps?.['rename'] !== true || value(row, 'title') !== action.title)) ||
            (kind === 'archive' && caps?.['archive'] !== true) ||
            (fork && (!action.branch?.nativeEnd || caps?.['fork'] !== true)) ||
            ((fork || kind === 'archive') && (row['status'] !== 'idle' || (row['requests'] as ArchiveObject[])?.length))) {
          throw new Error(blocked);
        }
        const body: ArchiveObject = { 'sessionId': target.id };
        if (kind === 'pin') { body['pinned'] = !action.pinned; }
        else {
          body['id'] = util.generateRandomUUID();
          if (fork) { body['messageId'] = action.branch!.nativeEnd; }
          else if (kind === 'archive') { body['archived'] = true; }
          else { body['title'] = action.input.trim(); }
        }
        if (!await this.bound() || !active()) { throw new Error(blocked); }
        sent = true;
        const result = await this.http.json(this.base, target.endpoint(fork ? 'fork' : kind), cookie,
          JSON.stringify(body), { 'X-CSRF-Token': csrf }) as ArchiveObject;
        if (!active()) { throw new Error(blocked); }
        if (fork && result['status'] === 'ready') {
          const child = value(result['result'] as ArchiveObject, 'id');
          if (child && child !== target.id && child.length <= 512) { return { 'id': child }; }
        }
        if (kind === 'pin' && result['id'] === target.id && result['bridgePinned'] === !action.pinned ||
            kind === 'archive' && result['status'] === 'confirmed' && result['id'] === target.id && result['archived'] === true ||
            kind === 'rename' && result['status'] === 'confirmed' && result['title'] === action.input.trim() &&
            (result['identity'] as ArchiveObject)?.['id'] === target.id) { return result; }
        throw new Error('unknown');
      }
      if (target.provider !== 'codex' || !row || catalog?.['readOnly'] === true || !action.allowed(row)) { throw new Error(blocked); }
      const path = '/api/sessions/' + target.id + '/' + action.kind + '?host=' + encodeURIComponent(target.host);
      let fresh: ArchiveObject | null = null;
      if (action.kind === 'delete' || action.kind === 'organization') {
        fresh = await get(path);
        if (fresh['id'] !== target.id || !await this.bound() || !active()) { throw new Error(blocked); }
        if (action.kind === 'delete') {
          if (!deletionMatches(fresh, target.id)) { throw new Error('请先在电脑端核对删除范围和上次操作'); }
        } else if (fresh['host'] !== target.host || fresh['status'] !== 'confirmed' || !Array.isArray(fresh['projects']) ||
            (fresh['identity'] as ArchiveObject)?.['id'] !== target.id) { throw new Error(blocked); }
        if (!action.preview) { return fresh; }
      }
      const body = action.payload(target.id, fresh);
      if (!await this.bound() || !active()) { throw new Error(blocked); }
      sent = true;
      const result = await this.http.json(this.base, path, cookie, JSON.stringify(body), { 'X-CSRF-Token': csrf }) as ArchiveObject;
      if (!active() || !action.accepted(result, target.id, target.host)) { throw new Error(blocked); }
      return result;
    } catch (error) {
      const reason = (error as Error).message;
      if (sent && !/ (400|401|403|404|409)$/.test(reason)) { throw new Error('操作结果待核对，请先查看电脑端。不会自动重试。'); }
      if (reason === blocked || reason.startsWith('请先在电脑端') || reason.startsWith('会话范围')) { throw new Error(reason); }
      throw new Error(sent ? '操作未获确认，请检查权限、运行任务和待处理操作' : '暂时无法核对会话，请检查连接和电脑端状态');
    } finally { this.menuWriting = false; }
  }
  private async root(target: SessionTarget, result: ReaderSnapshot,
    get: (path: string) => Promise<ArchiveObject>, memberOnly: boolean = false): Promise<ArchiveObject | null> {
    if (target.provider === 'codex' && target.host !== 'local' && target.entry === 'codex') {
      const inventory = await get(target.list('local'));
      result.retryRecent = inventory['pending'] === true || inventory['complete'] === false;
      if (result.retryRecent) { return null; }
      if (inventory['complete'] !== true || !Array.isArray(inventory['remoteHosts']) ||
          !(inventory['remoteHosts'] as string[]).includes(target.host)) { return null; }
    }
    // The original offset, host, readiness and uniqueness checks still apply
    // when an older gateway ignores the optional response projection.
    const projection = memberOnly && target.provider === 'codex' ? '&member=' + target.id : '';
    const catalog = await get(target.list(target.host, result.listOffset) + projection);
    const rows = catalog['sessions'] as ArchiveObject[];
    if (!completeCatalog(catalog, target.provider === 'codex')) {
      result.retryRecent = catalog['pending'] === true || catalog['complete'] === false;
      return null;
    }
    const matches = rows.filter((row: ArchiveObject) => row['id'] === target.id);
    if (matches.length !== 1) { result.message = '近期列表中未确认此会话，请检查电脑端状态'; return null; }
    if (!target.allowed(matches[0])) { result.deny(); return null; }
    result.directory = value(matches[0], 'cwd');
    return catalog;
  }
  // File and Git requests have their own cancellation lifetime. Changing a
  // directory must not cancel an older-message read in the adjacent pane.
  projectReader(): OnlineReader {
    const child = new OnlineReader(this.archive, this.account, this.base, this.selected,
      this.deltaEnabled, this.composeEnabled, this.isolatedDrafts);
    child.binding = this.binding; child.side = this.side; child.sideRoot = this.sideRoot;
    child.actions = this.actions; child.sideActions = this.sideActions;
    child.readAuth = this.readAuth; child.readMember = this.readMember;
    child.previews = this.previews; child.readingImages = this.readingImages;
    child.memoryListeners = this.memoryListeners;
    // Notify the owner without sharing any of its cached text with a child.
    child.clearRootAnswers = this.clearRootAnswers || (() => { this.reopened.clear(); });
    return child;
  }
  // Writes additionally require a current parent permission, not just an
  // earlier directory grant. A separate child reader owns this cancellation.
  async sideWriteProof(original: ReaderSnapshot, forSend: boolean = false, operation?: GatewayOperation): Promise<ReaderSnapshot | null> {
    const root = this.sideRoot, thread = this.side;
    if (!root || !thread || !this.permitsSide(root) || original.binding !== this.binding ||
        original.sideParent !== thread.parent || original.verifiedSession !== thread.session ||
        original.temporary !== thread.temporary || !original.sideEditable || original.denied) { return null; }
    const parent = new OnlineReader(this.archive, this.account, this.base, this.selected,
      this.deltaEnabled, this.composeEnabled, this.isolatedDrafts);
    parent.binding = this.binding; parent.actions = this.actions;
    this.checkingParent = parent;
    const ticket = this.generation;
    try {
      const grant = await parent.recent(root.verifiedSession, root.listOffset, undefined, forSend, undefined, operation);
      if (!grant || ticket !== this.generation || !this.permitsSide(grant) ||
          grant.writerScope !== root.writerScope || grant.verifiedSession !== root.verifiedSession || grant.directory !== root.directory ||
          grant.draftAccount !== root.draftAccount || grant.draftGateway !== root.draftGateway) { return null; }
      return await this.recent(original.verifiedSession, original.listOffset, undefined, forSend, undefined, operation);
    } finally { if (this.checkingParent === parent) { this.checkingParent = null; } }
  }
  async sideModels(proof: ReaderSnapshot, refresh: boolean): Promise<ArchiveObject> {
    const cookie = DeviceBinding.cookies(this.base);
    const fresh = await this.sideWriteProof(proof);
    const ticket = this.generation;
    const current = (): boolean => this.selected() && ticket === this.generation && DeviceBinding.cookies(this.base) === cookie;
    if (!fresh?.sideEditable || !current() || fresh.denied || !proof.modelVersion ||
        fresh.modelVersion !== proof.modelVersion || fresh.draftAccount !== proof.draftAccount ||
        fresh.writerScope !== proof.writerScope || fresh.parentAccount !== proof.parentAccount || fresh.draftGateway !== proof.draftGateway ||
        fresh.directory !== proof.directory || fresh.verifiedSession !== proof.verifiedSession ||
        fresh.sideParent !== proof.sideParent || fresh.temporary !== proof.temporary) { throw new Error('请重新核对侧聊'); }
    const parent = new SessionTarget(proof.sideParent), child = new SessionTarget(proof.verifiedSession);
    const path = parent.sideModels(child, proof.temporary, proof.modelVersion, refresh);
    const data = await this.http.json(this.base, path, cookie) as ArchiveObject;
    if (!current() || !await this.bound() || !current() || data['host'] !== child.host || data['id'] !== child.id ||
        data['parentId'] !== parent.id || data['temporary'] !== proof.temporary ||
        data['parentAccount'] !== proof.parentAccount) { throw new Error('侧聊模型目录已失效'); }
    return data;
  }
  private permitsSide(proof: ReaderSnapshot): boolean {
    return !proof.denied && !!proof.sideChats && !proof.sideParent && !!proof.verifiedSession &&
      proof.verifiedSession === proof.page?.session && !!proof.draftGateway && proof.binding === this.binding;
  }
  async sideDirectory(proof: ReaderSnapshot): Promise<SideDirectory | null> {
    this.cancel();
    const ticket = this.generation, result = new SideDirectory(), identity = new ReaderSnapshot();
    const cookie = DeviceBinding.cookies(this.base);
    const current = (): boolean => this.generation === ticket && this.selected() && this.permitsSide(proof) &&
      this.account.status === 'valid' && DeviceBinding.cookies(this.base) === cookie;
    const get = async (path: string): Promise<ArchiveObject> => {
      if (!current()) { throw new Error('侧聊已关闭'); }
      const data = await this.http.json(this.base, path, cookie) as ArchiveObject;
      if (!current()) { throw new Error('侧聊已关闭'); }
      return data;
    };
    try {
      if (this.side || !current()) { result.denied = true; return result; }
      const parent = new SessionTarget(proof.verifiedSession), list = parent.sideList();
      identity.listOffset = proof.listOffset;
      const enabled = await this.authenticate(cookie, get, identity);
      if (!enabled?.includes(parent.entry) || identity.draftGateway !== proof.draftGateway ||
          !await this.root(parent, identity, get) || identity.directory !== proof.directory) {
        result.denied = true; result.identityRejected = identity.identityRejected; return result;
      }
      const directory = await get(list);
      const items = SideThread.list(proof.verifiedSession, directory);
      result.multipleTemporary = directory['multipleTemporary'] === true;
      if (!await this.bound() || !current()) { result.denied = true; return result; }
      result.items = items; result.message = ''; return result;
    } catch (error) {
      if (this.generation !== ticket) { return null; }
      result.identityRejected = current() && (/ 401$/.test((error as Error).message) || GatewayHttp.reason(error as Error) === 'revoked');
      result.denied = result.identityRejected || !current() || / 403$/.test((error as Error).message);
      return result;
    }
  }
  sideReader(proof: ReaderSnapshot, thread: SideThread): OnlineReader {
    if (this.side || !this.permitsSide(proof) || thread.parent !== proof.verifiedSession || thread.archived) {
      throw new Error('侧聊不可用');
    }
    const child = this.projectReader();
    child.side = thread; child.sideRoot = proof; child.sideActions = { revision: 0 };
    return child;
  }
  private async scope(target: SessionTarget, result: ReaderSnapshot,
    get: (path: string) => Promise<ArchiveObject>, memberOnly: boolean = false): Promise<ArchiveObject | null> {
    if (!this.side) { return this.root(target, result, get, memberOnly); }
    const parent = this.sideRoot, thread = this.side;
    if (!parent || !this.permitsSide(parent) || thread.parent !== parent.verifiedSession ||
        thread.session !== JSON.stringify([target.provider, target.host, target.id]) ||
        thread.archived || result.draftGateway !== parent.draftGateway) { result.deny(); return null; }
    const root = new SessionTarget(thread.parent);
    result.listOffset = parent.listOffset;
    const catalog = await this.root(root, result, get);
    if (!catalog) { return null; }
    if (result.directory !== parent.directory) { result.deny(); return null; }
    const directory = await get(root.sideList());
    try {
      if (!SideThread.list(thread.parent, directory).some((item: SideThread) => thread.matches(item))) {
        result.deny(); return null;
      }
    } catch { result.deny(); return null; }
    result.parentAccount = parent.draftAccount;
    result.directory = thread.directory; result.sideParent = thread.parent; result.temporary = thread.temporary;
    return catalog;
  }
  private writerIdentity(directory: string, meta: ArchiveObject, compareDesktop: boolean = false): Promise<string> {
    const scope = JSON.stringify([directory, meta['owner'], meta['provider'], meta['auth'], meta['modelProvider'],
      compareDesktop ? 'desktop' : (meta['access'] as ArchiveObject)?.['runtime'], this.sideRoot?.writerScope]);
    return Digest.sha256(new util.TextEncoder().encodeInto(scope));
  }
  // A new turn changes the conversation stamp. Prove the original row and
  // file against the current authorized projection, even outside the tail.
  private async confirmImage(target: SessionTarget, proof: ReaderSnapshot, row: ReadingRow, file: ReadingFile,
    get: (path: string) => Promise<ArchiveObject>): Promise<boolean> {
    const key = row.key;
    const wire = await get(target.sync('mode=range&start=' + key + '&end=' + key + '&limit=1&indexOnly=1'));
    const meta = wire['meta'] as ArchiveObject, range = wire['range'] as ArchiveObject;
    const index = wire['index'] as ArchiveObject[];
    if (wire['pending'] || wire['reset'] || wire['loadingHistory'] || wire['readable'] === false ||
        wire['temporary'] || wire['attachedParent'] || !meta || !this.allows(target, meta) || meta['loadingHistory'] ||
        value(meta, 'draftAccountIdentity') !== proof.draftAccount || (meta['cwd'] && meta['cwd'] !== proof.directory) ||
        !range || range['complete'] !== true || range['start'] !== key || range['end'] !== key ||
        !Array.isArray(index) || index.length !== 1 || index[0]['key'] !== key || index[0]['version'] !== row.version ||
        index[0]['turnId'] !== row.turn || index[0]['role'] !== (row.bodyRole || row.role) ||
        await this.writerIdentity(proof.directory, meta) !== proof.writerScope) { return false; }
    const updated = readingFileIndex(proof.verifiedSession, wire, file.version, proof.directory)?.get(file.reference);
    return !!updated && file.sameTarget(updated);
  }
  referenceIssue: string = '';
  private referenceStale: boolean = false;
  private sameReferenceScope(proof: ReaderSnapshot, next: ReaderSnapshot | null): boolean {
    return !!next && !next.denied && !proof.denied && next.binding === proof.binding && next.writerScope === proof.writerScope &&
      next.draftGateway === proof.draftGateway && next.draftAccount === proof.draftAccount &&
      next.verifiedSession === proof.verifiedSession && next.directory === proof.directory &&
      next.sideParent === proof.sideParent && next.parentAccount === proof.parentAccount && next.temporary === proof.temporary;
  }
  // Reading history can intentionally freeze the visible window. Recheck a
  // changed stamp once in this independent reader, never move the viewport.
  async currentReference(proof: ReaderSnapshot, row: ReadingRow, file: ReadingFile,
    access: () => ReaderSnapshot | null, thumbnail: boolean = false): Promise<ReferenceContent | null> {
    const retained = file.image && file.version !== proof.sourceVersion &&
      cursorPattern.test(row.key) && digestPattern.test(row.version) && digestPattern.test(proof.sourceVersion) &&
      this.sameReferenceScope(proof, access());
    const first = await this.previewReference(proof, row, file, thumbnail, retained);
    const visible = access();
    if (!visible || !this.sameReferenceScope(proof, visible)) { return null; }
    if (first) { return first; }
    let next: ReaderSnapshot | null = visible;
    let source: ReadingRow | undefined = row;
    if (visible.sourceVersion === proof.sourceVersion) {
      if (!this.referenceStale) { return null; }
      next = await this.refresh(proof);
      if (!next?.page || !this.sameReferenceScope(proof, next) || !this.sameReferenceScope(proof, access())) { return null; }
      source = next.page.rows.find((item: ReadingRow) => item.key === row.key && item.version === row.version &&
        item.turn === row.turn && item.role === row.role && item.text === row.text);
    }
    const updated = source?.file(file.reference);
    if (!source || !updated || !file.sameTarget(updated) || updated.version !== next.sourceVersion) { return null; }
    const second = await this.previewReference(next, source, updated, thumbnail);
    const after = access();
    if (!after || !this.sameReferenceScope(proof, after) ||
        (after.sourceVersion !== visible.sourceVersion && after.sourceVersion !== next.sourceVersion)) { return null; }
    return second;
  }
  async previewReference(proof: ReaderSnapshot, row: ReadingRow, file: ReadingFile, thumbnail: boolean = false,
    retained: boolean = false, download: boolean = false): Promise<ReferenceContent | null> {
    this.cancel();
    this.referenceIssue = '文件引用已失效，请重新打开对话。';
    this.referenceStale = false;
    const session = proof.verifiedSession, version = proof.sourceVersion;
    if (!proof.page || proof.page.session !== session || proof.binding !== this.binding || proof.denied ||
        (download && (retained || thumbnail || file.image || proof.temporary || !proof.writerScope ||
          !proof.draftGateway || !proof.draftAccount || !/^[a-f0-9]{64}$/.test(file.id))) ||
        file.session !== session || !digestPattern.test(file.version) ||
        (retained ? !file.image || !digestPattern.test(version) || !cursorPattern.test(row.key) ||
          !digestPattern.test(row.version) : file.version !== version) ||
        !row.turn || !row.key || !row.version || row.file(file.reference) !== file || !row.text.includes(file.reference) ||
        !!proof.sideParent !== !!this.side || (this.side && (proof.sideParent !== this.side.parent ||
          proof.temporary !== this.side.temporary || session !== this.side.session))) { return null; }
    const target = new SessionTarget(session), ticket = this.generation, cookie = DeviceBinding.cookies(this.base);
    const current = (): boolean => ticket === this.generation && this.selected() && !proof.denied &&
      proof.verifiedSession === session && proof.sourceVersion === version &&
      row.file(file.reference)?.sameTarget(file) === true &&
      DeviceBinding.cookies(this.base) === cookie;
    const reads: GatewayReadBatch = {};
    const get = async (path: string): Promise<ArchiveObject> => {
      if (!current()) { throw new Error('预览已关闭'); }
      const data = await this.http.json(this.base, path, cookie, undefined, {}, undefined, reads) as ArchiveObject;
      if (!current()) { throw new Error('会话已变化'); }
      return data;
    };
    try {
      const artifact = target.artifact(file.id);
      const project = !this.side && proof.directory && file.project && !file.image && /^host-[a-f0-9]{64}$/.test(file.id) ?
        new ProjectRequest('preview', file.project) : null;
      if (!artifact && !project) { return null; }
      const check = new ReaderSnapshot();
      check.listOffset = proof.listOffset;
      this.referenceIssue = '无法核对当前会话的文件权限。';
      const enabled = await this.authenticate(cookie, get, check);
      if (!enabled?.includes(target.entry) || !await this.scope(target, check, get, true) ||
          check.draftGateway !== proof.draftGateway || (check.directory && check.directory !== proof.directory) ||
          (project && check.directory !== proof.directory) || !current()) { return null; }
      const watch = target.sync('mode=watch&waitMs=0');
      const matches = async (): Promise<boolean> => {
        const stamp = value(await get(watch), 'version');
        if (!digestPattern.test(stamp)) { return false; }
        this.referenceStale = stamp !== file.version;
        // An unchanged retained row may predate the current recent page.
        // Prove it and the exact file before *and* after reading any bytes.
        if ((retained || this.referenceStale) && file.image && cursorPattern.test(row.key) && digestPattern.test(row.version)) {
          this.referenceStale = false;
          this.referenceIssue = '无法核对这条消息里的原图，请刷新后重试。';
          return await this.confirmImage(target, proof, row, file, get) && current();
        }
        if (stamp !== file.version) { this.referenceIssue = '对话已更新，请重新打开文件。'; return false; }
        return current();
      };
      if (!await matches()) { return null; }
      this.referenceIssue = file.image || project?.imageType() ? '图片读取失败，请检查连接后重试。' : '文件不可用，或超出预览大小限制。';
      const result = new ReferenceContent();
      if (project && project.imageType()) {
        const picture = await this.projectImage(target, project, cookie, current);
        result.bytes = picture.data; result.mime = picture.mime;
      } else if (project) {
        const data = await get(target.project(project));
        if (!['image', 'text'].includes(value(data, 'kind'))) { return null; }
        result.project = new ProjectView(project, data);
        if (data['kind'] === 'image' && !result.project.imageData) { return null; }
        result.text = result.project.source;
      } else if (file.image) {
        const image = await this.imageBytes(proof, artifact, cookie, true, current, matches, reads, thumbnail);
        if (!image || !current()) { return null; }
        result.bytes = image.data; result.mime = image.mime; result.imageIdentity = image.identity;
        this.referenceIssue = '';
        return result;
      } else {
        const limit = download ? 20 * 1024 * 1024 : 512 * 1024;
        const fields: Record<string, string> = {};
        if (!download) { fields['Range'] = 'bytes=0-' + (limit - 1); }
        let reply = await this.http.request(this.base, artifact, cookie, limit, undefined, undefined, fields);
        if (!download && reply.status === 416 && current()) {
          // An empty document has no satisfiable range. Confirm it with
          // the same bounded read, rather than treating a 416 as empty.
          reply = await this.http.request(this.base, artifact, cookie, limit);
        }
        if (!current() || !await result.artifact(reply, download)) { return null; }
      }
      this.referenceIssue = '无法核对最新文件状态，请重新打开文件。';
      if (!await matches() || !await this.bound() || !current()) { result.artifactBytes?.fill(0); return null; }
      this.referenceIssue = '';
      return result;
    } catch (error) {
      if (file.image && (error as Error).message === '网关响应超过限制') {
        this.referenceIssue = thumbnail ? '点按查看原图' : '图片超过 20 MiB，无法打开。';
      }
      return null;
    } finally { reads.finish?.(); }
  }
  private async imageBytes(proof: ReaderSnapshot, path: string, cookie: string, artifact: boolean,
    current: () => boolean, matches: () => Promise<boolean>, reads: GatewayReadBatch,
    thumbnail: boolean = false): Promise<PreviewBytes | null> {
    const cacheKey = JSON.stringify([this.account.epoch, this.account.revision, proof.draftGateway,
      proof.draftAccount, proof.sideParent, proof.parentAccount, proof.verifiedSession, proof.directory, path]);
    if (proof.temporary) { return this.readImage(proof, path, cookie, artifact, current, matches, cacheKey, reads, thumbnail); }
    const key = cacheKey + ':' + proof.sourceVersion;
    const active = this.readingImages.get(key);
    if (active && active.current()) {
      let shared: PreviewBytes | null = null;
      try { shared = await active.result; }
      catch (error) {
        if (active.current() && (!active.thumbnail || thumbnail || (error as Error).message !== '网关响应超过限制')) { return null; }
      }
      if (!current()) { return null; }
      if (shared && thumbnail && shared.data.length > PicturePreview.thumbnailLimit) {
        this.referenceIssue = '点按查看原图'; return null;
      }
      if (shared && this.previews.get(cacheKey) === shared) {
        // The byte transfer is shared. A reader still owns its own watch,
        // binding, selection and mutable image buffer.
        if (!await matches() || !await this.bound() || !current() ||
            this.previews.get(cacheKey) !== shared) { return null; }
        return { tag: shared.tag, mime: shared.mime, data: shared.data.slice(), identity: shared.identity };
      }
      if (!shared && active.current() && active.thumbnail === thumbnail) { return null; }
      // A cancelled owner cannot strand another reader. A no-store reply
      // belongs to the original caller only and cannot satisfy a second tap.
      if (shared) { return this.readImage(proof, path, cookie, artifact, current, matches, cacheKey, reads, thumbnail); }
      const replacement = this.readingImages.get(key);
      if (replacement && replacement !== active && replacement.current()) {
        return this.imageBytes(proof, path, cookie, artifact, current, matches, reads, thumbnail);
      }
    }
    const transfer: PreviewTransfer = { current: current, thumbnail: thumbnail,
      result: this.readImage(proof, path, cookie, artifact, current, matches, cacheKey, reads, thumbnail) };
    this.readingImages.set(key, transfer);
    try {
      const image = await transfer.result;
      if (!image || !current()) { return null; }
      if (this.previews.get(cacheKey) !== image) { return image; }
      return { tag: image.tag, mime: image.mime, data: image.data.slice(), identity: image.identity };
    } finally {
      if (this.readingImages.get(key) === transfer) { this.readingImages.delete(key); }
    }
  }
  private async savedPreview(key: string, artifact: boolean, current: () => boolean): Promise<PreviewBytes | null> {
    try {
      const row = await this.archive.serial(() => this.archive.readPreview(this.account, this.base, key)) as ArchiveValue[] | null;
      if (!current() || !row || typeof row[0] !== 'string' || typeof row[1] !== 'string' ||
          !['image/png', 'image/jpeg', 'image/webp'].includes(row[1]) || !(row[2] instanceof Uint8Array)) { return null; }
      const digest = await Digest.sha256(row[2]);
      if (!current() || row[0] !== '"' + (artifact ? 'sha256-' : '') + digest + '"') { return null; }
      return { tag: row[0], mime: row[1], data: row[2] };
    } catch { return null; }
  }
  private async removePreview(key: string): Promise<void> {
    if (!key) { return; }
    await this.archive.serial(async () => {
      await this.archive.db.run('DELETE FROM preview_cache WHERE key=?', [key]);
      return null;
    }).catch(() => {});
  }
  private async readImage(proof: ReaderSnapshot, path: string, cookie: string, artifact: boolean,
    current: () => boolean, matches: () => Promise<boolean>, cacheKey: string,
    reads: GatewayReadBatch, thumbnail: boolean): Promise<PreviewBytes | null> {
    const limit = thumbnail ? PicturePreview.thumbnailLimit : PicturePreview.openLimit;
    const cacheBudget = 8 * 1024 * 1024;
    const memory = proof.temporary ? undefined : this.previews.get(cacheKey);
    let diskKey = '';
    if (!proof.temporary && !proof.sideParent && proof.verifiedSession && proof.draftGateway) {
      try {
        diskKey = await Digest.sha256(new util.TextEncoder().encodeInto(JSON.stringify(
          ['image-v1', this.base, this.account.gateway, this.account.identity, cacheKey])));
      } catch { /* An unavailable cache cannot prevent an authorized read. */ }
    }
    const stored = memory || (diskKey && current() ? await this.savedPreview(diskKey, artifact, current) : null);
    if (!current() || (!proof.temporary && this.previews.get(cacheKey) !== memory)) { return null; }
    // Revalidate the actual resource, including access, even when the chat version is unchanged.
    const extra: Record<string, string> = {};
    if (artifact && !proof.temporary) { extra['X-Bridge-Preview'] = thumbnail ? 'thumbnail' : 'revalidate'; }
    if (stored) { extra['If-None-Match'] = stored.tag; }
    const response = await this.http.request(this.base, path, cookie, limit, undefined, undefined, extra,
      undefined, reads);
    if (!current() || (!proof.temporary && this.previews.get(cacheKey) !== memory)) { return null; }
    const header = (name: string): string => {
      const key = Object.keys(response.headers).find((field: string) => field.toLowerCase() === name);
      return key ? String(response.headers[key]) : '';
    };
    const tag = header('etag'), policy = header('cache-control').toLowerCase();
    const allowed = !proof.temporary && (artifact ? /^"sha256-[a-f0-9]{64}"$/.test(tag) : /^"[a-f0-9]{64}"$/.test(tag)) &&
      /(?:^|,)\s*private\s*(?:,|$)/.test(policy) && !policy.includes('no-store');
    let data = response.data, mime = header('content-type').toLowerCase();
    if (response.status === 413 || data.length > limit) {
      this.referenceIssue = thumbnail ? '点按查看原图' : '图片超过 20 MiB，无法打开。'; return null;
    }
    if (response.status === 404) { this.referenceIssue = '图片已移除或当前会话无法访问。'; }
    if (response.status === 401 || response.status === 403) { this.referenceIssue = '当前没有查看此图片的权限。'; }
    if (response.status === 304) {
      if (!allowed || !stored || tag !== stored.tag || data.length || this.previews.get(cacheKey) !== memory) {
        this.previews.delete(cacheKey); await this.removePreview(diskKey); return null;
      }
      if (stored.data.length > limit) { this.referenceIssue = '点按查看原图'; return null; }
      data = stored.data; mime = stored.mime;
    } else {
      if (!proof.temporary && (response.status !== 200 || !allowed)) {
        this.previews.delete(cacheKey); await this.removePreview(diskKey);
      }
      if (response.status !== 200 || !data.length ||
          !['image/png', 'image/jpeg', 'image/webp'].includes(mime)) { return null; }
    }
    if (!await matches() || !await this.bound() || !current()) { return null; }
    const image: PreviewBytes = { tag: tag, mime: mime, data: data };
    if (allowed && data.length <= cacheBudget) {
      image.identity = response.status === 304 && stored?.identity ? stored.identity : new Object();
      if (this.previews.get(cacheKey) !== memory) { return null; }
      if (diskKey && response.status === 200) {
        try {
          const digest = await Digest.sha256(data);
          if (tag === '"' + (artifact ? 'sha256-' : '') + digest + '"' && current()) {
            await this.archive.serial(async () => {
              await this.archive.keepPreview(this.account, this.base, diskKey, tag, mime, data, current);
              return null;
            });
          } else { await this.removePreview(diskKey); }
        } catch { /* Storage pressure must not hide a validated network image. */ }
      } else if (diskKey) {
        await this.archive.serial(async () => {
          if (current()) { await this.archive.touchPreview(diskKey, tag); }
          return null;
        }).catch(() => {});
      }
      if (!current() || this.previews.get(cacheKey) !== memory) { return null; }
      this.previews.delete(cacheKey);
      this.previews.set(cacheKey, image);
      let used = 0;
      this.previews.forEach((entry: PreviewBytes) => { used += entry.data.length; });
      for (const key of this.previews.keys()) {
        if (this.previews.size <= 12 && used <= cacheBudget) { break; }
        used -= this.previews.get(key)!.data.length;
        this.previews.delete(key);
      }
    }
    return image;
  }
  async previewImage(proof: ReaderSnapshot, row: ReadingRow, index: number): Promise<Uint8Array | null> {
    return (await this.historyPicture(proof, row, index, false))?.preview || null;
  }
  async originalImage(proof: ReaderSnapshot, row: ReadingRow, index: number): Promise<OriginalImage | null> {
    return (await this.historyPicture(proof, row, index, true))?.original || null;
  }
  private async historyPicture(proof: ReaderSnapshot, row: ReadingRow, index: number,
    download: boolean): Promise<HistoryPicture | null> {
    this.cancel();
    if (!proof.page || proof.binding !== this.binding || proof.denied || proof.verifiedSession !== proof.page.session ||
        !digestPattern.test(proof.sourceVersion) || !row.turn || !row.key || !row.version ||
        (download && (proof.temporary || !proof.writerScope || !proof.draftGateway || !proof.draftAccount ||
          row.response || !cursorPattern.test(row.key) || !digestPattern.test(row.version))) ||
        !!proof.sideParent !== !!this.side || (this.side && (proof.sideParent !== this.side.parent ||
          proof.temporary !== this.side.temporary || proof.verifiedSession !== this.side.session)) ||
        !Number.isSafeInteger(index) || index < 0 || index >= row.attachmentRefs.length) { return null; }
    const ref = row.attachmentRefs[index], target = new SessionTarget(proof.verifiedSession);
    const path = target.imagePath(ref);
    if (!path || ref['onlineLabel'] !== true || ref['session'] !== proof.verifiedSession) { return null; }
    const ticket = this.generation, cookie = DeviceBinding.cookies(this.base);
    const version = proof.sourceVersion, session = proof.verifiedSession;
    const current = (): boolean => ticket === this.generation && this.selected() && !proof.denied &&
      proof.sourceVersion === version && proof.verifiedSession === session && proof.page?.session === session &&
      row.attachmentRefs[index] === ref && target.imagePath(ref) === path && DeviceBinding.cookies(this.base) === cookie;
    const reads: GatewayReadBatch = {};
    const get = async (query: string): Promise<ArchiveObject> => {
      if (!current()) { throw new Error('图片已关闭'); }
      const response = await this.http.json(this.base, query, cookie, undefined, {}, undefined, reads) as ArchiveObject;
      if (!current()) { throw new Error('会话已变化'); }
      return response;
    };
    try {
      const check = new ReaderSnapshot();
      check.listOffset = proof.listOffset;
      const enabled = await this.authenticate(cookie, get, check);
      if (!enabled?.includes(target.entry) || !await this.scope(target, check, get, true) ||
          check.draftGateway !== proof.draftGateway || (check.directory && check.directory !== proof.directory) ||
          !current()) { return null; }
      const matches = async (): Promise<boolean> => {
        const stamp = await get(target.sync('mode=watch&waitMs=0'));
        return stamp['version'] === version && current();
      };
      if (download) {
        // Never promote cached or inline bytes. Authorize a fresh original
        // against the same session, then check again after the transfer.
        if (!await matches() || !await this.bound() || !current()) { return null; }
        const reply = await this.http.request(this.base, path + '&download=1', cookie, PicturePreview.openLimit,
          undefined, undefined, {}, undefined, reads);
        let accepted = false;
        try {
          const original = await OriginalImage.verify(reply, ref, target.deepseek, current);
          if (!original || !await matches() || !await this.bound() || !current()) { return null; }
          accepted = true;
          return { preview: null, original: original };
        } finally { if (!accepted) { reply.data.fill(0); } }
      }
      const result = await this.imageBytes(proof, path, cookie, false, current, matches, reads);
      return result ? { preview: result.data, original: null } : null;
    } catch { return null; }
    finally { reads.finish?.(); }
  }
  // Project previews use the existing bounded binary route. JSON's 2 MiB
  // envelope cannot safely carry a full-sized base64 image.
  private async projectImage(target: SessionTarget, request: ProjectRequest, cookie: string,
    current: () => boolean): Promise<ProjectImage> {
    const mime = request.imageType();
    if (!mime || !current()) { throw new Error('无效项目图片'); }
    const path = target.projectReceipt(request.path) + '&preview=1';
    const reply = await this.http.request(this.base, path, cookie, PicturePreview.openLimit);
    if (reply.status !== 200 || !current()) { throw new Error('网关请求失败 ' + reply.status); }
    const header = (name: string): string => {
      const key = Object.keys(reply.headers).find((field: string) => field.toLowerCase() === name);
      return key ? String(reply.headers[key]) : '';
    };
    const data = reply.data;
    if (!data.length || data.length > PicturePreview.openLimit || header('content-range') ||
        header('content-length') !== String(data.length) ||
        !['application/octet-stream', mime].includes(header('content-type').toLowerCase()) ||
        header('etag') !== '"sha256-' + await Digest.sha256(data) + '"' || !current()) {
      throw new Error('图片校验失败');
    }
    return new ProjectImage(mime, data);
  }
  async project(proof: ReaderSnapshot, request: ProjectRequest): Promise<ProjectResponse | null> {
    this.cancel();
    const ticket = this.generation, result = new ProjectResponse(), identity = new ReaderSnapshot();
    const cookie = DeviceBinding.cookies(this.base);
    const current = (): boolean => ticket === this.generation && this.selected() && DeviceBinding.cookies(this.base) === cookie;
    const get = async (path: string): Promise<ArchiveObject> => {
      if (!current()) { throw new Error('已取消'); }
      const data = await this.http.json(this.base, path, cookie) as ArchiveObject;
      if (!current()) { throw new Error('已取消'); }
      return data;
    };
    let authenticated = false;
    try {
      if (this.side || proof.sideParent || !current() || proof.denied || !proof.verifiedSession || (proof.page && proof.verifiedSession !== proof.page.session) ||
          this.account.status !== 'valid') { result.denied = true; return result; }
      const target = new SessionTarget(proof.verifiedSession), query = request.copy();
      const path = target.project(query);
      const enabled = await this.authenticate(cookie, get, identity);
      if (!current()) { return null; }
      if (!enabled || !enabled.includes(target.entry)) {
        result.denied = true; result.identityRejected = identity.identityRejected; return result;
      }
      authenticated = true;
      if ((query.action === 'download-info' || query.imageType()) && (proof.binding !== this.binding || !proof.directory ||
          identity.draftGateway !== proof.draftGateway)) { result.denied = true; return result; }
      if (query.action === 'reference' && (!proof.canCompose || !proof.directory ||
          !proof.draftGateway || identity.draftGateway !== proof.draftGateway)) {
        result.denied = true; return result;
      }
      identity.listOffset = proof.listOffset;
      const catalog = await this.root(target, identity, get);
      if (!catalog || (proof.directory && proof.directory !== identity.directory)) {
        result.denied = true; return result;
      }
      if (query.imageType()) {
        const picture = await this.projectImage(target, query, cookie, current);
        if (!await this.bound() || proof.denied) { result.denied = true; return result; }
        if (!current()) { return null; }
        result.image = picture; result.message = ''; return result;
      }
      let data: ArchiveObject;
      let taskView: ProjectView | null = null;
      if (query.action === 'agents') {
        if (!proof.tasks) { result.message = '此会话未提供任务记录'; return result; }
        const codex = target.provider === 'codex';
        const index = new ProjectRequest('agents');
        const list = await get(target.project(index));
        const view = new ProjectView(index, list, target.id, codex);
        if (query.task) {
          if (!view.items.some((row) => row.next?.task === query.task)) {
            result.message = '任务列表已变化，请返回刷新'; return result;
          }
          data = await get(path);
          view.detail(query.task, data, list, codex);
        } else { data = list; }
        taskView = view;
      } else { data = await get(path); }
      if (query.action === 'git-diff') {
        const status = new ProjectRequest('git-status');
        status.offset = query.offset; status.version = query.version;
        const check = await get(target.project(status));
        if (!query.version || check['version'] !== query.version || check['offset'] !== query.offset ||
            !Array.isArray(check['entries']) || !(check['entries'] as ArchiveObject[]).some((item: ArchiveObject) =>
              item['path'] === query.path)) {
          result.message = '仓库已变化，请刷新变更列表'; return result;
        }
      }
      if (!await this.bound()) { result.denied = true; return result; }
      if (!current()) { return null; }
      result.tasks = taskView; result.data = data; result.message = ''; return result;
    } catch (error) {
      if (ticket !== this.generation) { return null; }
      const message = (error as Error).message;
      if (!current()) { result.denied = true; return result; }
      if (GatewayHttp.reason(error as Error) === 'revoked' || / 401$/.test(message) || (!authenticated && / 403$/.test(message))) {
        result.denied = true; result.identityRejected = true;
      } else if (message === '网关响应超过限制' || / 413$/.test(message)) {
        result.message = '图片超过 20 MiB 或电脑端的传输限额。';
      } else if (message === '图片校验失败') {
        result.message = '图片校验失败，请重新读取。';
      } else if (/ 403$/.test(message)) {
        result.message = '无权查看此项目内容';
      } else if (/ (400|404|409)$/.test(message)) {
        result.message = '项目内容已变化或不可用，请返回刷新';
      }
      return result;
    }
  }
  private uniqueLatest(target: SessionTarget, rows: ArchiveObject[]): boolean {
    let best = 0, id = '', tied = false;
    for (const row of rows) {
      if (!row['id'] || row['archived'] || row['readable'] === false ||
          (row['access'] as ArchiveObject)?.['readable'] === false || row['available'] === false) { continue; }
      const raw = Number(row['recency'] || row['updatedAt'] || row['lastUserInputAt'] || 0);
      if (!Number.isFinite(raw)) { return false; }
      const stamp = raw < 1e12 ? raw * 1000 : raw;
      if (stamp > best) { best = stamp; id = value(row, 'id'); tied = false; }
      else if (stamp === best) { tied = true; }
    }
    return best > 0 && !tied && id === target.id;
  }
  async turnPatch(proof: ReaderSnapshot, key: string, version: string, fileIndex: number,
    offset: number): Promise<ArchiveObject | null> {
    const rows = proof.page?.rows;
    const last = rows?.[rows.length - 1];
    const row = rows?.find((entry: ReadingRow) => entry.key === key && entry.version === version);
    if (!last || !row || !row.turn || row.turn !== last.turn || row.role !== 'event' ||
        row.kind !== 'fileChanges' || !row.completed || !Number.isSafeInteger(fileIndex) ||
        fileIndex < 0 || fileIndex >= row.changes.length ||
        !Number.isSafeInteger(offset) || offset < 0 || proof.denied || proof.page?.session !== proof.verifiedSession) { return null; }
    const route = new ReadingRoute('body', proof.verifiedSession, key, version, String(offset));
    const checked = await this.readVerified(route, proof, false, 0, null, undefined, fileIndex);
    return checked?.patch || null;
  }
  async read(route: ReadingRoute, parent: ReaderSnapshot | null = null, startup: boolean = false,
    offset: number = 0, prior: ReaderSnapshot | null = null, preview?: StartupPreview): Promise<ReaderSnapshot | null> {
    return this.readVerified(route, parent, startup, offset, prior, preview);
  }
  // A process can roll out of the live tail as another command arrives.
  // Only a directly selected, versioned Codex command with a complete
  // original scope may keep a read-only cursor across that projection change.
  commandReadAccess(proof: ReaderSnapshot): (() => boolean) | null {
    if (this.side || !this.ownsReading(proof) || !proof.directory || !queueDigest.test(proof.writerScope) ||
        !queueDigest.test(proof.draftGateway) || !queueDigest.test(proof.draftAccount) ||
        !digestPattern.test(proof.sourceVersion) || (proof.attachEpoch && !queueDigest.test(proof.attachEpoch))) { return null; }
    try { if (new SessionTarget(proof.verifiedSession).provider !== 'codex') { return null; } }
    catch { return null; }
    const login = DeviceBinding.revision, cookie = DeviceBinding.cookies(this.base);
    return (): boolean => !!cookie && login === DeviceBinding.revision && DeviceBinding.cookies(this.base) === cookie &&
      this.selected() && this.ownsReading(proof);
  }
  async selectedCommand(route: ReadingRoute, proof: ReaderSnapshot): Promise<ReaderSnapshot | null> {
    if (route.mode !== 'body' || !route.activity || route.bodyKind !== 'commandExecution' ||
        route.bodyRole !== 'activity' || !route.bodyTurn || route.session !== proof.verifiedSession ||
        route.wideChunk || !/^[0-9a-f]{24}-[0-9]+$/.test(route.key) || !this.commandReadAccess(proof)?.()) { return null; }
    return this.readVerified(route, proof, false, 0, null, undefined, -1, false, undefined, undefined,
      undefined, undefined, true);
  }
  // A changing whole-conversation stamp cannot by itself disprove a
  // particular command version. Check current read authority independently,
  // without fetching messages, refreshing the list, or activating anything.
  private async confirmCommand(target: SessionTarget, parent: ReaderSnapshot, result: ReaderSnapshot,
    get: (path: string) => Promise<ArchiveObject>): Promise<boolean> {
    const index = await get(target.sync('mode=recent&limit=1&indexOnly=1'));
    const meta = (index['session'] || index['meta']) as ArchiveObject;
    const actions = meta?.['actions'] as ArchiveObject | undefined;
    if (!this.ownsReading(parent) || index['readable'] === false || index['temporary'] || index['attachedParent'] ||
        (meta && (!this.allows(target, meta) || actions?.['read'] === false))) {
      result.commandInvalid = true; return false;
    }
    if (!meta || index['pending'] || index['reset'] || index['loadingHistory'] || index['scan'] || index['scanReset'] ||
        meta['loadingHistory'] || meta['preview'] || meta['activating'] || !digestPattern.test(value(index, 'sourceVersion'))) { return false; }
    if (value(meta, 'draftAccountIdentity') !== parent.draftAccount || value(meta, 'cwd') !== parent.directory ||
        (parent.attachEpoch ? actions?.['read'] !== true || value(actions, 'epoch') !== parent.attachEpoch :
          meta['actions'] !== undefined || (target.host === 'local' && (meta['access'] as ArchiveObject)?.['source'] === 'desktop')) ||
        await this.writerIdentity(parent.directory, meta) !== parent.writerScope) {
      result.commandInvalid = true; return false;
    }
    return true;
  }
  private async readVerified(route: ReadingRoute, parent: ReaderSnapshot | null, startup: boolean,
    offset: number, prior: ReaderSnapshot | null, preview?: StartupPreview, fileIndex: number = -1, forSend: boolean = false,
    showBody?: (page: ReadingPage) => void, operation?: GatewayOperation,
    checks?: GatewayReadBatch, lookup?: SendLookup, command: boolean = false): Promise<ReaderSnapshot | null> {
    const session = route.session, login = DeviceBinding.revision;
    this.cancel();
    const ticket = this.generation, result = new ReaderSnapshot();
    if (!this.selected() || this.account.status !== 'valid') { return result.deny(); }
    const cookie = DeviceBinding.cookies(this.base);
    const current = (): boolean => ticket === this.generation && login === DeviceBinding.revision &&
      this.selected() && DeviceBinding.cookies(this.base) === cookie;
    const reads: GatewayReadBatch = checks || (prior && !forSend && !lookup ? this.passiveChecks(prior) : {});
    const get = async (path: string, remaining?: number): Promise<ArchiveObject> => {
      if (!current()) { throw new Error('已取消'); }
      const response = (remaining === undefined ?
        await this.http.json(this.base, path, cookie, undefined, {}, operation, reads) :
        await this.http.json(this.base, path, cookie, undefined, {}, operation, reads, remaining)) as ArchiveObject;
      if (!current()) { throw new Error('已取消'); }
      return response;
    };
    try {
      const target = new SessionTarget(session);
      let query = queryFor(route) +
        (fileIndex >= 0 ? '&fileIndex=' + fileIndex : '');
      if ((parent && parent.binding !== this.binding) || (prior && prior.binding !== this.binding)) { return result.deny(); }
      result.binding = this.binding;
      if (parent ? (!parent.page || parent.page.session !== session || !digestPattern.test(parent.sourceVersion)) :
          (route.mode !== 'recent' || !!route.cursor)) { return result; }
      const enabled = await this.authenticate(cookie, get, result);
      if (!enabled || !enabled.includes(target.entry)) { return result.deny(result.identityRejected); }
      result.listOffset = parent ? parent.listOffset : offset;
      if (this.side && (startup || this.side.session !== session ||
          (parent && parent.sideParent !== this.side.parent) || (prior && prior.sideParent !== this.side.parent))) {
        return result.deny();
      }
      if (!this.side && (parent?.sideParent || prior?.sideParent)) { return result.deny(); }
      // Explicit opens, refreshes and sends only need the selected member
      // of this host page. Startup and preview still rank the whole page.
      const memberOnly = !startup && !preview && ((!!parent && (route.mode === 'process' || !!route.rangeStart || command)) ||
        (!parent && route.mode === 'recent' && !route.cursor && (forSend || !!prior || !!showBody)));
      const catalog = await this.scope(target, result, get, memberOnly);
      if (!catalog) { return result; }
      const rows = catalog['sessions'] as ArchiveObject[];
      if (parent && (parent.denied || parent.verifiedSession !== session || parent.draftGateway !== result.draftGateway ||
          (result.directory && parent.directory !== result.directory))) { return result.deny(); }
      let refreshAnchor = false;
      if (startup || preview) {
        // With several hosts the newest local row cannot prove global recency.
        const unique = (target.entry !== 'codex' || (target.host === 'local' && Array.isArray(catalog['remoteHosts']) &&
          !(catalog['remoteHosts'] as string[]).length)) && this.uniqueLatest(target, rows);
        if (startup && !unique) { return result; }
        if (preview && unique && !this.side && !parent && !prior && !offset && current() &&
            catalog['complete'] === true && catalog['connected'] !== false && !catalog['pending']) {
          refreshAnchor = true;
          preview.verified(this.archive, this.account, this.base, session, target.entry, current);
        }
      }
      if (lookup && result.recentDelivery && forSend && !parent && !this.side && target.provider === 'codex' &&
          target.host === 'local' && route.mode === 'recent' && !route.cursor) {
        if (lookup.cookie !== cookie || !childId.test(lookup.id) || !queueDigest.test(lookup.account)) {
          return result.deny();
        }
        lookup.requested = true;
        query += '&deliveryId=' + lookup.id + '&account=' + lookup.account +
          '&gatewayId=' + encodeURIComponent(this.account.gateway);
      }
      const separate = result.proseSupported && target.entry === 'codex' && target.host === 'local' && !forSend &&
        !lookup && (route.mode === 'recent' || route.mode === 'process');
      if (separate) { query += '&prose=1'; }
      let delta = '';
      if (prior) {
        if (prior.verifiedSession !== session || prior.page?.session !== session || prior.denied ||
            (prior.directory && result.directory && prior.directory !== result.directory)) { return result.deny(); }
        for (const row of prior.originals) {
          if (!this.deltaEnabled) { break; }
          const key = value(row, 'key'), version = value(row, 'version');
          if (!cursorPattern.test(key) || !digestPattern.test(version)) { delta = ''; break; }
          delta += '&known=' + key + ':' + version;
        }
      }
      // Ask for one proof only. No plaintext or content hash in the URL.
      let tail: ReadingRow | undefined = undefined;
      let points = 0;
      if (!forSend && delta && prior && prior.bodyWindow === 65536 && prior.page) {
        const rows = prior.page.rows, last = rows[rows.length - 1];
        if (last && last.role === 'assistant' && !last.truncated && !last.files.length && !last.attachments.length &&
            last.text.length >= 4096 && last.text.length <= 2097152 && cursorPattern.test(last.key)) {
          points = last.points();
          if (points > 0 && points <= 1048576) { tail = last; delta += '&tailFrom=' + last.key + ':' + points; }
        }
      }
      let previewText = '', fingerprint = '';
      if (tail && prior) {
        const old = prior.originals.find((item: ArchiveObject) => item['key'] === tail?.key && item['version'] === tail?.version);
        if (old && old['truncated'] === true && value(old, 'text') && tail.text.startsWith(value(old, 'text'))) {
          previewText = value(old, 'text');
          try {
            fingerprint = (await Digest.sha256(new util.TextEncoder().encodeInto(previewText))).slice(0, 24);
            if (digestPattern.test(fingerprint)) { delta += '&heldText=' + fingerprint; }
          } catch { /* The normal preview is still readable. */ }
        }
      }
      let wire: ArchiveObject;
      const started = Date.now();
      let requests = 0;
      // The DSH gateway binds a continuation to the exact initial options,
      // including known versions. Resolve that window before any delta fallback.
      const windows = target.deepseek ? new HistoryScan(started, 0) : null;
      const fetchWindow = (options: string): Promise<ArchiveObject> => {
        if (!windows) { requests++; return get(target.sync(options)); }
        return windows.read(current, (token: string, remaining: number) =>
          get(target.sync(options + (token ? '&scan=' + token : '')), remaining),
          forSend || lookup ? undefined : (ms: number) => this.waitForCatalog(ms));
      };
      const observe = result.continuitySupported && !this.side && !prior && !parent && !forSend &&
        !lookup && route.mode === 'recent' && !route.cursor && target.entry === 'codex' && target.host === 'local';
      try { wire = await fetchWindow(query + delta + (observe ? '&continuity=1' : '')); }
      catch (error) {
        if (command && parent && current() && GatewayHttp.reason(error as Error) === 'sync_cursor_changed') {
          // Only a typed conflict on this body may renew a compacted process
          // index. A single retry uses exactly the same version and cursor.
          if (!await this.confirmCommand(target, parent, result, get)) {
            result.message = '电脑正在更新执行记录，暂时无法核对原命令'; return result;
          }
          if (!await this.bound()) { return result.deny(); }
          wire = await fetchWindow(query);
        } else {
          // A gateway rollback can retire an advertised optional query.
          if (!tail || windows?.advanced || !current() || !/ 400$/.test((error as Error).message)) { throw error as Error; }
          delta = ''; wire = await fetchWindow(query);
        }
      }
      if (windows && wire['readable'] === false) { return result.deny(); }
      if (delta && Array.isArray(wire['rows'])) {
        for (const changed of wire['rows'] as ArchiveObject[]) {
          if (!changed || changed['textRef'] === undefined) { continue; }
          if (!fingerprint || changed['textRef'] !== fingerprint || changed['text'] !== undefined) {
            delta = ''; wire = await fetchWindow(query); break;
          }
          changed['text'] = previewText; changed['textRef'] = '';
        }
      }
      if (prior && delta && (wire['pending'] ? !windows : !recentDelta(wire, prior))) {
        wire = await fetchWindow(query);
      }
      if (!windows && (wire['pending'] || wire['scan'] !== undefined || wire['scanReset'])) {
        wire = await new HistoryScan(started, requests).finish(wire, current, (token: string, remaining: number) =>
          get(target.sync(query + (token ? '&scan=' + token : '')), remaining));
      }
      if (wire['readable'] === false) { return result.deny(); }
      const observedAt = Date.now();
      const checkpoint = value(wire, 'continuity');
      if (observe && /^[a-f0-9]{32}$/.test(checkpoint)) { result.continuity = checkpoint; }
      result.sourceVersion = parent ? parent.sourceVersion : value(wire, 'sourceVersion');
      if (command && !wire['pending'] && (wire['key'] !== route.key || wire['version'] !== route.version ||
          wire['offset'] !== Number(route.cursor) || (wire['turnId'] !== undefined && wire['turnId'] !== route.bodyTurn))) {
        result.commandInvalid = true; result.message = '命令版本已变化，请重新选择'; return result;
      }
      if (parent && !wire['pending']) {
        // A single version probe, never a watch loop or a second subscription.
        const proof = await get(target.sync('mode=watch&waitMs=0'));
        if (proof['version'] !== parent.sourceVersion ||
            (wire['sourceVersion'] && wire['sourceVersion'] !== parent.sourceVersion)) {
          if (!command || !digestPattern.test(value(proof, 'version')) ||
              (wire['sourceVersion'] && wire['sourceVersion'] !== parent.sourceVersion) ||
              wire['reset'] || wire['loadingHistory'] || (wire['attachments'] !== undefined &&
                (!Array.isArray(wire['attachments']) || (wire['attachments'] as ArchiveObject[]).length)) ||
              !await this.confirmCommand(target, parent, result, get)) {
            result.sourceAdvanced = true;
            result.message = command ? '会话已更新，暂时无法核对原命令' : '在线内容已变化，请返回列表重新核对';
            return result;
          }
        }
      }
      if (this.side && (!this.sideRoot || !this.permitsSide(this.sideRoot) ||
          !SideThread.list(this.side.parent, await get(new SessionTarget(this.side.parent).sideList()))
            .some((item: SideThread) => this.side!.matches(item)))) { return result.deny(); }
      if (!await this.bound()) { return result.deny(); }
      if (!current()) { return null; }
      if (route.bridgeGap) {
        const scope = (wire['session'] || wire['meta']) as ArchiveObject;
        if (!parent || this.side || route.mode !== 'recent' || !route.cursor || route.rangeStart || !scope ||
            !parent.draftAccount || !parent.draftGateway || !parent.writerScope || wire['sourceVersion'] !== parent.sourceVersion ||
            wire['gaps'] || wire['pending'] || wire['reset'] || wire['loadingHistory'] || scope['loadingHistory'] ||
            value(scope, 'draftAccountIdentity') !== parent.draftAccount || (scope['cwd'] && scope['cwd'] !== parent.directory) ||
            await this.writerIdentity(parent.directory, scope) !== parent.writerScope) { return result; }
        if (!current()) { return null; }
      }
      if (route.rangeStart) {
        // The range and the enclosing recent read must describe the same
        // projection. A watch stamp alone cannot authenticate an older range.
        const scope = (wire['session'] || wire['meta']) as ArchiveObject;
        if (wire['readable'] === false || wire['temporary'] || wire['attachedParent'] ||
            (scope && !this.allows(target, scope))) { return result.deny(); }
        if (!parent || !scope || wire['pending'] || wire['reset'] || wire['loadingHistory'] || scope['loadingHistory'] ||
            wire['sourceVersion'] !== parent.sourceVersion || !value(wire, 'version')) { return result; }
        if (value(scope, 'draftAccountIdentity') !== parent.draftAccount ||
            (scope['cwd'] && scope['cwd'] !== parent.directory) ||
            await this.writerIdentity(parent.directory, scope) !== parent.writerScope) { return result.deny(); }
        if (!current()) { return null; }
        const range = wire['range'] as ArchiveObject, index = wire['index'] as ArchiveObject[];
        const changed = wire['rows'] as ArchiveObject[], deleted = wire['deleted'] as string[];
        if (!range || range['complete'] !== true || range['start'] !== route.rangeStart || range['end'] !== route.rangeEnd ||
            !Array.isArray(index) || !index.length || index.length > 3 || index[0]['key'] !== route.rangeStart ||
            index[index.length - 1]['key'] !== route.rangeEnd || !Array.isArray(changed) || !Array.isArray(deleted) ||
            index.some((entry: ArchiveObject) => !cursorPattern.test(value(entry, 'key')) || !digestPattern.test(value(entry, 'version'))) ||
            new Set<string>(index.map((entry: ArchiveObject) => value(entry, 'key'))).size !== index.length) { return result; }
        const anchor = index.find((entry: ArchiveObject) => entry['key'] === route.key);
        const rows = changed.filter((row: ArchiveObject) => row['key'] === route.key);
        if (!anchor) {
          if (deleted.length === 1 && deleted[0] === route.key && !rows.length) { result.removedKey = route.key; }
          return result;
        }
        if (deleted.length || rows.length !== 1 || anchor['version'] === route.version) { return result; }
        // Read the revised row through the ordinary body and file validators.
        // Neighbouring rows are boundary evidence only.
        wire['rows'] = rows; wire['index'] = [anchor]; wire['hasMore'] = false; wire['before'] = '';
      }
      if (fileIndex >= 0) {
        const length = readingPoints(value(wire, 'text'));
        const meta = (wire['session'] || wire['meta']) as ArchiveObject;
        if (!parent || parent.denied || wire['pending'] || wire['reset'] || wire['loadingHistory'] || wire['temporary'] ||
            wire['attachedParent'] || wire['readable'] === false || (meta && (!this.allows(target, meta) || meta['loadingHistory'])) ||
            wire['key'] !== route.key || wire['version'] !== route.version || wire['fileIndex'] !== fileIndex ||
            wire['offset'] !== Number(route.cursor) || typeof wire['available'] !== 'boolean' ||
            typeof wire['text'] !== 'string' || length < 0 || length > 16000 || (!wire['available'] && (length || wire['next'] !== null)) ||
            (wire['next'] !== null && (!length || wire['next'] !== Number(route.cursor) + length))) { return result; }
        result.patch = { 'key': route.key, 'version': route.version, 'fileIndex': fileIndex, 'offset': wire['offset'],
          'available': wire['available'], 'text': wire['text'], 'next': wire['next'] };
        return result;
      }
      // An empty recent response is not proof of deletion. Do not wipe an
      // existing timeline while its owner is refreshing the first page.
      if (!this.side && prior?.page?.rows.length && Array.isArray(wire['rows']) && !(wire['rows'] as ArchiveObject[]).length &&
          !pendingQuestions((wire['session'] || wire['meta'] || {}) as ArchiveObject)) {
        const checked = this.page(route, target, wire, result, Date.now());
        if (checked.page) { checked.page = null; checked.message = '消息列表正在更新，请稍后重试'; }
        return checked;
      }
      const snapshot = this.page(route, target, wire, result, parent?.page?.synced || Date.now(), route.wideChunk);
      const meta = (wire['session'] || wire['meta']) as ArchiveObject;
      const answers = new Map<ReadingRow, string>();
      if (!forSend && snapshot.page && !snapshot.denied && (route.mode === 'recent' || route.mode === 'process')) {
        if (showBody && !this.side && !parent && !prior && !startup && meta && wire['bodyWindow'] === 65536 &&
            (!Array.isArray(wire['files']) || !(wire['files'] as ArchiveObject[]).length)) {
          const scope = this.answerScope(session, result, meta);
          for (const row of snapshot.page.rows) {
            const key = this.answerKey(scope, row);
            if (!key) { continue; }
            answers.set(row, key);
            const remembered = this.reopened.get(key);
            if (remembered && remembered.startsWith(row.text)) { row.finishBody(remembered); operation?.mark('textHit'); }
          }
        }
        if (showBody && !this.side && !startup && !parent && !prior && route.mode === 'recent' && !route.cursor &&
            !wire['temporary'] && !wire['attachedParent'] && !wire['pending'] && !wire['reset'] && wire['readable'] !== false &&
            meta && this.allows(target, meta) && !meta['temporary'] && !meta['attachedParent'] && !meta['loadingHistory'] &&
            (!result.directory || !value(meta, 'cwd') || result.directory === value(meta, 'cwd')) &&
            snapshot.page.rows.some((row: ReadingRow) => row.truncated && ['assistant', 'user', 'error'].includes(row.role))) {
          this.previewBody(snapshot.page, showBody);
          if (!current()) { return null; }
        }
        const wide = wire['bodyWindow'] === 65536;
        snapshot.bodyWindow = wide ? 65536 : 0;
        let fetched = false;
        // The initial recent viewport follows the tail. Preserve the actual
        // display order, and keep historical/process navigation sequential.
        const pending = showBody && !parent && !prior && route.mode === 'recent' && !route.cursor ?
          snapshot.page.rows.slice().reverse() : snapshot.page.rows;
        for (const row of pending) {
          if (!['assistant', 'user', 'error'].includes(row.role)) { continue; }
          const previous = prior?.page?.rows.find((old: ReadingRow) => old.key === row.key && old.version === row.version &&
            old.role === row.role && old.turn === row.turn && old.kind === row.kind &&
            old.phase === row.phase && old.response === row.response);
          // Recent carries a fresh manifest, even for conditionally reused
          // bodies. Discard old file grants and bind only that manifest below.
          if (previous && !previous.truncated && (!previous.files.length || Array.isArray(wire['files']))) {
            row.reuseBody(previous);
          }
          if (!row.truncated) { continue; }
          if (previous && previous.bodyChunks.length && previous.phase === row.phase && previous.kind === row.kind &&
              previous.text === row.text && !previous.response && !row.response) {
            row.chunkWidth = previous.chunkWidth; row.bodyLength = previous.bodyLength;
            row.bodyChunks = previous.bodyChunks.slice();
            continue;
          }
          if (previous && previous.resumeOffset > 0 && previous.text.startsWith(row.text)) {
            row.text = previous.text; row.resumeOffset = previous.resumeOffset; row.bodyLength = previous.bodyLength;
          }
          const prefix = wire['bodyPrefix'] as ArchiveObject;
          if (!previous && wide && tail && prefix && prefix['key'] === row.key && tail.key === row.key &&
              tail.turn === row.turn && tail.role === row.role && tail.kind === row.kind && tail.phase === row.phase &&
              !row.attachments.length && tail.text.startsWith(row.text) && prefix['points'] === points &&
              typeof prefix['length'] === 'number' && Number.isSafeInteger(prefix['length']) && Number(prefix['length']) > points &&
              queueDigest.test(value(prefix, 'sha256'))) {
            try {
              const hash = await Digest.sha256(new util.TextEncoder().encodeInto(tail.text));
              if (!current()) { return null; }
              if (hash === prefix['sha256']) {
                row.text = tail.text; row.resumeOffset = points; row.bodyLength = Number(prefix['length']);
              }
            } catch { /* An unavailable digest falls back to the versioned full body. */ }
          }
          if (!row.truncated) { continue; }
          const descriptors: ArchiveObject[] = [];
          let ahead: BodyFetch | null = null;
          const fetchPart = async (path: string): Promise<BodyFetch> => {
            try { return { path: path, data: await get(path) }; }
            catch (e) { return { path: path, error: e as Error }; }
          };
          await completeReadingBody(row, session, true, async (part: ReadingRoute, expected: number): Promise<ReadingPage | null> => {
            fetched = true;
            try {
              const path = target.sync(queryFor(part) + (wide ? '&wide=1' : ''));
              let data: ArchiveObject;
              try {
                let currentPart: BodyFetch;
                const next = Number(part.cursor) + 65536;
                if (ahead && ahead.path === path) {
                  currentPart = ahead;
                  ahead = null;
                } else if (wide && !parent && !this.side && expected > next &&
                    expected <= 1048576 && Number(part.cursor) > 0) {
                  // Only speculate one bounded, version-pinned GET after
                  // the first validated chunk. Join both before cancellation
                  // cleanup. Grants are processed in cursor order below.
                  const following = target.sync(queryFor(part.advance(String(next))) + '&wide=1');
                  const pair = await Promise.all([fetchPart(path), fetchPart(following)]);
                  currentPart = pair[0]; ahead = pair[1];
                  if (ahead.error && / (401|403)$/.test(ahead.error.message)) { throw ahead.error; }
                } else { currentPart = await fetchPart(path); }
                if (currentPart.error) { throw currentPart.error; }
                if (!currentPart.data || !current()) { return null; }
                data = currentPart.data;
              }
              catch (error) {
                // Retry this idempotent chunk only, never an authorization or format failure.
                const message = (error as Error).message;
                if (!current() || !transientBodyFailure(message)) { throw error as Error; }
                try { data = await get(path); }
                catch (retryError) {
                  if (current() && route.mode === 'recent' && transientBodyFailure((retryError as Error).message)) {
                    snapshot.bodyInterrupted = true;
                  }
                  throw retryError as Error;
                }
              }
              if (data['sourceVersion'] && data['sourceVersion'] !== snapshot.sourceVersion) { return null; }
              const chunk = this.page(part, target, data, new ReaderSnapshot(), snapshot.page!.synced, wide);
              if (chunk.denied) { snapshot.deny(); return null; }
              if (Array.isArray(data['files']) && descriptors.length <= 512) {
                descriptors.push(...(data['files'] as ArchiveObject[]).slice(0, 513));
              }
              return chunk.page;
            } catch (error) {
              if (!current() || / (401|403)$/.test((error as Error).message) ||
                  (this.side && / (400|404|410)$/.test((error as Error).message))) { throw error as Error; }
              // A revised or missing body cannot invalidate unrelated messages.
              return null;
            }
          }, route.mode === 'recent' && !parent && row === snapshot.page.rows[snapshot.page.rows.length - 1]);
          if (!current()) { return null; }
          if (snapshot.denied) { return snapshot; }
          // File grants are never carried forward by a text checkpoint.
          if (descriptors.length) { answers.delete(row); }
          if (row.truncated && descriptors.length) { row.resumeOffset = 0; }
          if (!row.truncated && descriptors.length) {
            const single = new ReadingPage(route, { 'id': session, 'rows': [], 'turns': [] } as ArchiveObject);
            single.rows = [row];
            bindReadingFiles(single, { 'files': descriptors }, snapshot.sourceVersion,
              parent?.directory || result.directory || (meta ? value(meta, 'cwd') : ''));
          }
        }
        if (fetched) {
          if (this.side && (!this.sideRoot || !this.permitsSide(this.sideRoot) ||
              !SideThread.list(this.side.parent, await get(new SessionTarget(this.side.parent).sideList()))
                .some((item: SideThread) => this.side!.matches(item)))) { return result.deny(); }
          if (!await this.bound() || !current()) { return result.deny(); }
          // Each body is pinned to the message version. Detail routes also
          // require the original parent snapshot to still be current.
          if (parent && (await get(target.sync('mode=watch&waitMs=0')))['version'] !== parent.sourceVersion) {
            result.page = null; result.message = '在线内容已变化，请返回列表重新核对'; return result;
          }
        }
      }
      if (!command && snapshot.page && !snapshot.denied && Array.isArray(wire['files'])) {
        bindReadingFiles(snapshot.page, wire, snapshot.sourceVersion,
          parent?.directory || result.directory || (meta ? value(meta, 'cwd') : ''));
      }
      if (!snapshot.denied && route.mode === 'recent' && !route.rangeStart && !route.cursor && !wire['pending'] && !wire['reset'] &&
          meta && this.allows(target, meta) && !wire['temporary'] && !wire['attachedParent'] && wire['readable'] !== false) {
        const listed = result.directory, actual = value(meta, 'cwd');
        if (listed && actual && listed !== actual) { return snapshot.deny(); }
        snapshot.directory = actual || listed;
        if (prior && prior.directory !== snapshot.directory) { return snapshot.deny(); }
        if (snapshot.page) {
          if (this.deltaEnabled || this.collectBranchPoints) {
            snapshot.originals = (wire['rows'] as ArchiveObject[]).slice(-snapshot.page.rows.length);
          }
          if (target.provider === 'codex') {
            await markQuestionMirrors(snapshot.page, meta, prior);
            if (!current()) { return null; }
          }
          snapshot.questionCount = pendingQuestions(meta);
          snapshot.liveLabel = activityLabel(meta, snapshot.page);
          snapshot.liveObservedAt = observedAt;
        }
        // Only the comparison digest may accompany an encrypted draft.
        snapshot.writerScope = await this.writerIdentity(snapshot.directory, meta);
        if (!current()) { return null; }
        if (prior?.canCompose || prior?.sideEditable) {
          if (prior.writerScope !== snapshot.writerScope) {
            // A passive record during Desktop reconnection has runtime=null.
            // Compare all other ownership fields against the exact old Desktop
            // digest. The comparison must never be installed as a writer scope.
            const passive = meta['access'] as ArchiveObject, grants = meta['actions'] as ArchiveObject;
            if (!forSend && !lookup && !parent && !this.side && target.entry === 'codex' && target.host === 'local' &&
                meta['connected'] === false && passive?.['source'] === 'desktop' && passive['runtime'] === null &&
                // Legacy access.canSend describes the reconnect capability.
                // Only the current action projection decides what is allowed.
                grants?.['read'] === true && grants['send'] === false && grants['approve'] !== true &&
                grants['stop'] !== true && prior.canCompose && !!prior.draftGateway && !!prior.draftAccount &&
                snapshot.draftGateway === prior.draftGateway && value(meta, 'draftAccountIdentity') === prior.draftAccount &&
                await this.writerIdentity(snapshot.directory, meta, true) === prior.writerScope) {
              if (!current()) { return null; }
              const paused = new ReaderSnapshot();
              paused.validationEvent = 3;
              paused.desktopLink = '电脑端暂未连接，保留当前阅读位置';
              paused.message = paused.desktopLink;
              return paused;
            }
            return snapshot.deny(false, 4);
          }
        }
        snapshot.verifiedSession = session;
        if (this.side) {
          // A child never inherits root editor, approval, task or project grants.
          snapshot.draftAccount = value(meta, 'draftAccountIdentity');
          if ((this.side.temporary && snapshot.draftAccount !== 'temporary:' + target.id) ||
              (prior && prior.draftAccount !== snapshot.draftAccount)) { return snapshot.deny(); }
          const childAccess = meta['access'] as ArchiveObject, features = meta['capabilities'] as ArchiveObject;
          snapshot.sideEditable = this.composeEnabled && !!snapshot.page && !!snapshot.draftGateway && !meta['readOnly'] &&
            !meta['activating'] && !meta['preview'] && meta['connected'] === true && !childAccess?.['readOnly'] &&
            childAccess?.['canSend'] === true && features?.['send'] !== false && (this.side.temporary ||
              /^[a-f0-9]{64}$/.test(snapshot.draftAccount));
          const controls = meta['sideControl'] as ArchiveObject;
          const scoped = snapshot.sideEditable && !meta['loadingHistory'] &&
              Array.isArray(meta['requests']) && controls?.['parentId'] === new SessionTarget(snapshot.sideParent).id &&
              controls['temporary'] === snapshot.temporary && /^[a-f0-9]{64}$/.test(snapshot.parentAccount);
          if (scoped && digestPattern.test(value(controls, 'queueVersion'))) {
            snapshot.queueVersion = value(controls, 'queueVersion');
          }
          if (scoped && !(meta['requests'] as Object[]).length && digestPattern.test(value(controls, 'uploadVersion')) &&
              (meta['status'] === 'idle' || (meta['status'] === 'active' && value(controls, 'turnId') &&
              (meta['liveActivity'] as ArchiveObject)?.['turnId'] === controls['turnId']))) {
            snapshot.uploadVersion = value(controls, 'uploadVersion');
          }
          if (scoped && meta['status'] === 'idle' && !(meta['requests'] as Object[]).length &&
              childAccess['canChangeModel'] === true && digestPattern.test(value(controls, 'modelVersion'))) {
            snapshot.modelVersion = value(controls, 'modelVersion');
            snapshot.model = value(meta, 'model'); snapshot.effort = value(meta, 'effort');
          }
          if (scoped && snapshot.page && meta['status'] === 'active') {
            const turn = value(controls, 'turnId'), rows = snapshot.page.rows, last = rows[rows.length - 1];
            const live = (meta['liveActivity'] as ArchiveObject)?.['turnId'];
            if (turn && last && last.turn === turn && !last.completed && last.role !== 'error' &&
                live === turn && activityLabel(meta, snapshot.page)) {
              snapshot.activeTurn = turn;
              if (childAccess['canInterrupt'] === true && digestPattern.test(value(controls, 'stopVersion'))) {
                snapshot.stopVersion = value(controls, 'stopVersion');
              }
              if (childAccess['canApprove'] === true) {
                snapshot.approvals = liveApprovals({ 'requests': meta['requests'],
                  'approvalVersions': controls['approvalVersions'] } as ArchiveObject)
                  .filter((card: Approval) => !card.plan && !card.asynchronous);
              }
            }
          }
          if (snapshot.sideEditable && Array.isArray(meta['requests']) && !(meta['requests'] as Object[]).length) {
            const modes = features?.['sendModes'] as ArchiveObject;
            if (meta['status'] === 'idle' && modes?.['send'] !== false) { snapshot.sideModes.push('send'); }
            if (meta['status'] === 'active' && snapshot.page && activityLabel(meta, snapshot.page)) {
              snapshot.sideTurn = value(meta['liveActivity'] as ArchiveObject, 'turnId');
              for (const mode of ['queue', 'steer']) {
                if (snapshot.sideTurn && features?.[mode] !== false && modes?.[mode] !== false) { snapshot.sideModes.push(mode); }
              }
            }
          }
          return snapshot;
        }
        const access = meta['access'] as ArchiveObject | null, capabilities = meta['capabilities'] as ArchiveObject | null;
        const actions = meta['actions'] as ArchiveObject | undefined;
        if (meta['actions'] !== undefined && actions?.['read'] !== true) { return snapshot.deny(false, 5); }
        snapshot.attachEpoch = actions ? value(actions, 'epoch') : '';
        if (target.provider === 'codex' && target.host === 'local' && access?.['source'] === 'desktop' &&
            meta['connected'] === false && actions?.['desktopLink'] === 'disconnected') {
          snapshot.desktopLink = '电脑网关尚未连接 Codex，请在电脑端检查接入';
        }
        snapshot.draftAccount = target.deepseek && meta['draftAccountIdentity'] === undefined ?
          value(wire, 'draftAccountIdentity') : value(meta, 'draftAccountIdentity');
        if (prior && ((prior.draftGateway && snapshot.draftGateway && prior.draftGateway !== snapshot.draftGateway) ||
            (prior.draftAccount && snapshot.draftAccount && prior.draftAccount !== snapshot.draftAccount))) {
          return snapshot.deny(false, 6);
        }
        snapshot.canCompose = this.composeEnabled && !target.deepseek && !!snapshot.page && !!snapshot.draftGateway && /^[a-f0-9]{64}$/.test(snapshot.draftAccount) &&
          !meta['readOnly'] && !meta['loadingHistory'] && !meta['activating'] && !meta['preview'] && !access?.['readOnly'] &&
          (target.provider === 'codex' ? meta['connected'] === true && access?.['canSend'] === true :
            capabilities?.['send'] === true && (meta['connected'] === true ||
              ['ready', 'active', 'awaiting'].includes(value(meta, 'connectionState'))));
        snapshot.canConnectDesktop = this.composeEnabled && target.provider === 'codex' && target.host === 'local' &&
          !!snapshot.page && !!snapshot.draftGateway && queueDigest.test(snapshot.draftAccount) && !!snapshot.directory &&
          meta['connected'] === false && !meta['activating'] && !meta['loadingHistory'] && !meta['preview'] &&
          !meta['temporary'] && !meta['attachedParent'] && !meta['archived'] && !meta['readOnly'] &&
          !meta['parentId'] && !meta['attachedParentId'] && !meta['sideChat'] && !meta['notFullyIdle'] &&
          !['awaiting', 'active'].includes(value(meta, 'connectionState')) &&
          ['idle', 'notLoaded'].includes(value(meta, 'status')) &&
          Array.isArray(meta['requests']) && !(meta['requests'] as Object[]).length &&
          ['queued', 'queue'].every((name: string) => meta[name] === undefined ||
            (Array.isArray(meta[name]) && !(meta[name] as Object[]).length)) &&
          access?.['source'] === 'desktop' && access['canReconnect'] === true && !access['readOnly'] &&
          (actions ? actions['attach'] === true && !!snapshot.attachEpoch : access['canSend'] === true);
        snapshot.liveDesktop = !this.side && target.entry === 'codex' && target.host === 'local' &&
          access?.['source'] === 'desktop' && access['runtime'] === 'desktop' && actions?.['read'] === true &&
          !meta['archived'] && !meta['temporary'] && !meta['sideChat'] && !meta['attachedParent'] &&
          !meta['parentId'] && !meta['attachedParentId'] && !meta['connecting'];
        if (!this.side && target.entry === 'codex' && target.host === 'local' && access?.['source'] === 'desktop' &&
            access['runtime'] === null && meta['connected'] === false && actions?.['read'] === true &&
            actions['send'] === false && actions['approve'] !== true && actions['stop'] !== true &&
            !meta['archived'] && !meta['temporary'] && !meta['sideChat'] && !meta['attachedParent'] &&
            !meta['parentId'] && !meta['attachedParentId'] && !meta['preview'] && !meta['loadingHistory'] &&
            queueDigest.test(snapshot.draftAccount) && snapshot.draftGateway && snapshot.directory) {
          snapshot.desktopComparison = await this.writerIdentity(snapshot.directory, meta, true);
          if (!current()) { return null; }
        }
        if (target.provider === 'codex' && (snapshot.canCompose || snapshot.prepareDesktop)) {
          snapshot.modelDisplayProvided = meta['model'] !== undefined || meta['effort'] !== undefined;
          snapshot.permissionDisplayProvided = meta['permissionMode'] !== undefined;
          snapshot.model = value(meta, 'model');
          snapshot.effort = value(meta, 'effort');
          const permission = value(meta, 'permissionMode');
          if (['ask', 'auto-review', 'full-access', 'custom'].includes(permission)) {
            snapshot.displayedPermission = permission;
          }
        }
        if (snapshot.canCompose && target.provider === 'codex') {
          const usage = meta['contextUsage'] as ArchiveObject | null;
          const used = usage?.['usedTokens'], limit = usage?.['contextWindow'];
          if (typeof used === 'number' && Number.isSafeInteger(used) && used >= 0) {
            snapshot.contextSummary = (usage?.['cached'] === true ? '上次记录 · ' : '') + used.toString() +
              (typeof limit === 'number' && Number.isSafeInteger(limit) && limit > 0 ?
                ' / ' + limit.toString() + ' tokens（' + Math.round(100 * used / limit).toString() + '%）' : ' tokens');
          }
          snapshot.sessionSummary = [value(meta, 'model'), value(meta, 'effort'), value(meta, 'collaborationMode'),
            snapshot.directory].filter((part: string) => !!part).join('\n');
          const goal = meta['goal'] as ArchiveObject | null;
          if (goal && typeof goal === 'object') {
            snapshot.goalStatus = value(goal, 'status'); snapshot.goalObjective = value(goal, 'objective');
          }
          if (target.host === 'local' && !meta['attachedParent'] && !meta['temporary'] &&
              digestPattern.test(value(meta, 'composerVersion')) && Array.isArray(meta['requests']) &&
              !(meta['requests'] as Object[]).length) {
            snapshot.composerVersion = value(meta, 'composerVersion');
            snapshot.canCompact = meta['status'] === 'idle' && capabilities?.['compact'] === true;
            snapshot.canGoal = access?.['canUseGoal'] === true && meta['goalRuntimeAvailable'] === true &&
              (!goal || (!!snapshot.goalStatus && !!snapshot.goalObjective));
          }
        }
        snapshot.terminal = !this.isolatedDrafts && snapshot.canCompose && target.provider === 'codex' &&
          (target.host === 'local' || target.host.startsWith('codex:')) && capabilities?.['terminal'] !== false &&
          !!snapshot.directory && !meta['attachedParent'] && !meta['temporary'];
        snapshot.canSelectSkills = snapshot.canCompose && target.provider === 'codex' &&
          access?.['canSelectSkills'] === true && capabilities?.['skills'] !== false;
        snapshot.canPlan = snapshot.canCompose && target.provider === 'codex' &&
          access?.['canUseModes'] === true && capabilities?.['plan'] !== false;
        if (target.provider === 'codex' && snapshot.canCompose && (!actions || actions['approve'] === true) && access?.['canApprove'] === true) {
          snapshot.approvals = liveApprovals(meta);
        }
        if (snapshot.canPlan) { snapshot.workMode = value(meta, 'collaborationMode'); }
        // The desktop's completed proposal is a choice, not a blocking tool request.
        const proposal = snapshot.approvals.length === 1 && !!snapshot.approvals[0].plan && snapshot.canPlan &&
          snapshot.workMode === 'plan' && meta['status'] === 'idle' && /^plan:[a-f0-9]{24}$/.test(snapshot.approvals[0].id);
        if (snapshot.canCompose && Array.isArray(meta['requests']) && (meta['requests'] as Object[]).length === (proposal ? 1 : 0)) {
          const runtime = access ? value(access, 'runtime') : '';
          if (target.provider === 'codex' && target.host === 'local' && !meta['attachedParent'] && !meta['temporary'] &&
              meta['status'] === 'idle' && access?.['canChangePermissions'] === true &&
              (meta['linuxPermissionChecks'] === true || (runtime === 'cli' && meta['cliPermissionChecks'] === true)) &&
              ['desktop', 'cli'].includes(runtime) && ['ask', 'auto-review', 'full-access', 'custom'].includes(value(meta, 'permissionMode'))) {
            snapshot.permissionMode = value(meta, 'permissionMode'); snapshot.permissionRuntime = runtime;
          }
          if (target.provider === 'codex' && (target.host === 'local' || target.host.startsWith('codex:')) &&
              digestPattern.test(value(meta, 'uploadVersion'))) { snapshot.uploadVersion = value(meta, 'uploadVersion'); }
          if (target.provider === 'codex' && access?.['canChangeModel'] === true && meta['status'] === 'idle' &&
              digestPattern.test(value(meta, 'modelVersion'))) {
            snapshot.modelVersion = value(meta, 'modelVersion');
          }
          const modes = capabilities?.['sendModes'] as ArchiveObject | null;
          if (meta['status'] === 'idle' && (!actions || actions['send'] === true) && modes?.['send'] !== false) { snapshot.modes.push('send'); }
          if (meta['status'] === 'active' && snapshot.page && activityLabel(meta, snapshot.page)) {
            snapshot.activeTurn = value(meta['liveActivity'] as ArchiveObject, 'turnId');
            for (const mode of ['queue', 'steer']) {
              if (snapshot.activeTurn && modes?.[mode] !== false && (capabilities?.[mode] === true ||
                  target.provider === 'codex' && capabilities?.[mode] !== false)) { snapshot.modes.push(mode); }
            }
          }
        }
        if (target.provider === 'codex' && snapshot.activeTurn && (!actions || actions['stop'] === true) && access?.['canInterrupt'] === true &&
            digestPattern.test(value(meta, 'stopVersion'))) { snapshot.stopVersion = value(meta, 'stopVersion'); }
        snapshot.sideChats = target.provider === 'codex' && (target.host === 'local' || target.host.startsWith('codex:')) &&
          access?.['canUseSideChat'] === true && capabilities?.['sideChat'] !== false && !!snapshot.draftGateway;
        if (snapshot.sideChats && snapshot.canCompose && digestPattern.test(value(meta, 'sideVersion'))) {
          snapshot.sideVersion = value(meta, 'sideVersion');
        }
        if (target.deepseek) {
          const member = rows.find((row: ArchiveObject) => row['id'] === target.id);
          if (member && this.composeEnabled && !catalog['readOnly'] && catalog['connected'] !== false) {
            snapshot.bindDeepSeek(meta, wire, member, !this.isolatedDrafts);
          }
        }
        snapshot.tasks = target.provider === 'codex' || capabilities?.['tasks'] === true;
      }
      if (lookup?.requested && current() && snapshot.canCompose && !snapshot.denied &&
          snapshot.draftAccount === lookup.account && snapshot.verifiedSession === session) {
        const receipt = wire['delivery'] as ArchiveObject;
        if (receipt && receipt['id'] === lookup.id && receipt['account'] === lookup.account) {
          lookup.receipt = receipt;
        }
      }
      if (answers.size && current() && !snapshot.denied && snapshot.verifiedSession === session && snapshot.page) {
        answers.forEach((key: string, row: ReadingRow) => {
          if (!row.truncated && !row.files.length && !row.attachments.length) { this.retainAnswer(key, row.text); }
        });
      }
      // Reuse this authorized response. Persist only an anchor whose version
      // already exists in the archive, with no extra network read or body copy.
      if (refreshAnchor) { this.saveStartupAnchor(session, snapshot, current).catch(() => false); }
      return snapshot;
    } catch (error) {
      if (ticket !== this.generation || login !== DeviceBinding.revision) { return null; }
      if (!current()) { return result.deny(); }
      const failure = error as Error, message = failure.message, reason = GatewayHttp.reason(failure);
      // authenticate() handles identity-endpoint failures before this catch.
      // Legacy main reads have no scope code, so keep the strict rejection.
      if (reason === 'revoked' || / 401$/.test(message)) { return result.deny(true); }
      if (this.side && / (400|403|404|410)$/.test(message)) { return result.deny(); }
      if (/ 403$/.test(message)) { return result.deny(reason !== 'session_denied'); }
      if (parent && !forSend && !lookup && reason === 'sync_cursor_changed') {
        result.cursorChanged = true; result.message = '此处内容已变化，请重新查看'; return result;
      }
      if (!forSend && !lookup && route.mode === 'recent' && !result.page) {
        result.retryRecent = GatewayHttp.retryRead(failure);
        result.retryBusy = / 429$/.test(message);
      }
      return result;
    } finally { if (!checks) { reads.finish?.(); } }
  }
}
