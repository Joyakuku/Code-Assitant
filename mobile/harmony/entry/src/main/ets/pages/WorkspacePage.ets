import { QuotaView } from '../services/ProviderQuota';
import { QuotaShortcut, QuotaPanel } from './QuotaPanel';
import { ReleaseFlow, ReleaseView } from '../services/ReleaseFlow';
import { ReleasePanel } from './ReleasePanel';
import { NativePreferences } from '../services/NativePreferences';
import { NetworkProbe } from '../services/NetworkProbe';
import { patchRows } from '../services/RowUpdates';
import { Motion } from './Motion';
import { WindowBackdrop } from './WindowBackdrop';
import { GatewayHttp } from '../services/GatewayHttp';
import { common } from '@kit.AbilityKit';
import { DirectoryFeed } from '../services/DirectoryFeed';
import { SessionMenu } from './SessionMenu';
import { SessionWindow } from '../services/SessionWindow';
import { ReadingRow } from '../services/ArchiveReader';
import { DraftTransfer } from '../services/DraftTransfer';
import { BrandHeading, SurfaceMessage, PageHeading, ChatOpening } from './VisualFrame';
import { ApplicationPanel } from './ApplicationPanel';
import { DeliveryPanel } from './DeliveryPanel';
import { SideTransfer } from '../services/SideTransfer';
import { DisplayValues, WorkspacePreferences } from '../services/WorkspacePreferences';
import { Approval } from '../services/Approval';
import { ProjectPanel } from './ProjectPanel';
import { ProjectDownload, ProjectBookmark, ProjectBookmarks, ProjectLayout } from '../services/ProjectTools';
import { KeyCode } from '@kit.InputKit';
import { MobileIdentity } from '../services/MobileIdentity';
import { reducedMotion } from './MessageArrival';
import { RailGesture } from '../services/RailGesture';
import { AnimatorResult, LengthMetrics } from '@kit.ArkUI';
import { ArchiveObject } from '../services/OfflineArchive';
import { DirectorySnapshot, OnlineReader, ReaderSnapshot, SessionTarget } from '../services/OnlineReader';
import { DirectoryItem, WorkspaceCatalog } from '../services/WorkspaceCatalog';
import { ReadingMetrics } from '../services/ReadingMetrics';
import { ReadingPage } from '../services/ArchiveReader';
import { StartupReading } from '../services/StartupReading';
import { NativeReadingPage } from './ReadingPage';
import { ActionButton, ReadingAction } from './ActionButton';
import { WindowPanel } from './WindowPanel';
import { PageMetrics, TypeScale } from './TypeScale';

class DirectorySource implements IDataSource {
  private listeners: DataChangeListener[] = [];
  private items: DirectoryItem[] = [];
  totalCount(): number { return this.items.length; }
  getData(index: number): DirectoryItem { return this.items[index]; }
  registerDataChangeListener(listener: DataChangeListener): void {
    if (!this.listeners.includes(listener)) { this.listeners.push(listener); }
  }
  unregisterDataChangeListener(listener: DataChangeListener): void {
    this.listeners = this.listeners.filter((item: DataChangeListener) => item !== listener);
  }
  private signatures: string[] = [];
  replace(items: DirectoryItem[]): void {
    const before = this.items, old = this.signatures;
    this.signatures = items.map((item: DirectoryItem) => item.signature());
    if (this.listeners.length && (before.length !== items.length ||
        before.some((item: DirectoryItem, i: number) => item.key !== items[i].key))) {
      const previous = new Map<string, string>();
      for (let i = 0; i < before.length; i++) { previous.set(before[i].key, old[i]); }
      this.items = before.slice();
      patchRows(this.items, items, this.listeners, before.map((item: DirectoryItem) => item.key),
        items.map((item: DirectoryItem) => item.key),
        items.map((item: DirectoryItem, i: number) => previous.get(item.key) !== this.signatures[i]));
      return;
    }
    this.items = items;
    this.listeners.forEach((listener: DataChangeListener) => {
      for (let i = 0; i < items.length; i++) { if (old[i] !== this.signatures[i]) { listener.onDataChange(i); } }
    });
  }
}

