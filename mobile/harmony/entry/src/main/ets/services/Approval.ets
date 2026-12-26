import { Sketch } from './Sketch';
import { ArchiveObject } from './OfflineArchive';

function approvalField(row: ArchiveObject, key: string): string {
  return typeof row[key] === 'string' ? row[key] as string : '';
}

export class ApprovalOption {
  label: string;
  description: string;
  constructor(row: ArchiveObject) {
    this.label = approvalField(row, 'label');
    this.description = approvalField(row, 'description');
    if (!this.label.trim()) { throw new Error('无效选项'); }
  }
}

export class ApprovalQuestion {
  id: string;
  title: string;
  multiple: boolean;
  custom: boolean;
  options: ApprovalOption[] = [];
  choices: string[] = [];
  text: string = '';
  constructor(row: ArchiveObject) {
    this.id = approvalField(row, 'id');
    this.title = approvalField(row, 'question') || approvalField(row, 'header');
    if (!this.id.trim() || this.id === '__proto__' || /[\u0000-\u001f\u007f]/.test(this.id) ||
        !this.title.trim() || row['isSecret'] || row['secret'] || row['canSkip'] || row['readOnly']) { throw new Error('请在原会话回答'); }
    this.multiple = row['multiSelect'] === true;
    const options = (row['options'] ?? []) as ArchiveObject[];
    if (!Array.isArray(options) || options.length > 100) { throw new Error('请在工作台查看完整选项'); }
    this.options = options.map((option: ArchiveObject) => new ApprovalOption(option));
    if (new Set(this.options.map((option: ApprovalOption) => option.label)).size !== this.options.length) {
      throw new Error('选项重复');
    }
    this.custom = row['allowCustom'] !== false;
    if (!this.custom && !options.length) { throw new Error('请在原会话处理'); }
  }
  toggle(label: string): void {
    if (!this.options.some((option: ApprovalOption) => option.label === label)) { return; }
    if (this.choices.includes(label)) { this.choices = this.choices.filter((item: string) => item !== label); }
    else if (this.multiple) { this.choices = this.choices.concat([label]); }
    else { this.choices = [label]; this.text = ''; }
  }
  edit(text: string): void {
    if (!this.custom) { return; }
    this.text = text;
    if (!this.multiple && text.trim()) { this.choices = []; }
  }
  answer(): string[] {
    const values = this.choices.slice();
    if (this.custom && this.text.trim() && !values.includes(this.text.trim())) { values.push(this.text.trim()); }
    if (!values.length || values.some((item: string) => item.length > 20000)) {
      throw new Error('请回答所有问题，每项最多 20000 字符');
    }
    return values;
  }
}

export class ApprovalDetail {
  label: string;
  text: string;
  paths: string[] = [];
  constructor(label: string, raw: Object, files: boolean = false) {
    this.label = label;
    this.text = typeof raw === 'string' ? raw : JSON.stringify(raw, null, 2);
    // Never flatten structured changes or obscure file boundaries in ambiguous names.
    if (files && Array.isArray(raw) && raw.length > 0 && raw.length <= 100) {
      const paths = raw as string[];
      if (paths.every((path: string) => typeof path === 'string' && !!path && path === path.trim() &&
          !/[\u0000-\u001f\u007f-\u009f\u2028-\u202e\u2066-\u2069]/.test(path))) {
        this.paths = paths.slice();
      }
    }
  }
}

