import { commandName } from './ComposerCommands';
import { util } from '@kit.ArkTS';
import { Approval } from './Approval';
import { Digest } from './Digest';
import { DeviceBinding } from './DeviceBinding';
import { GatewayHttp, GatewayOperation } from './GatewayHttp';
import { DraftFile, DraftFields, ModelCatalog, ModelOption } from './NativeDraft';
import { CommandLedger, NativeCommands, sameWriter } from './NativeCommands';
import { ArchiveAccount, ArchiveObject, OfflineArchive } from './OfflineArchive';
import { OnlineReader, ReaderSnapshot, SessionTarget } from './OnlineReader';

// Side drafts are scoped by both verified sessions. Temporary text and
// attachments stay in process memory. The request ID is kept independently.
export class SideTransfer {
  currentModel: string = '';
  currentEffort: string = '';
  readModels: ((refresh: boolean) => Promise<ModelCatalog>) | null = null;
  private catalog: ModelCatalog | null = null;
  private reading: number = 0;
  fields: DraftFields = new DraftFields();
  files: DraftFile[] = [];
  canUpload: boolean = false;
  private base: string;
  private binary: GatewayHttp = new GatewayHttp();
  modes: string[] = [];
  bindEditor: ((fields: DraftFields, revision: number) => void) | null = null;
  private static leases: Set<string> = new Set();
  private lease: string = '';
  private ledger: CommandLedger;
  private archive: OfflineArchive;
  private account: ArchiveAccount;
  private reader: OnlineReader;
  private proof: ReaderSnapshot;
  private current: () => boolean;
  private stamp: number = 0;
  private requested: boolean = false;
  private closed: boolean = false;
  private submitting: boolean = false;
  private attempted: boolean = false;
  private last: string = '';
  private saving: Promise<boolean> | null = null;
  constructor(base: string, key: string, reader: OnlineReader, proof: ReaderSnapshot,
    current: () => boolean, archive: OfflineArchive, account: ArchiveAccount) {
    const child = new SessionTarget(proof.verifiedSession), parent = new SessionTarget(proof.sideParent);
    parent.sideList();
    if (child.host !== parent.host || child.provider !== parent.provider || child.id === parent.id ||
        !proof.sideEditable || !proof.page || proof.page.session !== proof.verifiedSession || proof.denied ||
        !/^[a-f0-9]{64}$/.test(proof.draftGateway) || (proof.temporary ?
        proof.draftAccount !== 'temporary:' + child.id : !/^[a-f0-9]{64}$/.test(proof.draftAccount))) {
      throw new Error('请重新核对侧聊');
    }
    if (!key) { throw new Error('侧聊已关闭'); }
    this.base = base; this.archive = archive; this.account = account;
    this.reader = reader.projectReader(); this.proof = proof; this.current = current;
    this.ledger = new CommandLedger(archive, account, proof, current);
  }
  private commands(visible: () => boolean): NativeCommands {
    return new NativeCommands(this.base, this.reader, () => !this.closed && this.current() && visible(),
      this.archive, this.account);
  }
  private async write(fields: ArchiveObject, files: DraftFile[]): Promise<boolean> {
    const revision = this.stamp;
    const next: ArchiveObject = { 'revision': revision + 1, 'fields': fields,
      'writerScope': this.proof.writerScope,
      'files': files.map((file: DraftFile) => file.row) };
    const saved = await this.ledger.change((data: ArchiveObject): boolean => {
      const prior = data['sideDraft'] as ArchiveObject | null;
      if (data['pending'] || this.closed || this.stamp !== revision || (prior?.['revision'] ?? 0) !== revision) {
        return false;
      }
      data['sideDraft'] = next; return true;
    });
    if (saved) {
      this.stamp++; this.last = JSON.stringify(fields);
      this.bindEditor?.(this.fields, this.stamp);
    }
    return saved;
  }
  private async verify(): Promise<ReaderSnapshot> {
    const original = this.proof;
    if (this.closed || !this.current()) { throw new Error('侧聊已切换'); }
    const fresh = await this.reader.sideWriteProof(original);
    if (this.closed || !this.current() || !fresh?.page || !sameWriter(original, fresh) || fresh.denied || !fresh.sideEditable ||
        fresh.page.session !== original.verifiedSession || fresh.verifiedSession !== original.verifiedSession ||
        fresh.temporary !== original.temporary || fresh.sideParent !== original.sideParent ||
        fresh.parentAccount !== original.parentAccount || fresh.directory !== original.directory || fresh.draftAccount !== original.draftAccount ||
        fresh.draftGateway !== original.draftGateway) { throw new Error('请重新核对侧聊'); }
    return fresh;
  }
  async control(visible: () => boolean, card: Approval | null, reply: ArchiveObject | null): Promise<string> {
    const original = this.proof, version = card ? card.version : original.stopVersion;
    if (!visible() || this.requested || this.attempted || this.submitting || !version || !original.activeTurn ||
        (card && (!reply || card.plan || card.asynchronous))) { return 'blocked'; }
    this.submitting = true;
    try {
      this.attempted = true;
      return await this.commands(visible).control(original, card, reply);
    } finally { this.submitting = false; }
  }
  refresh(fresh: ReaderSnapshot): boolean {
    if (this.closed || !this.current() || !sameWriter(this.proof, fresh)) { return false; }
    if (this.submitting || this.attempted) { return true; }
    if (this.proof.modelVersion !== fresh.modelVersion) { this.catalog = null; this.reading++; }
    this.proof = fresh; this.canUpload = !!fresh.uploadVersion;
    this.currentModel = fresh.model; this.currentEffort = fresh.effort;
    this.readModels = fresh.modelVersion ? (reload: boolean): Promise<ModelCatalog> => this.loadModels(reload) : null;
    this.modes = fresh.sideModes.slice();
    return true;
  }
  async open(text: string, source: string, passive: boolean = false): Promise<void> {
    if (this.requested || this.closed) { throw new Error('编辑器已变化'); }
    this.requested = true;
    try {
      if (!passive) { this.proof = await this.verify(); }
      const lease = JSON.stringify([this.base, this.proof.verifiedSession]);
      if (SideTransfer.leases.has(lease)) { throw new Error('此侧聊已在编辑'); }
      this.lease = lease; SideTransfer.leases.add(lease);
      const record = await this.ledger.read();
      if (record['pending']) { throw new Error('请在侧聊的消息管理中核对上次发送结果'); }
      const draft = record['sideDraft'] as ArchiveObject | null;
      if (draft) {
        if (draft['writerScope'] !== undefined && draft['writerScope'] !== this.proof.writerScope) {
          throw new Error('本机侧聊草稿归属待确认');
        }
        if (!Number.isSafeInteger(draft['revision']) || Number(draft['revision']) <= 0 ||
            !draft['fields'] || !Array.isArray(draft['files'])) { throw new Error('请核对保存的侧聊草稿'); }
        this.stamp = Number(draft['revision']);
        this.fields = new DraftFields(draft['fields'] as ArchiveObject);
        this.files = this.parseFiles(draft);
      }
      this.last = JSON.stringify(this.fields.value());
      if (!this.refresh(this.proof)) { throw new Error('侧聊已切换'); }
      this.bindEditor?.(this.fields, this.stamp);
      if (text) {
        if (!text.trim() || text.length > 100000 || this.fields.quotes.length >= 8) { throw new Error('引用过长或已达到八条上限'); }
        this.fields.quotes.push({ 'text': text, 'source': source.slice(0, 500), 'provider': 'codex' } as ArchiveObject);
        if (!await this.save()) { throw new Error('未确认引用已保存，请在原侧聊中检查'); }
      }
    } catch (error) { await this.release(); throw error as Error; }
  }
  private parseFiles(response: ArchiveObject): DraftFile[] {
    const rows = response['files'] as ArchiveObject[];
    if (!Array.isArray(rows) || rows.length > 10) { throw new Error('请在原侧聊中核对附件'); }
    const files = rows.map((row: ArchiveObject) => new DraftFile(row));
    if (files.some((file: DraftFile) => !!file.path) ||
        new Set(files.map((file: DraftFile) => file.id)).size !== files.length ||
        files.reduce((sum: number, file: DraftFile) => sum + Number(file.row['size']), 0) > 104857600) {
      throw new Error('请在原侧聊中核对附件');
    }
    return files;
  }
  remainingBytes(): number {
    return 104857600 - this.files.reduce((sum: number, file: DraftFile) => sum + Number(file.row['size']), 0);
  }
  checking(): boolean { return this.files.some((file: DraftFile) => file.checking); }
  private async fileAction(action: string, file: ArchiveObject): Promise<boolean> {
    const files = this.files.slice(), index = files.findIndex((row: DraftFile) => row.id === file['id']);
    if (action === 'prepareFile') {
      if (index !== -1) { return false; }
      files.push(new DraftFile(file));
    } else if (index < 0) { return false; }
    else if (action === 'removeFile') { files.splice(index, 1); }
    else if (action === 'confirmFile') {
      const prior = files[index];
      files[index] = prior.receipt(file);
      if (files[index].row['image']) { files[index].preview = prior.preview; }
    }
    else if (action === 'checkFile') {
      const stored = (await this.ledger.read())['sideDraft'] as ArchiveObject;
      return files[index].checking && stored?.['revision'] === this.stamp &&
        JSON.stringify(stored['files']) === JSON.stringify(files.map((item: DraftFile) => item.row));
    } else { return false; }
    const next = this.parseFiles({ 'files': files.map((item: DraftFile) => item.row) });
    if (!await this.write(this.fields.value(), next)) { return false; }
    for (const item of next) { item.preview = files.find((row: DraftFile) => row.id === item.id)?.preview ?? null; }
    this.files = next; return true;
  }
  async removeFile(id: string): Promise<boolean> {
    if (this.submitting || this.attempted || !this.files.some((file: DraftFile) => file.id === id)) { return false; }
    this.submitting = true;
    try { return await this.save() && await this.fileAction('removeFile', { 'id': id }); }
    catch { return false; } finally { this.submitting = false; }
  }
  async uploadFile(name: string, data: ArrayBuffer | null, id: string, visible: () => boolean): Promise<string> {
    if (!this.canUpload || this.submitting || this.attempted || this.closed || !visible() || !this.current() ||
        (data ? !!id || data.byteLength < 1 || data.byteLength > Math.min(20971520, this.remainingBytes()) ||
        this.files.length >= 10 : !id)) { return 'blocked'; }
    this.submitting = true;
    const active = (): boolean => !this.closed && visible() && this.current();
    const cookie = DeviceBinding.cookies(this.base);
    let journaled = false;
    try {
      if (!await this.save()) { return 'unsaved'; }
      let intent: DraftFile | undefined;
      if (data) {
        const digest = await Digest.sha256(new Uint8Array(data));
        if (this.files.some((file: DraftFile) => file.checking && file.row['sha256'] === digest)) { return 'checkExisting'; }
        intent = DraftFile.pending(name, data.byteLength, digest);
      } else { intent = this.files.find((file: DraftFile) => file.id === id && file.checking); }
      if (!intent || !active()) { return 'blocked'; }
      const fresh = await this.verify();
      if (!active() || !fresh.uploadVersion || data && fresh.uploadVersion !== this.proof.uploadVersion) { return 'blocked'; }
      const child = new SessionTarget(fresh.verifiedSession), parent = new SessionTarget(fresh.sideParent);
      const binding = fresh.uploadVersion + ':' + fresh.parentAccount + ':' + fresh.draftAccount;
      const version = (await Digest.sha256(new util.TextEncoder().encodeInto(binding))).slice(0, 24);
      const path = parent.sideUploadPath(child, fresh.temporary, version, intent.id, data ? name : '');
      const csrf = await this.reader.uploadAccess(fresh, cookie);
      if (!active() || cookie !== DeviceBinding.cookies(this.base) ||
          !await this.fileAction(data ? 'prepareFile' : 'checkFile', intent.row)) { return 'blocked'; }
      journaled = true;
      if (data && name === '草图.png') {
        const pending = this.files.find((row: DraftFile) => row.id === intent?.id);
        if (pending) { pending.preview = data; }
      }
      if (!active() || cookie !== DeviceBinding.cookies(this.base)) { return 'unknown'; }
      const response = await this.binary.request(this.base, path, cookie, 8192, undefined, data ?? undefined,
        data ? { 'X-CSRF-Token': csrf } : {});
      if (response.status !== 200 || !active() || cookie !== DeviceBinding.cookies(this.base)) { return 'unknown'; }
      const receipt = JSON.parse(util.TextDecoder.create('utf-8', { ignoreBOM: true }).decodeToString(response.data)) as ArchiveObject;
      if (receipt['parentId'] !== parent.id || receipt['child'] !== child.id || receipt['host'] !== child.host ||
          receipt['temporary'] !== fresh.temporary || receipt['version'] !== version) { return 'unknown'; }
      intent.receipt(receipt);
      if (!await this.fileAction('confirmFile', receipt)) { return 'unknown'; }
      const ready = this.files.find((row: DraftFile) => row.id === receipt['id']);
      if (ready && data && ready.row['image']) { ready.preview = data; }
      return 'ready';
    } catch { return journaled ? 'unknown' : 'blocked'; }
    finally { this.submitting = false; }
  }
  private async loadModels(refresh: boolean): Promise<ModelCatalog> {
    if (this.closed || this.submitting || this.attempted || !this.current()) { throw new Error('侧聊已切换'); }
    const ticket = ++this.reading, proof = this.proof;
    this.catalog = null;
    const data = await this.reader.sideModels(proof, refresh);
    if (this.closed || !this.current() || ticket !== this.reading || this.submitting || this.attempted) {
      throw new Error('请重新核对模型目录');
    }
    const catalog = new ModelCatalog(data, proof.modelVersion, proof.draftAccount, proof.model, proof.effort);
    if (proof.temporary) {
      catalog.rows = catalog.rows.filter((option: ModelOption) => option.efforts.length > 0);
    }
    this.catalog = catalog;
    return catalog;
  }
  async applyModel(catalog: ModelCatalog, model: string, effort: string, visible: () => boolean): Promise<string> {
    if (this.closed || this.submitting || this.attempted || this.checking() || !visible() || !this.current() ||
        !this.catalog || this.catalog.stamp !== catalog.stamp || !this.catalog.allows(model, effort)) { return 'blocked'; }
    this.submitting = true;
    try {
      if (!await this.save()) { return 'unsaved'; }
      const revision = this.stamp, saved = this.last, fresh = await this.verify();
      if (!visible() || revision !== this.stamp || saved !== JSON.stringify(this.fields.value()) ||
          fresh.modelVersion !== this.proof.modelVersion || fresh.model !== this.currentModel ||
          fresh.effort !== this.currentEffort || !fresh.modelVersion) { return 'blocked'; }
      this.attempted = true;
      const result = await this.commands(visible).model(fresh, catalog.stamp, model, effort);
      return result === 'blocked' ? 'review' : result;
    } catch { return this.attempted ? 'unknown' : 'blocked'; }
    finally { this.submitting = false; }
  }
  private async flush(): Promise<boolean> {
    try {
      while (!this.closed && this.current() && this.requested && this.lease) {
        const fields = this.fields.value(), serialized = JSON.stringify(fields);
        if (this.last === serialized) { return true; }
        if (this.fields.text.length > 100000) { return false; }
        if (!await this.write(fields, this.files)) { return false; }
      }
    } catch { /* Preserve unsaved text in the editor. */ }
    return false;
  }
  async save(): Promise<boolean> {
    if (this.saving) {
      const result = await this.saving;
      if (!result || this.closed) { return false; }
      return this.last === JSON.stringify(this.fields.value()) || this.save();
    }
    this.saving = this.flush();
    try { return await this.saving; } finally { this.saving = null; }
  }
  async submit(mode: string, claimed?: (preview: string, count: number) => void,
    operation?: GatewayOperation): Promise<string> {
    if (this.closed || this.submitting || this.attempted || this.checking() || !this.modes.includes(mode)) { return 'blocked'; }
    this.submitting = true;
    try {
      if (this.fields.text === '/' || (this.fields.text.startsWith('/') && !!commandName(this.fields.text))) { return 'blocked'; }
      const body = this.fields.serialized();
      if ((!body.trim() && !this.files.length) || body.length > 100000 || !await this.save()) { return 'blocked'; }
      const saved = this.last, stamp = this.stamp, original = this.proof;
      if (body !== this.fields.serialized() || saved !== JSON.stringify(this.fields.value()) || stamp !== this.stamp ||
          this.closed || !this.current() || !original.sideModes.includes(mode)) { return 'blocked'; }
      const id = util.generateRandomUUID(), token = util.generateRandomUUID(), files = this.files;
      const payload: ArchiveObject = { 'id': id, 'mode': mode, 'text': body, 'skills': [],
        'workMode': mode === 'steer' ? null : 'default', 'uiLocale': 'zh-CN',
        'attachments': files.map((file: DraftFile) => file.id) };
      const notify = (): void => {
        try { claimed?.(body.slice(0, 160), files.length); } catch { /* Presentation cannot affect the ledger. */ }
      };
      const pending: ArchiveObject = { 'id': id, 'token': token, 'source': 'v2',
        'text': original.temporary ? '临时侧聊 · 待确认' : body };
      const result = await this.commands(() => true).send(original, payload, async (): Promise<boolean> => {
        const claimed = await this.ledger.change((data: ArchiveObject): boolean => {
          const draft = data['sideDraft'] as ArchiveObject | null;
          if (!draft || draft['revision'] !== stamp || data['pending'] || this.closed || this.stamp !== stamp ||
              this.files !== files || this.last !== saved || saved !== JSON.stringify(this.fields.value())) { return false; }
          data['pending'] = pending;
          return true;
        });
        this.attempted = claimed;
        if (claimed) { notify(); }
        return claimed;
      }, async (status: string): Promise<boolean> => {
        return this.ledger.change((data: ArchiveObject): boolean => {
          const request = data['pending'] as ArchiveObject | null, draft = data['sideDraft'] as ArchiveObject | null;
          if (request?.['id'] !== id || request['token'] !== token) { return false; }
          data['pending'] = null;
          if (status === 'confirmed' && draft?.['revision'] === stamp) { data['sideDraft'] = null; }
          return true;
        });
      }, false, false, operation);
      return result === 'submitted' ? 'confirmed' : result;
    } catch { return this.attempted ? 'unknown' : 'blocked'; }
    finally { this.submitting = false; }
  }
  async release(): Promise<void> {
    if (this.closed) { return; }
    if (this.saving) { await this.saving; }
    this.closed = true; this.reader.cancel(); this.binary.cancel();
    if (this.lease) { SideTransfer.leases.delete(this.lease); this.lease = ''; }
  }
}
