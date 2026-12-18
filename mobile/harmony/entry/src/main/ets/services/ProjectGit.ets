import { util } from '@kit.ArkTS';
import { GatewayHttp } from './GatewayHttp';
import { ArchiveObject } from './OfflineArchive';
import { OnlineReader, ReaderSnapshot, SessionTarget } from './OnlineReader';
import { ProjectRequest, ProjectView } from './ProjectTools';

function requireGit(condition: boolean): void {
  if (!condition) { throw new Error('仓库已变化或不允许此操作，请刷新后重新核对'); }
}

function count(data: ArchiveObject, key: string): number {
  const value = data[key] as number;
  requireGit(Number.isSafeInteger(value) && value >= 0);
  return value;
}

// Only a checked status page or a branch selected from this project may
// create an intent. An intent survives layout changes, never a second POST.
export class ProjectGit {
  private reader: OnlineReader;
  private proof: ReaderSnapshot;
  private current: () => boolean;
  private http: GatewayHttp = new GatewayHttp(60000);
  private target: SessionTarget;
  private version: string;
  private path: string;
  private offset: number;
  private section: string;
  private branch: string;
  private revision: string;
  private stopped: boolean = false;
  private ready: boolean = false;
  private consumed: boolean = false;
  private original: string = '';
  private sourceCommit: string = '';
  private scope: string = '';
  private merging: boolean = false;
  private staged: number = 0;
  private total: number = 0;
  private seen: Set<string> = new Set();
  private action: string;
  posted: boolean = false;
  title: string = '';
  detail: string = '';
  next: number = 0;

  constructor(reader: OnlineReader, proof: ReaderSnapshot, current: () => boolean, action: string,
    route: ProjectRequest, version: string, branch: string, revision: string) {
    this.reader = reader; this.proof = proof; this.current = current;
    this.target = new SessionTarget(proof.verifiedSession);
    this.action = action; this.version = version; this.branch = branch; this.revision = revision;
    this.path = route.path; this.section = route.section; this.offset = route.offset;
    if (route.action === 'git-diff') {
      requireGit(action === (route.section === 'staged' ? 'unstage' : 'stage') &&
        !!route.path && version === route.version && !branch && !revision);
      route.parameters();
    } else if (route.action === 'git-status') {
      requireGit(['stage-all', 'unstage-all', 'commit', 'abort-merge'].includes(action) && !branch && !revision);
    } else {
      requireGit(route.action === 'git-branches' && !version && (action === 'create-branch' ? !branch && !revision :
        ['switch-branch', 'merge'].includes(action) && !!branch && /^(?:[a-f0-9]{40}|[a-f0-9]{64})$/.test(revision)));
      return;
    }
    requireGit(/^[a-f0-9]{64}$/.test(version));
  }

  cancel(): void { this.stopped = true; this.reader.cancel(); this.http.cancel(); }
  private check(): void {
    requireGit(!this.stopped && this.current() && !this.proof.denied &&
      this.proof.verifiedSession === this.proof.page?.session && !!this.proof.directory && !!this.proof.draftGateway);
  }
  private async read(request: ProjectRequest): Promise<ArchiveObject> {
    this.check();
    const result = await this.reader.project(this.proof, request);
    this.check();
    if (!result?.data || result.denied) { throw new Error('无法确认当前仓库'); }
    new ProjectView(request, result.data);
    return result.data;
  }