export class Approval {
  id: string;
  version: string;
  title: string = '';
  details: ApprovalDetail[] = [];
  questions: ApprovalQuestion[] = [];
  decisions: string[] = [];
  plan: string = '';
  planTurn: string = '';
  requestTurn: string = '';
  feedback: string = '';
  sketch: string = '';
  annotateLast: boolean = false;
  expires: number = 0;
  png: ArrayBuffer | null = null;
  submission: string = '';
  uploading: boolean = false;
  sketchDraft: Sketch | null = null;
  clearSketch(): void {
    this.sketchDraft = null; this.png = null; this.submission = ''; this.uploading = false;
  }
  sameSketch(other: Approval): boolean {
    return this.id === other.id && this.version === other.version && this.scope === other.scope &&
      !!this.sketch && this.sketch === other.sketch && this.expires === other.expires &&
      this.expires * 1000 > Date.now();
  }
  asynchronous: boolean = false;
  scope: string = '';
  constructor(request: ArchiveObject, proof: ArchiveObject) {
    this.id = approvalField(proof, 'id'); this.version = approvalField(proof, 'version');
    const params = request['params'] as ArchiveObject, method = approvalField(request, 'method');
    if (!this.id.trim() || this.id.length > 512 || /[\u0000-\u001f\u007f]/.test(this.id) || String(request['id']) !== this.id || request['supported'] !== true ||
        !/^[0-9a-f]{24}$/.test(this.version) || !params || JSON.stringify(params).length > 100000) {
      throw new Error('审批需要重新核对');
    }
    this.requestTurn = approvalField(params, 'turnId');
    if (method === 'item/plan/requestImplementation') {
      this.title = '计划已就绪';
      this.plan = approvalField(params, 'planContent');
      this.planTurn = this.requestTurn;
      if (!this.plan.trim()) { throw new Error('请在工作台核对计划'); }
      return;
    }
    this.asynchronous = method === 'bridge/requestUserInputAsync';
    if (this.asynchronous || method === 'item/tool/requestUserInput' || method === 'tool/requestUserInput') {
      this.scope = approvalField(proof, 'scope');
      if (this.asynchronous && !/^[0-9a-f]{24}$/.test(this.scope)) { throw new Error('请在工作台核对问题'); }
      this.title = '回答问题';
      const rows = params['questions'] as ArchiveObject[];
      if (!Array.isArray(rows) || !rows.length || rows.length > 32) { throw new Error('请在工作台查看完整问题'); }
      if (rows.length === 1 && proof['imageMessage'] === true && proof['directImageResult'] === false &&
          /^[a-f0-9-]{36}$/.test(approvalField(proof,'sketch')) && Number(proof['expires']) * 1000 > Date.now()) {
        this.annotateLast = proof['baseImage'] === 'last-user-image';
        this.sketch = approvalField(proof,'sketch'); this.title = '草图请求'; this.expires = Number(proof['expires']);
      }
      this.questions = rows.map((row: ArchiveObject) => new ApprovalQuestion(row));
      if (proof['sketchRequest'] === true && !this.sketch && this.questions.length === 1) {
        this.title = proof['expires'] ? '草图请求已过期，可用文字回答' : '当前模型未确认读图能力，可用文字回答';
        this.questions[0].options = this.questions[0].options.filter((o: ApprovalOption) => o.label === '暂不提供');
        this.questions[0].title = this.title + '\n' + this.questions[0].title;
      }
      if (new Set(this.questions.map((q: ApprovalQuestion) => q.id)).size !== rows.length) { throw new Error('问题重复'); }
      return;
    }
    if (method === 'dsh/approval') {
      this.title = '允许本次操作？';
      const tool = approvalField(params, 'tool'), reason = approvalField(params, 'reason');
      if (!tool || !reason) { throw new Error('请在电脑端核对操作范围'); }
      this.details.push(new ApprovalDetail('工具', tool, false), new ApprovalDetail('原因', reason, false));
      this.decisions = ['accept', 'decline']; return;
    }
    if (method === 'item/commandExecution/requestApproval') { this.title = '允许运行此命令？'; }
    else if (method === 'item/fileChange/requestApproval') { this.title = '允许修改文件？'; }
    else if (method === 'item/permissions/requestApproval') { this.title = '允许本轮使用这些权限？'; }
    else { throw new Error('请在原会话核对'); }
    const keys = ['reason', 'command', 'cwd', 'networkApprovalContext', 'grantRoot', 'changes', 'permissions'];
    const labels = ['原因', '命令', '工作目录', '网络访问', '授权目录', '文件变更', '本轮权限'];
    keys.forEach((key: string, index: number) => {
      const raw = params[key];
      if (raw !== undefined && raw !== null && raw !== '') { this.details.push(new ApprovalDetail(labels[index], raw, key === 'changes')); }
    });
    const allowed = (proof['decisions'] ?? params['availableDecisions']) as string[] | null;
    const supported = method === 'item/permissions/requestApproval' ? ['accept', 'decline'] : ['accept', 'decline', 'cancel'];
    this.decisions = supported.filter((item: string) => !allowed || Array.isArray(allowed) && allowed.includes(item));
    if (!this.details.length || !this.decisions.length || method === 'item/commandExecution/requestApproval' &&
        !params['command'] && !params['networkApprovalContext'] ||
        method === 'item/permissions/requestApproval' && !params['permissions'] ||
        method === 'item/fileChange/requestApproval' && !(Array.isArray(params['changes']) && (params['changes'] as Object[]).length) && !params['grantRoot']) {
      throw new Error('请在工作台核对完整范围');
    }
  }
  restoreAfterSkip(prior: Approval, removed: string): void {
    if (!this.asynchronous || !prior.asynchronous || this.scope !== prior.scope || this.id !== prior.id) { return; }
    const retained = prior.questions.filter((q: ApprovalQuestion) => q.id !== removed);
    if (retained.length !== this.questions.length || retained.some((q: ApprovalQuestion, i: number) => {
      const row = this.questions[i];
      return row.id !== q.id || row.title !== q.title || row.custom !== q.custom || row.multiple !== q.multiple ||
        JSON.stringify(row.options) !== JSON.stringify(q.options);
    })) { return; }
    this.questions = retained;
  }
  reply(decision: string, editedPlan: string | null = null): ArchiveObject {
    if (this.plan) {
      if (decision === 'implement' && !this.feedback.trim()) {
        if (editedPlan === null || editedPlan === this.plan) { return { 'action': 'implement' }; }
        if (!editedPlan.trim() || editedPlan.length > 99000) { throw new Error('请核对计划正文'); }
        return { 'action': 'implement', 'planContent': editedPlan };
      }
      if (decision === 'revise' && this.feedback.trim() && this.feedback.length <= 20000) {
        return { 'action': 'revise', 'text': this.feedback };
      }
      throw new Error('请核对修改意见，最多 20000 字符');
    }
    if (this.questions.length && decision === 'answer') {
      const answers: ArchiveObject = {};
      this.questions.forEach((q: ApprovalQuestion) => { answers[q.id] = q.answer(); });
      if (Object.keys(answers).length !== this.questions.length) { throw new Error('请在工作台处理此问题'); }
      return { 'answers': answers };
    }
    if (!this.decisions.includes(decision)) { throw new Error('该请求不支持此操作'); }
    return { 'decision': decision };
  }
}

export function liveApprovals(meta: ArchiveObject): Approval[] {
  const requests = meta['requests'] as ArchiveObject[], versions = meta['approvalVersions'] as ArchiveObject[];
  const cards: Approval[] = [];
  if (!Array.isArray(requests) || !Array.isArray(versions) || !requests.length) { return cards; }
  const byId = new Map<string, ArchiveObject>();
  const duplicates = new Set<string>();
  for (const request of requests) {
    if (!request) { continue; }
    const id = String(request['id']);
    if (byId.has(id)) { duplicates.add(id); }
    byId.set(id, request);
  }
  const verified = new Set<string>();
  for (const proof of versions) {
    if (!proof) { continue; }
    const id = approvalField(proof, 'id');
    if (verified.has(id)) { duplicates.add(id); }
    verified.add(id);
  }
  for (const proof of versions) {
    try {
      const id = approvalField(proof, 'id'), request = byId.get(id);
      if (request && !duplicates.has(id)) { cards.push(new Approval(request, proof)); }
    } catch { /* Partial capability stays with the original controller. */ }
  }
  return cards;
}
