import { ReadingProbe } from '../services/ReadingProbe';
import { SessionWindow } from '../services/SessionWindow';
import { BackgroundSession, BackgroundTarget } from '../services/BackgroundSession';
import { SessionRuntime, SessionTargets } from '../services/SessionRuntime';
import { WindowBackdrop } from './WindowBackdrop';
import { ReadingRow } from '../services/ArchiveReader';
import { LocalChat } from '../services/StartupReading';
import { PageHeading, SurfaceMessage, BrandHeading, ChatOpening } from './VisualFrame';
import { SessionSubscription } from '../services/SessionSubscription';
import { RecoveryPanel } from './RecoveryPanel';
import { SideTransfer } from '../services/SideTransfer';
import { ProjectDownload } from '../services/ProjectTools';
import { WorkspacePreferences } from '../services/WorkspacePreferences';
import { Approval } from '../services/Approval';
import { DraftTransfer } from '../services/DraftTransfer';
import { ReadingStyle } from '../services/ArchiveReader';
import { ReadingMetrics } from '../services/ReadingMetrics';
import { WorkspacePage } from './WorkspacePage';
import { OnlineReader, ReaderSnapshot, SessionTarget } from '../services/OnlineReader';
import { TypeScale, PageMetrics } from './TypeScale';
import { LengthMetrics } from '@kit.ArkUI';
import { ActionButton } from './ActionButton';
import { PrivateNetwork } from '../services/PrivateNetwork';
import { AssistantNavigation } from '../services/AssistantNavigation';
import { AssistantWelcome } from './AssistantWelcome';
import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { statfs } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { ComputerStore } from '../services/ComputerStore';
import { GatewayUrl } from '../services/GatewayUrl';
import { GatewayHttp } from '../services/GatewayHttp';
import { DocumentGuard } from '../services/DocumentGuard';
import { NativePreferences } from '../services/NativePreferences';
import { AttachmentDownload, DownloadState } from '../services/AttachmentDownload';
import { RdbArchiveDatabase } from '../services/ArchiveDatabase';
import { OfflineArchive, ArchiveAccount, ArchiveObject } from '../services/OfflineArchive';
import { DeviceAuthentication } from '../services/DeviceAuthentication';
import { NativeReadingPage } from './ReadingPage';
import { DeviceBinding } from '../services/DeviceBinding';
import { NetworkPolicy } from '../services/NetworkPolicy';
import { HistoryTransfer } from '../services/HistoryTransfer';
import { NotificationRoute } from '../services/NotificationRoute';
import { TaskNotifications } from '../services/TaskNotifications';

import { NativeIdentity } from '../services/NativeIdentity';
import { TerminalOwnership } from '../services/TerminalOwnership';
import { CommandLedger, NativeCommands } from '../services/NativeCommands';
import { NewConversation } from './NewConversation';

@Entry
@Component
struct Index {
  private initialSession: string = '';
  // ArkUI component accessors can disappear from a generated HAP. Resolve
  // ownership through ordinary methods on every read, including callbacks.
  private targets(): SessionTargets { return this.runtime.targets(this.windowTicket); }
  private selectSession(key: string): void {
    const targets = this.runtime.targets(this.windowTicket);
    if (targets.selected && targets.selected !== key) { this.runtime.clearEditors(this.windowTicket); }
    targets.selected = key;
  }
  private migrationHold: boolean = false;
  private terminals: TerminalOwnership = new TerminalOwnership();
  @State creationEntry: string = '';
  @State creationHost: string = '';
  private receiveCreated: ((session: string) => void) | null = null;
  private applyTheme(mode: string): void {
    const app = (getContext(this) as common.UIAbilityContext).getApplicationContext();
    app.setColorMode(mode === 'dark' ? ConfigurationConstant.ColorMode.COLOR_MODE_DARK :
      mode === 'light' ? ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT : ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET);
  }
  private metrics: ReadingMetrics = new ReadingMetrics();
  @State diagnostics: string = '';
  @State recoverySaving: boolean = false;
  private closeDiagnostics(): void {
    if (!this.recoverySaving) { this.diagnostics = ''; }
  }
  private navigation: AssistantNavigation = new AssistantNavigation();
  @State choosingComputer: boolean = false;
  @State target: string = '';
  @State failure: string = '';
  @State licenseText: string = '';
  private booting: boolean = false;
  private firstConnection: boolean = true;
  @State launchChat: LocalChat | null = null;
  @State startingChat: boolean = true;
  @State localResume: boolean = false;
  @State checkingLocal: boolean = false;
  private runtime: SessionRuntime = SessionRuntime.shared;
  private windowTicket: number = 0;
  @State launchOffline: boolean = false;
  private launchGeneration: number = 0;
  private launchRead: Promise<void> | null = null;
  private clearLaunch(): void {
    this.launchRead = null;
    if (this.startingChat && !this.workspaceOpen && !this.connected) {
      this.checkingLocal = false; this.cover = false;
    }
    this.launchGeneration++; this.launchChat = null; this.startingChat = false; this.launchOffline = false;
  }
  // Keep the reader and its editor mounted while the encrypted projection is
  // rechecked. Neither a saved route nor a retained page is an online grant.
  private async resumeLaunch(): Promise<void> {
    const prior = this.launchChat, base = this.target, generation = ++this.launchGeneration;
    const current = (): boolean => generation === this.launchGeneration && this.foreground() &&
      this.startingChat && this.target === base && this.launchChat === prior && !this.workspaceOpen &&
      !this.connected && !this.recordsOpen && !NotificationRoute.pending;
    if (!current()) { return; }
    const fresh = this.archiveReady && this.prefs.enabled('preview') ?
      await LocalChat.load(this.archive, this.archiveReady, base, current).catch(() => null) : null;
    if (!current()) { return; }
    if (!prior && !fresh && this.network.available && !this.cancelled) {
      this.checkingLocal = false; this.cover = false;
      this.continueLaunch(); return;
    }
    if (!fresh || !this.prefs.enabled('preview') || (prior && (!prior.matches(fresh.owner) ||
        prior.page.session !== fresh.page.session || prior.page.synced !== fresh.page.synced ||
        prior.page.previewOwner !== fresh.page.previewOwner))) {
      this.showFailure('请重新连接并核对本机记录'); return;
    }
    if (!prior) { this.launchChat = fresh; this.applyTheme(fresh.page.display['theme'] || 'system'); }
    this.checkingLocal = false; this.cover = false;
    this.metrics?.mark('本机恢复可读');
    this.continueLaunch();
  }
  private continueLaunch(): void {
    if (this.foreground() && this.startingChat && this.launchOffline && !this.checkingLocal &&
        !this.opening && !this.connected && !this.cancelled && this.network.available && !NotificationRoute.pending) {
      this.connect(this.target, '', 'local', false, true);
    }
  }
  private prepareChat(base: string): void {
    const generation = ++this.launchGeneration;
    this.startingChat = true;
    const current = (): boolean => this.launchGeneration === generation && this.foreground() &&
      this.target === base && !this.failure && !this.cancelled && !NotificationRoute.pending &&
      !this.workspaceOpen && !this.recordsOpen && this.privateMessage !== 'login' && this.prefs.enabled('preview');
    if (!this.archiveReady || !current()) { return; }
    this.launchRead = LocalChat.load(this.archive, this.archiveReady, base, current).then(chat => {
      if (!chat || !current() || (this.connectedAccount && !chat.matches(this.connectedAccount))) { return; }
      this.metrics?.mark('本机候选就绪');
      this.launchChat = chat;
      this.applyTheme(chat.page.display['theme'] || 'system');
    }).catch(() => {});
  }
  private saveChat(proof: ReaderSnapshot, visible: ReadingRow[]): void {
    const account = this.connectedAccount, selected = this.workspaceCurrent, base = this.activeOrigin;
    if (!account || !selected() || proof.denied || proof.temporary || proof.sideParent) { return; }
    const generation = this.runtime.generation, binding = DeviceBinding.revision, target = proof.verifiedSession;
    const valid = (): boolean => this.runtime.owns(this.windowTicket) &&
      this.runtime.generation === generation + (this.runtime.visible ? 0 : 1) &&
      this.workspaceCurrent === selected && this.connectedAccount === account && account.status === 'valid' &&
      this.identity.owns(account, base) && DeviceBinding.revision === binding &&
      !proof.denied && proof.verifiedSession === target && this.targets().selected === target &&
      this.activeOrigin === base && !NotificationRoute.pending && this.prefs.enabled('preview');
    this.backgroundSession.save(proof, valid, selected, (current: () => boolean) =>
      LocalChat.save(this.archive, account, base, proof, current, visible)).catch(() => {});
  }
  private backgroundSession: BackgroundSession = new BackgroundSession();
  @State backgroundResult: string = '';
  private coldWorkspace: boolean = false;
  private preparing: boolean = false;
  private initialization: number = 0;
  private archiveReady: Promise<boolean> | null = null;
  private alertsReady: Promise<boolean> | null = null;
  private authorization: number = 0;
  @State cover: boolean = false;
  @State reconnectText: string = '';
  private cancelled: boolean = false;
  private loadingTimer: number = -1;
  private privateNet: PrivateNetwork = new PrivateNetwork();
  @State privatePage: boolean = false;
  @State privateMessage: string = '';
  @State privateInput: string = '';
  @State reconnecting: boolean = false;
  private networkTimer: number = -1;
  private networkRoute: string = '';
  private notificationRevision: number = 0;
  private notificationTap = (): void => { this.openNotification().catch(() => { this.toast('无法打开通知对应的聊天'); }); };
  @State addresses: string[] = [];
  @State activeOrigin: string = '';
  @State connected: boolean = false;
  @State ready: boolean = false;
  @State opening: boolean = false;
  @State errorText: string = '';
  @State renaming: string = '';
  @State computerName: string = '';
  @State downloadIdentity: string = '';
  @State savingDownload: boolean = false;
  @State download: DownloadState = new DownloadState();
  private displayOptions: WorkspacePreferences | null = null;
  @State workspaceOpen: boolean = false;
  @State connectedAccount: ArchiveAccount | null = null;
  private streams: Map<string, SessionSubscription> = new Map();
  private sideHint: (changed: boolean) => void = () => {};
  private editableSession: string = '';
  @State private liveSideVersion: string = '';
  private receiveHint: (changed: boolean) => void = () => {};
  private workspaceCurrent: () => boolean = () => false;
  private archiveDisplay: Record<string, string> = {};
  @State reading: ArchiveAccount | null = null;
  private onlineReader: OnlineReader | null = null;
  private readerBack: () => void = () => {};
  @State readerCovered: boolean = false;
  private flushReading: () => Promise<boolean> = async () => true;
  private checkReading: () => Promise<boolean> = async () => true;
  private pendingDraft: Promise<boolean> | null = null;
  private coverLocalReader(): void {
    if (!this.reading || this.reading.status !== 'valid' || !this.recordsOpen || this.connected ||
        this.workspaceOpen || this.opening || this.onlineReader) { this.closeReader(); return; }
    this.readerCovered = true;
    this.pendingDraft = this.flushReading().catch(() => false);
  }
  private async resumeLocalReader(): Promise<void> {
    const account = this.reading, revision = this.recordRevision;
    if (!account || !this.readerCovered || !this.foreground()) { return; }
    const current = (): boolean => this.reading === account && this.readerCovered && this.foreground() &&
      revision === this.recordRevision && this.recordsOpen && !this.connected && !this.opening;
    try {
      const saved = await this.pendingDraft;
      if (!current()) { return; }
      const valid = await this.checkReading();
      const checked = await this.archive.serial(() => this.archive.current(account)) as ArchiveAccount;
      if (!current()) { return; }
      if (valid && checked.revision === account.revision) {
        this.readerCovered = false; this.pendingDraft = null;
        if (saved === false) { this.toast('请核对本机草稿的保存状态'); }
        return;
      }
    } catch { /* Never reveal a stale account or clear revision. */ }
    if (current()) { this.closeReader(); this.toast('本机记录已变化，请重新选择'); }
  }
  private recordRevision: number = 0;
  @State recordsOpen: boolean = false;
  @State offlineAccounts: ArchiveAccount[] = [];
  @State alertsEnabled: boolean = false;
  @State savingAlerts: boolean = false;
  private database: RdbArchiveDatabase = new RdbArchiveDatabase();
  private archive: OfflineArchive = new OfflineArchive(this.database);
  private store: ComputerStore = new ComputerStore();
  private prefs: NativePreferences = new NativePreferences();
  private notifications: TaskNotifications = new TaskNotifications();
  private guard: DocumentGuard = new DocumentGuard();

