import { Digest } from './Digest';
import { goalActions } from './ComposerCommands';
import { util } from '@kit.ArkTS';
import { PermissionCatalog } from './NativeDraft';
import { Approval } from './Approval';
import { DeviceBinding } from './DeviceBinding';
import { GatewayHttp, GatewayOperation, GatewayReadBatch } from './GatewayHttp';
import { ArchiveAccount, ArchiveObject, OfflineArchive } from './OfflineArchive';
import { OnlineReader, ReaderSnapshot, SessionTarget, SideThread, SendLookup } from './OnlineReader';
import { childId } from './ProjectTools';

const commandHash = /^[a-f0-9]{64}$/;
const commandVersion = /^[a-f0-9]{24}$/;

function commandCopy(value: ArchiveObject): ArchiveObject {
  return JSON.parse(JSON.stringify(value)) as ArchiveObject;
}

export function sameWriter(prior: ReaderSnapshot, fresh: ReaderSnapshot): boolean {
  return !!prior.binding && prior.binding === fresh.binding && prior.writerScope === fresh.writerScope && !prior.denied && !fresh.denied &&
    prior.verifiedSession === fresh.verifiedSession && fresh.page?.session === prior.verifiedSession &&
    prior.page?.session === prior.verifiedSession && prior.directory === fresh.directory &&
    !!prior.draftGateway && prior.draftGateway === fresh.draftGateway && prior.draftAccount === fresh.draftAccount &&
    prior.sideParent === fresh.sideParent && prior.temporary === fresh.temporary && !!prior.webVersion === !!fresh.webVersion &&
    (prior.sideParent ? prior.sideEditable && fresh.sideEditable && prior.parentAccount === fresh.parentAccount :
      prior.canCompose && fresh.canCompose && !prior.temporary);
}

// Each ledger is a CAS row in the existing encrypted composer table. It is
// deliberately absent from the root history and auto-delivery indexes.
export class CommandLedger {
  private static temporaryDrafts: Map<string, ArchiveObject> = new Map();
  // Never evict unsent text. At capacity a new save stays in the editor.
  private static readonly temporaryLimit: number = 12;
  private static generation: number = 0;
  private generation: number = CommandLedger.generation;
  private writerScope: string;
  private memoryKey: string;
  static clearTemporary(): void {
    CommandLedger.generation++;
    CommandLedger.temporaryDrafts.clear();
  }
  private key: string;
  private archive: OfflineArchive;
  private account: ArchiveAccount;
  private temporary: boolean;
  private current: () => boolean;