@Component
export struct WorkspacePage {
  @Prop liveSideVersion: string = '';
  watchQueue: (proof: ReaderSnapshot, hint: (valid: boolean) => void) => () => void = () => () => {};
  journal: (proof: ReaderSnapshot, operation: string, attempt: string, previous: ArchiveObject | null,
    next: ArchiveObject | null) => Promise<string> = async () => '';
  online: OnlineReader | null = null;
  download: (proof: ReaderSnapshot, file: ProjectDownload) => void = () => {};
  respond: (proof: ReaderSnapshot, card: Approval, response: ArchiveObject) => Promise<string> = async () => 'blocked';
  webAction: (proof: ReaderSnapshot, action: string, fields: ArchiveObject) => Promise<string> = async () => 'blocked';
  stopTask: (proof: ReaderSnapshot) => Promise<string> = async () => 'blocked';
  verifyEditor: (initial: ReaderSnapshot, fresh: ReaderSnapshot) => void = () => {};
  editable: (session: string) => boolean = () => false;
  openComposer: (proof: ReaderSnapshot) => Promise<DraftTransfer | null> = async () => null;
  sideLifecycle: (proof: ReaderSnapshot, action: string, child: string, closeVersion: string,
    visible: () => boolean) => Promise<string> = async () => 'blocked';
  terminalSlot: (route: ArchiveObject) => Promise<string> = async () => '';
  sideTransfer: (reader: OnlineReader, proof: ReaderSnapshot) => SideTransfer | null = () => null;
  followSide: (session: string, changed: (valid: boolean) => void, proof: ReaderSnapshot,
    reader: OnlineReader, unavailable: () => void, latest: () => ReaderSnapshot | null) => () => void = () => () => {};
  follow: (session: string, changed: (valid: boolean) => void, proof: ReaderSnapshot, attempt: string,
    latest: () => ReaderSnapshot | null) => () => void = () => () => {};
  @Prop computer: string = '';
  @Prop resumeAction: string = '';
  resumeTap: () => void = () => {};
  @Prop @Watch('syncRail') readingOnly: boolean = false;
  initialSession: string = '';
  localPage: ReadingPage | null = null;
  @Prop @Watch('connectionChanged') awaitingConnection: boolean = false;
  @Prop launchOffline: boolean = false;
  connectionTap: () => void = () => {};
  connectedReader: () => OnlineReader | null = () => null;
  connectedOptions: () => WorkspacePreferences | null = () => null;
  private connectionChanged(): void {
    if (this.awaitingConnection) { this.cancelNetworkTest(); this.clearQuota(); return; }
    if (this.online) { return; }
    this.online = this.connectedReader();
    this.displayOptions = this.connectedOptions();
    if (!this.online || !this.startupPreview()) { this.clearPreview(); }
    if (this.online) { this.openDirectory(); }
  }
  discardLaunch: () => void = () => {};
  cachePage: (proof: ReaderSnapshot, visible: ReadingRow[]) => void = () => {};
  startupPreview: () => boolean = () => false;
  @State private startupPage: ReadingPage | null = null;
  private startupRead: StartupReading | null = null;
  @State private bodyPreview: ReadingPage | null = null;
  @State private previewOffline: boolean = false;
  private clearPreview(): void {
    this.previewOffline = false;
    this.bodyPreview = null; this.startupRead?.cancel(); this.startupRead = null; this.startupPage = null;
  }
  private previewCurrent(key: string, revision: number): boolean {
    return revision === this.generation && this.selection === key && !this.initialSession && this.loading &&
      !this.proof && !this.settings && !this.menuItem && !this.details && !this.transferring && !this.sessionsVisible() &&
      !this.moving && this.values['startup'] === 'recent' && this.model.contains(key) &&
      (this.localPage?.session === key || this.model.mostRecent() === key) && this.startupPreview();
  }
  registerSelection: (key: string) => void = () => {};
  private directoryReader: OnlineReader | null = null;
  @State private selectedItem: DirectoryItem | null = null;
  private directoryEpoch: number = 0;
  @State private directoryBusy: boolean = false;
  @State private directoryError: string = '';
  private firstLoad: boolean = true;
  metrics: ReadingMetrics | null = null;
  close: () => void = () => {};
  choose: () => void = () => {};
  reject: () => void = () => {};
  registerBack: (callback: () => void) => void = () => {};
  @Prop alertsEnabled: boolean = false;
  @Prop backgroundResult: string = '';
  @Prop savingAlerts: boolean = false;
  toggleAlerts: () => void = () => {};
  @State savingDelivery: boolean = false;
  displayOptions: WorkspacePreferences | null = null;
  @State category: number = -1;
  @State sideWidth: number = 0;
  @State values: DisplayValues = {};
  @State preferenceMessage: string = '';
  @State writing: boolean = false;
  @State loadingOptions: boolean = false;
  private settingsRevision: number = 0;
  private settingsScroll: Scroller = new Scroller();
  private async readOptions(): Promise<void> {
    if (!this.displayOptions || this.writing || this.loadingOptions) { return; }
    const revision = ++this.settingsRevision;
    this.loadingOptions = true; this.preferenceMessage = '';
    try {
      const values = await this.displayOptions.read();
      if (this.settingsRevision === revision) { this.values = values; }
    } catch (error) {
      if (this.settingsRevision === revision) {
        this.values = {};
        this.preferenceMessage = (error as Error).message === '工作台响应超时' ?
          '读取设置超时，请刷新重试' : '无法核对当前偏好，请刷新重试';
      }
    } finally { if (this.settingsRevision === revision) { this.loadingOptions = false; } }
  }
  private async modify(key: string, value: string): Promise<void> {
    if (!this.settings || this.loadingOptions || this.writing || !this.displayOptions || !this.values['theme'] ||
        this.values[key] === value ||
        !WorkspacePreferences.allowed(key, value)) { return; }
    const revision = ++this.settingsRevision;
    this.writing = true; this.preferenceMessage = '正在保存';
    try {
      const expected = this.values[key];
      const result = await this.displayOptions.change(key, expected, value);
      if (this.settingsRevision !== revision) { return; }
      const values = await this.displayOptions.read();
      if (this.settingsRevision !== revision) { return; }
      this.values = values;
      this.preferenceMessage = result === 'applied' && values[key] === value ? '已在本机生效' :
        result === 'blocked' ? '设置已变化，请核对后再选择' :
        result === 'partial' ? '仅部分保存，请刷新核对' : '保存结果待确认，请刷新核对';
    } catch {
      if (this.settingsRevision === revision) { this.values = {}; this.preferenceMessage = '保存结果待确认，请刷新核对'; }
    } finally { if (this.settingsRevision === revision) { this.writing = false; } }
  }
  nativePreferences: NativePreferences | null = null;
  releaseIdle: () => boolean = () => false;
  private saveInput: () => Promise<boolean> = async () => true;
  private updates: ReleaseFlow | null = null;
  @State release: ReleaseView | null = null;
  private newer(): boolean {
    return !!this.release && this.release.build > MobileIdentity.buildNumber() && !this.release.skipped;
  }
  private syncUpdates(): void {
    if (!this.nativePreferences) { return; }
    if (this.readingOnly || !this.foreground || !this.online || !this.online.releaseScope()) {
      this.updates?.close(); this.updates = null; this.release = null; return;
    }
    if (!this.nativePreferences || this.updates || this.directoryBusy || this.awaitingConnection) { return; }
    try {
      this.updates = new ReleaseFlow(this.online, this.nativePreferences,
        (view: ReleaseView) => { this.release = view; }, () => this.reject(), () => this.installIdle());
      this.updates.start();
      if (this.section === '版本更新') { this.updates.open(true); }
    } catch { this.updates = null; }
  }
  private installIdle(): boolean {
    return this.settings && this.section === '版本更新' && this.releaseIdle() && !this.readingOnly && this.foreground &&
      !this.transferring && !this.frameBusy && !this.framePending && !this.loading && !this.viewing &&
      !this.panelOpen && !this.paneLocked() && !SessionWindow.current;
  }
  private async updateAction(action: string): Promise<void> {
    const flow = this.updates, view = this.release;
    if (!flow || !view) { this.getUIContext().getPromptAction().showToast({ message: '请重新连接电脑后再试' }); return; }
    if (action === 'skip' || action === 'auto' || action === 'downloadOption') {
      await flow.option(action === 'auto' ? 'check' : action === 'downloadOption' ? 'download' : 'skip'); return;
    }
    if (action === 'install') {
      const result = await this.getUIContext().getPromptAction().showDialog({
        title: '安装 ' + view.version + '（' + view.build + '）？',
        message: '电脑将使用本机签名，通过 HDC 覆盖此应用。请确认没有未保存输入、上传、活动终端或待核对发送。安装时应用会关闭。',
        buttons: [{ text: '取消', color: $r('app.color.subtle') }, { text: '确认安装', color: $r('app.color.accent') }]
      }).catch(() => null);
      if (result?.index !== 1 || this.updates !== flow || view.seq !== this.release?.seq) { return; }
      if (!this.installIdle() || !await this.saveInput().catch(() => false) || !this.installIdle()) {
        this.getUIContext().getPromptAction().showToast({ message: '请先保存输入，关闭侧聊、终端和传输后再试。' }); return;
      }
      if (this.updates !== flow || view.seq !== this.release?.seq || view.sha256 !== this.release?.sha256) { return; }
    }
    await flow.request(action, action === 'check');
  }
  private openPreferences(quota: boolean = false): void {
    if (!this.canNavigate()) { return; }
    this.clearMotion();
    this.fromQuota = quota;
    this.category = quota ? WorkspacePreferences.quotaIndex : -1;
    this.settings = true; this.settingsLayout();
    if (quota) { this.showQuota(); }
    if (!this.values['theme']) { this.readOptions(); }
  }
  private settingsLayout(): void {
    const context = this.getUIContext();
    const width = WorkspacePreferences.columns(this.widthVp, context.px2vp(context.fp2px(16)) / 16);
    if (this.sideWidth && !width && this.category < 0) { this.category = 0; }
    this.sideWidth = width;
  }
  // A preference acknowledgement may arrive while the directory is
  // reading a previously captured exclusion list.
  private loadingIcons: Map<string, boolean> | null = null;
  private iconChanged(id: string, visible: boolean): void {
    this.loadingIcons?.set(id, visible);
    this.catalog.showIcon(id, visible);
  }
  @State private quota: QuotaView | null = null;
  @State quotaBusy: boolean = false;
  private fromQuota: boolean = false;
  private quotaTicket: number = 0;
  private quotaExpiry: number = -1;
  private clearQuota(): void {
    clearTimeout(this.quotaExpiry); this.quotaExpiry = -1;
    this.quotaTicket++; this.quota = null; this.quotaBusy = false;
  }
  private async showQuota(refresh: boolean = false): Promise<void> {
    if (this.quotaBusy || (!refresh && this.quota?.lifetime)) { return; }
    this.clearQuota();
    const online = this.online, entry = this.catalog.entry, host = this.catalog.host, ticket = this.quotaTicket;
    const current = (): boolean => this.foreground && !this.readingOnly && !this.viewing && !this.awaitingConnection &&
      ticket === this.quotaTicket && this.online === online && this.catalog.entry === entry && this.catalog.host === host &&
      (this.settings ? this.category === WorkspacePreferences.quotaIndex : this.sessionsVisible());
    if (!current()) { return; }
    if (host !== 'local' && host !== entry) { this.quota = new QuotaView('当前远程接入不支持额度查询'); return; }
    if (!online || !entry) { this.quota = new QuotaView('请先连接电脑并选择接入'); return; }
    this.quotaBusy = true;
    try {
      const started = Date.now();
      const view = await online.quota(entry, current, this.reject, refresh);
      if (!current()) { return; }
      if (view.lifetime > 0) {
        const elapsed = Date.now() - started;
        if (elapsed < 0 || elapsed >= view.lifetime * 1000) { this.clearQuota(); return; }
        this.quotaExpiry = setTimeout(() => {
          if (ticket === this.quotaTicket) { this.clearQuota(); }
        }, view.lifetime * 1000 - elapsed);
      }
      this.quota = view;
    } catch {
      if (current()) { this.quota = new QuotaView('暂时无法读取额度'); }
    } finally {
      if (this.quotaTicket === ticket) { this.quotaBusy = false; }
    }
  }
  private pageIndex(): number { return Math.max(0, this.category); }
  private selectCategory(index: number): void {
    if (this.writing || this.savingDelivery || this.category === index) { return; }
    this.cancelNetworkTest();
    this.cancelUsage();
    this.fromQuota = false;
    this.getUIContext().animateTo(Motion.timing(Motion.reveal), () => { this.category = index; });
    if (index === WorkspacePreferences.quotaIndex) { this.showQuota(); }
    else if (this.quotaBusy) { this.clearQuota(); }
    if (index === WorkspacePreferences.storageIndex) { this.refreshUsage(); }
    if (this.sideWidth) { this.settingsScroll.scrollEdge(Edge.Top); }
  }
  @State networkStep: number = 0;
  @State networkSummary: string = '';
  private probe: NetworkProbe | null = null;
  private cancelNetworkTest(): void {
    this.probe?.cancel(); this.probe = null;
    this.networkStep = 0; this.networkSummary = '';
  }
  private async testNetwork(): Promise<void> {
    const reader = this.online;
    const visible = (): boolean => this.settings && this.pageIndex() === 2 && this.online === reader &&
      this.foreground && !this.readingOnly && !this.awaitingConnection;
    if (!reader || this.probe || !visible()) { return; }
    const probe = new NetworkProbe();
    this.probe = probe; this.networkSummary = ''; this.networkStep = 1;
    const current = (): boolean => this.probe === probe && visible();
    try {
      const result = await reader.testNetwork(probe, current, (step: number) => {
        if (current()) { this.networkStep = step; }
      });
      if (current() && probe.sameRoute()) { this.networkSummary = result; }
    } catch {
      if (current() && probe.sameRoute()) { this.networkSummary = '无法核对当前连接，请重新连接电脑'; }
    } finally {
      probe.cancel();
      if (this.probe === probe) { this.probe = null; this.networkStep = 0; }
    }
  }
  @State archiveSummary: string = '';
  @State siteSummary: string = '';
  @State gatewaySummary: string = '';
  @State checkingUsage: boolean = false;
  private usageReader: OnlineReader | null = null;
  private cancelUsage(): void {
    this.usageReader?.cancel(); this.usageReader = null; this.checkingUsage = false;
    this.archiveSummary = ''; this.siteSummary = ''; this.gatewaySummary = '';
  }
  private async refreshUsage(): Promise<void> {
    if (!this.settings || this.category !== WorkspacePreferences.storageIndex || this.checkingUsage || !this.online) { return; }
    const reader = this.online.projectReader();
    this.usageReader = reader; this.checkingUsage = true;
    this.archiveSummary = '正在统计'; this.siteSummary = '正在估算'; this.gatewaySummary = '正在读取';
    const active = (): boolean => this.settings && this.category === WorkspacePreferences.storageIndex && this.usageReader === reader;
    const archive = async (): Promise<void> => {
      const counts = await reader.archiveUsage().catch(() => null);
      if (!active()) { return; }
      this.archiveSummary = counts ? '已保存 ' + String(counts['history']) + ' 个会话的记录\n' +
        String(counts['active']) + ' 个会话有草稿或待发内容，其中 ' + String(counts['pending']) + ' 个有待发内容' : '暂时无法统计本机记录';
    };
    const site = async (): Promise<void> => {
      const size = await this.displayOptions?.siteBytes(active).catch(() => null);
      if (active()) {
        this.siteSummary = typeof size === 'number' ? '约 ' + WorkspacePreferences.bytes(size) + '，仅统计当前账号的偏好数据' : '暂时无法估算显示偏好占用';
      }
    };
    const gateway = async (): Promise<void> => {
      const totals = await reader.transferUsage(() => {
        if (active()) { this.cancelUsage(); this.reject(); }
      }).catch(() => null);
      if (!active()) { return; }
      this.gatewaySummary = totals ? '本次登录涉及 ' + String(totals['sessionCount']) + ' 个会话\n已传输 ' +
        WorkspacePreferences.bytes(totals['totalBytes'] as number) + ' · 缓存复用 ' +
        WorkspacePreferences.bytes(totals['totalReusedBytes'] as number) : reader.settingsIssue || '暂时无法读取汇总，请稍后刷新';
    };
    await Promise.all([archive(), site(), gateway()]);
    if (active()) { this.checkingUsage = false; this.usageReader = null; }
  }
  openingExclusions: string[] | null = null;
  hiddenApplications: () => Promise<string[]> = async () => [];
  createChat: (entry: string, host: string, receive: (session: string) => void) => Promise<void> = async () => {};
  records: () => void = () => {};
  licenses: () => string = () => '';
  permission: () => boolean | null = () => null;
  @State @Watch('syncRail') settings: boolean = false;
  @State section: string = '';
  @State content: string = '';
  private childBack: () => void = () => {};
  private generation: number = 0;
  private model: WorkspaceCatalog = new WorkspaceCatalog();
  private list: DirectorySource = new DirectorySource();
  private scroll: Scroller = new Scroller();
  private searchTimer: number = -1;
  private attempt: string = '';
  @State @Watch('syncRail') widthVp: number = 0;
  @State @Watch('syncRail') heightVp: number = 0;
  @State @Watch('syncRail') panelOpen: boolean = false;
  @State @Watch('syncRail') drawer: boolean = false;
  private focusTimer: number = -1;
  private focus(id: string): void {
    clearTimeout(this.focusTimer);
    const generation = this.generation;
    this.focusTimer = setTimeout(() => {
      if (generation !== this.generation || this.settings || this.details || this.transferring) { return; }
      try { this.getUIContext().getFocusController().requestFocus(id); } catch { /* A transition detached the target. */ }
    }, 0);
  }
  @State @Watch('syncRail') private dockSessions: boolean = false;
  @State private moving: number = 0;
  @State private fraction: number = 0;
  private railAnimator: AnimatorResult | null = null;
  private origin: number = -1;
  private downAt: number = 0;
  private accepted: number = 0;
  private startFraction: number = 0;
  @State @Watch('syncRail') viewing: boolean = false;
  @State @Watch('syncRail') streamFocused: boolean = false;
  private streamReader: OnlineReader | null = null;
  private leaveStream: () => void = () => {};
  private openStream(): void {
    if (!this.online || !this.foreground || !this.canNavigate() || this.moving || this.frameBusy) { return; }
    this.streamReader = this.online.projectReader();
    this.viewing = true;
  }
  private closeStream(): void {
    this.streamReader?.cancel(); this.streamReader = null;
    this.leaveStream = () => {}; this.viewing = false; this.streamFocused = false;
    if (this.foreground && this.sessionsVisible()) { this.focus('sessions-stream'); }
  }
  private frame: ArrayBuffer | null = null;
  private frameTimer: number = -1;
  private frameGateway: string = '';
  @State framePending: boolean = false;
  @State frameBusy: boolean = false;
  private frameTarget: (png: ArrayBuffer) => Promise<boolean> = async () => false;
  private keepFrame(png: ArrayBuffer | null, gateway: string = ''): void {
    clearTimeout(this.frameTimer);
    this.frameGateway = png ? gateway : '';
    this.frame = this.frameGateway ? png : null; this.framePending = !!this.frame;
    if (this.frame) { this.frameTimer = setTimeout(() => this.keepFrame(null), 600000); if (this.panelOpen) { this.hideProject(); } }
  }
  private async insertFrame(): Promise<void> {
    const png = this.frame, key = this.selection, proof = this.verifiedReader(key);
    if (!png || this.frameBusy || !proof?.uploadVersion || proof.draftGateway !== this.frameGateway || this.panelOpen || this.readingOnly) { return; }
    this.frameBusy = true;
    try {
      const result = await this.getUIContext().getPromptAction().showDialog({
        title: '将标注加入「' + (this.selectedItem?.title || key) + '」的草稿？', message: '确认后上传附件，仍需点击发送。',
        buttons: [{ text: '取消', color: $r('app.color.subtle') }, { text: '加入草稿', color: $r('app.color.accent') }] });
      const current = this.verifiedReader(key);
      if (result.index !== 1 || png !== this.frame || !current?.uploadVersion || current.binding !== proof.binding ||
          current.writerScope !== proof.writerScope || current.draftAccount !== proof.draftAccount || current.draftGateway !== proof.draftGateway) { return; }
      if (await this.frameTarget(png)) { if (png === this.frame) { this.keepFrame(null); } }
      else { this.getUIContext().getPromptAction().showToast({ message: '请核对输入框和附件容量' }); }
    } catch {} finally { this.frameBusy = false; }
  }
  private paneLocked: () => boolean = () => false;
  private touch(event: TouchEvent): void {
    if (event.type === TouchType.Cancel || event.touches.length > 1) {
      this.origin = -1;
      if (this.accepted) { this.cancelPan(); }
      return;
    }
    if (event.type === TouchType.Down) {
      this.origin = event.touches.length === 1 && event.source === SourceType.TouchScreen &&
        event.sourceTool !== SourceTool.Pen ? event.touches[0].x : -1;
      this.downAt = Date.now();
    } else if (event.type === TouchType.Up) { this.origin = -1; }
  }
  private canNavigate(): boolean {
    return !this.viewing && !this.awaitingConnection && !this.readingOnly && !this.settings && !this.menuItem && !this.details && !this.transferring && !this.paneLocked();
  }
  private judge(event: PanGestureEvent): GestureJudgeResult {
    if (!this.canNavigate() || this.origin < 0) { return GestureJudgeResult.REJECT; }
    const side = RailGesture.side(this.origin, this.widthVp, event.offsetX, event.offsetY,
      Date.now() - this.downAt, this.sessionsVisible() ? this.navWidth() : 0,
      this.panelOpen ? this.panelSize() : 0, !!this.proof?.page, this.railAnimator ? this.moving : 0);
    this.origin = -1;
    this.accepted = side;
    return side ? GestureJudgeResult.CONTINUE : GestureJudgeResult.REJECT;
  }
  private stopAnimation(): void {
    const animation = this.railAnimator;
    this.railAnimator = null;
    animation?.cancel();
  }
  private clearMotion(): void {
    this.stopAnimation(); this.moving = 0; this.accepted = 0; this.origin = -1;
  }
  private startPan(offset: number): void {
    const side = this.accepted;
    if (!side || !this.canNavigate()) { this.accepted = 0; return; }
    this.stopAnimation();
    this.startFraction = this.exposure(side);
    this.moving = side;
    this.changePan(offset);
  }
  private changePan(offset: number): void {
    if (!this.accepted || this.moving !== this.accepted || this.railAnimator) { return; }
    this.fraction = RailGesture.position(this.startFraction, this.moving, offset,
      this.moving > 0 ? this.navWidth() : this.panelSize());
  }
  private endPan(event: GestureEvent): void {
    if (!this.accepted || this.moving !== this.accepted) { return; }
    this.changePan(event.offsetX);
    this.settle(this.moving, RailGesture.finish(this.fraction, this.moving, event.velocityX));
  }
  private cancelPan(): void {
    this.accepted = 0;
    if (this.moving && !this.railAnimator) { this.settle(this.moving, this.isOpen(this.moving)); }
  }
  private isOpen(side: number): boolean { return side > 0 ? this.sessionsVisible() : this.panelOpen; }
  private exposure(side: number): number {
    return this.moving === side ? this.fraction : this.isOpen(side) ? 1 : 0;
  }
  private settle(side: number, open: boolean): void {
    this.stopAnimation();
    this.accepted = 0;
    const from = this.exposure(side), to = open ? 1 : 0;
    this.moving = side; this.fraction = from;
    const finish = (): void => {
      this.railAnimator = null; this.moving = 0;
      // Canceling leaves the original focus, viewport and controllers intact.
      if (!this.canNavigate() || open === this.isOpen(side)) { return; }
      if (side > 0) { if (open) { this.showSessions(); } else { this.hideSessions(); } }
      else if (open) { this.reveal(); } else { this.hideProject(); }
    };
    try {
      if (Math.abs(from - to) < 0.01 ||
          reducedMotion()) { finish(); return; }
      const animation = this.getUIContext().createAnimator({
        duration: Motion.rail(from - to), easing: Motion.glide,
        delay: 0, fill: 'forwards', direction: 'normal', iterations: 1, begin: from, end: to
      });
      this.railAnimator = animation;
      animation.onFrame = (position: number) => { if (animation === this.railAnimator) { this.fraction = position; } };
      animation.onFinish = () => { if (animation === this.railAnimator) { finish(); } };
      animation.play();
    } catch { finish(); }
  }
  private sessionsVisible(): boolean { return this.drawer || this.leftSize() > 0; }
  private covering(): boolean { return this.drawer && !this.leftSize(); }
  private navWidth(): number {
    const available = ProjectLayout.sidebar(this.widthVp, this.heightVp, false);
    return this.leftSize() || available || Math.max(0, Math.min(420, this.widthVp * 0.9, this.widthVp - 12));
  }
  private showSessions(): void {
    if (!this.canNavigate()) { return; }
    this.clearMotion();
    this.dockSessions = true;
    if (!this.leftSize()) { this.panelOpen = false; }
    this.drawer = !this.leftSize();
    if (this.catalog.entry) { this.showQuota(); }
    this.focus(this.catalog.entry ? 'sessions-filter' : 'sessions-settings');
  }
  private hideSessions(): void {
    this.clearMotion();
    this.drawer = false; this.dockSessions = false;
    this.focus(this.proof?.page ? 'reading-title' : 'workspace-home');
  }
  private hideProject(): void {
    this.clearMotion();
    this.panelOpen = false;
    this.focus('reading-title');
  }
  @State private menuItem: DirectoryItem | null = null;
  private menuReader: OnlineReader | null = null;
  private menuBack: () => void = () => {};
  private menuAnchor: number = 0;
  private unreadKeys: Set<string> = new Set();
  private unreadRevision: number = 0;
  private async unread(key: string = '', marked: boolean = false): Promise<void> {
    if (!this.displayOptions || (!marked && key && !this.unreadKeys.has(key))) { return; }
    const revision = ++this.unreadRevision;
    try {
      const keys = await this.displayOptions.unread(key, marked);
      if (revision !== this.unreadRevision) { return; }
      this.unreadKeys = new Set(keys); this.filter();
    } catch {
      if (key && revision === this.unreadRevision) { this.getUIContext().getPromptAction().showToast({ message: '未能保存本机未读标记' }); }
    }
  }
  private showMenu(item: DirectoryItem, y: number): void {
    if (!this.canNavigate() || !this.online || this.directoryBusy || this.moving || item.group ||
        !this.model.contains(item.key) || !this.sessionsVisible()) { return; }
    const selected = this.model.detail(item.key);
    if (!selected) { return; }
    this.menuAnchor = y; this.menuReader = this.online.projectReader(); this.menuItem = selected;
  }
  private closeMenu(): void {
    this.menuReader?.cancel(); this.menuReader = null; this.menuItem = null; this.menuBack = () => {};
  }
  private finishMenu(kind: string, value: string): void {
    const item = this.menuItem;
    this.closeMenu();
    if (!item || this.readingOnly || this.awaitingConnection) { return; }
    if (kind === 'unread') { this.unread(item.key, !item.unread); return; }
    if (kind === 'copy') { this.getUIContext().getPromptAction().showToast({ message: '已复制' }); return; }
    if (kind === 'message-action') { this.openCreated(value); return; }
    if (!kind || kind === 'window') { return; }
    if (kind === 'archive' || kind === 'delete') {
      if (SessionWindow.current?.proof.verifiedSession === item.key) { SessionWindow.current.close(); }
      if (item.key === this.selection) { this.dismiss(); this.showSessions(); }
      this.unread(item.key);
    }
    this.load(this.catalog.entry, this.catalog.host, this.catalog.offset);
  }
  private chooseSession(key: string): void {
    if (!this.canNavigate()) { return; }
    if (key === this.selection && this.proof?.page) {
      this.unread(key);
      if (this.covering()) { this.hideSessions(); }
      else { this.focus('reading-title'); }
      return;
    }
    this.read(key);
  }
  private measure(width: number, height: number): void {
    if (width === this.widthVp && height === this.heightVp) { return; }
    this.clearMotion();
    this.widthVp = width; this.heightVp = height;
    if (this.settings) { this.settingsLayout(); }
    if (this.leftSize()) { this.drawer = false; }
    else if (this.dockSessions && !this.panelOpen) { this.drawer = true; }
  }
  @State panelReady: boolean = false;
  private projectReader: OnlineReader | null = null;
  private bookmarks: ProjectBookmarks = new ProjectBookmarks();
  private bookmark: ProjectBookmark = new ProjectBookmark();
  private suspendProject: () => void = () => {};
  private projectBack: () => void = () => {};
  private docked(): boolean { return ProjectLayout.dock(this.widthVp, this.heightVp); }
  private panelSize(): number { return ProjectLayout.panel(this.widthVp, this.heightVp); }
  private leftSize(): number {
    return this.dockSessions ? ProjectLayout.sidebar(this.widthVp, this.heightVp, this.panelOpen) : 0;
  }
  private reveal(): void {
    if (!this.canNavigate() || !this.proof?.page || !this.selection || this.proof.verifiedSession !== this.selection) { return; }
    this.clearMotion();
    if (!this.panelReady) {
      this.projectReader = this.online!.projectReader();
      this.bookmark = this.bookmarks.select(this.selection, this.proof.directory, this.proof.draftGateway, this.proof.draftAccount, this.proof.writerScope);
      this.panelReady = true;
    }
    if (this.drawer) { this.dockSessions = false; }
    this.drawer = false;
    this.panelOpen = true;
    this.focus('project-toolbar');
  }
  private disposePanel(): void {
    this.suspendProject(); this.suspendProject = () => {};
    this.projectReader?.cancel(); this.projectReader = null;
    this.paneLocked = () => false;
    this.panelOpen = false; this.panelReady = false; this.projectBack = () => {};
  }
  @State catalog: DirectorySnapshot = new DirectorySnapshot();
  @State search: string = '';
  @State pinned: boolean = false;
  @State source: string = '';
  @State filters: boolean = false;
  @State empty: boolean = false;
  @State loading: boolean = false;
  @State error: string = '';
  @State selection: string = '';
  @State proof: ReaderSnapshot | null = null;
  @State details: DirectoryItem | null = null;
  @State originalTitle: string = '';
  @State @Watch('syncRail') transferring: boolean = false;
  private entry: string = '';
  private host: string = '';
  private requestedOffset: number = 0;