  private identity: NativeIdentity = new NativeIdentity(this.archive, this.guard);
  private network: NetworkPolicy = new NetworkPolicy(() => { this.networkChanged(); });
  private transfer: HistoryTransfer = new HistoryTransfer(this.archive, this.network,
    () => statfs.getFreeSizeSync((getContext(this) as common.UIAbilityContext).filesDir), () => { this.toast('无法保存附件，请重试'); });
  private downloads: AttachmentDownload = new AttachmentDownload(state => {
    const copy = new DownloadState();
    copy.phase = state.phase; copy.name = state.name; copy.bytes = state.bytes;
    copy.total = state.total; copy.speed = state.speed; copy.error = state.error; copy.restart = state.restart; this.download = copy;
  });
  private foreground(): boolean { return this.runtime.visible && this.runtime.owns(this.windowTicket); }
  private foregroundChanged = (foreground: boolean): void => {
    if (!this.runtime.owns(this.windowTicket)) { return; }
    this.runtime.visibility(foreground);
    if (foreground) { this.metrics.begin('回前台'); }

    if (!foreground) {
      let targets: BackgroundTarget[] = [];
      try {
        if (this.workspaceOpen && this.connected && !this.cover) {
          const current = this.targets();
          targets = BackgroundTarget.capture(current.selected, current.rootView?.() || null, current.sideView?.() || null);
        }
      } catch { /* A disappearing view cannot block transport shutdown. */ }
      const launch = this.startingChat && !!this.target && !this.workspaceOpen && !this.recordsOpen &&
        (!this.connected || this.opening) && !this.failure && !NotificationRoute.pending && this.privateMessage !== 'login';
      if (launch) {
        this.launchGeneration++; this.launchOffline = true; this.launchRead = null;
        if (this.connected) {
          this.connected = false; this.authorization++; this.connectedAccount = null;
          this.identity.detach(); this.notifications.detach();
        }
      }
      else if (this.target || this.workspaceOpen) { this.clearLaunch(); }
      this.localResume = false;
      if (this.target) { this.firstConnection = false; }
      this.coldWorkspace = false;
      if (!this.workspaceOpen && !launch) { this.recordRevision++; this.coverLocalReader(); }
      this.checkingLocal = this.workspaceOpen || launch;
      this.cover = this.connected || launch;
      this.pauseWrites(); this.identity.cancelResume(); this.privateNet.suspend();
      this.notifications.visibility(false); this.downloads.pause(); clearTimeout(this.networkTimer); this.network.stop();
      this.backgroundSession.hide(this.prefs.backgroundMode(), targets);
    } else {
      this.backgroundResult = this.backgroundSession.resume();
      this.privateNet.resume(); this.updateForeground(); this.resumeLocalReader();
      if (this.cover && this.connected && this.workspaceOpen) {
        this.checkLocalReading(this.activeOrigin, this.guard.generation);
      }
      if (this.cover && this.startingChat && !this.connected) { this.resumeLaunch(); }
      const cycle = this.runtime.generation;
      this.network.start().then(() => {
        if (!this.runtime.current(this.windowTicket, cycle)) { return; }
        this.startWorkspace(); this.resumePrivate(); this.notificationTap();
      }).catch(() => {
        if (this.runtime.current(this.windowTicket, cycle) && !this.startingChat) { this.holdWorkspace('无法读取网络状态'); }
      });
    }
    this.updateForeground();
  };
  private pauseWrites(): void {
    this.runtime.blocked = true; this.coldWorkspace = false;
    for (const stream of this.streams.values()) { stream.cancel(); }
    this.streams.clear();
    for (const watch of this.queueWatches.values()) { watch(false); }
    if (this.targets().root) { this.receiveHint(false); }
    if (this.targets().side) { this.sideHint(false); }
  }
  private resumeFeeds: Map<string, () => void> = new Map();
  private resumeWorkspace(): void {
    if (!this.workspaceOpen && !this.recordsOpen) {
      this.initialSession = this.targets().selected;
      this.openWorkspace();
    } else {
      for (const resume of this.resumeFeeds.values()) { resume(); }
      for (const watch of this.queueWatches.values()) { watch(true); }
    }
  }
  private cancelConnection(): void {
     this.metrics?.mark('取消');
    if (!this.launchChat || !this.startingChat) { this.clearLaunch(); }
    else { this.launchOffline = true; }
    this.cancelled = true; this.pendingRoute = false; clearTimeout(this.networkTimer);
    this.privateNet.stop(); this.identity.cancelResume();
    if (this.cover && !this.reconnecting && !this.opening) { this.holdWorkspace('连接已暂停'); }
  }
  private async startPrivate(base: string, cold: boolean = false): Promise<boolean> {
    try {
      this.metrics.mark('开始连接');
      const connected = await this.privateNet.open(getContext(this) as common.UIAbilityContext, base,
        () => this.foreground(), value => {
          if (this.reconnecting && value !== 'login') { this.reconnectText = '正在重新连接'; }
          else if (value === 'login') {
            this.clearLaunch(); this.localResume = false; this.privateMessage = value;
          } else if (!this.startingChat) { this.privateMessage = value; }
        }, undefined, () => cold && this.startingChat && !!this.launchChat && !this.cancelled &&
          this.target === base && this.network.available && !NotificationRoute.pending);
      if (connected) { this.metrics.mark('通道可用'); }
      return connected;
    } catch (e) { this.errorText = (e as Error).message || '无法建立私网连接'; return false; }
    finally { this.privateMessage = ''; }
  }
  // The local check grants reading only. Online proof is still required by
  // workspaceCurrent, all stream owners and every write.
  private checkLocalReading(base: string, generation: number): void {
    const ticket = this.runtime.local(), account = this.reading;
    this.checkingLocal = true;
    // The local check belongs to this foreground document, independently of
    // dial retries. A callback from a previous background cycle is inert.
    this.identity.readable(base, generation).catch(() => false).then(allowed => {
      if (!this.runtime.acceptsLocal(this.windowTicket, ticket)) { return; }
      this.checkingLocal = false;
      if (this.guard.generation !== generation || this.activeOrigin !== base || !this.foreground() ||
          !this.connected || !this.cover || this.privateMessage === 'login') { return; }
      this.localResume = allowed && this.workspaceOpen && !!account && account === this.reading &&
        this.identity.owns(account, base) && !this.creationEntry && !this.choosingComputer && !NotificationRoute.pending;
      if (this.localResume) { this.metrics?.mark('本机恢复可读'); }
    });
  }
  private holdWorkspace(message: string): void {
    if (!this.workspaceOpen || !this.connected) { this.showFailure(message); return; }
    this.cover = true; this.reconnectText = message; this.privateMessage = '';
    if (!this.localResume && !this.checkingLocal) { this.checkLocalReading(this.activeOrigin, this.guard.generation); }
    if (!this.runtime.blocked) { this.pauseWrites(); }
  }
  private retryWorkspace(): void {
    if (!this.cover || this.reconnecting || this.opening || !this.connected || !this.foreground()) { return; }
    this.cancelled = false;
    if (!this.network.available) { this.reconnectText = '网络不可用，恢复后会自动重连'; return; }
    this.resumePrivate();
  }
  private pendingRoute: boolean = false;
  private settleRoute(): void {
    if (!this.pendingRoute || this.opening || this.reconnecting) { return; }
    this.pendingRoute = false;
    if (!this.foreground() || !this.connected) { return; }
    if (!this.network.available || !this.privateNet.routeCurrent()) {
      this.downloads.pause();
      this.notifications.visibility(false); this.privateNet.stop();
    }
    if (this.network.available) { this.resumePrivate(); }
    else if (this.connected) {
      this.pauseWrites();
      if (this.workspaceOpen) { this.holdWorkspace('网络不可用，恢复后会自动重连'); }
      else { this.reconnectText = '网络不可用'; }
    }
  }
  private async resumePrivate(): Promise<void> {
    const base = this.activeOrigin;
    if (!this.foreground() || !this.connected || this.opening || this.reconnecting || this.cancelled || this.recordsOpen ||
        !GatewayUrl.privateRoutes.has(base) || (this.privateNet.connected(base) && !this.runtime.blocked)) { return; }
    const generation = this.guard.generation, revision = this.runtime.begin();
    const current = (): boolean => this.foreground() && this.connected && this.activeOrigin === base &&
      this.guard.generation === generation && this.runtime.current(this.windowTicket, revision);
    this.reconnecting = true; this.cover = true; this.reconnectText = '正在重新连接'; this.errorText = ''; this.pauseWrites();
    try {
      // The optional local check never holds up dialing. A late answer cannot
      // uncover a new document or an interactive authorization screen.
      if (!this.localResume && !this.checkingLocal) { this.checkLocalReading(base, generation); }
      const connected = await this.startPrivate(base);
      if (!current()) { return; }
      if (connected && !this.cancelled) {
        this.reconnectText = '正在核对连接';
        const verified = await this.identity.verifyResume(base, generation);
        if (!current()) { return; }
        if (verified && !this.cancelled && this.privateNet.connected(base)) {
          if (!this.runtime.verified(this.windowTicket, revision)) { return; }
          this.checkingLocal = false; this.cover = false; this.reconnectText = '';
          this.errorText = ''; this.updateForeground();
          this.metrics?.mark('恢复核验通过');
          this.resumeWorkspace();
          return;
        }
        if (!this.cancelled) {
          this.privateNet.stop(); this.identity.detach(); this.notifications.detach();
          this.showFailure('登录状态已变化，请重新连接', true); return;
        }
      }
      this.privateNet.stop();
      this.holdWorkspace(this.cancelled ? '连接已暂停' : '暂时无法连接电脑');
    } catch (error) {
      if (current()) {
        this.privateNet.stop();
        this.holdWorkspace(this.cancelled ? '连接已暂停' :
          (error as Error).message === GatewayHttp.UPGRADE ? GatewayHttp.UPGRADE : '无法核对连接，请重试');
      }
    } finally {
      if (!this.runtime.owns(this.windowTicket)) { return; }
      if (!this.cover) { this.localResume = false; }
      this.reconnecting = false; this.settleRoute();
      if (!this.runtime.blocked) { this.notificationTap(); }
      if (this.foreground() && this.connected && !current() && !this.cancelled) { this.resumePrivate(); }
    }
  }
  private async forgetPrivate(reconnect: boolean = false): Promise<void> {
    const generation = this.guard.generation;
    const confirmed = await this.getUIContext().getPromptAction().showDialog({
      title: '清除本机 Tailscale 身份？',
      message: '下次连接需重新授权。已保存的电脑地址将保留。如需撤销旧节点，请在 Tailscale 管理页移除它。',
      buttons: [{ text: '取消', color: $r('app.color.accent') }, { text: '清除', color: $r('app.color.danger') }]
    }).then(result => result.index === 1).catch(() => false);
    if (!confirmed || this.opening || generation !== this.guard.generation || !this.foreground()) { return; }
    this.downloads.pause(); this.downloadIdentity = '';
    this.connected = false; this.updateForeground(); this.privatePage = false;
    this.revokeEditors();
    this.failure = '需要重新授权私网';
    try {
      this.privateNet.forget(getContext(this) as common.UIAbilityContext);
      this.errorText = ''; this.toast('本机私网身份已清除');
      if (reconnect && this.target) { await this.connect(this.target, '', 'local', true); }
    } catch { this.failure = '无法清除身份，请等待私网断开后重试'; }
  }
  private recoveringIdentity: boolean = false;
  private async recoverPrivate(): Promise<void> {
    const base = this.target;
    const generation = this.runtime.generation;
    const valid = (): boolean => this.foreground() && this.runtime.owns(this.windowTicket) &&
      generation === this.runtime.generation && this.ready && !!this.failure &&
      !this.opening && !this.reconnecting && !this.connected && !this.controlBusy &&
      !this.creationEntry && !this.privatePage && !this.choosingComputer && !this.diagnostics &&
      this.target === base && this.privateNet.canRecover(base);
    if (this.recoveringIdentity || !valid()) { return; }
    this.recoveringIdentity = true;
    try {
      const confirmed = await this.getUIContext().getPromptAction().showDialog({
        title: '保留旧身份并重新授权？',
        message: '会在本机保留旧的加密身份文件，再打开 Tailscale 授权。电脑地址、离线记录和草稿会保留。新设备可能需要批准。',
        buttons: [{ text: '取消', color: $r('app.color.subtle') }, { text: '继续', color: $r('app.color.accent') }]
      }).then(result => result.index === 1).catch(() => false);
      if (!confirmed || !valid()) { return; }
      try { this.privateNet.retainIdentity(base); }
      catch (e) { this.failure = (e as Error).message; return; }
      this.failure = '已保留旧身份，请继续授权';
      await this.connect(base, '', 'local', true);
    } finally { this.recoveringIdentity = false; }
  }
  private async privateConnect(raw: string): Promise<void> {
    try {
      PrivateNetwork.address(raw);
      this.errorText = '';
      await this.connect(raw, '', 'local', true);
      if (this.connected) { this.privatePage = false; this.privateInput = ''; }
    } catch { this.errorText = '请填写完整的 https://电脑名.网络名.ts.net 地址'; }
  }
  private updateForeground(): void {
    if (!this.connected && !this.opening) { this.privateNet.stop(); }

    this.notifications.visibility(this.foreground() && this.connected && !this.runtime.blocked && this.privateNet.connected(this.activeOrigin));
    this.guard.foreground = this.foreground() && this.connected && !this.recordsOpen;
  }