  constructor(archive: OfflineArchive, account: ArchiveAccount, proof: ReaderSnapshot, current: () => boolean) {
    this.archive = archive; this.account = account; this.temporary = proof.temporary;
    this.writerScope = proof.writerScope;
    this.current = () => current() && (!this.temporary || this.generation === CommandLedger.generation);
    const target = new SessionTarget(proof.verifiedSession);
    if (!commandHash.test(proof.draftGateway) || (proof.temporary ? proof.draftAccount !== 'temporary:' + target.id :
        !commandHash.test(proof.draftAccount))) { throw new Error('无法核对会话身份'); }
    if (proof.sideParent) {
      const parent = new SessionTarget(proof.sideParent);
      parent.sideList();
      if (parent.host !== target.host || target.provider !== parent.provider || parent.id === target.id ||
          !commandHash.test(proof.parentAccount)) { throw new Error('无法核对侧聊归属'); }
    } else if (proof.temporary) { throw new Error('临时侧聊缺少主聊'); }
    this.key = 'native-commands-v1:' + JSON.stringify([account.gateway, account.identity, proof.draftGateway,
      proof.draftAccount, proof.sideParent, proof.parentAccount, proof.verifiedSession, proof.temporary]);
    this.memoryKey = JSON.stringify([this.key, account.epoch, account.revision]);
  }
  private async readRow(): Promise<ArchiveObject> {
    const active = await this.archive.current(this.account);
    if (!this.current() || active.revision !== this.account.revision) { throw new Error('身份已变化'); }
    return this.archive.composer(active, 'composerRead', { 'sessionId': this.key });
  }
  private contents(row: ArchiveObject): ArchiveObject {
    const data = commandCopy((row['value'] as ArchiveObject) || {});
    if (this.temporary) {
      const saved = CommandLedger.temporaryDrafts.get(this.memoryKey);
      const memory = saved?.['writerScope'] === this.writerScope ? saved : undefined;
      data['sideDraft'] = memory?.['sideDraft'] ? commandCopy(memory['sideDraft'] as ArchiveObject) : null;
      data['editor'] = memory?.['editor'] ? commandCopy(memory['editor'] as ArchiveObject) : null;
    }
    return data;
  }
  async read(): Promise<ArchiveObject> {
    return await this.archive.serial(async (): Promise<ArchiveObject> => {
      const data = this.contents(await this.readRow());
      if (!this.current()) { throw new Error('会话已变化'); }
      return data;
    }) as ArchiveObject;
  }
  async change(update: (record: ArchiveObject) => boolean): Promise<boolean> {
    return await this.archive.serial(async (): Promise<boolean> => {
      if (!this.current()) { return false; }
      const row = await this.readRow();
      const data = this.contents(row);
      if (!this.current() || !update(data)) { return false; }
      const draft = data['sideDraft'] as ArchiveObject | null, editor = data['editor'] as ArchiveObject | null;
      // Do not persist temporary chat content. An outstanding opaque request
      // ID survives process death so a missing response cannot trigger a retry.
      if (this.temporary) {
        if ((draft || editor) && !CommandLedger.temporaryDrafts.has(this.memoryKey) &&
            CommandLedger.temporaryDrafts.size >= CommandLedger.temporaryLimit) { return false; }
        data['sideDraft'] = null; data['editor'] = null;
      }
      const saved = await this.archive.composer(this.account, 'composerWrite',
        { 'sessionId': this.key, 'revision': row['revision'], 'value': data });
      if (saved['applied'] !== true || !this.current()) { return false; }
      if (this.temporary) {
        if (draft || editor) {
          CommandLedger.temporaryDrafts.set(this.memoryKey, commandCopy({ 'writerScope': this.writerScope, 'sideDraft': draft, 'editor': editor }));
        }
        else { CommandLedger.temporaryDrafts.delete(this.memoryKey); }
      }
      return this.current();
    }) as boolean;
  }
}

export class NativeCommands {
  private base: string;
  private reader: OnlineReader;
  private current: () => boolean;
  private archive: OfflineArchive;
  private account: ArchiveAccount;
  private http: GatewayHttp = new GatewayHttp();
  private static busy: Set<string> = new Set();
  private dispatchEpoch: string | null = null;