  private foreground: boolean = false;
  private unbindRail: () => void = () => {};
  private feed: DirectoryFeed | null = null;
  private railActive = (active: boolean): void => { if (!active) { this.keepFrame(null); } this.foreground = active; this.syncRail(); };
  private syncRail(): void {
    if ((this.probe || this.networkSummary) && (!this.foreground || this.readingOnly || this.awaitingConnection || !this.settings)) {
      this.cancelNetworkTest();
    }
    if (!this.foreground || this.readingOnly || this.awaitingConnection || this.viewing ||
        (this.quotaBusy && !this.settings && !this.sessionsVisible())) { this.clearQuota(); }
    if (this.nativePreferences && (!this.foreground || this.readingOnly || !this.firstLoad)) { this.syncUpdates(); }
    if (this.streamFocused || !this.foreground || !this.sessionsVisible() || this.settings || this.transferring || this.readingOnly ||
        !this.online || this.directoryBusy || !this.catalog.entry) {
      this.feed?.stop(); this.feed = null; return;
    }
    if (!this.feed) {
      this.model.clearActivity(); this.filter();
      this.feed = new DirectoryFeed(this.model, () => this.filter(), (fresh: DirectorySnapshot) => {
        // Keep the local icon preferences and the long-press target intact.
        fresh.excluded = this.catalog.excluded; fresh.clients = fresh.filterIcons();
        if (this.catalog.entry !== fresh.entry || this.catalog.host !== fresh.host) { this.clearQuota(); }
        this.model.replace(fresh); fresh.sessions = []; this.catalog = fresh;
        if (this.selection && this.model.contains(this.selection)) { this.selectedItem = this.model.detail(this.selection); }
        this.filter(); this.syncRail();
      }, () => this.reject());
    }
    this.feed.open(this.online, this.catalog);
  }
  aboutToAppear(): void {
    this.foreground = true;
    const hub = (this.getUIContext().getHostContext() as common.UIAbilityContext).eventHub;
    hub.on('bridge-foreground', this.railActive);
    this.unbindRail = () => hub.off('bridge-foreground', this.railActive);
    this.registerBack(() => this.back());
    if (!this.initialSession && this.localPage && this.startupPreview()) { this.startupPage = this.localPage; }
    if (!this.awaitingConnection) { this.openDirectory(); }
  }
  private openDirectory(): void {
    this.registerBack(() => this.back());
    let entry = '', host = '';
    const openingKey = this.initialSession || this.startupPage?.session || '';
    if (openingKey) {
      try {
        const target = new SessionTarget(openingKey);
        entry = target.entry; host = target.host;
      } catch {
        this.directoryError = '通知对应的会话已失效';
        this.firstLoad = false; this.readOptions(); return;
      }
    }
    this.load(entry, host, 0, true);
  }
  aboutToDisappear(): void {
    this.railActive(false);
    this.closeStream();
    this.unbindRail();
    this.closeMenu(); this.unreadRevision++;
    this.clearPreview();
    this.clearMotion(); this.directoryEpoch++; this.directoryReader?.cancel(); this.directoryReader = null;
    this.cancelUsage();
    this.settingsRevision++; clearTimeout(this.focusTimer); this.disposePanel(); this.generation++; clearTimeout(this.searchTimer); this.online?.cancel(); this.registerBack(() => {});
  }
  private back(): void {
    if (this.viewing) { this.leaveStream(); return; }
    if (this.menuItem) { this.menuBack(); return; }
    if (this.transferring) { return; }
    if (this.moving) { this.clearMotion(); return; }
    if (this.section === '版本更新') { this.updates?.open(false); }
    if (this.section) { this.section = ''; this.content = ''; return; }
    if (this.settings) {
      if (this.writing || this.savingDelivery) { return; }
      this.cancelNetworkTest();
      this.cancelUsage();
      if (!this.sideWidth && this.category >= 0 && !this.fromQuota) {
        if (this.quotaBusy) { this.clearQuota(); }
        this.category = -1; return;
      }
      this.settingsRevision++; this.loadingOptions = false;
      this.settings = false; this.category = -1;
      this.focus(this.sessionsVisible() ? (this.fromQuota ? 'sessions-quota' : 'sessions-settings') : this.proof?.page ? 'reading-title' : 'workspace-home'); return;
    }
    if (this.details) { this.originalTitle = ''; this.details = null; this.focus(this.sessionsVisible() ? 'sessions-filter' : 'reading-title'); return; }
    if (this.covering() || (this.sessionsVisible() && !this.panelOpen)) {
      if (this.filters) { this.filters = false; } else { this.hideSessions(); }
      return;
    }
    if (this.panelOpen) { this.projectBack(); return; }
    if (this.proof?.page) { this.childBack(); return; }
    if (this.selection) { this.dismiss(); return; }
    if (this.filters) { this.filters = false; return; }
    if (this.search || this.source || this.pinned) { this.reset(); this.filter(); return; }
    this.close();
  }
  private revoke(key: string): void {
    if (this.selection !== key) { return; }
    this.keepFrame(null);
    this.dismiss();
    this.load(this.catalog.entry, this.catalog.host, this.catalog.offset);
  }
  private dismiss(): void {
    this.closeMenu();
    this.pendingCreated = '';
    this.clearPreview();
    this.clearMotion();
    if (this.drawer) { this.dockSessions = false; }
    this.drawer = false; this.disposePanel(); clearTimeout(this.focusTimer);
    this.selectedItem = null;
    if (this.selection) { this.registerSelection(''); }
    this.generation++; this.online?.cancel(); this.selection = ''; this.proof = null;
    this.details = null; this.originalTitle = '';
    this.loading = false; this.error = ''; this.childBack = () => {};
  }
  private reset(): void {
    clearTimeout(this.searchTimer); this.search = ''; this.source = ''; this.pinned = false; this.filters = false;
  }
  private filter(): void {
    const rows = this.model.rows(this.search, this.pinned, this.source);
    for (const item of rows) { item.unread = !item.group && this.unreadKeys.has(item.key); }
    this.empty = !rows.length; this.list.replace(rows);
  }
  private async load(entry: string, host: string, offset: number = 0, opening: boolean = false): Promise<void> {
    if (this.transferring || !this.online || this.paneLocked()) { return; }
    // Directory queries have their own lifetime. Refreshing a group or
    // looking at another source cannot cancel a live page or its tools.
    this.feed?.stop(); this.feed = null;
    const revision = ++this.directoryEpoch;
    const initialRead = opening && this.firstLoad;
    // A displayed local conversation owns the reading position. Directory
    // ordering must never navigate the tablet to a different conversation.
    const shown = initialRead && !this.initialSession ? this.startupPage?.session || '' : '';
    const options = opening ? this.readOptions() : null;
    this.directoryReader?.cancel();
    const reader = this.selection ? this.online.projectReader() : this.online;
    this.directoryReader = reader;
    if (entry !== this.catalog.entry || host !== this.catalog.host) {
      this.clearQuota();
      this.reset(); this.list.replace([]); this.empty = false;
      const blank = new DirectorySnapshot();
      blank.clients = this.catalog.clients; blank.authorized = this.catalog.authorized;
      blank.excluded = this.catalog.excluded;
      this.model.replace(blank); this.catalog = blank;
    }
    this.entry = entry; this.host = host; this.requestedOffset = offset;
    this.previewOffline = false; this.directoryBusy = true; this.directoryError = '';
    if (!this.selection) { this.loading = true; this.error = ''; }
    const initial = this.openingExclusions;
    this.openingExclusions = null;
    const visibility = initial && !entry && !host && !offset ?
      async (): Promise<string[]> => initial : this.hiddenApplications;
    const changes = new Map<string, boolean>();
    this.loadingIcons = changes;
    const mark = this.metrics?.directory();
    let ready = false;
    try {
      const data = await reader.directory(entry, host, offset, visibility, mark);
      if (revision !== this.directoryEpoch) { return; }
      if (!data || data.denied) {
        if (initialRead && data?.denied) { this.clearPreview(); }
        if (data?.identityRejected) { this.reject(); }
        else { this.directoryError = '当前来源不可用，请重新选择应用'; }
        return;
      }
      if (data.message) { this.directoryError = data.message; return; }
      if (data.entry !== entry) { this.reset(); }
      changes.forEach((visible: boolean, key: string) => data.showIcon(key, visible));
      this.model.replace(data);
      if (this.selection && this.model.contains(this.selection)) { this.selectedItem = this.model.detail(this.selection); }
      if (initialRead) { this.unread(); }
      data.sessions = [];
      if (this.catalog.entry !== data.entry || this.catalog.host !== data.host) { this.clearQuota(); }
      this.catalog = data;
      if (!this.model.sources.includes(this.source)) { this.source = ''; }
      this.filter(); ready = true;
      if (shown && !this.model.contains(shown)) {
        this.clearPreview();
      }
      if (initialRead) { await options; }
    } catch {
      if (revision === this.directoryEpoch) { this.directoryError = '无法读取会话，请重试'; }
    } finally {
      if (this.loadingIcons === changes) { this.loadingIcons = null; }
      mark?.(revision !== this.directoryEpoch ? '目录取消' : ready ? '目录数据就绪' : '目录读取失败');
      if (revision === this.directoryEpoch) {
        this.directoryReader = null; this.directoryBusy = false;
        if (ready) { this.syncRail(); } else { this.model.clearActivity(); this.filter(); }
        if (initialRead) {
          this.discardLaunch();
          if (!ready) { this.previewOffline = !!this.startupPage && this.startupPreview(); }
        }
        if (!this.selection) { this.loading = false; this.error = this.directoryError; }
      }
    }
    if (!ready || !initialRead || (!this.initialSession && !this.catalog.entry)) {
      if (initialRead && revision === this.directoryEpoch && !this.previewOffline) { this.clearPreview(); }
      return;
    }
    this.firstLoad = false;
    if (revision === this.directoryEpoch && (this.sessionsVisible() || this.settings)) { this.syncUpdates(); }
    if (revision !== this.directoryEpoch || this.selection || this.settings || this.details ||
        this.sessionsVisible() || this.moving || this.transferring) { return; }
    const key = this.initialSession || (this.values['startup'] === 'recent' ? shown || this.model.mostRecent() : '');
    if (key && this.model.contains(key)) { await this.read(key, !this.initialSession && !offset); }
    else {
      this.clearPreview();
      if (this.initialSession) { this.directoryError = '当前列表中没有这条通知对应的会话'; }
      else if (shown && key) { this.directoryError = '原对话暂不可用，请从会话列表选择'; }
    }
    this.syncUpdates();
  }
  private async read(key: string, opening: boolean = false): Promise<void> {
    if (!this.canNavigate() || this.directoryBusy || !this.model.contains(key)) { return; }
    this.directoryEpoch++;
    this.metrics?.probe?.open();
    const operation = GatewayHttp.begin('open');
    const cached = opening && this.startupPage?.session === key ? this.startupPage : null;
    this.dismiss();
    if (cached) { this.startupPage = cached; }
    const revision = this.generation;
    this.loading = true; this.selection = key; this.selectedItem = this.model.detail(key);
    this.attempt = this.metrics?.begin('在线核对') || ''; this.metrics?.mark('读取在线页', this.attempt);
    try {
      const current = (): boolean => this.previewCurrent(key, revision);
      if (opening && current()) {
        const preview = new StartupReading();
        this.startupRead = preview;
        preview.allow = (): boolean => this.startupRead === preview && current();
        preview.display = this.values;
        preview.show = (page: ReadingPage) => {
          if (!preview.allow() || page.session !== key || this.startupPage || this.bodyPreview) { return; }
          this.startupPage = page;
        };
      }
      const response = await this.online!.recent(key, this.catalog.offset, this.startupRead || undefined, false,
        (page: ReadingPage) => {
          if (revision !== this.generation || !this.loading || this.selection !== key || page.session !== key ||
              this.proof || this.startupPage || this.awaitingConnection || !this.model.contains(key)) { return; }
          this.metrics?.probe?.event(3, page.rows.length);
          this.bodyPreview = page; operation?.mark('preview');
        }, operation);
      if (revision !== this.generation || this.selection !== key) { return; }
      if (!response || response.denied) {
        if (response?.identityRejected) { this.reject(); } else { this.error = '无法确认当前会话，请重新选择'; }
        return;
      }
      if (!response.page) {
        this.error = response.message || '暂时无法读取此对话，请重试';
        this.previewOffline = !!cached && this.startupPreview();
      }
      else if (response.verifiedSession !== key || response.page.session !== key) {
        this.error = '会话已变化，请重新选择'; return;
      }
      else {
        this.metrics?.probe?.event(4, response.page.rows.length);
        operation?.mark('ready'); this.metrics?.mark('在线页已核对', this.attempt);
        this.registerSelection(key);
        if (!opening) { this.unread(key); }

      }
      this.proof = response;
    } catch {
      if (revision === this.generation) {
        this.error = '无法读取对话，请重试'; this.previewOffline = !!cached && this.startupPreview();
      }
    } finally {
      operation?.mark('closed');
      if (revision === this.generation) {
        if (!this.previewOffline) { this.clearPreview(); }
        this.loading = false;
      }
    }
  }
  private showInfo(license: boolean): void {
    try {
      const traffic = license ? '' : GatewayHttp.traffic();
      this.content = license ? this.licenses() : GatewayHttp.report() + (traffic ? '\n' + traffic : '') + '\n\n' + (this.metrics?.report() || '暂无运行耗时记录');
      this.section = license ? '开源许可' : '本次运行耗时';
    } catch { this.getUIContext().getPromptAction().showToast({ message: '无法打开，请重试' }); }
  }
  private mayCreate(): boolean {
    return !!this.catalog.entry && (this.catalog.host === 'local' || this.catalog.host === this.catalog.entry) &&
      this.catalog.clients.some((item: ArchiveObject) => item['id'] === this.catalog.entry && item['create'] === true);
  }
  private async openCreation(): Promise<void> {
    if (this.transferring || this.loading || this.directoryBusy || !this.mayCreate()) { return; }
    if (!this.canNavigate()) { return; }
    this.transferring = true;
    const revision = this.generation, entry = this.catalog.entry, host = this.catalog.host;
    try {
      await this.createChat(entry, host, (key: string) => {
        if (revision !== this.generation || this.catalog.entry !== entry || this.catalog.host !== host) { return; }
        this.openCreated(key);
      });
    }
    finally { this.transferring = false; }
  }
  // Follow the returned ID inside this workspace. A read retry must never
  // submit a second creation or silently choose the most recent conversation.
  private pendingCreated: string = '';
  private async openCreated(key: string): Promise<void> {
    if (!key || !this.canNavigate() || this.directoryBusy || !this.online) { return; }
    const target = new SessionTarget(key);
    if (target.entry !== this.catalog.entry || target.host !== this.catalog.host) { return; }
    this.dismiss(); this.reset(); this.initialSession = ''; this.firstLoad = false;
    this.pendingCreated = key;
    const revision = this.generation, epoch = this.directoryEpoch + 1;
    await this.load(target.entry, target.host);
    if (revision !== this.generation || epoch !== this.directoryEpoch || this.pendingCreated !== key ||
        this.selection || this.sessionsVisible() || !this.canNavigate()) { return; }
    if (this.directoryError || !this.model.contains(key)) {
      this.error = '对话已创建，列表尚未同步。请重试打开。'; return;
    }
    await this.read(key);
  }
  private name(): string {
    const entry = this.catalog.authorized.find((item: ArchiveObject) => item['id'] === this.catalog.entry);
    return entry ? entry['name'] as string : '选择应用';
  }
  private stamp(time: number): string {
    const date = new Date(time);
    if (date.toDateString() === new Date().toDateString()) {
      return String(date.getHours()).padStart(2, '0') + ':' + String(date.getMinutes()).padStart(2, '0');
    }
    return String(date.getMonth() + 1) + '月' + String(date.getDate()) + '日';
  }
  @Builder
  private row(item: DirectoryItem) {
    Button({ type: ButtonType.Normal }) {
      Column({ space: 4 }) {
        Row({ space: PageMetrics.pair }) {
          Stack() {
            if (item.group) {
              Image($r('app.media.rail_disclosure')).width(PageMetrics.railIcon).height(PageMetrics.railIcon)
                .fillColor($r('app.color.subtle')).rotate({ angle: item.expanded ? 90 : 0 }).animation(Motion.timing(Motion.selection)).accessibilityLevel('no')
            } else if (item.pinned) {
              Image($r('app.media.rail_pin')).width(PageMetrics.railIcon).height(PageMetrics.railIcon)
                .fillColor($r('app.color.subtle')).accessibilityLevel('no')
            }
          }.width(PageMetrics.railIcon).height(TypeScale.compactLine)
          Text(item.listTitle()).fontSize(TypeScale.body)
            .maxLines(item.group ? undefined : 1).textOverflow({ overflow: item.group ? TextOverflow.None : TextOverflow.Ellipsis })
            .lineHeight(TypeScale.compactLine)
            .fontWeight(item.group || item.unread || item.key === this.selection ? FontWeight.Medium : FontWeight.Regular)
            .fontColor(item.key === this.selection ? $r('app.color.accent') : $r('app.color.ink'))
            .layoutWeight(1).wordBreak(WordBreak.BREAK_ALL)
          if (item.running) {
            Row({ space: PageMetrics.small }) {
              if (this.viewing || reducedMotion()) {
                Row().width(11).height(11).borderRadius(6).border({ color: $r('app.color.accent'), width: 2 })
              } else {
                LoadingProgress().width(15).height(15).color($r('app.color.accent'))
              }
              if (item.group) { Text(String(item.running)).fontSize(TypeScale.caption).fontColor($r('app.color.accent')) }
            }.height(TypeScale.compactLine).accessibilityLevel('no')
          }
          if (item.awaiting) {
            Text(item.group ? '! ' + item.awaiting : '!').fontSize(TypeScale.note).fontWeight(FontWeight.Bold)
              .fontColor($r('app.color.waiting')).lineHeight(TypeScale.compactLine).accessibilityLevel('no')
          }
          if (item.unread) {
            Row().width(8).height(8).borderRadius(4).backgroundColor($r('app.color.accent')).margin({ top: 8 }).accessibilityLevel('no')
          }
          if (item.group || item.time) {
            Text(item.group ? String(item.count) : this.stamp(item.time))
              .fontSize(TypeScale.caption)
              .lineHeight(TypeScale.compactLine)
              .fontFeature('tnum').fontColor($r('app.color.subtle')).textAlign(TextAlign.End)
              .constraintSize({ maxWidth: '36%' }).wordBreak(WordBreak.BREAK_ALL)
          }
        }.width('100%').alignItems(VerticalAlign.Top)
        if (item.subtitle) {
          Text(item.subtitle).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).wordBreak(WordBreak.BREAK_ALL)
            .fontColor($r('app.color.subtle')).width('100%').padding({ left: PageMetrics.railIcon + PageMetrics.railGap })
        }
      }.width('100%').alignItems(HorizontalAlign.Start)
    }.width('100%').constraintSize({ minHeight: 48 }).borderRadius(PageMetrics.corner)
      .padding({ top: PageMetrics.pair, bottom: PageMetrics.pair, left: PageMetrics.railGap, right: PageMetrics.railGap })
      .backgroundColor(item.key === this.selection ? $r('app.color.selection') : Color.Transparent)
      .enabled(!this.transferring && !this.directoryBusy)
      .accessibilityText(item.title + (item.running ? '，运行中' + (item.group ? item.running : '') : '') +
        (item.awaiting ? '，待回应' + (item.group ? item.awaiting : '') : '') + (item.unread ? '，未读' : '') + (item.key === this.selection ? '，已选' : '') + (item.pinned ? '，已置顶' : '') + (item.group ? (item.expanded ? '，已展开' : '，已折叠') : ''))
      .onClick(() => {
        if (!item.group) { this.chooseSession(item.key); }
        else if (!this.search.trim() && !this.pinned && !this.source) { this.model.toggle(item.key); this.filter(); }
      })
      .gesture(LongPressGesture({ repeat: false }).onAction((event: GestureEvent) => {
        this.showMenu(item, event.fingerList[0]?.globalY || this.heightVp / 2);
      }))
  }
  @Builder
  private applicationIcon(app: ArchiveObject) {
    Button({ type: ButtonType.Normal }) {
      Image($rawfile('generated/client-icons/' + app['family'] + '.png'))
        .width(30).height(30).objectFit(ImageFit.Contain)
    }.width(48).height(48).borderRadius(PageMetrics.corner)
      .backgroundColor(this.catalog.entry === app['id'] ? $r('app.color.selection') : Color.Transparent)
      .bindTips(String(app['name']))
      .accessibilityText(String(app['name']) + (this.catalog.entry === app['id'] ? '，已选择' : ''))
      .onClick(() => {
        if (app['id'] !== this.catalog.entry && this.catalog.clients.some((item: ArchiveObject) => item['id'] === app['id'])) {
          this.load(app['id'] as string, '');
        }
      })
  }
  @Builder
  private streamPanel() {
    WindowPanel({ reader: this.streamReader,
      focusStream: active => { if (this.viewing || !active) { this.streamFocused = active; } },
      visible: () => this.viewing && this.foreground && !this.awaitingConnection && !this.readingOnly && !!this.online,
      back: cb => { this.leaveStream = cb; }, close: () => this.closeStream(),
      capture: (png, gateway) => { if (this.viewing && this.foreground && gateway) { this.keepFrame(png, gateway); } } })
  }
  @Builder
  private navigation() {
    Column({ space: PageMetrics.pair }) {
      Scroll() {
        Column({ space: PageMetrics.pair }) {
          Row({ space: PageMetrics.small }) {
            if (this.catalog.clients.length === 1) {
              ForEach(this.catalog.clients, (app: ArchiveObject) => {
                this.applicationIcon(app)
              }, (app: ArchiveObject) => JSON.stringify([app['id'], app['name'], app['family']]))
            }
            Button({ type: ButtonType.Normal }) {
              Row({ space: PageMetrics.pair }) {
                Text(this.computer).fontSize(TypeScale.section).lineHeight(TypeScale.sectionLine).fontWeight(TypeScale.bodyWeight)
                  .wordBreak(WordBreak.BREAK_ALL).fontColor($r('app.color.ink')).layoutWeight(1)
                Text('切换').fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.accent'))
                  .constraintSize({ maxWidth: '36%' }).wordBreak(WordBreak.BREAK_ALL)
              }.width('100%')
            }.layoutWeight(1).constraintSize({ minHeight: 48 }).padding(PageMetrics.pair).borderRadius(PageMetrics.corner)
              .backgroundColor(Color.Transparent).accessibilityText('切换电脑，' + this.computer).onClick(() => this.choose())
          ReadingAction({ label: '刷新', icon: $r('sys.symbol.arrow_clockwise'), spinning: this.directoryBusy && !this.viewing, available: !this.directoryBusy,
          action: () => this.load(this.catalog.entry, this.catalog.host, this.catalog.offset) })
          }.width('100%')
          if (this.catalog.clients.length > 1) {
            Scroll() {
              Row({ space: 4 }) {
                ForEach(this.catalog.clients, (app: ArchiveObject) => {
                  this.applicationIcon(app)
                }, (app: ArchiveObject) => JSON.stringify([app['id'], app['name'], app['family']]))
              }
            }.scrollable(ScrollDirection.Horizontal).width('100%').align(Alignment.Start)
              .onTouch((event: TouchEvent) => { if (event.type === TouchType.Down) { event.stopPropagation(); } })
          }
          if (this.catalog.entry) {
            if (this.catalog.clients.length > 1 || this.catalog.host !== 'local') {
              Text(this.name() + (this.catalog.host !== 'local' && this.catalog.entry !== this.catalog.host ? ' · ' + this.catalog.host : ''))
              .fontSize(TypeScale.note).fontColor($r('app.color.subtle')).wordBreak(WordBreak.BREAK_ALL)
            }
            Row({ space: 4 }) {
              Search({ value: this.search, placeholder: '搜索会话' }).layoutWeight(1).constraintSize({ minHeight: 48 })
                .backgroundColor($r('app.color.paper')).borderRadius(PageMetrics.corner).accessibilityText('搜索已载入会话')
                .onTouch((event: TouchEvent) => { if (event.type === TouchType.Down) { event.stopPropagation(); } })
                .onChange((term: string) => {
                  this.search = term; clearTimeout(this.searchTimer);
                  this.searchTimer = setTimeout(() => { this.filter(); }, 100);
                })
              if (this.mayCreate()) {
                Button({ type: ButtonType.Normal }) {
                  Image($r('app.media.rail_add')).width(22).height(22).fillColor($r('app.color.accent')).accessibilityLevel('no')
                }.constraintSize({ minWidth: 48, minHeight: 48 }).padding(4).backgroundColor(Color.Transparent)
                  .accessibilityText('新建对话').enabled(!this.directoryBusy && !this.loading).onClick(() => { this.openCreation(); })
              }
              Button({ type: ButtonType.Normal }) {
                if (this.filters) {
                  Text('完成').fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).wordBreak(WordBreak.BREAK_ALL).fontColor($r('app.color.accent'))
                } else {
                  Image($r('app.media.rail_filter')).width(22).height(22)
                    .fillColor(this.source || this.pinned ? $r('app.color.accent') : $r('app.color.ink')).accessibilityLevel('no')
                }
              }.constraintSize({ minWidth: 48, minHeight: 48, maxWidth: '30%' }).padding(4)
                .accessibilityText(this.filters ? '完成筛选' : this.source || this.pinned ? '筛选会话，已应用' : '筛选会话')
                .id('sessions-filter').backgroundColor(Color.Transparent).onClick(() => { this.filters = !this.filters; })
            }.width('100%')
            if (this.filters) {
              Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(8), cross: LengthMetrics.vp(8) } }) {
                ActionButton({ label: '仅置顶', secondary: !this.pinned, action: () => { this.pinned = !this.pinned; this.filter(); } })
                ForEach(this.model.sources, (name: string) => {
                  ActionButton({ label: name, secondary: this.source !== name, action: () => {
                    this.source = this.source === name ? '' : name; this.filter();
                  } })
                })
                if (this.catalog.hosts.length > 1) {
                  ForEach(this.catalog.hosts, (host: string) => {
                    ActionButton({ label: host === 'local' ? '本机' : host, secondary: this.catalog.host !== host,
                      action: () => this.load(this.catalog.entry, host) })
                  })
                }
              }.width('100%')
            }
          }
        }.width('100%').alignItems(HorizontalAlign.Start)
      }.width('100%').constraintSize({ maxHeight: '49%' })
      List({ scroller: this.scroll }) {
        if (this.directoryBusy) {
          ListItem() {
            Row({ space: PageMetrics.control }) {
              if (!this.viewing && !reducedMotion()) {
                LoadingProgress().width(20).height(20).color($r('app.color.accent')).accessibilityLevel('no')
              }
              Text(this.entry ? '正在读取会话' : '正在核对应用和会话').fontSize(TypeScale.note).lineHeight(TypeScale.noteLine)
                .fontColor($r('app.color.subtle')).layoutWeight(1)
            }.width('100%').padding(PageMetrics.control)
          }
        }
        if (this.directoryError) {
          ListItem() {
            Column({ space: PageMetrics.pair }) {
              Text(this.directoryError).fontSize(TypeScale.body).lineHeight(TypeScale.bodyLine).fontColor($r('app.color.subtle'))
              ActionButton({ label: '重试', secondary: true, action: () => this.load(this.entry, this.host, this.requestedOffset) })
            }.width('100%')
          }
        } else if (!this.directoryBusy && this.empty) {
          ListItem() {
            Text(this.catalog.entry ? '没有匹配的会话' : (this.catalog.clients.length ? '选择上方应用查看会话' : '当前没有可浏览的应用'))
              .fontSize(TypeScale.body).fontColor($r('app.color.subtle')).padding(PageMetrics.control)
          }
        }
        LazyForEach(this.list, (item: DirectoryItem) => {
          ListItem() { this.row(item) }
            .padding({ top: item.group ? PageMetrics.pair : 2 })
        }, (item: DirectoryItem) => item.signature())
        if (this.catalog.more) {
          ListItem() {
            ActionButton({ label: '载入更多会话', secondary: true, available: !this.directoryBusy,
              action: () => this.load(this.catalog.entry, this.catalog.host, this.catalog.offset + 100) })
          }
        }
      }.layoutWeight(1).width('100%').cachedCount(4)
      Divider().color($r('app.color.separator'))
      Row() {
        ActionButton({ label: this.newer() ? '设置 · 有更新' : '设置', symbol: $r('sys.symbol.gearshape'), focusKey: 'sessions-settings',
          secondary: true, quiet: true, action: () => this.openPreferences() }).layoutWeight(1)
        ActionButton({ label: '应用串流', symbol: $r('sys.symbol.square_grid_2x2'), focusKey: 'sessions-stream',
          secondary: true, quiet: true, available: !!this.online && !this.awaitingConnection && !this.frameBusy,
          action: () => this.openStream() }).layoutWeight(1.4)
          .bindContentCover(this.viewing, this.streamPanel(), {
            enableSafeArea: true, backgroundColor: $r('app.color.paper'), transition: Motion.enter(Motion.cover, 0, 18),
            onWillDismiss: () => this.leaveStream()
          })
        QuotaShortcut({ view: this.quota, busy: this.quotaBusy, open: () => this.openPreferences(true) })
      }.width('100%')
    }.height('100%').width(this.navWidth()).padding(PageMetrics.control)
      .backgroundColor($r('app.color.navigation'))
      .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
      .translate({ x: (this.exposure(1) - 1) * this.navWidth() })
      .visibility(this.sessionsVisible() || this.moving > 0 ? Visibility.Visible : Visibility.Hidden)
      .enabled(!this.readingOnly && this.sessionsVisible() && !this.settings && !this.menuItem && !this.details && !this.transferring)
      .hitTestBehavior(this.moving ? HitTestMode.Block : HitTestMode.Default)
      .accessibilityLevel(this.settings || this.menuItem || this.details || !this.sessionsVisible() ? 'no-hide-descendants' : 'auto')
  }
  @Builder
  private option(group: string, key: string, value: string, label: string) {
    Button({ type: ButtonType.Normal }) {
      Text(label).fontSize(TypeScale.body).lineHeight(TypeScale.bodyLine).fontWeight(this.values[key] === value ? FontWeight.Medium : FontWeight.Regular)
        .fontColor(this.values[key] === value ? $r('app.color.accent') : $r('app.color.ink'))
        .wordBreak(WordBreak.BREAK_ALL).textAlign(TextAlign.Center)
    }.constraintSize({ minWidth: 48, minHeight: 48, maxWidth: '100%' }).borderRadius(PageMetrics.corner)
      .backgroundColor(this.values[key] === value ? $r('app.color.selection') : Color.Transparent)
      .padding(PageMetrics.control).enabled(!this.writing && !this.loadingOptions)
      .accessibilitySelected(this.values[key] === value)
      .accessibilityText(group + '，' + label + (this.values[key] === value ? '，已选' : ''))
      .onClick(() => this.modify(key, value))
  }
  @Builder
  private subheading(label: string) {
    Text(label).fontSize(TypeScale.body).lineHeight(TypeScale.bodyLine).fontColor($r('app.color.ink')).fontWeight(TypeScale.bodyWeight)
      .wordBreak(WordBreak.BREAK_ALL).margin({ top: PageMetrics.control })
  }
  @Builder
  private usageGroup(title: string, source: string) {
    this.subheading(title)
    // Builder value arguments keep their initial value on device. Read
    // each state property inside Text so asynchronous results repaint.
    Text(source === 'archive' ? this.archiveSummary : source === 'site' ? this.siteSummary : this.gatewaySummary)
      .fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.subtle'))
      .width('100%').wordBreak(WordBreak.BREAK_ALL)
  }
  @Builder
  private groupContents() {
    if (this.loadingOptions && this.pageIndex() <= 1) {
      Text('正在核对设置').fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.subtle'))
    }
    if (this.pageIndex() === 0) {
      if (this.values['theme']) {
        this.subheading('启动时')
        Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(PageMetrics.pair) } }) {
          this.option('启动时', 'startup', 'empty', '空白页')
          this.option('启动时', 'startup', 'recent', '最近活动的对话')
        }.width('100%')
        if (!this.values['startup']) {
          Text('没有可用的启动偏好，将显示空白页').fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.subtle'))
        }
        this.subheading('后台保持')
        Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(PageMetrics.pair) } }) {
          this.option('后台保持', 'background', 'off', '关闭')
          this.option('后台保持', 'background', 'smart', '智能保持')
          this.option('后台保持', 'background', 'always', '持久在线')
        }.width('100%')
        Text(!this.values['background'] ? '无法核对选择，已暂停后台保持。请重新选择。' :
          this.values['background'] === 'off' ? '转入后台即断开，回到前台再同步。' :
          this.values['background'] === 'smart' ? '有任务运行时尝试保持连接。当前系统限制后台联网，回到前台再同步。' :
          '空闲时也尝试保持连接，更耗电。当前系统限制后台联网，回到前台再同步。')
          .fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.subtle')).width('100%')
        if (this.backgroundResult) {
          Text('上次退到后台：' + this.backgroundResult)
            .fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.subtle')).width('100%')
        }
      }
    } else if (this.pageIndex() === 1) {
      if (this.values['theme']) {
        this.subheading('对话字号')
        Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(PageMetrics.pair) } }) {
          this.option('对话字号', 'fontSize', '15', '小')
          this.option('对话字号', 'fontSize', '17', '标准')
          this.option('对话字号', 'fontSize', '20', '大')
          if (!['15', '17', '20'].includes(this.values['fontSize'])) {
            Text('当前 ' + this.values['fontSize'] + ' fp').fontSize(TypeScale.note).lineHeight(TypeScale.noteLine)
              .fontColor($r('app.color.subtle')).constraintSize({ minHeight: PageMetrics.touch })
          }
        }.width('100%')
        this.subheading('主题')
        Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(PageMetrics.pair) } }) {
          this.option('主题', 'theme', 'system', '跟随系统')
          this.option('主题', 'theme', 'light', '浅色')
          this.option('主题', 'theme', 'dark', '深色')
        }.width('100%')
      }
    } else if (this.pageIndex() === 2) {
      PreferenceRow({ label: '电脑管理', detail: this.computer,
        action: () => this.choose() })
      this.subheading('网络质量')
      Text('测试本机到当前电脑的私网往返延迟和波动，不测 Wi-Fi 信号格数或带宽。')
        .fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.subtle')).width('100%')
      ActionButton({ label: this.networkStep ? '正在测试 ' + this.networkStep + '/5' : '测试当前网络',
        secondary: true, available: !this.networkStep && !!this.online && !this.readingOnly && !this.awaitingConnection,
        action: () => { this.testNetwork(); } })
      if (this.networkSummary) {
        Text(this.networkSummary).fontSize(TypeScale.body).lineHeight(TypeScale.bodyLine).fontColor($r('app.color.ink'))
          .width('100%').wordBreak(WordBreak.BREAK_ALL)
      }
    } else if (this.pageIndex() === 3) {
      ApplicationPanel({ online: this.online, preferences: this.displayOptions, saving: $writing,
        reconcile: (id: string, visible: boolean) => this.iconChanged(id, visible),
        reject: () => this.reject() })
    } else if (this.pageIndex() === 4) {
      Text('当前电脑尚未配置账号与中转。').fontSize(TypeScale.body).lineHeight(TypeScale.bodyLine)
        .fontColor($r('app.color.subtle')).wordBreak(WordBreak.BREAK_ALL)
    } else if (this.pageIndex() === 5) {
      this.subheading('本机通知')
      PreferenceRow({ label: this.savingAlerts ? '正在保存' : (this.alertsEnabled ? '关闭任务提醒' : '开启任务提醒'),
        detail: this.savingAlerts ? '正在更新本机提醒设置' :
          this.permission() === false ? '系统通知权限已关闭' : '任务提醒独立于后台保持。后台联网暂停时，回到前台再核对。',
        available: !this.savingAlerts && !this.savingDelivery, action: () => this.toggleAlerts() })
      DeliveryPanel({ online: this.online, preferences: this.displayOptions, saving: $savingDelivery,
        localBusy: this.savingAlerts, reject: this.reject })
    } else if (this.pageIndex() === WorkspacePreferences.quotaIndex) {
      QuotaPanel({ view: this.quota, busy: this.quotaBusy, refresh: () => { this.showQuota(true); } })
    } else if (this.pageIndex() === WorkspacePreferences.storageIndex) {
      this.usageGroup('本机加密归档', 'archive')
      PreferenceRow({ label: '管理离线记录', detail: '查看会话、草稿和清理选项',
        action: () => this.records() })
      this.usageGroup('显示偏好占用', 'site')
      this.usageGroup('网关传输', 'gateway')
      ActionButton({ label: this.checkingUsage ? '正在刷新' : '刷新统计', secondary: true, available: !this.checkingUsage,
        action: () => { this.refreshUsage(); } })
    } else {
      Row({ space: PageMetrics.control }) {
        Image($r('app.media.startIcon')).width(48).height(48).accessibilityLevel('no')
        Column({ space: 4 }) {
          Text('Code Assitant').fontSize(TypeScale.section).lineHeight(TypeScale.sectionLine).fontWeight(TypeScale.bodyWeight).fontColor($r('app.color.ink'))
          Text(MobileIdentity.version()).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.subtle'))
        }.alignItems(HorizontalAlign.Start).layoutWeight(1)
      }.width('100%').padding({ top: PageMetrics.pair, bottom: PageMetrics.control })
      PreferenceRow({ label: '版本更新', detail: this.newer() ? '发现新版本 ' + this.release?.version : '检查更新与下载设置',
        action: () => { this.section = '版本更新'; this.syncUpdates(); this.updates?.open(true); } })
      PreferenceRow({ label: '本次运行耗时', detail: '本次运行最近 96 个节点',
        action: () => this.showInfo(false) })
      PreferenceRow({ label: '开源许可', detail: '',
        action: () => this.showInfo(true) })
    }
    if (this.preferenceMessage && this.pageIndex() <= 1) {
      Text(this.preferenceMessage).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.subtle'))
      if (!this.writing && !this.loadingOptions && this.preferenceMessage !== '已在本机生效') {
        ActionButton({ label: '刷新设置', secondary: true, action: () => { this.readOptions(); } })
      }
    }
  }
  private categorySymbol(index: number): Resource {
    switch (index) {
      case 0: return $r('sys.symbol.gearshape');
      case 1: return $r('sys.symbol.paintpalette');
      case 2: return $r('sys.symbol.link');
      case 3: return $r('sys.symbol.square_grid_2x2');
      case 4: return $r('sys.symbol.person');
      case 5: return $r('sys.symbol.bell');
      case 6: return $r('sys.symbol.archivebox');
      case WorkspacePreferences.quotaIndex: return $r('sys.symbol.circle');
      default: return $r('sys.symbol.info_circle');
    }
  }
  @Builder
  private categories() {
    Scroll() {
      Column({ space: PageMetrics.small }) {
        ForEach(WorkspacePreferences.groups, (name: string, index: number) => {
          Button({ type: ButtonType.Normal }) {
            Row({ space: PageMetrics.pair }) {
              SymbolGlyph(this.categorySymbol(index)).fontSize(TypeScale.icon).accessibilityLevel('no')
                .fontColor([this.sideWidth && this.pageIndex() === index ? $r('app.color.accent') : $r('app.color.subtle')])
              Text(name).fontSize(TypeScale.body).lineHeight(TypeScale.bodyLine).fontColor(this.sideWidth && this.pageIndex() === index ? $r('app.color.accent') : $r('app.color.ink')).wordBreak(WordBreak.BREAK_ALL)
                .fontWeight(this.sideWidth && this.pageIndex() === index ? FontWeight.Medium : FontWeight.Regular)
                .layoutWeight(1)
              if (!this.sideWidth) {
                Image($r('app.media.rail_disclosure')).width(16).height(16).fillColor($r('app.color.subtle')).accessibilityLevel('no')
              }
            }.width('100%')
          }.width('100%').constraintSize({ minHeight: 48 }).borderRadius(PageMetrics.corner)
            .padding(PageMetrics.control).enabled(!this.writing && !this.savingDelivery)
            .backgroundColor(this.sideWidth && this.pageIndex() === index ? $r('app.color.selection') : Color.Transparent)
            .accessibilitySelected(!!this.sideWidth && this.pageIndex() === index)
            .accessibilityText(name + (this.sideWidth && this.pageIndex() === index ? '，已选' : ''))
            .onClick(() => this.selectCategory(index))
        }, (name: string) => name)
      }.width('100%').padding({ left: PageMetrics.pair, right: PageMetrics.pair })
    }.height('100%').align(Alignment.Top).width(this.sideWidth || '100%')
      .padding({ top: PageMetrics.control, bottom: PageMetrics.control })
      .backgroundColor(this.sideWidth ? $r('app.color.navigation') : $r('app.color.paper'))
  }
  @Builder
  private preferences() {
    Column() {
      PageHeading({ title: this.section || (!this.sideWidth && this.category >= 0 ?
        WorkspacePreferences.groups[this.category] : '设置'), dismissLabel: '返回',
        available: !this.writing && !this.savingDelivery, dismiss: () => this.back() })
        .width('100%').constraintSize({ maxWidth: PageMetrics.column + 208 })
        .padding({ left: PageMetrics.inset, right: PageMetrics.control })
      Divider().color($r('app.color.separator'))
      if (this.section === '版本更新') {
        if (this.release) {
          ReleasePanel({ view: this.release, perform: (action: string) => { this.updateAction(action); } })
        } else {
          SurfaceMessage({ message: '请重新连接当前电脑后检查更新。' })
        }
      } else if (this.section) {
        if (this.section === '本次运行耗时') {
          Text('本次保留最近 96 条记录。详细档另列最近 30 个完整秒的接收字节。切档清空。')
            .fontSize(TypeScale.note).fontColor($r('app.color.ink')).width('100%').padding(PageMetrics.inset)
          Flex({ wrap: FlexWrap.Wrap }) {
            ForEach(['关闭并清空', '轻量', '详细'], (label: string, level: number) => {
              ActionButton({ label: label, secondary: true, action: () => {
                GatewayHttp.diagnostics(level); this.showInfo(false);
              } })
            })
            ActionButton({ label: '刷新记录', secondary: true, action: () => this.showInfo(false) })
          }.width('100%').padding({ left: PageMetrics.inset, right: PageMetrics.inset })
        }
        Scroll() {
          Text(this.content).fontColor($r('app.color.ink')).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine)
            .wordBreak(WordBreak.BREAK_ALL).copyOption(CopyOptions.LocalDevice).width('100%').padding(PageMetrics.inset)
        }.width('100%').layoutWeight(1).align(Alignment.Top)
      } else {
        Row() {
          if (this.sideWidth || this.category < 0) { this.categories() }
          if (this.sideWidth || this.category >= 0) {
            Scroll(this.settingsScroll) {
              Column({ space: PageMetrics.pair }) {
                if (this.sideWidth) {
                  Row() {
                    Text(WorkspacePreferences.groups[this.pageIndex()]).fontSize(TypeScale.section).lineHeight(TypeScale.sectionLine)
                      .fontColor($r('app.color.ink')).fontWeight(TypeScale.bodyWeight)
                      .wordBreak(WordBreak.BREAK_ALL).layoutWeight(1)
                  }.width('100%').constraintSize({ minHeight: PageMetrics.touch })
                }
                this.groupContents()
              }.width('100%').constraintSize({ maxWidth: PageMetrics.roster })
                .padding({ left: PageMetrics.inset, right: PageMetrics.inset,
                  top: this.sideWidth ? PageMetrics.control : PageMetrics.inset, bottom: PageMetrics.inset })
                .alignItems(HorizontalAlign.Start)
            }.layoutWeight(1).height('100%').align(Alignment.Top).transition(Motion.enter(Motion.reveal, 12))
          }
        }.layoutWeight(1).width('100%').constraintSize({ maxWidth: PageMetrics.column + 208 })
      }
    }.width('100%').height('100%').backgroundColor($r('app.color.paper'))
      .transition(Motion.enter(Motion.page, 18))
  }
  private shortcut(side: number): void {
    if (!this.canNavigate() || (side < 0 && !this.proof?.page)) { return; }
    this.clearMotion();
    this.settle(side, !this.isOpen(side));
  }
  @Builder
  private accessibleNavigation() {
    Row() {
      Text(this.sessionsVisible() ? '隐藏会话栏' : '会话栏').width(96).height(48)
        .accessibilityLevel('yes').onClick(() => this.shortcut(1))
      if (this.proof?.page) {
        Text(this.panelOpen ? '隐藏工作区' : '工作区').width(96).height(48)
          .accessibilityLevel('yes').onClick(() => this.shortcut(-1))
      }
    }
  }
  private readerKey(): string {
    if (this.proof?.page) { return this.selection; }
    if (this.loading && this.bodyPreview?.session === this.selection && !this.settings && !this.details &&
        !this.sessionsVisible() && !this.awaitingConnection) { return this.selection; }
    if (!this.startupPage || this.settings || this.details || this.sessionsVisible() || !this.startupPreview()) { return ''; }
    return this.awaitingConnection || this.previewOffline || (this.directoryBusy && !this.selection) ||
      (this.loading && this.startupPage.session === this.selection) ? this.startupPage.session : '';
  }
  private verifiedReader(key: string): ReaderSnapshot | null {
    const proof = this.proof;
    return !this.awaitingConnection && !!this.online && this.selection === key && proof?.verifiedSession === key &&
      proof.page?.session === key && !proof.denied && !proof.sideParent ? proof : null;
  }
  build() {
    Stack({ alignContent: Alignment.End }) {
      Row() {
          Column() {
            if (this.framePending && !this.panelOpen) {
              Row() {
                Text('截帧标注 · 选择会话后加入，保留 10 分钟').fontColor($r('app.color.ink')).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).layoutWeight(1)
                ActionButton({ label: '加入草稿', available: !this.frameBusy && !!this.proof?.uploadVersion && this.proof.draftGateway === this.frameGateway,
                  action: () => this.insertFrame() })
                ActionButton({ label: '丢弃', quiet: true, available: !this.frameBusy, action: () => this.keepFrame(null) })
              }.padding(PageMetrics.pair).width('100%')
            }
            if (this.readerKey()) {
              ForEach([this.readerKey()], (key: string) => {
                NativeReadingPage({ registerInstall: flush => {
                  if (this.selection === key) { this.saveInput = async () => this.selection !== key || await flush(); }
                }, acceptFrame: use => {
                  if (this.selection === key) { this.frameTarget = async png => this.selection === key && await use(png); }
                }, initialPage: this.bodyPreview || this.startupPage, readingOnly: this.readingOnly, resumeAction: this.resumeAction, resumeTap: this.resumeTap,
                  verified: !!this.proof?.page, verifiedProof: () => this.verifiedReader(key),
                  verifiedOnline: () => this.verifiedReader(key) ? this.online : null,
                  verifiedAttempt: () => this.attempt, canCreate: () => this.mayCreate(),
                  connectionNote: this.awaitingConnection ? (this.launchOffline ? '离线 · 显示本机记录' : '正在连接') :
                    (this.previewOffline ? '同步暂不可用 · 显示本机记录' : this.bodyPreview ? '正在读取完整正文' : '正在同步'),
                  connectionAction: this.awaitingConnection ? (this.launchOffline ? '重新连接' : '取消连接') :
                    (this.previewOffline ? '重试' : ''),
                  connectionTap: () => {
                    if (this.awaitingConnection) { this.connectionTap(); }
                    else if (this.previewOffline && this.selection) { this.read(this.selection, true); }
                    else if (this.previewOffline) { this.load(this.entry, this.host, this.requestedOffset, true); }
                  },
                  streamFocused: this.streamFocused, presented: !this.viewing && !this.covering() && !(this.panelOpen && !this.docked()) && !this.settings && !this.menuItem && !this.details && !this.transferring,
                  cachePage: (fresh: ReaderSnapshot, visible: ReadingRow[]) => {
                    if (!this.initialSession && this.selection === key) { this.cachePage(fresh, visible); }
                  },
                  display: this.startupPage?.display || this.values, watchQueue: this.watchQueue, journal: this.journal,
                  initialProof: this.verifiedReader(key),
                  newChat: () => { if (this.selection === key) { this.openCreation(); } },
                  respond: this.respond, webAction: this.webAction, stopTask: this.stopTask, verifyEditor: this.verifyEditor, editable: this.editable, openComposer: this.openComposer, follow: this.follow, online: this.verifiedReader(key) ? this.online : null, metrics: this.metrics, initialAttempt: this.attempt,
                  registerBack: (back: () => void) => { if (this.selection === key) { this.childBack = back; } },
                  directoryTitle: this.selectedItem?.key === key ? this.selectedItem.title : '',
                  showDetails: (title: string) => {
                    if (this.canNavigate() && this.selectedItem?.key === key) {
                      this.originalTitle = title === this.selectedItem.title ? '' : title;
                      this.details = this.selectedItem;
                    }
                  },
                  unavailable: () => this.revoke(key), close: () => this.close(), reject: () => this.reject() }).layoutWeight(1).width('100%')
              }, (key: string) => key)
            } else if (this.loading || this.directoryBusy) {
              ChatOpening({ title: this.selectedItem?.title || '' })
            } else {
              Scroll() {
                Column({ space: PageMetrics.group }) {
                  if (this.error || this.directoryError) {
                    SurfaceMessage({ error: true, message: this.error || this.directoryError })
                      .id('workspace-home').focusable(true)
                    ActionButton({ label: '重试', secondary: true, action: () => {
                      if (this.pendingCreated) { this.openCreated(this.pendingCreated); }
                      else if (this.selection && this.model.contains(this.selection)) { this.read(this.selection); }
                      else { this.load(this.entry, this.host, this.requestedOffset, this.firstLoad); }
                    } })
                    ActionButton({ label: '切换电脑', secondary: true, quiet: true, action: () => this.choose() })
                  } else {
                    BrandHeading({ home: true, contextLine: this.catalog.entry ? this.name() : '' })
                    if (this.mayCreate()) {
                      ActionButton({ label: '新建对话', prominent: true, symbol: $r('sys.symbol.square_and_pencil'),
                        action: () => { this.openCreation(); } }).margin({ top: PageMetrics.control })
                    } else if (!this.catalog.entry && this.catalog.clients.length) {
                      Text('选择应用').fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.subtle'))
                      ForEach(this.catalog.clients, (app: ArchiveObject) => {
                        Button({ type: ButtonType.Normal }) {
                          Row({ space: PageMetrics.control }) {
                            Image($rawfile('generated/client-icons/' + app['family'] + '.png')).width(28).height(28)
                              .objectFit(ImageFit.Contain).accessibilityLevel('no')
                            Text(String(app['name'])).layoutWeight(1).fontSize(TypeScale.body).lineHeight(TypeScale.bodyLine)
                              .wordBreak(WordBreak.BREAK_ALL).fontColor($r('app.color.ink'))
                          }.width('100%')
                        }.width('100%').constraintSize({ maxWidth: 336, minHeight: 48 })
                          .padding(PageMetrics.control).backgroundColor($r('app.color.panel')).borderRadius(PageMetrics.corner)
                          .accessibilityText(String(app['name'])).onClick(() => { this.load(app['id'] as string, '', 0, true); })
                      }, (app: ArchiveObject) => String(app['id']))
                    } else if (!this.catalog.clients.length) {
                      Text('暂无可用应用').fontSize(TypeScale.body).lineHeight(TypeScale.bodyLine).fontColor($r('app.color.subtle'))
                      ActionButton({ label: '设置', secondary: true, action: () => this.openPreferences() })
                    }
                  }
                }.width('100%').constraintSize({ maxWidth: PageMetrics.form }).padding(PageMetrics.inset)
              }.width('100%').height('100%').padding({ bottom: '6%' })
            }
          }.height('100%').layoutWeight(1).justifyContent(FlexAlign.Center)
      }.width('100%').height('100%').justifyContent(FlexAlign.Center)
        .padding({ left: this.leftSize(), right: this.panelOpen && this.docked() ? this.panelSize() + 12 : 0 })
        .enabled(!this.covering() && !(this.panelOpen && !this.docked()) && !this.settings && !this.menuItem && !this.details && !this.transferring)
        .accessibilityLevel(this.covering() || (this.panelOpen && !this.docked()) || this.settings || this.menuItem || this.details ?
          'no-hide-descendants' : 'auto')
      if (this.covering() || (this.moving > 0 && !ProjectLayout.sidebar(this.widthVp, this.heightVp, false))) {
        Column().height('100%').width('100%').backgroundColor($r('app.color.scrim'))
          .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM]).opacity(this.exposure(1))
          .zIndex(this.moving > 0 ? 2 : 0)
          .accessibilityLevel('no').onClick(() => { if (this.covering() && !this.moving) { this.settle(1, false); } })
      }
      // One mounted directory keeps search, fold preferences and list offset.
      Row() {
        this.navigation()
      }.height('100%').width('100%').justifyContent(FlexAlign.Start)
        .hitTestBehavior(HitTestMode.Transparent).zIndex(this.moving > 0 ? 3 : 0)
      if (!this.docked() && (this.panelOpen || this.moving < 0)) {
        Column().height('100%').width('100%').backgroundColor($r('app.color.scrim'))
          .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM]).opacity(this.exposure(-1))
          .accessibilityLevel('no').onClick(() => { if (this.panelOpen && !this.moving && this.canNavigate()) { this.settle(-1, false); } })
      }
      if (this.moving < 0 && !this.panelReady) {
        // The first drag never opens a project, terminal or subscription.
        Column({ space: PageMetrics.control }) {
          Text('文件').fontSize(TypeScale.section).lineHeight(TypeScale.sectionLine).fontWeight(TypeScale.bodyWeight).fontColor($r('app.color.ink'))
          Text(this.proof?.directory || '').fontSize(TypeScale.note).lineHeight(TypeScale.noteLine)
            .fontColor($r('app.color.subtle')).wordBreak(WordBreak.BREAK_ALL)
        }.width(this.panelSize()).height('100%').alignItems(HorizontalAlign.Start)
          .padding(PageMetrics.inset).backgroundColor($r('app.color.paper'))
          .translate({ x: (1 - this.fraction) * this.panelSize() }).accessibilityLevel('no-hide-descendants')
      }
      if (this.panelReady && this.proof && this.projectReader) {
        Row() {
          if (this.docked()) {
            Column() {
              Divider().vertical(true).height('100%').color($r('app.color.separator'))
            }.width(12).height('100%').accessibilityLevel('no')
          }
          Column() {
            ForEach([this.selection], (key: string) => {
              ProjectPanel({ readingOnly: this.readingOnly, resumeAction: this.resumeAction, resumeTap: this.resumeTap, webAction: this.webAction, liveSideVersion: this.liveSideVersion, landscape: this.widthVp > this.heightVp, display: this.values, watchQueue: this.watchQueue, journal: this.journal, reader: this.projectReader, terminalSlot: this.terminalSlot,
                streamFocused: this.streamFocused, presented: !this.viewing && this.panelOpen && !this.settings && !this.menuItem && !this.details && !this.transferring, proof: this.proof, bookmark: this.bookmark, download: this.download,
                sideLifecycle: this.sideLifecycle, followSide: this.followSide, sideTransfer: this.sideTransfer, editableRoot: this.editable,
                visible: () => !this.viewing && this.selection === key && this.panelOpen && !this.settings && !this.menuItem && !this.details && !this.transferring,
                registerLock: (locked: () => boolean) => { if (this.selection === key) { this.paneLocked = locked; } },
                registerSuspend: (stop: () => void) => { if (this.selection === key) { this.suspendProject = stop; } },
                registerBack: (back: () => void) => { if (this.selection === key) { this.projectBack = back; } },
                close: () => this.hideProject(), reject: () => this.reject(),
                expired: () => this.revoke(key) })
            }, (key: string) => key)
          }.width(this.panelSize()).height('100%')
        }.height('100%').width(this.panelSize() + (this.docked() ? 12 : 0))
          .backgroundColor($r('app.color.paper'))
          .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
          .translate({ x: (1 - this.exposure(-1)) * (this.panelSize() + (this.docked() ? 12 : 0)) })
          .visibility(this.panelOpen || this.moving < 0 ? Visibility.Visible : Visibility.Hidden)
          .enabled(this.panelOpen && !this.settings && !this.menuItem && !this.details && !this.transferring)
          .hitTestBehavior(this.moving ? HitTestMode.Block : HitTestMode.Default)
          .accessibilityLevel(!this.panelOpen || this.settings || this.menuItem || this.details ? 'no-hide-descendants' : 'auto')
      }
      if (!this.settings && !this.menuItem && !this.details && !this.transferring) {
        // This node publishes screen-reader operations only. It paints nothing
        // and cannot intercept a touch in the reading or tool surfaces.
        Column().width(192).height(48).hitTestBehavior(HitTestMode.None)
          .align(Alignment.TopStart).accessibilityVirtualNode(this.accessibleNavigation.bind(this))
      }
      if (this.menuItem && this.menuReader) {
        SessionMenu({ item: this.menuItem, anchor: this.menuAnchor, viewportHeight: this.heightVp, viewportWidth: this.widthVp,
          reader: this.menuReader, listOffset: this.catalog.offset, display: this.values,
          current: () => !!this.menuItem && !this.readingOnly && !this.awaitingConnection && !this.directoryBusy &&
            !this.paneLocked() && this.model.contains(this.menuItem.key),
          register: (back: () => void) => { this.menuBack = back; },
          finish: (kind: string, value: string) => this.finishMenu(kind, value) })
      }
      if (this.settings || this.details) { WindowBackdrop() }
      if (this.settings) { this.preferences() }
      if (this.details) {
        Scroll() {
          Column({ space: PageMetrics.group }) {
            ActionButton({ label: '返回', secondary: true, quiet: true, action: () => this.back() })
            Text(this.details.title).fontSize(TypeScale.section).lineHeight(TypeScale.sectionLine).fontColor($r('app.color.ink'))
              .wordBreak(WordBreak.BREAK_ALL).copyOption(CopyOptions.LocalDevice)
            if (this.details.project) {
              Text('项目').fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.subtle'))
              Text(this.details.project).fontSize(TypeScale.body).lineHeight(TypeScale.bodyLine).fontColor($r('app.color.ink'))
                .wordBreak(WordBreak.BREAK_ALL).copyOption(CopyOptions.LocalDevice)
            }
            if (this.details.path) {
              Text('工作目录').fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.subtle'))
              Text(this.details.path).fontSize(TypeScale.body).lineHeight(TypeScale.bodyLine).fontColor($r('app.color.ink'))
                .wordBreak(WordBreak.BREAK_ALL).copyOption(CopyOptions.LocalDevice)
            }
            Text('会话 ID').fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.subtle'))
            Text(new SessionTarget(this.details.key).id).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.subtle'))
              .wordBreak(WordBreak.BREAK_ALL).copyOption(CopyOptions.LocalDevice)
            if (this.originalTitle) {
              Text('原始标题').fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.subtle'))
              Text(this.originalTitle).fontSize(TypeScale.body).lineHeight(TypeScale.bodyLine)
                .fontColor($r('app.color.ink')).wordBreak(WordBreak.BREAK_WORD).copyOption(CopyOptions.LocalDevice)
            }
          }.width('100%').constraintSize({ maxWidth: PageMetrics.roster }).padding(PageMetrics.inset).alignItems(HorizontalAlign.Start)
        }.width('100%').height('100%').align(Alignment.Top).backgroundColor($r('app.color.paper'))
      }
    }.width('100%').height('100%').backgroundColor($r('app.color.paper'))
      // Full-window scrims extend beyond the content bounds into both system bars.
      .onAreaChange((_old, area) => this.measure(Number(area.width), Number(area.height)))
      .onTouch((event: TouchEvent) => this.touch(event))
      .gesture(PanGesture({ fingers: 1, isFingerCountLimited: true, direction: PanDirection.Horizontal, distance: RailGesture.distance })
        .tag('workspace-rail')
        .onActionStart((event: GestureEvent) => this.startPan(event.offsetX))
        .onActionUpdate((event: GestureEvent) => this.changePan(event.offsetX))
        .onActionEnd((event: GestureEvent) => this.endPan(event))
        .onActionCancel(() => this.cancelPan()))
      .onGestureJudgeBegin((info: GestureInfo, event: BaseGestureEvent) =>
        info.tag === 'workspace-rail' ? this.judge(event as PanGestureEvent) : GestureJudgeResult.CONTINUE)
      .onKeyEvent((event: KeyEvent) => {
        if (event.type !== KeyType.Down || !this.canNavigate() || !event.getModifierKeyState?.(['Ctrl', 'Alt'])) { return false; }
        if (event.keyCode === KeyCode.KEYCODE_DPAD_LEFT) { this.shortcut(1); return true; }
        if (event.keyCode === KeyCode.KEYCODE_DPAD_RIGHT && this.proof?.page) { this.shortcut(-1); return true; }
        return false;
      })
  }
}

// Value arguments to a local builder can retain the first render. Keep
// visible text, accessibility and interaction on the same reactive inputs.
@Component
struct PreferenceRow {
  @Prop label: string;
  @Prop detail: string = '';
  @Prop available: boolean = true;
  action: () => void = () => {};
  build() {
    Button({ type: ButtonType.Normal }) {
      Column({ space: 4 }) {
        Text(this.label).fontSize(TypeScale.body).lineHeight(TypeScale.bodyLine).fontWeight(TypeScale.bodyWeight)
          .fontColor($r('app.color.ink')).wordBreak(WordBreak.BREAK_ALL)
        if (this.detail) {
          Text(this.detail).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine)
            .fontColor($r('app.color.subtle')).wordBreak(WordBreak.BREAK_ALL)
        }
      }.width('100%').alignItems(HorizontalAlign.Start)
    }.width('100%').constraintSize({ minHeight: 48 }).borderRadius(PageMetrics.corner).enabled(this.available)
      .backgroundColor(Color.Transparent).padding({ top: PageMetrics.control, bottom: PageMetrics.control })
      .accessibilityText(this.label + (this.detail ? '，' + this.detail : '')).onClick(() => { if (this.available) { this.action(); } })
  }
}