  private trimMemory = (): void => {
    if (this.runtime.owns(this.windowTicket)) { this.onlineReader?.trimMemory(); }
  };
  aboutToAppear(): void {
    const context = getContext(this) as common.UIAbilityContext;
    this.windowTicket = this.runtime.attach(() => this.releaseWindow(context));
    const app = context.applicationInfo;
    if (app?.debug && this.metrics) { this.metrics.probe = ReadingProbe.attach(app.debug, app.appProvisionType); }
    context.eventHub.on('bridge-foreground', this.foregroundChanged);
    context.eventHub.on('bridge-memory', this.trimMemory);
    context.eventHub.on('bridge-notification', this.notificationTap);
    this.initialize(context);
  }

  private initialize(context: common.UIAbilityContext): void {
    if (this.preparing || this.ready) { return; }
    this.preparing = true;
    const attempt = this.metrics?.begin('冷启动');
    this.privateNet.stage = (stage: string) => { this.metrics?.mark(stage); };
    const revision = ++this.initialization;
    this.downloads.init(context);
    if (!this.archiveReady) {
      this.archiveReady = this.database.init(context).then(() => this.archive.init()).then(() => true).catch(() => false);
    }
    if (!this.alertsReady) { this.alertsReady = this.notifications.init(context).then(() => true).catch(() => false); }
    this.archiveReady.then(ok => { if (ok) { this.metrics?.mark('归档就绪', attempt); } });
    this.identity.authorized = (account, base, cookie, gateway) => {
      if (!this.foreground() || this.activeOrigin !== base || !this.connected || !this.privateNet.connected(base)) { return; }
      if (this.workspaceOpen && this.reading && !this.identity.owns(this.reading, base)) { this.closeReader(); }
      if (this.connectedAccount && (this.connectedAccount.id !== account.id || this.connectedAccount.epoch !== account.epoch ||
          this.connectedAccount.revision !== account.revision)) {
        this.revokeEditors();
        this.downloads.pause(); this.downloadIdentity = '';
      }
      if (this.launchChat && !this.launchChat.matches(account)) { this.clearLaunch(); }
      this.connectedAccount = account;
      this.metrics?.mark('原生身份核验');

      const proof = ++this.authorization, generation = this.guard.generation;
      AttachmentDownload.identityFor(account.gateway, account.identity).then(identity => {
        if (proof === this.authorization && generation === this.guard.generation && this.activeOrigin === base &&
            this.identity.owns(account, base) && DeviceBinding.cookies(base) === cookie) { this.downloadIdentity = identity;  }
      }).catch(() => {});
      this.alertsReady?.then(ready => {
        if (!ready || proof !== this.authorization || generation !== this.guard.generation || this.activeOrigin !== base ||
            !this.connected || DeviceBinding.cookies(base) !== cookie) { return; }
        this.notifications.configure(account, base, cookie, gateway);
        this.alertsEnabled = this.notifications.enabled();
      }).catch(() => {});
    };
    this.identity.unauthorized = () => {
      if (!this.runtime.owns(this.windowTicket)) { return; }
      this.revokeEditors();
      this.clearLaunch(); this.localResume = false;

      this.downloads.pause(); this.downloadIdentity = '';  this.connectedAccount = null;
      if (this.onlineReader) { this.closeReader(); }
       this.authorization++; this.notifications.detach(); this.alertsEnabled = false; };
    if (this.foreground()) { this.network.start().catch(() => {}); }
    Promise.all([this.privateNet.init(context), this.store.init(context), this.prefs.init(context)]).then(() => {
      if (revision !== this.initialization) { return; }
      this.addresses = this.store.list().filter(base => GatewayUrl.privateRoutes.has(base));
      this.metrics?.mark('配置就绪', attempt);
      this.ready = true; this.startWorkspace();
    }).catch(() => { if (revision === this.initialization) { this.clearLaunch(); this.failure = '无法读取本机配置'; } })
      .finally(() => { if (revision === this.initialization) { this.preparing = false; } });
  }

  aboutToDisappear(): void {
    this.runtime.detach(this.windowTicket);
  }
  private releaseWindow(context: common.UIAbilityContext): void {
    this.metrics?.probe?.close();
    this.closeReader();
    for (const stream of this.streams.values()) { stream.cancel(); }
    this.streams.clear(); this.resumeFeeds.clear();
    this.clearLaunch(); this.initialization++; this.authorization++; this.notificationRevision++; this.recordRevision++;
    this.preparing = false;
    context.eventHub.off('bridge-foreground', this.foregroundChanged);
    context.eventHub.off('bridge-memory', this.trimMemory);
    context.eventHub.off('bridge-notification', this.notificationTap);
    clearTimeout(this.loadingTimer);
    this.pendingRoute = false; this.privateNet.stop();
    clearTimeout(this.networkTimer);
    this.guard.foreground = false; this.downloads.pause(); this.identity.detach(); this.network.stop(); this.notifications.detach();
  }

  private async startWorkspace(): Promise<void> {
    if (!this.ready || this.target || !this.foreground() || this.booting || this.connected || this.opening || this.recordsOpen) { return; }
    const base = this.navigation.startup(this.addresses, this.store.last());
    if (!base) { this.clearLaunch(); return; }
    this.target = base;
    const cold = this.firstConnection && !NotificationRoute.pending;
    if (cold) { this.prepareChat(base); } else { this.clearLaunch(); }
    this.firstConnection = false;
    try {
      const route = this.openNotification();
      this.booting = true;
      await route;
    } catch { this.toast('无法打开通知对应的聊天'); }
    finally { this.booting = false; }
    if (!this.connected && !this.failure && !this.recordsOpen) {

      if (this.foreground()) { await this.connect(base, '', 'local', false, cold); }
      else if (!cold || !this.startingChat) { this.showFailure('连接已暂停'); }
    }
    this.notificationTap();
  }

  private revokeEditors(): void {
    if (!this.runtime.owns(this.windowTicket)) { return; }
    this.backgroundSession.cancel();
    this.runtime.clearEditors(this.windowTicket);
    CommandLedger.clearTemporary();
  }
  private showFailure(message: string, rejected: boolean = false): void {
    if (!this.runtime.owns(this.windowTicket)) { return; }
    this.runtime.invalidate(); this.checkingLocal = false;
    if (rejected) { this.revokeEditors(); }
    clearTimeout(this.loadingTimer);
     this.metrics.mark('失败');
    this.clearLaunch(); this.localResume = false;
    this.failure = message; this.privatePage = false; this.closeReader(); this.cover = false; this.reconnectText = '';
    this.connected = false; this.updateForeground();
  }

  private retry(): void {
    if (!this.ready) { this.failure = ''; this.initialize(getContext(this) as common.UIAbilityContext); return; }
    if (this.target) { this.connect(this.target, '', 'local', true); }
    else { this.privatePage = true; }
  }

