import { util } from '@kit.ArkTS';
import { GatewayHttp, GatewayOperation } from './GatewayHttp';
import { DeviceBinding } from './DeviceBinding';
import { NativeCommands, sameWriter } from './NativeCommands';
import { Digest } from './Digest';
import { ArchiveAccount, ArchiveObject, OfflineArchive } from './OfflineArchive';
import { ProjectRequest } from './ProjectTools';
import { DraftFile, ModelCatalog, NativeDraft, PermissionCatalog, SkillPage } from './NativeDraft';
import { OnlineReader, ReaderSnapshot, SessionTarget } from './OnlineReader';

// A native editor is scoped to one verified selection. No UI callback
// carries a credential, draft payload or executable expression.
export class DraftTransfer {
  private static leases: Set<string> = new Set();
  private lease: string = '';
  private base: string;
  private reader: OnlineReader;
  private catalog: OnlineReader;
  private current: () => boolean;
  private commands: NativeCommands | null = null;
  private stopped: boolean = false;
  private requested: boolean = false;
  private editor: NativeDraft | null = null;
  private initialText: string = '';
  private opened: ReaderSnapshot | null = null;
  private submitting: boolean = false;
  private binary: GatewayHttp = new GatewayHttp();
  private visiblePermissions: PermissionCatalog | null = null;
  private visibleModels: ModelCatalog | null = null;
  private renewEditor: (next: ReaderSnapshot) => boolean;
  private editorGeneration: number = 0;
  constructor(base: string, reader: OnlineReader, current: () => boolean,
    renewEditor: (next: ReaderSnapshot) => boolean = () => false) {
    this.base = base; this.reader = reader.projectReader(); this.catalog = reader.projectReader(); this.current = current;
    this.renewEditor = renewEditor;
  }
  private active(): boolean { return !this.stopped && this.current(); }
  async open(archive: OfflineArchive, account: ArchiveAccount, proof: ReaderSnapshot, passive: boolean = false): Promise<NativeDraft> {
    if (this.requested || !this.active() || (!proof.canCompose && !proof.prepareDesktop) || !proof.page || proof.denied || proof.sideParent ||
        proof.page.session !== proof.verifiedSession) { throw new Error('无法确认编辑目标'); }
    const lease = JSON.stringify([this.base, proof.verifiedSession]);
    if (DraftTransfer.leases.has(lease)) { throw new Error('草稿正在使用'); }
    this.requested = true; this.lease = lease; DraftTransfer.leases.add(lease);
    try {
      const fresh = passive ? proof : await this.reader.recent(proof.verifiedSession, proof.listOffset);
      if (!this.active() || !fresh?.page || (!sameWriter(proof, fresh) &&
          !(passive && proof.prepareDesktop && proof.sameAttachment(fresh)))) { throw new Error('会话权限已变化'); }
      const model = new NativeDraft(archive, account, proof.verifiedSession, fresh.page.title, this.reader.isolatedDrafts);
      await model.open();
      if (!this.active()) { throw new Error('页面已切换'); }
      model.requireOwner(async (): Promise<boolean> => !this.stopped && DraftTransfer.leases.has(lease));
      // Compare the encrypted draft against its expected desktop owner. The
      // detached proof itself remains read-only, with its original writerScope.
      await model.bindOnline(fresh.draftGateway, fresh.draftAccount, passive,
        fresh.prepareDesktop ? fresh.desktopComparison : fresh.writerScope, fresh.prepareDesktop);
      if (!this.active()) { throw new Error('页面已切换'); }
      this.commands = new NativeCommands(this.base, this.reader, () => this.active(), archive, account);
      this.opened = fresh;
      model.webReady = !!fresh.webVersion;
      if (fresh.directory && !fresh.prepareDesktop) { model.configureFiles(); }
      model.configure(fresh.canPlan, fresh.canSelectSkills ?
        async (query: string, offset: number, ids: string[]): Promise<ArchiveObject> => {
          if (!this.active() || this.submitting) { throw new Error('编辑器已关闭'); }
          const source = this.opened;
          if (!source?.canSelectSkills) { throw new Error('当前无法选择技能'); }
          const result = await this.catalog.skills(source, query, offset, ids);
          if (!this.active() || this.submitting || !await model.unchanged() || !this.active()) {
            throw new Error('编辑器已变化');
          }
          return result;
        } : null);
      model.adoptMode(fresh.workMode);
      this.update(fresh, model);
      this.initialText = model.fields.text;
      this.editor = model;
      return model;
    } catch (error) {
      await this.release();
      throw error as Error;
    }
  }
  input(): NativeDraft | null { return this.editor; }
  // Adopt only the action set the reader has actually displayed. Never switch
  // the target or reinterpret an in-flight gesture for a different turn.
  refresh(fresh: ReaderSnapshot): boolean {
    if (!this.editor || !this.opened || this.stopped) { return false; }
    if (this.opened.attachEpoch !== fresh.attachEpoch && this.opened.sameDetachedEditor(fresh)) {
      if (!this.renewEditor(fresh) || !this.active()) { return false; }
      // Revoke any gesture waiting on storage or preflight. A later gesture
      // still verifies the new epoch through connectDesktop and the gateway.
      this.editorGeneration++;
      this.update(fresh, this.editor);
      return true;
    }
    if (!this.active()) { return false; }
    const detached = this.opened.prepareDesktop;
    if (!sameWriter(this.opened, fresh) && !(detached && (this.opened.sameAttachment(fresh) ||
        this.opened.acceptsDesktop(fresh)))) { return false; }
    if (!this.submitting) {
      if (detached && fresh.canCompose) {
        this.editor.desktopReady(fresh.writerScope);
        if (fresh.directory) { this.editor.configureFiles(); }
      }
      this.update(fresh, this.editor);
    }
    return true;
  }
  private update(fresh: ReaderSnapshot, model: NativeDraft): void {
    // A sparse refresh can retain a displayed label for the same live owner.
    // Never carry a write grant, an explicit empty value, or a prior account.
    const prior = this.opened;
    const retain = !!prior && prior !== fresh && sameWriter(prior, fresh) &&
      prior.attachEpoch === fresh.attachEpoch && !fresh.webVersion && !fresh.sideParent;
    if (!retain && prior !== fresh) { model.rememberNames(null); }
    if (!retain || fresh.modelDisplayProvided || fresh.model || fresh.modelVersion) {
      model.currentModel = fresh.model; model.currentEffort = fresh.effort;
    }
    if (!retain || fresh.permissionDisplayProvided || fresh.displayedPermission || fresh.permissionMode || fresh.permissionTitle) {
      model.displayedPermission = fresh.displayedPermission || '';
    }
    if (this.opened?.modelVersion !== fresh.modelVersion) { this.visibleModels = null; }
    if (this.opened?.workMode !== fresh.workMode) { model.adoptMode(fresh.workMode); }
    if (this.opened?.permissionMode !== fresh.permissionMode || this.opened?.permissionRuntime !== fresh.permissionRuntime ||
        this.opened?.modelVersion !== fresh.modelVersion) { this.visiblePermissions = null; }
    this.opened = fresh;
    model.composerVersion = fresh.composerVersion;
    model.canGoal = fresh.canGoal; model.canCompact = fresh.canCompact;
    model.goalStatus = fresh.goalStatus; model.goalObjective = fresh.goalObjective;
    model.sessionSummary = fresh.sessionSummary; model.contextSummary = fresh.contextSummary;
    model.permissionMode = fresh.permissionMode; model.permissionTitle = fresh.permissionTitle;
    if (fresh.webVersion) { model.canPlan = fresh.canPlan; }
    model.readPermissions = null;
    if (fresh.permissionMode && fresh.modes.includes('send')) {
      model.readPermissions = async (): Promise<PermissionCatalog> => {
        this.visiblePermissions = null;
        if (!this.active() || !this.commands || this.submitting) { throw new Error('当前无法读取权限'); }
        const catalog = await this.commands.permissions(fresh);
        if (!this.active() || this.submitting || this.opened?.permissionMode !== fresh.permissionMode ||
            this.opened?.permissionRuntime !== fresh.permissionRuntime || this.opened?.modelVersion !== fresh.modelVersion) {
          throw new Error('对话已变化');
        }
        this.visiblePermissions = catalog;
        return catalog;
      };
    }
    model.modes = fresh.prepareDesktop ? ['send'] : fresh.modes.slice();
    model.canUpload = model.canAttach && !!fresh.uploadVersion;
    model.readModels = null;
    if (fresh.modelVersion) {
      model.readModels = async (refresh: boolean): Promise<ModelCatalog> => {
        if (!this.active() || this.submitting || this.opened?.modelVersion !== fresh.modelVersion) { throw new Error('编辑器已关闭'); }
        this.visibleModels = null; model.rememberNames(null);
        const data = await this.catalog.models(fresh, refresh);
        if (!this.active() || this.submitting || this.opened?.modelVersion !== fresh.modelVersion || !await model.unchanged() || !this.active()) {
          throw new Error('编辑器已变化');
        }
        const result = new ModelCatalog(data, fresh.modelVersion, fresh.draftAccount, fresh.model, fresh.effort);
        this.visibleModels = result;
        model.rememberNames(result);
        return result;
      };
    }
  }
  // Only measure an unchanged, already populated plain draft. This is
  // observational and never releases the editor or invokes a submission.
  async initialSendReady(): Promise<boolean> {
    const editor = this.editor, proof = this.opened;
    if (!editor || !proof || !proof.canCompose || proof.activeTurn || editor.fields.text !== this.initialText || !this.active() ||
        this.submitting || !editor.allows('send') ||
        editor.files.length || editor.skillIds.length || editor.plan || editor.fields.quotes.length) { return false; }
    const revision = editor.revision(), text = editor.fields.text;
    try {
      if (!await editor.unchanged() || !this.active() || this.submitting) { return false; }
      return this.active() && !this.submitting && editor.revision() === revision &&
        editor.fields.text === text && !editor.fields.quotes.length && !editor.files.length && !editor.plan &&
        !editor.skillIds.length && editor.allows('send');
    } catch { return false; }
  }
  projectProof(): ReaderSnapshot | null {
    return this.active() && this.editor?.canAttach && !this.submitting ? this.opened : null;
  }
  private async reference(proof: ReaderSnapshot, path: string, directory: boolean): Promise<DraftFile> {
    const result = await this.catalog.project(proof, new ProjectRequest('reference', path));
    if (!this.active() || !result?.data || result.denied) { throw new Error('无法核对项目文件'); }
    return DraftFile.reference(path, directory, result.data);
  }
  async attachProject(path: string, directory: boolean, current: () => boolean = () => true): Promise<void> {
    const editor = this.editor, proof = this.projectProof();
    const epoch = this.reader.actionEpoch;
    if (!editor || !proof || this.submitting || !current()) { throw new Error('编辑器已变化'); }
    this.submitting = true;
    try {
      const file = await this.reference(proof, path, directory);
      if (epoch !== this.reader.actionEpoch || !current()) { throw new Error('编辑器已变化'); }
      const fresh = await this.reader.recent(proof.verifiedSession, proof.listOffset);
      if (!this.active() || !fresh?.canCompose || !fresh.page || fresh.denied || !sameWriter(proof, fresh) ||
          fresh.draftAccount !== proof.draftAccount || fresh.draftGateway !== proof.draftGateway ||
          fresh.directory !== proof.directory || !await editor.unchanged() || !this.active() ||
          epoch !== this.reader.actionEpoch || !current()) {
        throw new Error('会话或项目已变化');
      }
      editor.attach(file);
    } finally { this.submitting = false; }
  }
  // A POST requires freshly selected bytes. A recorded intent can only GET
  // the original immutable receipt, even across process restarts.
  async uploadFile(name: string, data: ArrayBuffer | null, id: string = ''): Promise<string> {
    const epoch = this.reader.actionEpoch;
    const current = (): boolean => epoch === this.reader.actionEpoch && this.active();
    const editor = this.editor, proof = this.projectProof();
    if (!editor?.canUpload || !proof?.uploadVersion || this.submitting || editor.pending().length ||
        (data ? !!id || data.byteLength < 1 || data.byteLength > Math.min(editor.remainingBytes(), 20971520) ||
          editor.files.length >= 10 : !id)) { return 'blocked'; }
    this.submitting = true; this.catalog.cancel();
    const cookie = DeviceBinding.cookies(this.base);
    let issued = false, attached = false, saved = false, intent: DraftFile | undefined;
    try {
      if (data) {
        const digest = await Digest.sha256(new Uint8Array(data));
        if (editor.files.some((file: DraftFile) => file.checking && file.row['sha256'] === digest)) {
          return 'checkExisting';
        }
        intent = DraftFile.pending(name, data.byteLength, digest);
      } else {
        intent = editor.files.find((item: DraftFile) => item.checking && item.id === id);
      }
      if (!intent || !this.active()) { return 'blocked'; }
      const fresh = await this.reader.recent(proof.verifiedSession, proof.listOffset);
      if (!this.active() || !fresh?.page || fresh.denied || !fresh.canCompose ||
          !sameWriter(proof, fresh) || fresh.directory !== proof.directory ||
          fresh.draftAccount !== proof.draftAccount || fresh.draftGateway !== proof.draftGateway ||
          !fresh.uploadVersion || data && fresh.uploadVersion !== proof.uploadVersion ||
          !await editor.unchanged() || !this.active()) { return 'blocked'; }
      const target = new SessionTarget(proof.verifiedSession);
      const path = target.uploadPath(fresh.uploadVersion, intent.id, data ? name : '', fresh.draftAccount);
      if (data) {
        if (name === '草图.png') { intent.preview = data; }
        editor.attach(intent); attached = true;
        await editor.store(); saved = true;
      }
      const csrf = await this.reader.uploadAccess(fresh, cookie);
      if (!current() || !await editor.unchanged() || !current() || DeviceBinding.cookies(this.base) !== cookie ||
          !editor.files.includes(intent)) { throw new Error('会话已变化'); }
      issued = true;
      const response = await this.binary.request(this.base, path, cookie, 8192, undefined, data ?? undefined,
        data ? { 'X-CSRF-Token': csrf } : {});
      if (response.status !== 200 || !current() || DeviceBinding.cookies(this.base) !== cookie ||
          !await editor.unchanged() || !this.active()) { return 'unknown'; }
      const receipt = JSON.parse(util.TextDecoder.create('utf-8', { ignoreBOM: true }).decodeToString(response.data)) as ArchiveObject;
      editor.confirmFile(intent, receipt);
      const ready = editor.files.find((row: DraftFile) => row.id === intent?.id);
      if (ready && data && ready.row['image']) { ready.preview = data; }
      try { await editor.store(); } catch { return 'unsaved'; }
      return 'ready';
    } catch {
      if (!issued && attached && intent && this.active()) {
        editor.removeFile(intent.id);
        if (saved) { try { await editor.store(); } catch { return 'unsaved'; } }
      }
      return issued ? 'unknown' : 'blocked';
    } finally { this.submitting = false; }
  }
  async applyPermission(catalog: PermissionCatalog, preset: string, confirmed: boolean): Promise<string> {
    const proof = this.opened;
    if (!proof || !this.commands || !this.editor || this.editor.pending().length || !this.active() || this.submitting ||
        catalog !== this.visiblePermissions || !catalog.allows(preset) || proof.permissionMode !== catalog.mode) { return 'blocked'; }
    this.submitting = true; this.visiblePermissions = null;
    try { return await this.commands.permission(proof, preset, confirmed, catalog); }
    finally { this.submitting = false; }
  }
  async applyModel(catalog: ModelCatalog, model: string, effort: string): Promise<string> {
    const epoch = this.reader.actionEpoch;
    const current = (): boolean => epoch === this.reader.actionEpoch && this.active();
    const editor = this.editor, proof = this.opened;
    if (!editor || !proof?.modelVersion || !current() || this.submitting || this.visibleModels?.stamp !== catalog.stamp ||
        !catalog.allows(model, effort) || !this.visibleModels.allows(model, effort) || editor.pending().length) { return 'blocked'; }
    this.submitting = true; this.catalog.cancel();
    try {
      if (!this.commands || !await editor.unchanged() || !current()) { return 'blocked'; }
      return await this.commands.model(proof, catalog.stamp, model, effort);
    } finally { this.visibleModels = null; this.submitting = false; }
  }
  private async pendingValid(proof: ReaderSnapshot, body: ArchiveObject): Promise<boolean> {
    if (!proof.webVersion && new SessionTarget(proof.verifiedSession).deepseek &&
        Object.keys(body).some((key: string) => key !== 'text' && key !== 'mode')) { return false; }
    const keys = ['text', 'mode', 'workMode', 'skills', 'attachments', 'references', 'uiLocale', 'plugins'];
    if (Object.keys(body).some((name: string) => !keys.includes(name)) ||
        body['mode'] !== 'send' || !proof.modes.includes('send') || typeof body['text'] !== 'string' ||
        (body['text'] as string).length > 100000 || (body['workMode'] && !['plan', 'default'].includes(body['workMode'] as string)) ||
        (body['workMode'] === 'plan' && !proof.canPlan)) { return false; }
    for (const name of ['skills', 'attachments', 'references', 'plugins']) {
      if (body[name] !== undefined && !Array.isArray(body[name])) { return false; }
    }
    const files = (body['attachments'] || []) as string[], refs = (body['references'] || []) as ArchiveObject[];
    const ids = (body['skills'] || []) as string[];
    if (((body['plugins'] || []) as string[]).length || (!files.length && !refs.length && !(body['text'] as string).trim()) ||
        files.length + refs.length > 10 || ids.length > 8 || new Set(ids).size !== ids.length ||
        files.some((id: string) => typeof id !== 'string' || !/^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/.test(id)) ||
        ids.some((id: string) => typeof id !== 'string' || !/^[a-f0-9]{64}$/.test(id))) { return false; }
    if (ids.length) {
      if (!proof.canSelectSkills) { return false; }
      const page = new SkillPage(await this.catalog.skills(proof, '', 0, ids), 0, ids);
      if (page.selected.length !== ids.length || page.cached) { return false; }
    }
    for (const ref of refs) {
      if (!this.active() || !proof.directory || !ref || typeof ref['path'] !== 'string' ||
          typeof ref['absolutePath'] !== 'string') { return false; }
      const path = ref['path'] as string;
      const result = await this.catalog.project(proof, new ProjectRequest('reference', path));
      if (!result?.data || result.denied ||
          DraftFile.reference(path, result.data['kind'] === 'directory', result.data).absolute !== ref['absolutePath']) {
        return false;
      }
    }
    return this.active();
  }
  async composerAction(version: string, action: string, objective: string): Promise<string> {
    const epoch = this.reader.actionEpoch;
    const current = (): boolean => epoch === this.reader.actionEpoch && this.active();
    const proof = this.opened, editor = this.editor, commands = this.commands;
    if (!proof || !commands || !editor || !version || proof.composerVersion !== version || !current() ||
        this.submitting || editor.needsReview() || editor.pending().length || editor.extras()) { return 'blocked'; }
    if ((action === 'create' || action === 'edit') &&
        (editor.files.length || editor.skillIds.length || editor.fields.quotes.length)) { return 'blocked'; }
    this.submitting = true;
    try {
      if (!await editor.unchanged() || !current() || proof !== this.opened) { return 'blocked'; }
      return await commands.composerAction(proof, action, objective);
    } finally { this.submitting = false; }
  }
  async submit(mode: string, claimed?: (preview: string, count: number) => void,
    operation?: GatewayOperation): Promise<string> {
    const epoch = this.reader.actionEpoch;
    const editorGeneration = this.editorGeneration;
    const current = (): boolean => epoch === this.reader.actionEpoch && this.active() &&
      this.editorGeneration === editorGeneration;
    const model = this.editor;
    let proof = this.opened;
    const commands = this.commands, queued = mode === 'pending' || mode === 'check';
    if (!commands || !model || !proof || !current() || this.submitting || (!queued && !model.allows(mode))) {
      return 'blocked';
    }
    this.submitting = true; this.catalog.cancel();
    const revision = model.revision(), fields = JSON.stringify(model.fields.value());
    let attempted = false;
    try {
      if (proof.prepareDesktop) {
        const original = proof;
        const unchanged = (): boolean => current() && this.opened === original &&
          model.revision() === revision && JSON.stringify(model.fields.value()) === fields &&
          !model.pending().length && !model.files.length && !model.plan && !model.skillIds.length;
        if (mode !== 'send' || !unchanged() || !await model.unchanged() || !unchanged()) { return 'blocked'; }
        // One user gesture, one activation at most. No message, receipt or
        // attachment goes to the activation endpoint.
        try {
          if (!await this.reader.connectDesktop(original, unchanged) || !unchanged()) { return 'connection'; }
        } catch {
          return 'connection';
        }
        const live = await this.reader.recent(original.verifiedSession, original.listOffset);
        if (!unchanged() || !live || !original.acceptsDesktop(live) || live.attachEpoch !== original.attachEpoch ||
            !live.modes.includes('send') || !await model.unchanged() || !unchanged()) { return 'connection'; }
        proof = live;
      }
      if (queued) {
        const item = model.pending()[0], id = item?.['id'] as string, body = item?.['body'] as ArchiveObject;
        if (!body || item['state'] !== (mode === 'check' ? 'checking' : 'pending') ||
            (mode === 'pending' && !await this.pendingValid(proof, body)) ||
            !await model.unchanged() || !current()) { return 'blocked'; }
        const payload = JSON.parse(JSON.stringify(body)) as ArchiveObject;
        payload['id'] = id;
        const result = await commands.send(proof, payload, async (): Promise<boolean> => {
          attempted = await model.claim(id, body, revision, true); return attempted;
        }, (status: string) => model.settle(id, status), true, mode === 'check', operation);
        if (result !== 'blocked') { await this.release(); }
        return result;
      }
      const ids = model.skillIds.slice(), plan = model.plan, files = model.files;
      for (const item of files) {
        if (item.path && (await this.reference(proof, item.path, item.directory)).absolute !== item.absolute) {
          return 'blocked';
        }
      }
      if (ids.length) {
        const page = new SkillPage(await this.catalog.skills(proof, '', 0, ids), 0, ids);
        if (page.selected.length !== ids.length || page.cached) { return 'blocked'; }
      }
      // NativeCommands verifies this exact writer and turn inside its per-session
      // guard. Keep the editor CAS checks here, without a second history read.
      if (!current() || model.files !== files || model.plan !== plan ||
          JSON.stringify(ids) !== JSON.stringify(model.skillIds) || !await model.unchanged() ||
          !current() || !model.allows(mode)) { return 'blocked'; }
      const id = util.generateRandomUUID(), target = new SessionTarget(proof.verifiedSession);
      const body: ArchiveObject = { 'text': model.fields.serialized(), 'mode': mode };
      if (target.provider === 'codex') {
        body['workMode'] = mode === 'steer' ? null : plan ? 'plan' : 'default';
        body['skills'] = ids; body['uiLocale'] = 'zh-CN';
        body['attachments'] = files.filter((file: DraftFile) => !file.path).map((file: DraftFile) => file.id);
        body['references'] = files.filter((file: DraftFile) => !!file.path).map((file: DraftFile) => file.row['reference']);
      }
      if (target.provider === 'deepseek' && proof.webVersion) {
        if (mode === 'send' && proof.canPlan) { body['workMode'] = plan ? 'plan' : 'default'; }
        if (ids.length) { body['skills'] = ids; }
        if (files.length) {
          body['attachments'] = files.filter((file: DraftFile) => !file.path).map((file: DraftFile) => file.id);
          body['references'] = files.filter((file: DraftFile) => !!file.path).map((file: DraftFile) => file.row['reference']);
        }
      }
      const payload = JSON.parse(JSON.stringify(body)) as ArchiveObject;
      payload['id'] = id;
      const verifiedScope = proof.writerScope;
      const result = await commands.send(proof, payload, async (): Promise<boolean> => {
        if (!current() || !model.allows(mode) || model.files !== files || model.plan !== plan ||
            JSON.stringify(model.skillIds) !== JSON.stringify(ids) || JSON.stringify(model.fields.value()) !== fields) { return false; }
        if (this.opened?.prepareDesktop) { model.desktopReady(verifiedScope); }
        attempted = await model.claim(id, body, revision, false);
        if (attempted) {
          try { claimed?.((body['text'] as string).slice(0, 160), files.length); }
          catch { /* Presentation cannot affect the ledger. */ }
        }
        return attempted;
      }, (status: string) => model.settle(id, status), false, false, operation);
      if (!attempted && (result === 'blocked' || result === 'waiting')) { return result; }
      await this.release();
      return result === 'blocked' || result === 'waiting' ? 'unknown' : result;
    } catch { return attempted ? 'unknown' : 'blocked'; }
    finally { this.submitting = false; }
  }
  async release(): Promise<boolean> {
    this.stopped = true; this.initialText = ''; this.reader.cancel(); this.catalog.cancel(); this.binary.cancel();
    try { await this.editor?.seal(); return true; }
    catch { return false; }
    finally {
      if (this.lease) { DraftTransfer.leases.delete(this.lease); this.lease = ''; }
    }
  }
}