  constructor(base: string, reader: OnlineReader, current: () => boolean, archive: OfflineArchive, account: ArchiveAccount) {
    this.base = base; this.reader = reader.projectReader(); this.current = current;
    this.archive = archive; this.account = account;
  }
  private valid(proof: ReaderSnapshot): boolean {
    return (this.dispatchEpoch === null || this.dispatchEpoch === this.reader.actionEpoch) &&
      this.current() && !proof.denied && !!proof.binding && proof.page?.session === proof.verifiedSession &&
      (proof.sideParent ? proof.sideEditable : proof.canCompose) && this.account.status === 'valid';
  }
  private async verify(proof: ReaderSnapshot, forSend: boolean = false, operation?: GatewayOperation,
    checks?: GatewayReadBatch, lookup?: SendLookup): Promise<ReaderSnapshot> {
    if (!this.valid(proof)) { throw new Error('当前会话不可写'); }
    const fresh = proof.sideParent ? await this.reader.sideWriteProof(proof, forSend, operation) :
      await this.reader.recent(proof.verifiedSession, proof.listOffset, undefined, forSend, undefined, operation, checks, proof, lookup);
    if (!fresh || !this.valid(proof) || !sameWriter(proof, fresh)) { throw new Error('当前会话已变化'); }
    return fresh;
  }
  private route(target: SessionTarget, action: string): string {
    if (target.provider === 'codex') {
      return '/api/sessions/' + target.id + '/' + action + '?host=' + encodeURIComponent(target.host);
    }
    return '/api/desktop-sessions/' + target.provider.split(':')[0] + '/' + action + '?sessionId=' +
      encodeURIComponent(target.id) + (target.provider.includes(':') ? '&entry=' + encodeURIComponent(target.provider) : '');
  }
  private async once(proof: ReaderSnapshot, run: () => Promise<string>, checks?: GatewayReadBatch): Promise<string> {
    const key = JSON.stringify([this.base, proof.verifiedSession]);
    if (this.dispatchEpoch !== null || NativeCommands.busy.has(key) || !this.valid(proof)) { return 'blocked'; }
    this.dispatchEpoch = this.reader.actionEpoch;
    NativeCommands.busy.add(key);
    try { return await run(); }
    catch { return 'blocked'; }
    finally { this.dispatchEpoch = null; NativeCommands.busy.delete(key); checks?.finish?.(); }
  }
  private async dispatch(proof: ReaderSnapshot, path: string, body: ArchiveObject,
    enter: () => Promise<boolean>, receipt: (wire: ArchiveObject) => Promise<string>, operation?: GatewayOperation,
    checks?: GatewayReadBatch): Promise<string> {
    const cookie = DeviceBinding.cookies(this.base);
    const csrf = await this.reader.commandAccess(proof, cookie, operation, checks);
    // Release the read connection before the durable claim. POST always owns a new session.
    checks?.finish?.();
    const active = (): boolean => this.valid(proof) && !!cookie && DeviceBinding.cookies(this.base) === cookie;
    if (!active() || !await enter()) { return 'blocked'; }
    try {
      if (!active()) { return 'unknown'; }
      operation?.mark('dispatch');
      const result = await this.http.json(this.base, path, cookie, JSON.stringify(body), { 'X-CSRF-Token': csrf }, operation) as ArchiveObject;
      operation?.mark('receipt');
      if (!active() || !result) { return 'unknown'; }
      return await receipt(result);
    } catch { return 'unknown'; }
  }
  private async versioned(proof: ReaderSnapshot, action: string, version: string,
    body: ArchiveObject, accept: (wire: ArchiveObject) => boolean, result: string): Promise<string> {
    const target = new SessionTarget(proof.verifiedSession);
    if (target.provider !== 'codex' || !commandVersion.test(version)) { return 'blocked'; }
    const parent = proof.sideParent ? new SessionTarget(proof.sideParent) : null;
    const ledger = new CommandLedger(this.archive, this.account, proof, this.current);
    let path = action === 'model-choice' ? target.modelPath(version, false) : this.route(target, action);
    body['account'] = proof.draftAccount;
    if (parent) {
      path = this.route(parent, 'side-chat');
      body['action'] = action; body['id'] = target.id; body['temporary'] = proof.temporary;
      body['parentAccount'] = proof.parentAccount; body['version'] = version;
    }
    return this.dispatch(proof, path, body, () => ledger.change((record: ArchiveObject): boolean => {
      const key = action + ':' + version;
      if (record[action] === version || record[key]) { return false; }
      record[key] = true;
      return true;
    }), async (wire: ArchiveObject) => accept(wire) ? result :
      action === 'reply-request' && wire['status'] === 'submitted' ? 'mismatch' : 'unknown');
  }
  private async dispatchWeb(fresh: ReaderSnapshot, action: string, fields: ArchiveObject, success: string): Promise<string> {
    const target = new SessionTarget(fresh.verifiedSession);
    if (target.provider !== 'deepseek' || !commandVersion.test(fresh.webVersion) || fresh.sideParent) { return 'blocked'; }
    const id = util.generateRandomUUID(), ledger = new CommandLedger(this.archive, this.account, fresh, this.current);
    const key = 'web:' + action + ':' + fresh.webVersion + ':' + String(fields['requestId'] || fields['queueId'] || fields['taskId'] || '');
    const body = commandCopy(fields);
    body['id'] = id; body['sessionId'] = target.id; body['webAccount'] = fresh.draftAccount; body['webVersion'] = fresh.webVersion;
    return this.dispatch(fresh, this.route(target, action), body,
      () => ledger.change((record: ArchiveObject): boolean => {
        if (record[key]) { return false; }
        record[key] = id; return true;
      }), async (wire: ArchiveObject): Promise<string> => {
        if (wire['id'] !== id || wire['status'] !== 'accepted' ||
            action === 'access' && wire['mode'] !== body['mode'] || action === 'settings' &&
              (wire['model'] !== body['model'] || !!body['effort'] && wire['effort'] !== body['effort'])) { return 'unknown'; }
        const done = await ledger.change((record: ArchiveObject): boolean => {
          if (record[key] !== id) { return false; }
          record[key] = null; return true;
        });
        return done ? success : 'unknown';
      });
  }
  async webAction(proof: ReaderSnapshot, action: string, fields: ArchiveObject): Promise<string> {
    if (!proof.webVersion || !['continue', 'queue-action', 'stop-task'].includes(action)) { return 'blocked'; }
    const payload = commandCopy(fields);
    return this.once(proof, async (): Promise<string> => {
      const fresh = await this.verify(proof);
      if (fresh.webVersion !== proof.webVersion || action === 'continue' && !fresh.webContinue ||
          action === 'queue-action' && (!fresh.webQueueActions || !fresh.webQueue.some((row: ArchiveObject) =>
            row['id'] === payload['queueId'] && row['version'] === payload['itemVersion'] && row['placement'] === 'queued'))) {
        return 'blocked';
      }
      return this.dispatchWeb(fresh, action, payload, 'submitted');
    });
  }
  async control(proof: ReaderSnapshot, card: Approval | null, reply: ArchiveObject | null): Promise<string> {
    const version = card ? card.version : proof.stopVersion, request = card?.id || '';
    if (card ? !reply || !proof.approvals.some((item: Approval) => item.id === request && item.version === version) ||
        !!proof.sideParent && (!!card.plan || card.asynchronous) : !proof.activeTurn || !version) { return 'blocked'; }
    const response = reply ? commandCopy(reply) : null;
    return this.once(proof, async (): Promise<string> => {
      const fresh = await this.verify(proof);
      if (fresh.activeTurn !== proof.activeTurn || (card ?
          !fresh.approvals.some((item: Approval) => item.id === request && item.version === version) :
          fresh.stopVersion !== version)) { return 'blocked'; }
      if (response?.['sketch']) {
        if (!card?.png || card.sketchDraft || fresh.sideParent || card.expires * 1000 <= Date.now() ||
            response['sketch'] !== card.sketch || response['submission'] !== card.submission ||
            !/^[a-f0-9-]{36}$/.test(card.submission) || !fresh.approvals.some((item: Approval) =>
              card.sameSketch(item))) { return 'blocked'; }
        const png = card.png;
        const target = new SessionTarget(fresh.verifiedSession), cookie = DeviceBinding.cookies(this.base);
        const csrf = await this.reader.commandAccess(fresh, cookie);
        const digest = await Digest.sha256(new Uint8Array(png));
        const path = '/api/sketch-upload?grant=' + card.sketch + '&account=' + fresh.draftAccount +
          '&submission=' + card.submission + '&client=' + target.provider + '&sid=' + encodeURIComponent(target.id) +
          '&host=' + encodeURIComponent(target.host);
        if (!this.valid(fresh) || cookie !== DeviceBinding.cookies(this.base) || card.png !== png ||
            card.expires * 1000 <= Date.now() || response['submission'] !== card.submission) { return 'blocked'; }
        const readOnly = card.uploading; card.uploading = true;
        const result = await this.http.request(this.base, path, cookie, 8192, undefined, readOnly ? undefined : png,
          readOnly ? {} : { 'X-CSRF-Token': csrf });
        if (result.status !== 200 || !this.valid(fresh) || cookie !== DeviceBinding.cookies(this.base)) { return 'blocked'; }
        const row = JSON.parse(util.TextDecoder.create('utf-8').decodeToString(result.data)) as ArchiveObject;
        if (card.png !== png || card.expires * 1000 <= Date.now() || card.submission !== response['submission'] ||
            row['sha256'] !== digest || row['size'] !== card.png.byteLength || row['image'] !== 'image/png') { return 'blocked'; }
      }
      if (fresh.webVersion) {
        const fields: ArchiveObject = {};
        if (response?.['sketch']) { fields['sketch'] = response['sketch']; fields['submission'] = response['submission']; }
        if (card && response) {
          fields['requestId'] = request;
          if (response['decision']) { fields['decision'] = response['decision']; }
          if (response['answers']) {
            const raw = response['answers'] as ArchiveObject, answers: ArchiveObject = {};
            Object.keys(raw).forEach((name: string) => { answers[name] = { 'answers': raw[name] } as ArchiveObject; });
            fields['answers'] = answers;
          }
        }
        return this.dispatchWeb(fresh, card ? 'respond' : 'stop', fields, 'requested');
      }
      const body: ArchiveObject = { 'version': version };
      if (card) { body['requestId'] = request; body['response'] = response; }
      if (!card || fresh.sideParent) { body['turnId'] = fresh.activeTurn; }
      const target = new SessionTarget(fresh.verifiedSession);
      return this.versioned(fresh, card ? 'reply-request' : 'interrupt-turn', version, body,
        (wire: ArchiveObject): boolean => wire['status'] === (card ? 'submitted' : 'requested') &&
        (!fresh.sideParent || (wire['id'] === target.id && wire['turnId'] === fresh.activeTurn && wire['version'] === version)) &&
        (card ? wire['version'] === version : wire['turnId'] === fresh.activeTurn), 'requested');
    });
  }
  async composerAction(proof: ReaderSnapshot, action: string, objective: string): Promise<string> {
    const target = new SessionTarget(proof.verifiedSession), version = proof.composerVersion;
    const compact = action === 'compact', writing = action === 'create' || action === 'edit';
    if ((target.provider !== 'codex' && !proof.webVersion) || target.host !== 'local' || proof.sideParent || proof.temporary ||
        !commandVersion.test(version) || (writing ? !objective.trim() || objective.length > 4000 : !!objective)) {
      return 'blocked';
    }
    return this.once(proof, async (): Promise<string> => {
      const fresh = await this.verify(proof);
      if (fresh.composerVersion !== version || fresh.activeTurn !== proof.activeTurn ||
          (compact ? !fresh.canCompact : !fresh.canGoal || !goalActions(fresh.goalStatus, fresh.modes.includes('send')).includes(action))) {
        return 'blocked';
      }
      const id = util.generateRandomUUID(), ledger = new CommandLedger(this.archive, this.account, fresh, this.current);
      if (fresh.webVersion) {
        const fields: ArchiveObject = {};
        if (!compact) {
          fields['operation'] = action === 'create' ? 'set' : action === 'cancel' ? 'clear' : action;
          if (writing) { fields['objective'] = objective; }
          if (fresh.webGoal) { fields['expected'] = fresh.webGoal; }
        }
        return this.dispatchWeb(fresh, compact ? 'compact' : 'goal', fields, 'submitted');
      }
      const key = 'composer:' + action + ':' + version;
      const body: ArchiveObject = { 'action': action, 'objective': objective, 'version': version, 'id': id,
        'account': fresh.draftAccount };
      return this.dispatch(fresh, this.route(target, 'composer-action'), body,
        () => ledger.change((record: ArchiveObject): boolean => {
          if (record[key]) { return false; }
          record[key] = id; return true;
        }), async (wire: ArchiveObject): Promise<string> => {
          const expected = compact ? 'accepted' : action === 'cancel' ? 'cancelled' :
            action === 'pause' || action === 'edit' ? 'paused' : 'active';
          return wire['id'] === id && wire['sessionId'] === target.id && wire['status'] === expected &&
            (compact || wire['confirmed'] === true) ? 'submitted' : 'unknown';
        });
    });
  }
  private permissionPath(proof: ReaderSnapshot): string {
    const target = new SessionTarget(proof.verifiedSession);
    if (target.provider === 'deepseek' && proof.webVersion && proof.permissionRuntime === 'dsh' &&
        proof.modes.includes('send') && this.valid(proof)) { return this.route(target, 'access'); }
    if (target.provider !== 'codex' || target.host !== 'local' || proof.sideParent || proof.temporary ||
        !['desktop', 'cli'].includes(proof.permissionRuntime) || !proof.permissionMode || proof.activeTurn ||
        !proof.modes.includes('send') || !this.valid(proof)) { throw new Error('此对话无法更改权限'); }
    return this.route(target, 'permissions');
  }
  async permissions(proof: ReaderSnapshot): Promise<PermissionCatalog> {
    const path = this.permissionPath(proof), cookie = DeviceBinding.cookies(this.base);
    if (!cookie) { throw new Error('连接已变化'); }
    const result = await this.http.json(this.base, path, cookie) as ArchiveObject;
    const fresh = await this.verify(proof);
    if (this.permissionPath(fresh) !== path || fresh.permissionRuntime !== proof.permissionRuntime ||
        fresh.permissionMode !== proof.permissionMode || fresh.modelVersion !== proof.modelVersion ||
        cookie !== DeviceBinding.cookies(this.base)) { throw new Error('请重新核对权限'); }
    return new PermissionCatalog(result, fresh.permissionMode, !!fresh.webVersion);
  }
  async permission(proof: ReaderSnapshot, preset: string, confirmed: boolean, shown?: PermissionCatalog): Promise<string> {
    return this.once(proof, async (): Promise<string> => {
      if (preset === 'full-access' && !confirmed) { return 'blocked'; }
      const catalog = await this.permissions(proof);
      if (!catalog.allows(preset)) { return 'blocked'; }
      if (proof.webVersion) {
        if (!confirmed || !shown || !catalog.sameChoice(shown, preset)) { return 'blocked'; }
        return this.dispatchWeb(proof, 'access', { 'mode': preset }, 'applied');
      }
      return this.dispatch(proof, this.permissionPath(proof),
        { 'preset': preset, 'confirmed': preset === 'full-access' && confirmed, 'expectedRuntime': proof.permissionRuntime },
        async (): Promise<boolean> => this.valid(proof),
        async (wire: ArchiveObject): Promise<string> => wire['applied'] === true && wire['confirmed'] === true &&
          wire['permissionMode'] === preset ? 'applied' : 'unknown');
    });
  }
  async model(proof: ReaderSnapshot, catalog: string, model: string, effort: string): Promise<string> {
    return this.once(proof, async (): Promise<string> => {
      const fresh = await this.verify(proof), version = proof.modelVersion;
      if (!version || !commandVersion.test(catalog) || fresh.modelVersion !== version ||
          fresh.model !== proof.model || fresh.effort !== proof.effort || !model || proof.temporary && !effort) { return 'blocked'; }
      const target = new SessionTarget(fresh.verifiedSession);
      if (fresh.webVersion) {
        if (catalog !== fresh.webVersion) { return 'blocked'; }
        return this.dispatchWeb(fresh, 'settings', { 'model': model, 'effort': effort }, 'applied');
      }
      return this.versioned(fresh, 'model-choice', version, { 'catalog': catalog, 'model': model, 'effort': effort },
        (wire: ArchiveObject): boolean => wire['status'] === 'applied' && wire['version'] === version &&
          (!fresh.sideParent || (wire['host'] === target.host && wire['id'] === target.id &&
           wire['parentId'] === new SessionTarget(fresh.sideParent).id && wire['temporary'] === fresh.temporary)), 'applied');
    });
  }
  async sideLifecycle(proof: ReaderSnapshot, action: string, child: string, closeVersion: string): Promise<string> {
    return this.once(proof, async (): Promise<string> => {
      const fresh = await this.verify(proof), parent = new SessionTarget(fresh.verifiedSession);
      parent.sideList();
      const ending = action === 'end-temporary', temporary = action === 'create-temporary';
      if (fresh.sideParent || !fresh.sideChats || !commandVersion.test(fresh.sideVersion) ||
          fresh.sideVersion !== proof.sideVersion || (!ending && !temporary && action !== 'create') ||
          (ending ? !childId.test(child) || child === parent.id || !commandVersion.test(closeVersion) :
            !!child || !!closeVersion)) { return 'blocked'; }
      const body: ArchiveObject = { 'action': action, 'account': fresh.draftAccount, 'version': fresh.sideVersion };
      const attempt = util.generateRandomUUID();
      let previousChildren: SideThread[] = [];
      let temporaryRecord: CommandLedger | null = null;
      if (ending || temporary) {
        const list = await this.reader.sideDirectory(fresh);
        const found = list?.items.find((item: SideThread) => item.temporary &&
          (!ending || new SessionTarget(item.session).id === child));
        if (!list || list.denied || list.message || (ending ? !found || found.closeVersion !== closeVersion :
            !!found && !list.multipleTemporary)) { return 'blocked'; }
        if (temporary && list.multipleTemporary) {
          body['newTemporary'] = true; previousChildren = list.items;
        }
        if (ending && found) {
          const scope = new ReaderSnapshot();
          scope.sideParent = fresh.verifiedSession; scope.parentAccount = fresh.draftAccount;
          scope.verifiedSession = found.session; scope.draftGateway = fresh.draftGateway;
          scope.draftAccount = 'temporary:' + child; scope.temporary = true;
          temporaryRecord = new CommandLedger(this.archive, this.account, scope, this.current);
          if ((await temporaryRecord.read())['pending']) { return 'blocked'; }
        }
      }
      if (ending) { body['id'] = child; body['closeVersion'] = closeVersion; }
      else { body['creationId'] = attempt; }
      const ledger = new CommandLedger(this.archive, this.account, fresh, this.current);
      return this.dispatch(fresh, this.route(parent, 'side-chat'), body, () => ledger.change((record: ArchiveObject): boolean => {
        if (record['mutation']) { return false; }
        record['mutation'] = attempt; return true;
      }), async (wire: ArchiveObject): Promise<string> => {
        const id = wire['id'] as string;
        if (wire['host'] !== parent.host || wire['parentId'] !== parent.id || !childId.test(id) || id === parent.id ||
            previousChildren.some((item: SideThread) => new SessionTarget(item.session).id === id) ||
            (ending ? id !== child || wire['closed'] !== true : (wire['temporary'] ?? false) !== temporary)) { return 'unknown'; }
        if (temporaryRecord) {
          await temporaryRecord.change((record: ArchiveObject): boolean => {
            record['sideDraft'] = null; record['editor'] = null; return true;
          });
        }
        if (!await ledger.change((record: ArchiveObject): boolean => {
          if (record['mutation'] !== attempt) { return false; }
          record['mutation'] = null; return true;
        })) { return 'unknown'; }
        return ending ? 'closed' : JSON.stringify([parent.provider, parent.host, id]);
      });
    });
  }
  async queueRecord(proof: ReaderSnapshot, operation: string, attempt: string,
    previous: ArchiveObject | null, next: ArchiveObject | null): Promise<string> {
    if (!this.valid(proof) || !childId.test(attempt) || operation === 'release') { return ''; }
    const ledger = new CommandLedger(this.archive, this.account, proof, this.current);
    if (operation === 'read') {
      const data = await ledger.read(), pending = data['pending'] as ArchiveObject | null;
      return JSON.stringify({ 'editor': data['editor'] || null, 'pending': pending ? [pending] : [] } as ArchiveObject);
    }
    const saved = await ledger.change((data: ArchiveObject): boolean => {
      if (operation === 'ignore-local') {
        const item = data['pending'] as ArchiveObject | null;
        if (!previous || next || !item || item['token'] !== previous['token'] || item['id'] !== previous['id'] ||
            item['source'] !== previous['source'] || data['editor']) { return false; }
        data['pending'] = null; return true;
      }
      if (operation !== 'save' || JSON.stringify(data['editor'] ?? null) !== JSON.stringify(previous) ||
          (next && (next['operation'] !== 'edit' || next['sourceId'] !== next['id'] || !childId.test(next['id'] as string) ||
          typeof (next['body'] as ArchiveObject)?.['text'] !== 'string' ||
          !['editing', 'unknown'].includes(next['status'] as string)))) { return false; }
      data['editor'] = next; return true;
    });
    return saved ? 'saved' : '';
  }
  // A side submission has its own receipt namespace. A root submission
  // moves its exact saved input to 'checking' in the same CAS as the claim.
  async send(proof: ReaderSnapshot, body: ArchiveObject, claim: () => Promise<boolean>,
    settle: (status: string) => Promise<boolean>, queued: boolean = false, check: boolean = false,
    operation?: GatewayOperation): Promise<string> {
    const payload = commandCopy(body), id = payload['id'] as string, mode = payload['mode'] as string;
    if (!childId.test(id) || !['send', 'queue', 'steer'].includes(mode) ||
        typeof payload['text'] !== 'string' || (payload['text'] as string).length > 100000) { return 'blocked'; }
    const checks: GatewayReadBatch | undefined = !proof.sideParent && mode === 'send' ? {} : undefined;
    return this.once(proof, async (): Promise<string> => {
      operation?.mark('verify');
      const lookup: SendLookup | undefined = checks && !check && !queued ?
        { id: id, account: proof.draftAccount, cookie: DeviceBinding.cookies(this.base) } : undefined;
      const fresh = await this.verify(proof, true, operation, checks, lookup), target = new SessionTarget(fresh.verifiedSession);
      operation?.mark('verified');
      const side = !!fresh.sideParent;
      if (target.deepseek && !check) {
        if (side || !proof.modes.includes(mode) || proof.webVersion !== fresh.webVersion) { return 'blocked'; }
        if (!fresh.webVersion && (mode !== 'send' ||
            Object.keys(payload).some((key: string) => !['id', 'mode', 'text'].includes(key)))) { return 'blocked'; }
      }
      if (!check && (side ? fresh.sideTurn !== proof.sideTurn || !fresh.sideModes.includes(mode) :
          fresh.activeTurn !== proof.activeTurn || !fresh.modes.includes(mode) ||
          (payload['workMode'] === 'plan' && !fresh.canPlan) ||
          ((payload['skills'] as string[])?.length && !fresh.canSelectSkills))) { return 'blocked'; }
      let path = this.route(target, 'send');
      if (target.provider !== 'codex') { payload['sessionId'] = target.id; }
      if (fresh.webVersion && mode !== 'send') {
        payload['webVersion'] = fresh.webVersion; payload['webAccount'] = fresh.draftAccount;
      }
      const verified = async (status: string): Promise<string> => {
        const accepted = ['accepted', 'queued', 'sent', 'delivered', 'ready'].includes(status);
        if (!accepted && !['rejected', 'failed', 'withdrawn', 'cancelled'].includes(status)) { return 'unknown'; }
        if (!await settle(accepted ? 'confirmed' : 'failed')) { return 'unknown'; }
        operation?.mark('settled');
        return accepted ? 'submitted' : 'review';
      };
      if (!side && mode === 'send') {
        // The delivery endpoint checks gateway and account inside the
        // existing gateway operation. A checking row can *only* perform GET.
        payload['sessionId'] = target.id;
        path = this.route(target, 'delivery') + '&id=' + id + '&account=' + fresh.draftAccount +
          '&gatewayId=' + encodeURIComponent(this.account.gateway);
        const cookie = DeviceBinding.cookies(this.base);
        if (lookup && lookup.cookie !== cookie) { return 'blocked'; }
        const receipt = lookup?.requested ? lookup.receipt :
          await this.http.json(this.base, path, cookie, undefined, {}, operation, checks) as ArchiveObject;
        if (!receipt || (lookup?.requested && receipt['id'] !== id) || !this.valid(fresh) || !cookie || cookie !== DeviceBinding.cookies(this.base) ||
            receipt['deliveryVersion'] !== 1 || receipt['account'] !== fresh.draftAccount) { return 'blocked'; }
        if (check || receipt['status'] !== 'notFound') {
          if (!check && !queued) { return 'blocked'; }
          // A previous client may already have dispatched this ID. Freeze
          // the pending entry even if a later GET cannot find the receipt.
          if (!check && !await claim()) { return 'blocked'; }
          return verified(receipt['status'] as string);
        }
        if (receipt['ready'] !== true) {
          // A verified negative preflight has not claimed or sent this input.
          return !queued && receipt['ready'] === false ? 'waiting' : 'blocked';
        }
      } else if (check) {
        if (side || target.provider !== 'codex') { return 'unknown'; }
        const result = await this.reader.messageQueue(fresh, this.current, id);
        const rows = result['receipts'] as ArchiveObject[];
        return this.valid(fresh) && Array.isArray(rows) && rows.length === 1 && rows[0]['id'] === id ?
          verified(rows[0]['status'] as string) : 'unknown';
      }
      return this.dispatch(fresh, path, payload, claim, async (wire: ArchiveObject): Promise<string> =>
        wire['id'] === id ? verified(wire['status'] as string) : 'unknown', operation, checks);
    }, checks);
  }
}