  private networkChanged(): void {
    const route = this.network.available ? 'up:' + this.network.route : 'down';
    if (route === this.networkRoute) { return; }
    if (this.networkRoute && this.foreground() && this.connected) { this.metrics?.mark('网络变化'); if (!this.runtime.blocked) { this.metrics?.begin('切换网络'); } }
    this.networkRoute = route; clearTimeout(this.networkTimer); this.pendingRoute = false;
    if (!this.foreground()) { return; }
    this.networkTimer = setTimeout(() => {
      if (!this.foreground() || this.networkRoute !== route) { return; }
      if (this.launchOffline && !this.connected) { this.continueLaunch(); return; }
      this.pendingRoute = true; this.settleRoute();
    }, 300);
  }
  private async openNotification(): Promise<void> {
    if (this.creationEntry || this.controlBusy || this.choosingComputer || !this.ready || !this.foreground() || this.opening || this.booting || this.reconnecting || this.recordsOpen) { return; }
    const key = NotificationRoute.take(); if (!key) { return; }
    this.clearLaunch(); this.coldWorkspace = false; this.firstConnection = false;
    const revision = ++this.notificationRevision;
    if (!await this.alertsReady || !await this.archiveReady) { this.toast('无法核实通知目标'); return; }
    if (revision !== this.notificationRevision || !this.foreground() || this.opening) { return; }
    const route = this.notifications.route(key);
    if (route?.['appUpdate'] === true) { return; }
    if (!route || typeof route['base'] !== 'string') { return; }
    const base = route['base'] as string, thread = route['thread'] as string || '', host = route['host'] as string || 'local';
    if (!this.addresses.includes(base)) { return; }
    const account = await this.archive.serial(() => this.archive.forAddress(base)) as ArchiveAccount | null;
    if (revision !== this.notificationRevision || !this.foreground() || this.opening || !this.addresses.includes(base) || !account || account.gateway !== route['gateway'] || account.identity !== route['identity'] || account.status !== 'valid') { return; }
    await this.connect(base, thread, host);
  }
  private toast(message: string): void {
    this.getUIContext().getPromptAction().showToast({ message, duration: 2200 });
  }


  private async connect(raw: string, thread: string = '', host: string = 'local', explicit: boolean = false, cold: boolean = false): Promise<void> {
    if (!this.ready || this.opening || this.reconnecting || this.controlBusy || !!this.creationEntry) { return; }
    this.firstConnection = false;
    if (!cold || thread) { this.clearLaunch(); }
    const launch = this.runtime.generation;
    let cycle = launch;
    const interrupted = (): boolean => !this.runtime.owns(this.windowTicket) ||
      (cold && cycle !== this.runtime.generation);
    const unavailable = async (message: string): Promise<void> => {
      // Only join the existing local read on failure. Dial and decryption
      // remain independent on the successful path.
      if (cold && !this.launchChat && this.launchRead) { await this.launchRead; }
      if (interrupted()) { return; }
      if (!cold || !this.launchChat || !this.startingChat || !this.foreground() || NotificationRoute.pending) {
        this.showFailure(message); return;
      }
      if (!this.cancelled) { this.metrics.mark('失败'); }
      this.connected = false; this.identity.detach(); this.notifications.detach();
      this.connectedAccount = null; this.launchOffline = true; this.updateForeground();
    };
    this.opening = true;
    try {
      this.notificationRevision++;
      const origin = PrivateNetwork.address(raw);
      if (thread) { GatewayUrl.chat(origin, thread, host); }
      if (this.connected && origin !== this.activeOrigin) {
        const confirmed = await this.getUIContext().getPromptAction().showDialog({
          title: '切换电脑？', message: '将暂停当前电脑的连接，保留已保存的草稿和记录。',
          buttons: [{ text: '取消', color: $r('app.color.subtle') }, { text: '切换', color: $r('app.color.accent') }]
        }).then(result => result.index === 1).catch(() => false);
        if (!confirmed || !this.foreground()) { return; }
      }
      if (origin !== this.activeOrigin) {
        if (this.activeOrigin) { this.revokeEditors(); }
        this.downloads.pause(); this.downloadIdentity = ''; this.selectSession('');
      }
      const desktop = host.startsWith('desktop:');
      this.initialSession = thread ? JSON.stringify([desktop ? host.slice(8) : 'codex', desktop ? 'local' : host, thread]) :
        explicit ? this.targets().selected : '';
      this.closeReader(); this.identity.detach(); this.notifications.detach(); this.connectedAccount = null;
      this.alertsEnabled = false; this.connected = false;
      this.cancelled = false; this.target = origin; this.failure = ''; this.errorText = ''; this.choosingComputer = false;
      const initialRestore = cold && !this.launchOffline;
      if (this.launchOffline) { this.metrics.begin('切换连接'); }
      this.launchOffline = false;
      const prepared = await this.startPrivate(origin, initialRestore);
      if (interrupted()) { return; }
      if (!prepared || !this.foreground() || this.cancelled || !this.privateNet.connected(origin)) {
        await unavailable(this.errorText || '连接已暂停'); return;
      }
      if (!this.startingChat) { this.privateMessage = '正在核对电脑身份'; }
      const generation = this.guard.navigate(origin); cycle = this.runtime.begin();
      this.activeOrigin = origin; this.connected = true; this.cover = false; this.reconnectText = '';
      this.updateForeground();
      const selected = (): boolean => this.runtime.current(this.windowTicket, cycle) && !this.cancelled && this.guard.generation === generation &&
        this.privateNet.connected(origin) && this.activeOrigin === origin && this.connected;
      const ready = await this.archiveReady;
      if (interrupted()) { return; }
      if (!ready || !selected()) { this.showFailure('无法读取本机加密记录'); return; }
      const archived = await this.archive.serial(() => this.archive.forAddress(origin));
      const prior = !!archived || !!await DeviceBinding.load(origin);
      if (interrupted()) { return; }
      if (!selected()) { await unavailable('连接已中断'); return; }
      this.migrationHold = await this.store.requiresHandoff(origin, prior);
      if (interrupted()) { return; }
      if (!selected()) { await unavailable('连接已中断'); return; }
      const authenticated = await this.identity.connect(origin, generation, selected);
      if (interrupted()) { return; }
      if (!authenticated) { await unavailable('暂时无法连接电脑'); return; }
      if (!selected() || !this.connectedAccount) { this.showFailure('无法验证连接'); return; }
      const next = this.addresses.includes(origin) ? this.addresses : [origin, ...this.addresses];
      await this.store.save(next);
      this.addresses = next;
      if (interrupted()) { return; }
      if (!selected()) { await unavailable('连接已中断'); return; }
      await this.store.verified(origin);
      if (!selected() || !this.runtime.verified(this.windowTicket, cycle)) { return; }
      this.updateForeground();
      this.coldWorkspace = cold && cycle === launch + 1 && !thread && !NotificationRoute.pending;
      this.privatePage = false; this.privateInput = '';
      if (!selected() || !this.openWorkspace()) { this.showFailure('无法打开会话，请重新连接'); }
    } catch (error) {
      if (interrupted()) { return; }
      if (this.cancelled) { await unavailable('连接已取消'); }
      else if ((error as Error).message === GatewayHttp.UPGRADE) { this.showFailure(GatewayHttp.UPGRADE); }
      else { this.showFailure('无法核对电脑和本机身份，请检查私网连接后重试'); }
    } finally {
      if (!this.runtime.owns(this.windowTicket)) { return; }
      this.privateMessage = ''; this.opening = false;
      if (!this.connected) { this.privateNet.stop(); }
      this.settleRoute(); this.notificationTap();
      if (interrupted()) { this.continueLaunch(); }
    }
  }

  private async remove(origin: string): Promise<void> {
    if (!this.ready || this.opening || this.reconnecting || !this.addresses.includes(origin)) { return; }
    const generation = this.guard.generation;
    const confirmed = await this.getUIContext().getPromptAction().showDialog({
      title: '移除 ' + this.store.label(origin) + '？', message: '移除本机地址并解除离线记录关联。保留聊天和草稿，若没有其他关联地址，再次查看需通过设备验证。移除当前电脑会关闭工作台。',
      buttons: [{ text: '取消', color: $r('app.color.accent') }, { text: '移除', color: $r('app.color.danger') }]
    }).then(result => result.index === 1).catch(() => false);
    if (!confirmed || !this.foreground() || generation !== this.guard.generation || this.opening ||
        this.reconnecting || !this.addresses.includes(origin)) { return; }
    this.opening = true;
    const selected = origin === this.activeOrigin || origin === this.target;
    try {
      this.notificationRevision++;
      if (selected) {
        this.downloads.pause(); this.downloadIdentity = '';
        this.runtime.invalidate(); this.revokeEditors(); this.authorization++; this.recordRevision++;
        this.pauseWrites(); clearTimeout(this.loadingTimer);
        this.connected = false; this.activeOrigin = ''; this.target = ''; this.failure = ''; this.choosingComputer = false;
        this.identity.detach(); this.notifications.detach(); this.privateNet.stop(); this.alertsEnabled = false;
        this.closeReader(); this.connectedAccount = null; this.updateForeground();
      }
      // Revoke local access before changing the address preference. A failed
      // storage operation must never leave a removed route eligible for reuse.
      if (!await this.archiveReady) { throw new Error('本机存储不可用'); }
      await this.archive.serial(async () => { await this.archive.unlinkRoute(origin); return null; });
      const next = this.addresses.filter((value: string) => value !== origin);
      await this.store.save(next);
      this.addresses = next;
      if (selected) {
        if (next.length && this.foreground()) { this.opening = false; await this.connect(next[0]); }
        else if (next.length) { this.target = next[0]; this.failure = '连接已暂停'; }
      }
    } catch {
      if (selected) { this.target = origin; this.showFailure('无法完成移除，请检查本机存储后重试'); }
      else { this.toast('无法完成移除，请检查本机存储后重试'); }
    }
    finally { this.opening = false; this.notificationTap(); }
  }

  onBackPress(): boolean {
    if (this.launchOffline && this.launchChat && !this.opening) { this.clearLaunch(); return true; }
    if (this.cover && this.connected) {
      if (this.localResume && this.workspaceOpen) { this.readerBack(); return true; }
      if (this.reconnecting || this.opening) { this.cancelConnection(); return true; }
      return false;
    }

    if (this.licenseText) { this.licenseText = ''; return true; }
    if (this.creationEntry) { this.created(''); return true; }
    if (this.opening || this.reconnecting) { this.cancelConnection(); return true; }
    if (this.diagnostics) { this.closeDiagnostics(); return true; }
    if (this.privatePage) { this.privatePage = false; return true; }
    if (this.renaming) { this.renaming = ''; return true; }
    if (this.choosingComputer) { this.choosingComputer = false; return true; }
    if (this.readerCovered) { this.closeReader(); return true; }
    if (this.reading) { this.readerBack(); return true; }
    if (this.recordsOpen) { this.closeRecords(); return true; }

    return false;
  }