  private async inspect(): Promise<void> {
    const request = new ProjectRequest('git-status');
    request.version = this.version; request.offset = this.offset;
    const state = await this.read(request);
    const counts = state['counts'] as ArchiveObject;
    const version = state['version'] as string, scope = state['scope'] as string;
    const original = state['branch'] as string, commit = state['commit'] as string;
    requireGit(state['available'] === true && state['section'] === 'all' && !!counts &&
      !!original && !!scope && !!commit && (!this.version || version === this.version) &&
      (state['operation'] === null || state['operation'] === 'merge'));
    const total = count(counts, 'total'), staged = count(counts, 'staged'), conflicts = count(counts, 'conflict');
    const pending = count(counts, 'unstaged') + count(counts, 'untracked');
    const merging = state['operation'] === 'merge';
    requireGit(state['total'] === total && staged <= total && conflicts <= total && pending <= total);
    if (this.ready) {
      requireGit(this.original === original && this.scope === scope && this.sourceCommit === commit &&
        this.staged === staged && this.total === total && this.merging === merging);
    }
    this.version = version; this.original = original; this.scope = scope; this.sourceCommit = commit;
    this.staged = staged; this.total = total; this.merging = merging;
    const root = scope === '.';
    const subject = original === '(detached)' ? '分离 HEAD ' + commit.slice(0, 12) : original;
    if (this.action === 'stage' || this.action === 'unstage') {
      const entries = (state['entries'] as ArchiveObject[]).filter((item: ArchiveObject) => item['path'] === this.path);
      requireGit(entries.length === 1 && entries[0]['submodule'] === false);
      const entry = entries[0];
      requireGit(this.section === 'conflict' ? entry['conflict'] === true :
        this.section === 'untracked' ? entry['untracked'] === true : !entry['conflict'] && !entry['untracked'] &&
          entry[this.section === 'staged' ? 'index' : 'worktree'] !== '.');
      this.title = this.action === 'stage' ? '暂存文件' : '取消暂存';
      this.detail = subject + '\n' + this.path + (entry['oldPath'] ? '\n原路径 ' + String(entry['oldPath']) : '') +
        (this.section === 'conflict' ? '\n暂存会将此冲突标为已解决，请先核对文件内容。' : '');
    } else if (this.action === 'stage-all' || this.action === 'unstage-all') {
      const add = this.action === 'stage-all';
      requireGit(add ? pending + conflicts > 0 : staged > 0);
      this.title = add ? '全部暂存' : '全部取消暂存';
      this.detail = subject + '\n当前项目共 ' + total + ' 项变更，操作范围包括其他页面。' +
        (add ? '将暂存未跟踪文件和所有工作区改动。' : '保留工作区文件。') +
        (add && conflicts ? '\n其中 ' + conflicts + ' 项冲突将标为已解决。' : '');
    } else if (this.action === 'commit') {
      requireGit(root && original !== '(detached)' && !conflicts && (staged > 0 || merging));
      this.title = merging ? '完成合并' : '提交到本地分支';
      this.detail = subject + '\n提交全部 ' + staged + ' 项暂存内容，保留未暂存的改动。';
    } else if (this.action === 'abort-merge') {
      requireGit(root && merging);
      this.title = '中止合并';
      this.detail = subject + '\n将尝试恢复合并前的工作区。解决冲突时做出的改动可能丢失。';
    } else {
      requireGit(root && !merging && total === 0);
      if (this.action === 'create-branch') {
        this.title = '创建并切换分支'; this.detail = '从 ' + subject + ' 创建本地分支。';
      } else {
        const branches = await this.read(new ProjectRequest('git-branches'));
        const matches = (branches['branches'] as ArchiveObject[]).filter((row: ArchiveObject) => row['name'] === this.branch);
        requireGit(matches.length === 1 && matches[0]['id'] === this.revision &&
          matches[0]['current'] === false && this.branch !== original);
        const merge = this.action === 'merge';
        this.title = merge ? '合并到当前分支' : '切换分支';
        this.detail = (merge ? '将 ' + this.branch + ' 合并到 ' + subject + '，可能产生提交或冲突。' :
          '从 ' + subject + ' 切换到 ' + this.branch + '，工作区文件会随之更新。') + '\n目标提交 ' + this.revision;
      }
    }
  }
  async prepare(): Promise<string[]> {
    requireGit(!this.ready && !this.consumed);
    await this.inspect(); this.check(); this.ready = true;
    if (this.action === 'commit') { return this.more(); }
    this.next = -1; return [];
  }
  async more(): Promise<string[]> {
    requireGit(this.ready && !this.consumed && this.action === 'commit' && this.next >= 0);
    const request = new ProjectRequest('git-status');
    request.version = this.version; request.offset = this.next; request.section = 'staged';
    const page = await this.read(request);
    requireGit(page['section'] === 'staged' && page['total'] === this.staged &&
      page['branch'] === this.original && page['scope'] === '.' && this.next === request.offset);
    const paths: string[] = [];
    for (const row of page['entries'] as ArchiveObject[]) {
      const path = row['path'] as string;
      requireGit(!!path && !this.seen.has(path) && !row['untracked'] && !row['conflict'] && row['index'] !== '.');
      this.seen.add(path); paths.push(path);
    }
    this.next = page['nextOffset'] === null ? -1 : page['nextOffset'] as number;
    requireGit(this.seen.size === (this.next < 0 ? this.staged : this.next));
    return paths;
  }
  inputError(input: string): string {
    if (this.action === 'commit' && (!input.trim() || input.includes('\0') ||
        new util.TextEncoder().encodeInto(input).length > 16000)) { return '请填写提交说明，最多 16000 字节'; }
    if (this.action === 'create-branch' && (!input || input.length > 200 || input === '@' ||
        /^-|[\s~^:?*\[\u0000-\u001f\u007f\\]|\.\.|@\{|[.\/]$/.test(input) ||
        input.split('/').some((part: string) => !part || part.startsWith('.') || part.endsWith('.lock')))) {
      return '请填写有效的本地分支名称，最多 200 个字符';
    }
    return '';
  }
  async execute(input: string): Promise<string> {
    this.check();
    requireGit(this.ready && !this.consumed && this.next === -1);
    requireGit(!this.inputError(input));
    this.consumed = true;
    const body: ArchiveObject = { 'action': this.action, 'version': this.version, 'limit': 200 };
    if (this.action === 'commit') {
      body['message'] = input;
    } else if (this.action === 'create-branch') {
      body['branch'] = input;
    } else {
      requireGit(!input);
      if (this.branch) { body['branch'] = this.branch; body['branchRevision'] = this.revision; }
      if (this.path) { body['path'] = this.path; }
    }
    await this.inspect(); this.check();
    const access = await this.reader.projectAccess(this.proof, false);
    this.check();
    requireGit(access.current());
    this.posted = true;
    const response = await this.http.request(access.base, this.target.gitAction(), access.cookie, 2097152,
      undefined, JSON.stringify(body), { 'X-CSRF-Token': access.csrf });
    this.check();
    requireGit(response.status === 200 && await access.valid());
    this.check();
    const receipt = JSON.parse(util.TextDecoder.create('utf-8', { ignoreBOM: true }).decodeToString(response.data)) as ArchiveObject;
    const state = receipt['state'] as ArchiveObject;
    requireGit(state?.['available'] === true && state['scope'] === this.scope && /^[a-f0-9]{64}$/.test(String(state['version'])));
    const result = receipt['outcome'];
    if (this.action === 'merge') { requireGit(state['branch'] === this.original); }
    if (this.action === 'merge' && state['operation'] === 'merge' && (result === 'conflict' || result === 'merge-pending')) {
      return '合并尚未完成，请检查冲突和暂存内容';
    }
    const expected = this.action === 'create-branch' ? input : this.action === 'switch-branch' ? this.branch : this.original;
    requireGit(result === 'success' && state['branch'] === expected &&
      (this.action !== 'switch-branch' || state['commit'] === this.revision));
    return this.title + '已完成';
  }
}