  private closeRecords(): void {
    this.recordRevision++; this.recordsOpen = false; this.updateForeground();
    if (this.connected) { this.resumePrivate(); if (!this.runtime.blocked) { this.resumeWorkspace(); } this.notificationTap(); }
  }
  private async records(): Promise<void> {
    if (!this.ready) { return; }
    const revision = ++this.recordRevision;
    if (!await this.archiveReady) { this.toast('本机存储不可用，无法读取离线记录'); return; }
    const accounts = await this.archive.serial(() => this.archive.available()) as ArchiveAccount[];
    if (revision !== this.recordRevision || !this.foreground()) { return; }
    this.offlineAccounts = accounts; this.recordsOpen = true; this.updateForeground();
  }
  private licenses(): string {
    const resources = getContext(this).resourceManager;
    return ['licenses/LICENSE', 'licenses/NOTICE', 'licenses/Mobile-NOTICE.md', 'licenses/LICENSE.tailscale',
      'terminal/LICENSE-xterm', 'terminal/LICENSE-fit', 'preview/vendor/katex/LICENSE', 'preview/vendor/mermaid/LICENSE']
      .map((file: string) => file + '\n\n' + util.TextDecoder.create('utf-8')
        .decodeToString(resources.getRawFileContentSync('generated/' + file))).join('\n\n');
  }
  private async changeAlerts(): Promise<void> {
    if (this.savingAlerts) { return; }
    const generation = this.guard.generation, account = this.connectedAccount, base = this.activeOrigin;
    if (!account || !this.identity.owns(account, base) || this.runtime.blocked || !this.foreground() || !this.connected) {
      this.toast('请先重新连接当前电脑'); return;
    }
    this.savingAlerts = true;
    try {
      await this.notifications.enable(!this.alertsEnabled);
      if (generation === this.guard.generation && this.identity.owns(account, base)) {
        this.alertsEnabled = this.notifications.enabled();
      }
    } catch { this.toast('未能保存，请检查登录状态和系统通知权限'); }
    finally { this.savingAlerts = false; }
  }
  private openingExclusions: string[] | null = null;
  private openWorkspace(hidden?: string[]): boolean {
    const account = this.connectedAccount, base = this.activeOrigin, generation = this.guard.generation;
    if (!account || this.reading || this.recordsOpen) { return false; }
    const revision = ++this.recordRevision;
    const selected = (): boolean => this.foreground() && this.connected && !this.runtime.blocked && !this.cover &&
      this.network.available && revision === this.recordRevision &&
      this.activeOrigin === base && this.addresses.includes(base) && this.privateNet.connected(base) &&
      this.guard.accepts(base, this.activeOrigin, generation) && this.identity.owns(account, base);
    if (!selected()) { this.toast('请先重新连接当前电脑'); return false; }
     this.choosingComputer = false;
    this.openingExclusions = hidden || null;
    this.workspaceCurrent = selected; this.onlineReader = new OnlineReader(this.archive, account, base, selected,
      this.prefs.enabled('delta'), this.prefs.enabled('compose'), this.migrationHold);

    this.displayOptions = new WorkspacePreferences(base, account, () => this.workspaceCurrent === selected && selected(),
      this.archive, (mode: string) => this.applyTheme(mode), this.prefs);
    this.workspaceOpen = true; this.reading = account; return true;
  }
  private async hiddenApplications(): Promise<string[]> {
    if (!this.displayOptions || !this.workspaceCurrent()) { throw new Error('电脑已切换'); }
    return this.displayOptions.hiddenApplications();
  }
  private async createFromDirectory(entry: string, host: string, receive: (session: string) => void): Promise<void> {
    if (!this.workspaceCurrent() || this.creationEntry || !entry || !host) { return; }
    this.receiveCreated = receive;
    this.creationHost = host; this.creationEntry = entry;
  }
  private created(session: string): void {
    const receive = this.receiveCreated;
    this.receiveCreated = null; this.creationEntry = '';
    if (session && this.workspaceCurrent()) { receive?.(session); }
  }
  private stopFollowing(key: string): void {
    if (!key) { return; }
    if (key === this.targets().side) { this.targets().side = ''; this.sideHint = () => {}; this.targets().sideView = null; }
    else if (key === this.targets().root) {
      this.targets().root = ''; this.targets().rootView = null; this.editableSession = ''; this.liveSideVersion = ''; this.editorProof = null; this.receiveHint = () => {};

    }
    else { return; }
    this.cancelStream(key);

    this.resumeFeeds.delete(key);
    this.queueWatches.get(key)?.(false); this.queueWatches.delete(key);
  }
  private cancelStream(key: string): void {

    const stream = this.streams.get(key);
    this.streams.delete(key);
    stream?.cancel();
  }
  private editorProof: ReaderSnapshot | null = null;
  private verifyEditor(initial: ReaderSnapshot, fresh: ReaderSnapshot): void {
    const reader = this.onlineReader, session = this.targets().selected;
    if (this.editorProof !== initial || !this.targets().root || !this.workspaceOpen || !this.workspaceCurrent() ||
        !reader || !session || initial.verifiedSession !== session) { return; }
    this.editableSession = !fresh.denied && !fresh.sideParent && fresh.verifiedSession === session &&
      fresh.page?.session === session && fresh.canCompose && reader.allowsEditor() &&
      (!initial.canCompose || initial.writerScope === fresh.writerScope) &&
      !!initial.binding && fresh.binding === initial.binding && !!fresh.draftGateway && !!fresh.draftAccount &&
      (!initial.draftGateway || initial.draftGateway === fresh.draftGateway) &&
      (!initial.draftAccount || initial.draftAccount === fresh.draftAccount) &&
      (!initial.directory || initial.directory === fresh.directory) &&
      (!this.migrationHold || reader.isolatedDrafts) ? session : '';
    // The first online snapshot may precede desktop attachment. Only publish
    // the version from the same verified editor, never a cached page.
    this.liveSideVersion = this.editableSession && fresh.sideChats && fresh.draftAccount === initial.draftAccount &&
      fresh.draftGateway === initial.draftGateway && fresh.directory === initial.directory ? fresh.sideVersion : '';
  }
  private follow(session: string, changed: (valid: boolean) => void, side: boolean = false,
    proof?: ReaderSnapshot, attempt: string = '', child?: OnlineReader, unavailable?: () => void,
    latest?: () => ReaderSnapshot | null): () => void {
    if (!this.workspaceOpen || !this.workspaceCurrent()) { changed(false); return () => {}; }
    this.stopFollowing(side ? this.targets().side : this.targets().root);
    const key = util.generateRandomUUID();
    if (side) { this.targets().side = key; this.sideHint = changed; }
    else { this.targets().root = key; this.receiveHint = changed; }
    const current = (): boolean => key === (side ? this.targets().side : this.targets().root);
    const sideMark = side ? this.metrics?.sideSubscription() : undefined;
    const mark = (stage: string): void => {
      if (!current()) { return; }
      if (side) { sideMark?.(stage); } else { this.metrics?.mark(stage, attempt); }
    };

    const reader = side ? child : this.onlineReader, selected = this.workspaceCurrent;
    const valid = (): boolean => current() && this.workspaceOpen && this.workspaceCurrent === selected && selected();
    if (!proof || !reader || proof.verifiedSession !== session || proof.denied ||
        (side ? !proof.sideParent || proof.sideParent !== this.targets().selected : !!proof.sideParent)) {
      this.stopFollowing(key); changed(false); return () => {};
    }
    const view = (): ReaderSnapshot | null => {
      const fresh = current() && latest ? latest() : null;
      return fresh && fresh.verifiedSession === session && fresh.binding === proof.binding &&
        fresh.draftGateway === proof.draftGateway && fresh.draftAccount === proof.draftAccount &&
        fresh.directory === proof.directory && fresh.temporary === proof.temporary &&
        fresh.sideParent === proof.sideParent && fresh.parentAccount === proof.parentAccount ? fresh : null;
    };
    if (side) { this.targets().sideView = view; }
    else {
      this.targets().rootView = view;
      this.selectSession(session); this.editorProof = proof;
      // Older bindings use a separate native draft and cannot adopt web receipts.
      this.editableSession = proof.canCompose && reader.allowsEditor() &&
        (!this.migrationHold || reader.isolatedDrafts && proof.binding && proof.page?.session === session &&
          !!proof.draftAccount && !!proof.draftGateway) ? session : '';
      this.liveSideVersion = this.editableSession && proof.sideChats ? proof.sideVersion : '';
    }
    const openedAt = this.runtime.generation;
    const listen = (): void => {
      if (!valid()) { return; }
      this.cancelStream(key);
      if (!reader.allowsStream(proof)) { changed(true); return; }
      // A reconnect still needs a fresh action proof even if the body is unchanged.
      if (!proof.continuity || this.runtime.generation !== openedAt) { changed(true); }
      // A reconnect can reuse the session key. Only the active stream may
      // invalidate identity, update the timeline or report its first frame.
      const live = (): boolean => valid() && this.streams.get(key) === stream;
      const report = (stage: string): void => { if (live()) { mark(stage); } };
      const stream: SessionSubscription = new SessionSubscription(reader, proof, live,
        (fresh: boolean) => { if (live()) { changed(fresh); } }, (denied: boolean, identityRejected: boolean) => {
        if (!live()) { return; }
        if (identityRejected) { this.rejectReader(); return; }
        if (denied && side) { this.stopFollowing(key); unavailable?.(); return; }
        if (denied) { this.editableSession = ''; this.liveSideVersion = ''; }
        changed(false);
      }, () => report('原生订阅首帧'), report);
      this.streams.set(key, stream); stream.start();
    };
    this.resumeFeeds.set(key, listen);
    listen();
    return () => this.stopFollowing(key);
  }
  private queueWatches: Map<string, (active: boolean) => void> = new Map();
  private watchQueue(proof: ReaderSnapshot, hint: (valid: boolean) => void): () => void {
    const selected = this.workspaceCurrent, key = proof.sideParent ? this.targets().side : this.targets().root;
    if (!key || proof.temporary || !selected() || proof.denied ||
        this.editableSession !== (proof.sideParent || proof.verifiedSession)) { return () => {}; }
    this.queueWatches.get(key)?.(false);
    let timer = -1, epoch = 0;
    const watch = (active: boolean): void => {
      clearInterval(timer); timer = -1;
      const ticket = ++epoch;
      if (!active) { return; }
      timer = setInterval(() => {
        if (ticket === epoch && this.workspaceCurrent === selected && selected() &&
            key === (proof.sideParent ? this.targets().side : this.targets().root)) { hint(true); }
      }, 15000);
    };
    this.queueWatches.set(key, watch); watch(true);
    return () => {
      watch(false);
      if (this.queueWatches.get(key) === watch) { this.queueWatches.delete(key); }
    };
  }
  private async queueRecord(proof: ReaderSnapshot, operation: string, attempt: string,
    previous: ArchiveObject | null, next: ArchiveObject | null): Promise<string> {
    const target = new SessionTarget(proof.verifiedSession), key = this.targets().root, selected = this.workspaceCurrent;
    const parent = proof.sideParent ? new SessionTarget(proof.sideParent) : null, sideKey = this.targets().side;
    if (parent) { parent.sideQueue(target, proof.temporary, proof.queueVersion, '', false); }
    else { target.managementPath(); }
    const current = (): boolean => !!key && key === this.targets().root && this.workspaceOpen &&
      selected === this.workspaceCurrent && selected() && this.editableSession === (proof.sideParent || proof.verifiedSession) &&
      (!parent || (!!sideKey && sideKey === this.targets().side && proof.sideEditable)) && !proof.denied;
    if (!current() || !['read', 'save', 'status', 'ignore-local', 'release'].includes(operation)) { return ''; }

    if (!this.onlineReader || !this.reading || (operation !== 'release' && !current())) { return ''; }
    return new NativeCommands(this.activeOrigin, this.onlineReader, current, this.archive, this.reading)
      .queueRecord(proof, operation, attempt, previous, next);
  }
  private async terminalSlot(route: ArchiveObject): Promise<string> {
    const active = this.workspaceOpen && this.workspaceCurrent() && !this.migrationHold &&
      this.editableSession === JSON.stringify([route['provider'] || 'codex', route['host'], route['id']]);
    return this.terminals.update(this.activeOrigin, route, active);
  }
  private sideTransfer(reader: OnlineReader, proof: ReaderSnapshot): SideTransfer | null {
    const selected = this.workspaceCurrent, base = this.activeOrigin, key = this.targets().side;
    const current = (): boolean => !!key && this.targets().side === key && selected === this.workspaceCurrent &&
      this.workspaceOpen && selected() && this.activeOrigin === base && this.editableSession === proof.sideParent;

    if (!current() || !this.reading) { return null; }
    const account = this.reading;
    const transfer = new SideTransfer(base, key, reader, proof, current, this.archive, account);
    transfer.bindEditor = (fields, revision) => {
      if (current()) { this.runtime.bindEditor(this.windowTicket, base, account, proof, revision, fields, reader.isolatedDrafts); }
    };
    return transfer;
  }
  private async sideLifecycle(proof: ReaderSnapshot, action: string, child: string, closeVersion: string,
    visible: () => boolean): Promise<string> {
    const selected = this.workspaceCurrent, base = this.activeOrigin, key = this.targets().root, epoch = this.guard.generation;
    const current = (): boolean => !!key && this.targets().root === key && this.guard.generation === epoch &&
      this.workspaceCurrent === selected && selected() && this.workspaceOpen && this.foreground() && !this.cover &&
      !this.runtime.blocked && this.activeOrigin === base && visible() &&
      this.editableSession === proof.verifiedSession && !this.targets().side;
    if (!current() || !proof.sideVersion || !proof.sideChats || proof.denied || !proof.canCompose) { return 'blocked'; }

    if (!this.onlineReader || !this.reading) { return 'blocked'; }
    return new NativeCommands(base, this.onlineReader, current, this.archive, this.reading)
      .sideLifecycle(proof, action, child, closeVersion);
  }
  private controlBusy: boolean = false;
  private async controlTask(proof: ReaderSnapshot, card: Approval | null = null, reply: ArchiveObject | null = null, web: string = ''): Promise<string> {
    if (this.controlBusy || !this.onlineReader || !this.targets().root || (web ? !proof.webVersion || !reply : card ? !reply : !proof.stopVersion || !proof.activeTurn) ||
        this.editableSession !== proof.verifiedSession) { return 'blocked'; }
    const selected = this.workspaceCurrent, key = this.targets().root, generation = this.guard.generation;
    const base = this.activeOrigin, reader = this.onlineReader.projectReader();
    const current = (): boolean => selected === this.workspaceCurrent && selected() && generation === this.guard.generation &&
      this.targets().root === key && this.editableSession === proof.verifiedSession && this.foreground() &&
      this.activeOrigin === base && !this.runtime.blocked && !this.cover;

    if (!this.reading) { return 'blocked'; }
    this.controlBusy = true;
    try {
      const commands = new NativeCommands(base, reader, current, this.archive, this.reading);
      if (web && reply) { return await commands.webAction(proof, web, reply); }
      return await commands.control(proof, card, reply);
    }
    finally { this.controlBusy = false; reader.cancel(); }
  }
  private async openComposer(proof: ReaderSnapshot): Promise<DraftTransfer | null> {
    const account = this.reading, selected = this.workspaceCurrent, listener = this.targets().root;
    if (!listener || !account || !this.workspaceOpen || !this.onlineReader || !selected() || !proof.page) { return null; }
    const reader = this.onlineReader, base = this.activeOrigin;
    const draftCurrent = (): boolean => {
      const initial = this.editorProof, visible = this.targets().rootView?.();
      return proof.prepareDesktop && !!initial && !!visible && !visible.denied &&
        visible.attachEpoch === proof.attachEpoch &&
        (visible.writerScope === proof.writerScope || proof.acceptsDesktop(visible)) &&
        initial.binding === proof.binding &&
        initial.verifiedSession === proof.verifiedSession && this.targets().selected === proof.verifiedSession &&
        (!initial.draftGateway || proof.draftGateway === initial.draftGateway) &&
        (!initial.draftAccount || proof.draftAccount === initial.draftAccount) &&
        (!initial.directory || proof.directory === initial.directory) &&
        reader.allowsEditor() && (!this.migrationHold || reader.isolatedDrafts);
    };
    if (!(proof.canCompose && this.editableSession === proof.verifiedSession) && !draftCurrent()) { return null; }
    const current = (): boolean => this.workspaceCurrent === selected && selected() && listener === this.targets().root &&
      (proof.prepareDesktop ? draftCurrent() && this.onlineReader === reader && this.activeOrigin === base &&
        this.foreground() && !this.cover && !this.runtime.blocked : this.editableSession === proof.verifiedSession) &&
      this.workspaceOpen && this.reading === account;
    const session = new DraftTransfer(this.activeOrigin, this.onlineReader, current);
    const model = await session.open(this.archive, account, proof, true);
    if (current()) {
      const isolated = this.onlineReader.isolatedDrafts;
      model.afterEdit = () => {
        if (current()) {
          this.runtime.bindEditor(this.windowTicket, this.activeOrigin, account, proof,
            model.revision(), model.fields, isolated);
        }
      };
      model.afterEdit();
      return session;
    }
    await session.release(); return null;
  }
  private closeReader(): void {
    this.backgroundSession.cancel();
    if (this.runtime.owns(this.windowTicket)) { SessionWindow.current?.close(); }
    this.receiveCreated = null; this.creationEntry = '';
    this.coldWorkspace = false;
    this.openingExclusions = null;
     this.stopFollowing(this.targets().side); this.stopFollowing(this.targets().root);
    this.readerCovered = false; this.pendingDraft = null;
    this.flushReading = async () => true; this.checkReading = async () => true;
    this.displayOptions = null; this.workspaceOpen = false; this.workspaceCurrent = () => false; this.readerBack = () => {};
    this.onlineReader?.cancel(); this.onlineReader = null; this.reading = null; this.archiveDisplay = {};
  }
  private rejectReader(): void {
    if (!this.runtime.owns(this.windowTicket)) { return; }
    const account = this.reading, base = this.activeOrigin;
    this.closeReader();
    if (!account || !base || !this.identity.owns(account, base)) { return; }
    this.pauseWrites(); this.cover = true; this.recordRevision++; this.authorization++;
    this.recordsOpen = false; this.offlineAccounts = [];
    this.identity.detach(); this.notifications.detach(); this.alertsEnabled = false;
    this.privateNet.stop(); this.showFailure('登录状态已变化，请重新连接', true);
    DeviceBinding.clear(base).catch(() => {});
    this.archive.serial(async () => {
      const bound = await this.archive.forAddress(base);
      if (bound && bound.id === account.id && bound.epoch === account.epoch && bound.status === 'valid') {
        await this.archive.status(bound, 'unknownRejected');
      }
      return null;
    }).catch(() => { this.toast('无法更新本机登录状态'); });
  }
  private async browse(account: ArchiveAccount): Promise<void> {
    const revision = ++this.recordRevision;
    if (['revoked', 'unknownRejected'].includes(account.status)) { this.toast('登录状态需要验证，请使用原账号重新连接'); return; }
    if (account.status !== 'valid' && !await DeviceAuthentication.verify()) { this.toast('身份验证未完成，请使用设备屏幕锁验证'); return; }
    let display: Record<string, string> = {};
    const current = await this.archive.serial(async () => {
      const verified = await this.archive.current(account, false);
      if (verified.status === account.status && revision === this.recordRevision) {
        display = ReadingStyle.archived(await this.archive.appearance(verified));
      }
      return verified;
    }) as ArchiveAccount;
    if (revision !== this.recordRevision || !this.recordsOpen || !this.foreground() || current.status !== account.status) { return; }
    {
      const base = this.activeOrigin, generation = this.guard.generation, route = this.network.route;
      const selected = (): boolean => this.foreground() && this.connected && this.recordsOpen && !this.runtime.blocked &&
        this.network.available && this.network.route === route && revision === this.recordRevision &&
        this.activeOrigin === base && this.guard.generation === generation && this.addresses.includes(base) &&
        this.privateNet.connected(base) && this.identity.owns(current, base);
      this.onlineReader = selected() ? new OnlineReader(this.archive, current, base, selected,
        this.prefs.enabled('delta'), false) : null;
      this.applyTheme(display['theme'] || 'system');
      this.archiveDisplay = display; this.reading = current;

    }
    this.updateForeground();
  }
  private async clearRecords(account: ArchiveAccount): Promise<void> {
    const result = await this.getUIContext().getPromptAction().showDialog({ title: '清除离线缓存？',
      message: '清除“' + account.name + '”保存在此设备上的聊天、附件、草稿和待发送内容，电脑上的内容和绑定保持不变。',
      buttons: [{ text: '取消', color: $r('app.color.accent') }, { text: '清除', color: $r('app.color.danger') }] });
    if (result.index !== 1) { return; }
    await this.archive.serial(async () => { await this.archive.clear(account, 0, Number.MAX_SAFE_INTEGER, true); return null; });
     await this.records();
  }

  private downloadCurrent(): boolean {
    return this.downloads.belongs(this.activeOrigin, this.downloadIdentity) &&
      !!this.connectedAccount && this.identity.owns(this.connectedAccount, this.activeOrigin);
  }
  private downloadProject(proof: ReaderSnapshot, file: ProjectDownload): void {
    if (!this.workspaceOpen || !this.workspaceCurrent() || !this.downloadIdentity || this.reading?.id !== this.connectedAccount?.id ||
        !this.foreground() || proof.denied || !proof.directory) {
      this.toast('请重新核对当前电脑和会话'); return;
    }
    if (['running', 'paused', 'complete'].includes(this.download.phase)) { this.toast('请先处理已有下载'); return; }
    const path = new SessionTarget(proof.verifiedSession).download(file);
    const disposition = "attachment; filename*=UTF-8''" + encodeURIComponent(file.name);
    this.downloads.start(getContext(this) as common.UIAbilityContext, this.activeOrigin + path, this.activeOrigin,
      disposition, file.size, this.downloadIdentity).catch(() => { this.toast('无法开始下载，请检查登录和存储空间'); });
  }
  private async saveDownload(): Promise<void> {
    if (!this.downloadCurrent() || this.savingDownload) { return; }
    this.savingDownload = true;
    const generation = this.guard.generation;
    try {
      await this.downloads.save(getContext(this) as common.UIAbilityContext,
        () => this.downloadCurrent() && this.guard.generation === generation && this.foreground() && this.connected);
    } catch { this.toast('无法保存文件，请核对连接和存储空间后重试'); }
    finally { this.savingDownload = false; }
  }
  private async discardDownload(): Promise<void> {
    const state = this.downloads.state;
    const confirmed = await this.getUIContext().getPromptAction().showDialog({
      title: '删除本机下载？', message: '将放弃已下载的内容。电脑上的原文件会保留。',
      buttons: [{ text: '保留', color: $r('app.color.accent') }, { text: '删除', color: $r('app.color.danger') }]
    }).then(result => result.index === 1).catch(() => false);
    if (confirmed && state === this.downloads.state && this.foreground() && !this.savingDownload) { this.downloads.cancel(); }
  }
  @Builder
  private downloadPanel() {
    if (['running', 'paused', 'complete', 'failed'].includes(this.download.phase) && this.downloadIdentity) {
      Scroll() {
        Column({ space: PageMetrics.pair }) {
          if (this.downloadCurrent()) {
            Text(this.download.name).fontSize(TypeScale.body).lineHeight(TypeScale.bodyLine).fontWeight(TypeScale.bodyWeight)
              .fontColor($r('app.color.ink')).wordBreak(WordBreak.BREAK_ALL).width('100%')
            if (this.download.phase === 'complete' && this.download.error) {
              Text(this.download.error).fontColor($r('app.color.danger')).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).width('100%')
            }
            if (this.download.phase === 'running' || this.download.phase === 'paused') {
              Text(this.download.error || ((this.download.phase === 'running' ? '已下载 ' : '已暂停 · ') +
                (this.download.bytes / 1048576).toFixed(1) + ' MiB' + (this.download.total ? ' / ' +
                (this.download.total / 1048576).toFixed(1) + ' MiB' : '') + (this.download.phase === 'running' ?
                ' · ' + (this.download.speed / 1024).toFixed(0) + ' KiB/s' : '')))
                .fontSize(TypeScale.note).fontColor($r('app.color.subtle')).width('100%')
              if (this.download.total > 0) { Progress({ value: this.download.bytes, total: this.download.total, type: ProgressType.Linear }) }
            }
          } else {
            Text('已有其他电脑或账号的下载，请切回原账号处理。').width('100%')
              .fontSize(TypeScale.note).fontColor($r('app.color.subtle'))
          }
          Flex({ wrap: FlexWrap.Wrap, alignItems: ItemAlign.Center,
            space: { main: LengthMetrics.vp(8), cross: LengthMetrics.vp(8) } }) {
            if (this.downloadCurrent()) {
              if (this.download.phase === 'complete') {
                ActionButton({ label: this.savingDownload ? '正在保存' : '保存文件', available: !this.savingDownload,
                  action: () => { this.saveDownload(); } })
              } else if (this.download.phase === 'running') {
                ActionButton({ label: '暂停', secondary: true, action: () => { this.downloads.pause(); } })
              } else {
                ActionButton({ label: this.download.restart ? '重新下载' : '继续下载',
                  action: () => { if (this.downloadCurrent()) { this.downloads.resume(this.download.restart); } } })
              }
            }
            ActionButton({ label: '放弃下载', available: !this.savingDownload, danger: true, action: () => { this.discardDownload(); } })
          }.width('100%')
        }.width('100%').constraintSize({ maxWidth: PageMetrics.roster }).padding(PageMetrics.control)
      }.width('100%').constraintSize({ maxHeight: '34%' }).backgroundColor($r('app.color.panel'))
    }
  }

  @Builder
  pageHeader(title: string, close: () => void) {
    PageHeading({ title: title, dismiss: close })
  }

  build() {
    Stack() {
      WindowBackdrop()
      if (this.startingChat && !this.workspaceOpen && !this.failure && !this.recordsOpen && !this.diagnostics && !this.choosingComputer) {
        if (!this.launchChat) {
          ChatOpening({ status: this.ready ? '正在同步' : '', cancel: this.opening ? () => this.cancelConnection() : null })
        }
      }
      if (!this.connected && !this.diagnostics && !this.choosingComputer && !this.startingChat) {
        AssistantWelcome({ ready: this.ready, name: this.target ? this.store.label(this.target) : '', error: this.failure,
          connect: () => { this.privatePage = true; }, retry: () => { this.retry(); },
          canRecover: !!this.failure && this.privateNet.canRecover(this.target),
          recover: () => { this.recoverPrivate(); },
          choose: () => { this.choosingComputer = true; },
          diagnostics: () => { this.diagnostics = this.metrics.report(); },
          records: () => { this.records().catch(() => { this.toast('无法读取离线记录'); }); } })
      }
      // Keep the same workspace node through local reading, directory verification and live updates.
      if ((this.workspaceOpen && this.reading && this.onlineReader) ||
          (this.startingChat && this.launchChat && !this.failure && !this.recordsOpen && !this.diagnostics && !this.choosingComputer)) {
        Column() {
          Column() {
            WorkspacePage({ nativePreferences: this.prefs,
              releaseIdle: () => this.workspaceOpen && this.workspaceCurrent() && !this.controlBusy &&
                !this.creationEntry && !this.targets().side && !this.terminals.hasActivity() && !this.downloads.activeTransfer(),
              liveSideVersion: this.liveSideVersion, initialSession: this.initialSession, readingOnly: this.cover,
              resumeAction: this.cover ? (this.reconnecting || this.opening ? '取消' : '重连') : '',
              resumeTap: () => { if (this.reconnecting || this.opening) { this.cancelConnection(); } else { this.retryWorkspace(); } },
              awaitingConnection: !this.workspaceOpen, launchOffline: this.launchOffline,
              connectionTap: () => {
                if (this.workspaceOpen || !this.launchChat) { return; }
                if (this.launchOffline) { this.connect(this.target, '', 'local', false, true); }
                else { this.cancelConnection(); }
              },
              localPage: this.launchChat?.page || null,
              connectedReader: () => this.workspaceCurrent() ? this.onlineReader : null,
              connectedOptions: () => this.workspaceCurrent() ? this.displayOptions : null,
              discardLaunch: () => this.clearLaunch(), cachePage: (proof: ReaderSnapshot, visible: ReadingRow[]) => this.saveChat(proof, visible),
              startupPreview: () => this.prefs.enabled('preview') && !NotificationRoute.pending &&
                (this.workspaceOpen ? this.coldWorkspace && this.workspaceCurrent() &&
                  (!this.launchChat || (!!this.reading && this.launchChat.matches(this.reading))) :
                  this.startingChat && !!this.launchChat && (this.cover || this.foreground())),
              registerSelection: (key: string) => { this.selectSession(key); }, online: this.onlineReader, openingExclusions: this.openingExclusions,
              watchQueue: (proof, hint) => this.watchQueue(proof, hint),
              journal: (proof, op, attempt, prior, next) => this.queueRecord(proof, op, attempt, prior, next), terminalSlot: (route) => this.terminalSlot(route), download: (proof, file) => this.downloadProject(proof, file), respond: (proof, card, reply) => this.controlTask(proof, card, reply),
              verifyEditor: (initial, fresh) => this.verifyEditor(initial, fresh),
              webAction: (proof, action, fields) => this.controlTask(proof, null, fields, action),
              stopTask: (proof: ReaderSnapshot) => this.controlTask(proof), editable: (session: string) => this.editableSession === session, openComposer: (proof) => this.openComposer(proof),
              follow: (session, changed, proof, attempt, latest) =>
                this.follow(session, changed, false, proof, attempt, undefined, undefined, latest),
              sideLifecycle: (proof, action, child, version, visible) => this.sideLifecycle(proof, action, child, version, visible),
              sideTransfer: (reader, proof) => this.sideTransfer(reader, proof),
              followSide: (session, changed, proof, reader, unavailable, latest) =>
                this.follow(session, changed, true, proof, '', reader, unavailable, latest),
              computer: this.workspaceOpen && this.activeOrigin ? this.store.label(this.activeOrigin) : '', metrics: this.metrics,
              registerBack: (back: () => void) => { this.readerBack = back; },
              reject: () => { this.rejectReader(); },
              choose: () => { this.choosingComputer = true; },
              alertsEnabled: this.alertsEnabled, savingAlerts: this.savingAlerts, backgroundResult: this.backgroundResult,
              permission: () => this.notifications.permission(), toggleAlerts: () => { this.changeAlerts(); },
              licenses: () => this.licenses(), displayOptions: this.displayOptions,
              hiddenApplications: () => this.hiddenApplications(),
              createChat: (entry: string, host: string, receive: (session: string) => void) => this.createFromDirectory(entry, host, receive),
              records: () => { this.closeReader(); this.records().catch(() => { this.toast('无法读取离线记录'); this.resumeWorkspace(); }); },
              close: () => { (getContext(this) as common.UIAbilityContext).moveAbilityToBackground().catch(() => {}); } })
              .layoutWeight(1).width('100%')
            this.downloadPanel()
          }.width('100%').layoutWeight(1).backgroundColor($r('app.color.paper'))
            .visibility(this.cover && !this.localResume ? Visibility.Hidden : Visibility.Visible)
            .enabled((!this.cover || this.localResume) && !this.choosingComputer && !this.creationEntry)
            .accessibilityLevel((this.cover && !this.localResume) || this.choosingComputer || this.creationEntry ? 'no-hide-descendants' : 'auto')
        }.width('100%').height('100%').backgroundColor($r('app.color.paper'))
      } else if (this.reading) {
        Column() {
          NativeReadingPage({ display: this.archiveDisplay, registerResume: (flush, check) => { this.flushReading = flush; this.checkReading = check; },
            allowDraft: !this.connected && !this.opening, archive: this.archive, account: this.reading, transfers: this.transfer, online: this.onlineReader, metrics: this.metrics,
            reject: () => { this.rejectReader(); },
            registerBack: (back: () => void) => { this.readerBack = back; },
            close: () => { this.closeReader(); } })
        }.width('100%').height('100%').backgroundColor($r('app.color.paper'))
          .visibility(this.readerCovered ? Visibility.Hidden : Visibility.Visible)
          .enabled(!this.readerCovered).accessibilityLevel(this.readerCovered ? 'no-hide-descendants' : 'auto')
        if (this.readerCovered) {
          Column({ space: PageMetrics.control }) {
            LoadingProgress().width(32).height(32)
            Text('正在核对本机记录').fontColor($r('app.color.subtle')).fontSize(TypeScale.body).lineHeight(TypeScale.bodyLine)
            ActionButton({ label: '返回列表', secondary: true, action: () => { this.closeReader(); } })
          }.width('100%').height('100%').justifyContent(FlexAlign.Center).backgroundColor($r('app.color.paper'))
        }
      }

      if ((this.creationEntry && this.onlineReader) || this.choosingComputer || this.diagnostics ||
        this.licenseText || (this.recordsOpen && !this.reading) || this.privatePage || this.privateMessage ||
        this.renaming || (this.cover && this.connected && !this.localResume && !this.checkingLocal)) {
        WindowBackdrop()
      }
      if (this.creationEntry && this.onlineReader) {
        NewConversation({ entry: this.creationEntry, host: this.creationHost, online: this.onlineReader,
          done: (key: string) => this.created(key) })
          .enabled(!this.cover).accessibilityLevel(this.cover ? 'no-hide-descendants' : 'auto')
      }
      // Keep the selection, but only mount the front sheet's Close action.
      if (this.choosingComputer && !this.diagnostics && !this.privatePage && !this.renaming) {
        Scroll() {
          Column({ space: PageMetrics.group }) {
            this.pageHeader('切换电脑', () => { this.choosingComputer = false; })
            ForEach(this.addresses, (base: string) => {
              Column({ space: PageMetrics.pair }) {
                if (base === this.activeOrigin && this.connected) {
                  Text('当前电脑').fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.accent'))
                }
                ActionButton({ label: this.store.label(base), secondary: true, action: () => {
                  if (base === this.activeOrigin && this.connected && !this.runtime.blocked) { this.choosingComputer = false; }
                  else { this.connect(base); }
                } })
                Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(8), cross: LengthMetrics.vp(8) } }) {
                  ActionButton({ label: '重命名', secondary: true, quiet: true, action: () => {
                    this.computerName = this.store.label(base); this.renaming = base;
                  } })
                  ActionButton({ label: '移除', danger: true, action: () => { this.remove(base); } })
                }
                Divider().color($r('app.color.separator'))
              }.width('100%').alignItems(HorizontalAlign.Start)
            }, (base: string) => JSON.stringify([base, this.store.label(base), this.activeOrigin, this.connected]))
            ActionButton({ label: '添加电脑', symbol: $r('sys.symbol.plus'), action: () => { this.privateInput = ''; this.privatePage = true; } })
            ActionButton({ label: '查看本次运行耗时', secondary: true, quiet: true, action: () => { this.diagnostics = this.metrics.report(); } })
          }.width('100%').constraintSize({ maxWidth: PageMetrics.roster }).padding(PageMetrics.inset).alignItems(HorizontalAlign.Start)
        }.width('100%').height('100%').align(Alignment.Top).backgroundColor($r('app.color.paper'))
      }
      if (this.diagnostics) {
        Scroll() {
          Column({ space: PageMetrics.group }) {
            this.pageHeader('本次运行耗时', () => { this.closeDiagnostics(); })
            if (this.ready) {
              RecoveryPanel({ prefs: this.prefs, saving: $recoverySaving })
            }
            Text('每次操作独立计时。仅保留最近 96 个节点，退出进程后清除。连接、读取与发送权限分别核对。')
              .fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.subtle'))
            Text(this.diagnostics).fontFamily('monospace').fontSize(TypeScale.note).lineHeight(TypeScale.noteLine)
              .fontColor($r('app.color.ink')).copyOption(CopyOptions.LocalDevice).wordBreak(WordBreak.BREAK_ALL)
          }.width('100%').constraintSize({ maxWidth: PageMetrics.roster }).padding(PageMetrics.inset).alignItems(HorizontalAlign.Start)
        }.width('100%').height('100%').align(Alignment.Top).backgroundColor($r('app.color.paper'))
      }
      if (this.licenseText) {
        Column({ space: PageMetrics.group }) {
          this.pageHeader('开源许可', () => { this.licenseText = ''; })
          Scroll() {
            Text(this.licenseText).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine)
              .fontColor($r('app.color.ink')).wordBreak(WordBreak.BREAK_ALL).copyOption(CopyOptions.LocalDevice)
          }.layoutWeight(1).constraintSize({ maxWidth: PageMetrics.column })
        }.width('100%').height('100%').padding(PageMetrics.inset).backgroundColor($r('app.color.paper'))
      }
      if (this.recordsOpen && !this.reading) {
        Scroll() {
          Column({ space: PageMetrics.group }) {
            this.pageHeader('保存的离线记录', () => { this.closeRecords(); })
            if (!this.offlineAccounts.length) {
              Text('暂无保留的离线记录').fontSize(TypeScale.body).lineHeight(TypeScale.bodyLine).fontColor($r('app.color.subtle'))
            }
            ForEach(this.offlineAccounts, (account: ArchiveAccount) => {
              Column({ space: PageMetrics.pair }) {
                Text(account.name).fontSize(TypeScale.section).lineHeight(TypeScale.sectionLine).fontWeight(TypeScale.bodyWeight)
                  .fontColor($r('app.color.ink')).wordBreak(WordBreak.BREAK_ALL).width('100%')
                if (account.status !== 'valid') {
                  Text(['revoked', 'unknownRejected'].includes(account.status) ? '请使用原账号重新连接' : '查看前需要设备验证')
                    .fontSize(TypeScale.note).fontColor($r('app.color.subtle')).lineHeight(TypeScale.noteLine)
                }
                Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(8), cross: LengthMetrics.vp(8) } }) {
                  ActionButton({ label: '查看记录与草稿', secondary: true, action: () => {
                    this.browse(account).catch(() => { this.toast('无法读取本机记录'); });
                  } })
                  ActionButton({ label: '清除', danger: true, action: () => {
                    this.clearRecords(account).catch(() => { this.toast('无法清除离线缓存'); });
                  } })
                }
                Divider().color($r('app.color.separator'))
              }.width('100%').alignItems(HorizontalAlign.Start)
            }, (account: ArchiveAccount) => JSON.stringify([account.id, account.name, account.status, account.epoch, account.revision]))
          }.width('100%').constraintSize({ maxWidth: PageMetrics.roster }).padding(PageMetrics.inset).alignItems(HorizontalAlign.Start)
        }.width('100%').height('100%').align(Alignment.Top).backgroundColor($r('app.color.paper'))
      }
      if (this.privatePage) {
        Scroll() {
          Column({ space: PageMetrics.group }) {
            this.pageHeader('连接电脑', () => { this.privatePage = false; this.errorText = ''; })
            Column({ space: PageMetrics.pair }) {
              Text('电脑的私网 HTTPS 地址').fontSize(TypeScale.body).lineHeight(TypeScale.bodyLine).fontColor($r('app.color.ink'))
              TextInput({ text: this.privateInput, placeholder: 'https://computer.network.ts.net' })
                .backgroundColor($r('app.color.panel')).fontColor($r('app.color.ink')).fontSize(TypeScale.body)
                .borderRadius(PageMetrics.corner).constraintSize({ minHeight: 52 }).accessibilityText('电脑的私网 HTTPS 地址')
                .enabled(!this.opening).onChange((value: string) => { this.privateInput = value; this.errorText = ''; })
                .enterKeyType(EnterKeyType.Go).onSubmit(() => { if (!this.opening) { this.privateConnect(this.privateInput); } })
              if (this.errorText) {
                Text(this.errorText).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.danger')).wordBreak(WordBreak.BREAK_ALL)
              }
            }.width('100%').alignItems(HorizontalAlign.Start)
            Text('首次使用需在浏览器授权。仅连接所选电脑，切到后台会暂停连接。')
              .fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.subtle'))
            ActionButton({ label: this.opening ? '正在连接' : '连接', prominent: true, available: !this.opening,
              action: () => { this.privateConnect(this.privateInput); } })
          }.width('100%').constraintSize({ maxWidth: PageMetrics.form }).padding(PageMetrics.inset).alignItems(HorizontalAlign.Start)
        }.width('100%').height('100%').backgroundColor($r('app.color.paper'))
      }
      if (this.privateMessage) {
        Scroll() {
          Column({ space: PageMetrics.group }) {
            BrandHeading({ contextLine: this.target ? this.store.label(this.target) : '' })
            Text(this.privateMessage === 'login' ? '登录与电脑相同的 Tailscale 私网，授权后返回 Code Assitant。' : this.privateMessage)
              .fontSize(TypeScale.body).fontColor($r('app.color.subtle')).textAlign(TextAlign.Center).wordBreak(WordBreak.BREAK_ALL)
            if (this.privateMessage === 'login') {
              ActionButton({ label: '在浏览器中授权', action: () => {
                this.privateNet.authorize(getContext(this) as common.UIAbilityContext).catch(() => { this.toast('无法打开授权页，请重新连接'); });
              } })
            } else { LoadingProgress().width(32).height(32).color($r('app.color.accent')) }
            ActionButton({ label: '取消连接', secondary: true, quiet: true, action: () => { this.cancelConnection(); } })
          }.width('100%').constraintSize({ maxWidth: PageMetrics.form }).padding(PageMetrics.inset)
        }.width('100%').height('100%').backgroundColor($r('app.color.paper'))
      }
      if (this.renaming) {
        Scroll() {
          Column({ space: 16 }) {
            Text('重命名电脑').fontSize(TypeScale.title).lineHeight(TypeScale.titleLine).fontWeight(TypeScale.bodyWeight).fontColor($r('app.color.ink')).width('100%')
            TextInput({ text: this.computerName }).accessibilityText('电脑名称').fontSize(TypeScale.body)
              .backgroundColor($r('app.color.panel')).borderRadius(PageMetrics.corner).constraintSize({ minHeight: 52 }).maxLength(80).onChange(value => { this.computerName = value; })
            ActionButton({ label: '保存', action: () => {
              this.store.rename(this.renaming, this.computerName).then(() => {
                this.renaming = ''; this.addresses = [...this.addresses];
              }).catch(() => { this.toast('未能保存电脑名称'); });
            } })
            ActionButton({ label: '取消', secondary: true, action: () => { this.renaming = ''; } })
          }.width('100%').constraintSize({ maxWidth: PageMetrics.form }).padding(PageMetrics.inset)
        }.width('100%').height('100%').backgroundColor($r('app.color.paper'))
      }
      if (this.cover && this.connected && !this.localResume && this.checkingLocal && this.foreground()) {
        ChatOpening({ status: '' })
      }
      if (this.cover && this.connected && !this.privateMessage && !this.localResume && !this.checkingLocal) {
        Scroll() {
          Column({ space: PageMetrics.group }) {
            SurfaceMessage({ loading: this.reconnecting || this.opening,
              message: this.reconnectText || '正在核对连接' })
            if (this.reconnecting || this.opening) {
              ActionButton({ label: '取消连接', secondary: true, quiet: true, action: () => { this.cancelConnection(); } })
            } else {
              ActionButton({ label: '重新连接', action: () => { this.retryWorkspace(); } })
            }
          }.width('100%').constraintSize({ maxWidth: PageMetrics.form }).padding(PageMetrics.inset)
        }.width('100%').height('100%').backgroundColor($r('app.color.paper'))
      }
    }.width('100%').height('100%')
  }
}
