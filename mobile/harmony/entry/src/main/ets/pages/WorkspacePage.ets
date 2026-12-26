import { ReadRecovery } from '../services/ReadRecovery';
import { QuotaView } from '../services/ProviderQuota';
import { QuotaShortcut, QuotaPanel } from './QuotaPanel';
import { DiagnosticPanel } from './DiagnosticPanel';
import { DisplayOption, DisplayToggle } from './DisplayPreference';
import { HistoryTransfer } from '../services/HistoryTransfer';
import { OfflineSelection } from '../services/OfflineCapture';
import { OfflinePanel } from './OfflinePanel';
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
import { AnswerBranch } from '../services/AnswerBranch';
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
import { WorkspaceIndex } from './WorkspaceIndex';
import { ProjectPanel } from './ProjectPanel';
import { ProjectDownload, ProjectBookmark, ProjectBookmarks, ProjectLayout } from '../services/ProjectTools';
import { KeyCode } from '@kit.InputKit';
import { MobileIdentity } from '../services/MobileIdentity';
import { reducedMotion } from './MessageArrival';
import { RailGesture } from '../services/RailGesture';
import { AnimatorResult } from '@kit.ArkUI';
import { ArchiveObject } from '../services/OfflineArchive';
import { DirectorySnapshot, OnlineReader, ReaderSnapshot, ReadingHint, SessionTarget } from '../services/OnlineReader';
import { deviceInfo } from '@kit.BasicServicesKit';
import { SessionFilters } from './SessionFilters';
import { DirectoryItem, DirectoryFilter, WorkspaceCatalog } from '../services/WorkspaceCatalog';
import { ReadingMetrics } from '../services/ReadingMetrics';
import { ReadingPage } from '../services/ArchiveReader';
import { StartupReading } from '../services/StartupReading';
import { NativeReadingPage } from './ReadingPage';
import { ActionButton, MoreDots, ReadingAction } from './ActionButton';
import { ArchivedPanel } from './ArchivedPanel';
import { WindowPanel } from './WindowPanel';
import { PageMetrics, TypeScale } from './TypeScale';

// Only a direct choice clears a manual unread mark. Automatic location
// has no cached body, unlike a verified startup preview.
type ReadingIntent = 'manual' | 'preview' | 'located';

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
  transfers: HistoryTransfer | null = null;
  cleanup: (() => void) | null = null;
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
  followSide: (session: string, changed: ReadingHint, proof: ReaderSnapshot,
    reader: OnlineReader, unavailable: () => void, latest: () => ReaderSnapshot | null) => () => void = () => () => {};
  follow: (session: string, changed: ReadingHint, proof: ReaderSnapshot, attempt: string,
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
  locateLaunch: (current: () => boolean) => Promise<string | null> = async () => null;
  // Missing local previews may still have a verified location after login.
  // A user action or suspension permanently ends this automatic handoff.
  private launchUnchanged: boolean = true;
  private launchGuarded: boolean = false;
  private readingIntent: ReadingIntent = 'manual';
  private canLocateLaunch(): boolean {
    return this.launchUnchanged && this.foreground && !this.awaitingConnection && !this.readingOnly &&
      !this.selection && !this.initialSession && !this.localPage && !this.startupPage &&
      !this.sessionsVisible() && !this.settings && !this.moving && !this.transferring && this.startupPreview();
  }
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
  private directoryRecovery: ReadRecovery = new ReadRecovery();
  private openingRecovery: ReadRecovery = new ReadRecovery();
  private pausedRead: (() => void) | null = null;
  @State private directoryBusy: boolean = false;
  @State private directoryError: string = '';
  private firstLoad: boolean = true;
  metrics: ReadingMetrics | null = null;
  close: () => void = () => {};
  choose: () => void = () => {};
  reject: () => void = () => {};
  registerBack: (callback: () => void) => void = () => {};
  alertReport: () => string = () => '';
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
  private canChangeDisplay(): boolean {
    return this.settings && !this.section && (this.category >= 0 || this.sideWidth > 0) &&
      !this.writing && !this.loadingOptions && !this.readingOnly && !this.awaitingConnection &&
      !!this.displayOptions && !!this.values['theme'];
  }
  private async manageDisplay(reset: boolean): Promise<void> {
    const service = this.displayOptions;
    if (!service || !this.foreground || this.pageIndex() !== 0 || !this.canChangeDisplay()) { return; }
    const expected = this.values, context = this.settingsRevision;
    const confirmation = await this.getUIContext().getPromptAction().showDialog({
      title: reset ? '重置本机偏好？' : '清除启动预览？',
      message: reset ? '恢复本机的启动连接、最近一屏和后台保持，重置当前电脑的启动页和当前账号的外观。保留账号、应用、草稿和离线记录。' :
        '仅清除当前电脑的启动预览。保留本机草稿和离线记录。',
      buttons: [{ text: '取消', color: $r('app.color.subtle') },
        { text: reset ? '重置' : '清除', color: $r('app.color.accent') }]
    }).catch(() => null);
    if (confirmation?.index !== 1 || this.settingsRevision !== context || this.displayOptions !== service ||
        this.values !== expected || !this.foreground || this.pageIndex() !== 0 || !this.canChangeDisplay()) { return; }
    const revision = ++this.settingsRevision;
    this.writing = true; this.preferenceMessage = reset ? '正在重置' : '正在清除';
    try {
      const result = reset ? await service.resetDisplay(expected) : await service.clearLaunchPreview();
      if (this.settingsRevision !== revision || this.displayOptions !== service) { return; }
      const values = await service.read();
      if (this.settingsRevision !== revision || this.displayOptions !== service) { return; }
      this.values = values;
      this.preferenceMessage = result === 'applied' ? '' : result === 'blocked' ? '设置已变化，请核对后再选择' :
        result === 'partial' ? '重置未全部确认，请核对当前设置' : '操作结果待确认，请刷新核对';
      if (result === 'applied' && this.foreground) {
        try {
          this.getUIContext().getPromptAction().showToast({ message: reset ? '已重置本机偏好' : '已清除启动预览' });
        } catch (_) { /* Window changed after confirmation. */ }
      }
    } catch {
      if (this.settingsRevision === revision && this.displayOptions === service) {
        this.values = {}; this.preferenceMessage = '操作结果待确认，请刷新核对';
      }
    } finally { if (this.settingsRevision === revision) { this.writing = false; } }
  }
  private async modify(key: string, value: string): Promise<void> {
    const group = ['connect', 'preview', 'startup', 'background'].includes(key) ? 0 : 1;
    if (!this.foreground || this.pageIndex() !== group || !this.canChangeDisplay() || !this.displayOptions ||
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
    this.launchUnchanged = false;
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
    if (host !== 'local' && host !== entry) { this.quota = new QuotaView('当前远程接入不支持额度查询', true); return; }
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
  private streamDevice(): boolean {
    // Device class is stable across rotation, keyboard and split screen.
    try { return deviceInfo.deviceType === 'tablet'; } catch { return false; }
  }
  private streamVisible(): boolean {
    return this.streamDevice() && (this.catalog.windowStream || this.catalog.windowReason === 'hostUnavailable');
  }
  private streamReason(): string {
    if (this.awaitingConnection || this.readingOnly || !this.online || !this.foreground) { return '电脑暂时离线'; }
    if (!this.catalog.windowStream) { return '电脑端串流组件暂不可用'; }
    return this.frameBusy ? '正在处理截图' : '';
  }
  private openStream(): void {
    if (!this.streamVisible() || this.streamReason() || !this.online || !this.foreground || !this.canNavigate() ||
        !this.sessionsVisible() || this.moving || this.frameBusy) { return; }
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
  @State private paneBusy: boolean = false;
  // A docked panel can lock the still-visible sidebar. Its callback identity
  // distinguishes remounts even if the same reader and selection survive.
  private registerPaneLock(key: string, reader: OnlineReader | null, locked: () => boolean): (retire: boolean) => void {
    if (!reader || !this.panelReady || this.selection !== key || this.projectReader !== reader) { return () => {}; }
    this.paneLocked = locked; this.paneBusy = locked();
    return (retire: boolean): void => {
      if (!this.panelReady || this.selection !== key || this.projectReader !== reader || this.paneLocked !== locked) { return; }
      if (retire) { this.paneLocked = () => false; }
      this.paneBusy = this.paneLocked();
    };
  }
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
  private menuBranch: AnswerBranch | null = null;
  private showMenu(item: DirectoryItem, y: number, workspace: boolean = false, answer: AnswerBranch | null = null): void {
    if (!this.canNavigate() || !this.online || this.directoryBusy || this.moving || item.group ||
        !this.model.contains(item.key)) { return; }
    if (answer) {
      if (answer.session !== item.key || item.key !== this.selection || this.covering() ||
          (this.panelOpen && !this.docked()) || !answer.matchesOwner(this.workspaceProof())) { return; }
    } else if (workspace ? !this.panelOpen || !this.panelIndex || item.key !== this.selection ||
        !this.workspaceProof() : !this.sessionsVisible()) { return; }
    const selected = this.model.detail(item.key);
    if (!selected || (answer && !selected.fork)) { return; }
    this.menuBranch = answer;
    this.menuAnchor = y; this.menuReader = this.online.projectReader(); this.menuItem = selected;
  }
  private closeMenu(): void {
    this.menuBranch = null; this.menuReader?.cancel(); this.menuReader = null; this.menuItem = null; this.menuBack = () => {};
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
  @State panelIndex: boolean = true;
  @State showRecords: boolean = false;
  @State toolMounted: boolean = false;
  private firstTool: string = '';
  private firstTask: string = '';
  private changeTool: (tool: string, task: string) => void = () => {};
  private readerSnapshot: () => ReaderSnapshot | null = () => null;
  private addProjectReference: (proof: ReaderSnapshot, path: string, directory: boolean,
    active: () => boolean) => Promise<boolean> = async () => false;
  private async attachFile(key: string, proof: ReaderSnapshot, path: string, directory: boolean,
    active: () => boolean): Promise<boolean> {
    const reader = this.projectReader, use = this.addProjectReference;
    const current = (): boolean => {
      const owner = this.workspaceProof();
      return !!owner && active() && !this.readingOnly && !this.awaitingConnection && !this.viewing &&
        this.foreground && this.panelOpen && !this.panelIndex && this.toolMounted && this.selection === key &&
        reader === this.projectReader && this.addProjectReference === use && owner.binding === proof.binding &&
        owner.verifiedSession === key && proof.verifiedSession === key && owner.draftGateway === proof.draftGateway &&
        owner.draftAccount === proof.draftAccount && owner.writerScope === proof.writerScope &&
        owner.canCompose && owner.directory === proof.directory;
    };
    if (!current()) { return false; }
    const accepted = await use(proof, path, directory, current);
    if (accepted && current()) { this.hideProject(); }
    return accepted;
  }
  private readerCommand: (action: string) => boolean = () => false;
  private readOffline: () => OfflineSelection | null = () => null;
  private captureBack: () => void = () => {};
  private captureGuard: () => boolean = () => false;
  private captureOptions: DirectoryItem[] = [];
  private captureSequence: number = 0;
  @State private captureTicket: number = 0;
  private offlineSelection(): OfflineSelection | null {
    const proof = this.workspaceProof(), selected = this.readOffline();
    return proof && !proof.temporary && selected?.proof === proof &&
      selected.proof.verifiedSession === this.selection && selected.current() ? selected : null;
  }
  private canCapture(batch: boolean): boolean {
    if (!this.foreground || this.readingOnly || this.awaitingConnection || this.viewing || this.menuItem ||
        this.details || !this.transfers || !this.online || this.moving || this.loading || this.directoryBusy ||
        !this.catalog.entry || this.paneLocked()) { return false; }
    return batch ? this.settings && this.category === WorkspacePreferences.storageIndex &&
      !this.section && !this.writing && !this.savingDelivery : !this.settings && this.panelOpen &&
      this.panelIndex && !this.showRecords && !!this.selection && !!this.workspaceProof();
  }
  private openCapture(batch: boolean): void {
    if (this.captureTicket || this.transferring || !this.canCapture(batch)) { return; }
    if (!batch && !this.offlineSelection()) {
      this.getUIContext().getPromptAction().showToast({ message: '当前对话暂时无法保存，请在内容就绪后重试' });
      return;
    }
    const key = this.selection, entry = this.catalog.entry, host = this.catalog.host;
    const reader = this.online, transfers = this.transfers, generation = this.generation;
    const ticket = ++this.captureSequence;
    this.captureOptions = batch ? this.model.offlineRows() : [];
    this.captureGuard = (): boolean => this.captureTicket === ticket && this.generation === generation &&
      this.online === reader && this.transfers === transfers && this.catalog.entry === entry &&
      this.catalog.host === host && this.selection === key && this.canCapture(batch);
    this.captureBack = () => this.closeCapture(ticket);
    this.captureTicket = ticket; this.transferring = true;
  }
  private closeCapture(ticket: number): void {
    if (!ticket || ticket !== this.captureTicket) { return; }
    this.captureTicket = 0; this.captureBack = () => {}; this.captureGuard = () => false;
    this.captureOptions = []; this.transferring = false;
    if (this.panelOpen && !this.settings) { this.focus('workspace-save'); }
  }
  private workspaceProof(): ReaderSnapshot | null {
    const shown = this.readerSnapshot(), proof = this.proof;
    if (!shown || !proof || !this.online || !this.selection || proof.denied || shown.denied ||
        !proof.binding || proof.binding !== shown.binding || proof.verifiedSession !== this.selection ||
        shown.verifiedSession !== this.selection || shown.page?.session !== this.selection ||
        shown.sideParent || proof.directory !== shown.directory || proof.draftAccount !== shown.draftAccount ||
        proof.draftGateway !== shown.draftGateway || proof.writerScope !== shown.writerScope) { return null; }
    return shown;
  }
  private closeIndex(): void {
    if (this.showRecords) { this.showRecords = false; return; }
    this.hideProject();
  }
  private workspaceAction(key: string, action: string, task: string = ''): void {
    const proof = this.workspaceProof();
    if (!this.canNavigate() || !this.panelOpen || !this.panelIndex || key !== this.selection || !proof || this.moving) { return; }
    if (action === 'details' && this.selectedItem?.key === key) {
      const title = proof.page?.title || '';
      this.originalTitle = title === this.selectedItem.title ? '' : title;
      this.details = this.selectedItem; return;
    }
    if (action === 'menu' && this.selectedItem?.key === key) {
      this.showMenu(this.selectedItem, this.heightVp / 2, true); return;
    }
    if (action === 'save') { this.openCapture(false); return; }
    if (action === 'records') { this.showRecords = true; return; }
    if (action === 'queue' || action === 'changes') {
      if (this.readerCommand(action)) { this.hideProject(); }
      else { this.getUIContext().getPromptAction().showToast({ message: '会话状态已更新，请返回重新打开' }); }
      return;
    }
    if (!['files', 'git-status', 'side', 'terminal', 'agents'].includes(action) ||
        (action === 'side' && !proof.sideChats) || (action === 'terminal' && !proof.terminal) ||
        (action === 'agents' && !proof.tasks) || (task && (action !== 'agents' || proof.webVersion))) { return; }
    this.panelIndex = false;
    if (this.toolMounted) { this.changeTool(action, task); }
    else { this.firstTool = action; this.firstTask = task; this.toolMounted = true; }
    this.focus('project-toolbar');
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
    this.showRecords = false; this.panelIndex = true;
    this.panelOpen = true;
    this.focus('workspace-close');
  }
  private disposePanel(): void {
    this.suspendProject(); this.suspendProject = () => {};
    this.projectReader?.cancel(); this.projectReader = null;
    this.paneLocked = () => false; this.paneBusy = false;
    this.panelOpen = false; this.panelReady = false; this.projectBack = () => {};
    this.readerSnapshot = () => null; this.readerCommand = () => false; this.readOffline = () => null;
    if (this.captureTicket) { this.closeCapture(this.captureTicket); }
    this.addProjectReference = async () => false;
    this.firstTool = ''; this.firstTask = ''; this.toolMounted = false; this.changeTool = () => {};
    this.panelIndex = true; this.showRecords = false;
  }
  @State catalog: DirectorySnapshot = new DirectorySnapshot();
  @State search: string = '';
  @State directoryFilter: DirectoryFilter = new DirectoryFilter();
  private filterEpoch: number = 0;
  @State archivesOpen: boolean = false;
  private archiveReader: OnlineReader | null = null;
  private archiveEntry: string = '';
  private archiveHost: string = '';
  private archiveEpoch: number = 0;
  private archiveBusy: boolean = false;
  private archiveDirty: boolean = false;
  private archivePending: Set<string> = new Set<string>();
  private filterEntry: string = '';
  private filterHost: string = '';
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
    if (!this.foreground || this.readingOnly || this.settings || this.transferring || this.sessionsVisible()) {
      this.launchUnchanged = false;
    }
    this.syncOpening();
    if ((this.probe || this.networkSummary) && (!this.foreground || this.readingOnly || this.awaitingConnection || !this.settings)) {
      this.cancelNetworkTest();
    }
    if (!this.foreground || this.readingOnly || this.awaitingConnection || this.viewing ||
        (this.quotaBusy && !this.settings && !this.sessionsVisible())) { this.clearQuota(); }
    if (this.nativePreferences && (!this.foreground || this.readingOnly || !this.firstLoad)) { this.syncUpdates(); }
    if (this.archivesOpen && !this.archiveCurrent()) { this.closeArchives(false); }
    if (this.archivesOpen || this.streamFocused || !this.foreground || !this.sessionsVisible() || this.settings || this.transferring || this.readingOnly ||
        !this.online || this.directoryBusy || !this.catalog.entry) {
      this.feed?.stop(); this.feed = null; return;
    }
    if (!this.feed) {
      this.model.clearActivity(); this.filter();
      this.feed = new DirectoryFeed(this.model, () => this.filter(), (fresh: DirectorySnapshot) => {
        // Keep the local icon preferences and the long-press target intact.
        fresh.excluded = this.catalog.excluded; fresh.clients = fresh.filterIcons();
        if (this.archivesOpen) { return; }
        if (this.catalog.entry !== fresh.entry || this.catalog.host !== fresh.host) { this.clearQuota(); this.reset(); }
        this.model.replace(fresh); fresh.sessions = []; this.catalog = fresh;
        if (!this.model.sources.includes(this.directoryFilter.source)) { this.directoryFilter.source = ''; }
        if (this.selection && this.model.contains(this.selection)) { this.selectedItem = this.model.detail(this.selection); }
        this.filter(); this.syncRail();
      }, () => this.reject());
    }
    this.feed.open(this.online, this.catalog);
  }
  // A mounted reader has its own recovery. Here only the uncompleted
  // read that would open the workspace or selected page can be resumed.
  private syncOpening(): void {
    if (this.foreground && !this.readingOnly && !this.awaitingConnection) {
      const resume = this.pausedRead; this.pausedRead = null;
      resume?.(); return;
    }
    if (this.pausedRead || !this.online) { return; }
    if (this.directoryBusy && this.directoryReader && !this.selection && this.firstLoad) {
      const epoch = ++this.directoryEpoch, entry = this.entry, host = this.host, offset = this.requestedOffset;
      this.directoryRecovery.reset();
      this.directoryReader.cancel(); this.directoryReader = null;
      this.pausedRead = () => {
        if (epoch === this.directoryEpoch && this.firstLoad && !this.selection) { this.load(entry, host, offset, true); }
      };
    } else if (this.loading && this.selection && !this.proof?.page && !this.directoryBusy) {
      const revision = ++this.generation, key = this.selection, intent = this.readingIntent;
      this.openingRecovery.reset();
      this.online.cancel(); this.startupRead?.cancel(); this.startupRead = null;
      this.pausedRead = () => {
        if (revision === this.generation && this.selection === key && !this.proof?.page) {
          this.read(key, intent, true);
        }
      };
    }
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
    const locate = !openingKey && !this.launchGuarded && this.canLocateLaunch();
    if (locate) { this.launchGuarded = true; }
    this.load(entry, host, 0, true, locate);
  }
  aboutToDisappear(): void {
    this.railActive(false);
    this.pausedRead = null; this.openingRecovery.reset(); this.directoryRecovery.reset();
    this.closeStream();
    this.unbindRail();
    this.closeMenu(); this.unreadRevision++;
    this.clearPreview();
    this.clearMotion(); this.directoryEpoch++; this.directoryReader?.cancel(); this.directoryReader = null;
    this.cancelUsage();
    this.settingsRevision++; clearTimeout(this.focusTimer); this.disposePanel(); this.generation++; clearTimeout(this.searchTimer); this.online?.cancel(); this.registerBack(() => {});
  }
  private back(): void {
    if (this.archivesOpen) { this.closeArchives(true); return; }
    if (this.viewing) { this.leaveStream(); return; }
    if (this.menuItem) { this.menuBack(); return; }
    if (this.captureTicket) { this.captureBack(); return; }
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
    if (this.panelOpen) { if (this.panelIndex) { this.closeIndex(); } else { this.projectBack(); } return; }
    if (this.proof?.page) { this.childBack(); return; }
    if (this.selection) { this.dismiss(); return; }
    if (this.filters) { this.filters = false; return; }
    if (this.search || this.directoryFilter.active()) { this.reset(); this.filter(); return; }
    this.close();
  }
  private revoke(key: string): void {
    if (this.selection !== key) { return; }
    this.keepFrame(null);
    this.dismiss();
    this.load(this.catalog.entry, this.catalog.host, this.catalog.offset);
  }
  private dismiss(): void {
    this.readingIntent = 'manual';
    this.pausedRead = null; this.openingRecovery.reset();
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
    clearTimeout(this.searchTimer); this.search = ''; this.directoryFilter = new DirectoryFilter(); this.filters = false;
  }
  private archiveVisible(): boolean {
    return !!this.online && !this.search.trim() && !this.directoryFilter.active() && !this.directoryError &&
      /^(codex|deepseek|(codex|wsl|deepseek):[a-f0-9]{32})$/.test(this.catalog.entry);
  }
  private archiveCurrent(): boolean {
    return this.archivesOpen && this.foreground && this.sessionsVisible() && this.canNavigate() &&
      !this.directoryBusy && this.archiveEpoch === this.directoryEpoch && this.archiveEntry === this.catalog.entry &&
      this.archiveHost === this.catalog.host && this.archiveVisible();
  }
  private openArchives(): void {
    if (!this.online || !this.foreground || !this.sessionsVisible() || !this.canNavigate() || this.archivesOpen ||
        this.directoryBusy || this.filters || !this.archiveVisible()) { return; }
    this.feed?.stop(); this.feed = null;
    this.archiveEntry = this.catalog.entry; this.archiveHost = this.catalog.host;
    this.archiveEpoch = this.directoryEpoch; this.archiveReader = this.online.projectReader();
    this.archiveDirty = false; this.archiveBusy = false; this.archivesOpen = true;
  }
  private closeArchives(resume: boolean): void {
    if (!this.archivesOpen || (resume && this.archiveBusy)) { return; }
    const update = resume && this.archiveDirty && this.archiveCurrent();
    this.archivesOpen = false; this.archiveBusy = false; this.archiveDirty = false;
    this.archiveReader?.cancel(); this.archiveReader = null;
    if (update) { this.load(this.catalog.entry, this.catalog.host, this.catalog.offset); }
    else if (resume) { this.syncRail(); }
  }
  private openFilter(): void {
    if (!this.catalog.entry || !this.sessionsVisible() || this.filters || this.directoryBusy) { return; }
    this.filterEntry = this.catalog.entry; this.filterHost = this.catalog.host; this.filterEpoch = this.directoryEpoch;
    this.filters = true;
  }
  private applyFilter(filter: DirectoryFilter, host: string): void {
    if (!this.filters) { return; }
    this.filters = false;
    if (!this.foreground || !this.canNavigate() || this.directoryBusy || this.filterEpoch !== this.directoryEpoch ||
        !this.sessionsVisible() || this.filterEntry !== this.catalog.entry || this.filterHost !== this.catalog.host) { return; }
    if (host !== this.catalog.host) {
      if (this.foreground && this.canNavigate() && !this.directoryBusy && this.catalog.hosts.includes(host)) {
        this.load(this.catalog.entry, host);
      }
      return;
    }
    if (filter.source && !this.model.sources.includes(filter.source)) { filter.source = ''; }
    this.directoryFilter = filter; this.filter();
    this.focus('sessions-filter');
  }
  private filter(): void {
    const rows = this.model.rows(this.search, this.directoryFilter, this.unreadKeys);
    this.empty = !rows.length; this.list.replace(rows);
  }
  private async load(entry: string, host: string, offset: number = 0, opening: boolean = false,
    locate: boolean = false): Promise<void> {
    if (this.transferring || !this.online || this.paneLocked()) { return; }
    if (this.archivesOpen) { this.closeArchives(false); }
    // Directory queries have their own lifetime. Refreshing a group or
    // looking at another source cannot cancel a live page or its tools.
    this.feed?.stop(); this.feed = null;
    this.directoryRecovery.reset();
    const revision = ++this.directoryEpoch;
    const initialRead = opening && this.firstLoad;
    // A displayed local conversation owns the reading position. Directory
    // ordering must never navigate the tablet to a different conversation.
    const shown = initialRead && !this.initialSession ? this.startupPage?.session || '' : '';
    const unspecified = initialRead && !entry && !host && !offset && !this.initialSession && !shown;
    // This survives interruption before the first /clients reply. Only an
    // explicit application choice may bypass a cancelled startup lookup.
    const guarded = unspecified && this.launchGuarded;
    let queried = false, confirmedEmpty = false;
    const options = opening ? this.readOptions() : null;
    this.directoryReader?.cancel();
    const reader = this.selection ? this.online.projectReader() : this.online;
    this.directoryReader = reader;
    if (entry !== this.catalog.entry || host !== this.catalog.host) {
      this.clearQuota();
      this.reset(); this.list.replace([]); this.empty = false;
      const blank = new DirectorySnapshot();
      blank.clients = this.catalog.clients; blank.authorized = this.catalog.authorized;
      blank.windowStream = this.catalog.windowStream; blank.windowReason = this.catalog.windowReason;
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
      const active = (): boolean => revision === this.directoryEpoch && this.directoryReader === reader &&
        this.foreground && !this.readingOnly && !this.awaitingConnection && !this.transferring;
      const lookup = guarded ? async (valid: () => boolean): Promise<string | null> => {
        if (!locate || queried) { return null; }
        queried = true;
        const current = (): boolean => valid() && active() && this.canLocateLaunch();
        if (!current()) { return null; }
        await options;
        if (!current() || this.values['startup'] !== 'recent') { return null; }
        const key = await this.locateLaunch(current);
        if (!current()) { return null; }
        // Only an authenticated absence permits the single-source default.
        confirmedEmpty = key === '';
        return key;
      } : undefined;
      let data = await reader.directory(entry, host, offset, visibility, mark, lookup);
      while (data?.retryRead && !data.denied && !queried &&
        await this.directoryRecovery.wait(active, data.retryBusy)) {
        if (!active()) { return; }
        data = await reader.directory(entry, host, offset, visibility, mark, lookup);
      }
      if (revision !== this.directoryEpoch) { return; }
      if (!data || data.denied) {
        if (initialRead && data?.denied) { this.clearPreview(); }
        if (data?.identityRejected) { this.reject(); }
        else { this.directoryError = '当前来源不可用，请重新选择应用'; }
        return;
      }
      if (data.message) { this.directoryError = data.message; return; }
      if (guarded && data.entry && (!this.canLocateLaunch() || (!confirmedEmpty && !data.locatedSession))) {
        const unselected = new DirectorySnapshot();
        unselected.clients = data.clients; unselected.authorized = data.authorized; unselected.excluded = data.excluded;
        unselected.windowStream = data.windowStream; unselected.windowReason = data.windowReason;
        data = unselected;
      }
      if (data.entry !== entry || data.host !== host) { this.reset(); }
      const directory = data;
      changes.forEach((visible: boolean, key: string) => directory.showIcon(key, visible));
      this.model.replace(data);
      if (this.selection && this.model.contains(this.selection)) { this.selectedItem = this.model.detail(this.selection); }
      if (initialRead) { this.unread(); }
      data.sessions = [];
      if (this.catalog.entry !== data.entry || this.catalog.host !== data.host) { this.clearQuota(); }
      this.catalog = data;
      if (!this.model.sources.includes(this.directoryFilter.source)) { this.directoryFilter.source = ''; }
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
    // A located session is a navigation hint only. Never substitute the
    // newest row, publish a cached body, or confer any write permissions.
    const exact = guarded && !confirmedEmpty;
    if ((unspecified && !this.launchUnchanged) || (exact && !this.catalog.locatedSession) ||
        (guarded && (!this.canLocateLaunch() || this.values['startup'] !== 'recent'))) {
      this.clearPreview(); this.syncUpdates(); return;
    }
    const key = exact ? this.catalog.locatedSession :
      this.initialSession || (this.values['startup'] === 'recent' ? shown || this.model.mostRecent() : '');
    if (key && this.model.contains(key)) {
      await this.read(key, exact ? 'located' : !this.initialSession && !offset ? 'preview' : 'manual');
    }
    else {
      this.clearPreview();
      if (this.initialSession) { this.directoryError = '当前列表中没有这条通知对应的会话'; }
      else if ((shown || exact) && key) { this.directoryError = '原对话暂不可用，请从会话列表选择'; }
    }
    this.syncUpdates();
  }
  private async read(key: string, intent: ReadingIntent = 'manual', continuing: boolean = false): Promise<void> {
    if (!this.canNavigate() || this.directoryBusy || !this.model.contains(key)) { return; }
    this.directoryEpoch++;
    this.metrics?.probe?.open();
    const operation = GatewayHttp.begin('open');
    const opening = intent === 'preview';
    const cached = opening && this.startupPage?.session === key ? this.startupPage : null;
    if (continuing && this.selection === key && !this.proof?.page) { this.openingRecovery.reset(); }
    else { this.dismiss(); }
    this.readingIntent = intent;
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
      const reader = this.online!, offset = this.catalog.offset;
      const active = (): boolean => revision === this.generation && this.selection === key && reader === this.online &&
        offset === this.catalog.offset && this.foreground && !this.readingOnly && !this.awaitingConnection &&
        !this.transferring && this.model.contains(key);
      const fetchPage = (): Promise<ReaderSnapshot | null> => reader.recent(key, offset, this.startupRead || undefined, false,
        (page: ReadingPage) => {
          if (revision !== this.generation || !this.loading || this.selection !== key || page.session !== key ||
              this.proof || this.startupPage || this.awaitingConnection || !this.model.contains(key)) { return; }
          this.metrics?.probe?.event(3, page.rows.length);
          this.bodyPreview = page; operation?.mark('preview');
        }, operation);
      let response = await fetchPage();
      while (response?.retryRecent && !response.page && !response.denied &&
          await this.openingRecovery.wait(active, response.retryBusy)) {
        if (!active()) { return; }
        response = await fetchPage();
      }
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
        if (intent === 'manual') { this.unread(key); }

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
      this.content = license ? this.licenses() : '';
      this.section = license ? '开源许可' : '本次运行耗时';
    } catch { this.getUIContext().getPromptAction().showToast({ message: '无法打开，请重试' }); }
  }
  private mayCreate(): boolean {
    return !!this.catalog.entry && (this.catalog.host === 'local' || this.catalog.host === this.catalog.entry) &&
      this.catalog.clients.some((item: ArchiveObject) => item['id'] === this.catalog.entry && item['create'] === true);
  }
  private creationAvailable(): boolean {
    return !this.paneBusy && !this.directoryBusy && !this.loading && this.mayCreate() && this.canNavigate();
  }
  private async openCreation(): Promise<void> {
    if (!this.creationAvailable()) { return; }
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
    if (!key || !this.foreground || !this.canNavigate() || this.directoryBusy || !this.online) { return; }
    const target = new SessionTarget(key);
    if (target.entry !== this.catalog.entry || target.host !== this.catalog.host) { return; }
    this.dismiss(); this.reset(); this.initialSession = ''; this.firstLoad = false;
    this.pendingCreated = key;
    const revision = this.generation, epoch = this.directoryEpoch + 1;
    await this.load(target.entry, target.host);
    // A docked rail can stay alongside the new conversation. A covering
    // drawer or gesture started during this list read keeps navigation.
    if (revision !== this.generation || epoch !== this.directoryEpoch || this.pendingCreated !== key ||
        this.selection || !this.foreground || this.covering() || this.moving || !this.canNavigate() ||
        this.catalog.entry !== target.entry || this.catalog.host !== target.host) { return; }
    if (this.directoryError || !this.model.contains(key)) {
      this.error = '对话已创建，列表尚未同步。请重试打开。'; return;
    }
    await this.read(key);
  }
  private name(session: string = ''): string {
    // The sidebar can browse another app while the current conversation stays open.
    let id = this.catalog.entry;
    if (session) {
      try { id = new SessionTarget(session).entry; } catch { return ''; }
    }
    const entry = this.catalog.authorized.find((item: ArchiveObject) => item['id'] === id);
    return entry ? this.applicationName(entry) : '选择应用';
  }
  private applicationName(app: ArchiveObject): string {
    const name = String(app['name']);
    if (app['id'] === 'codex' && !/codex/i.test(name)) { return 'Codex · ' + name; }
    if (app['family'] === 'deepseek' && !/DSH/i.test(name)) {
      return /^DeepSeek Harness$/i.test(name) ? 'DSH' : 'DSH · ' + name;
    }
    return name;
  }
  private async switchApplication(id: string): Promise<void> {
    // A tap can race a directory refresh or a sidebar preference change.
    // Reload only the directory. The reader and its draft keep their owner.
    if (!this.foreground || !this.sessionsVisible() || !this.canNavigate() || this.directoryBusy ||
        id === this.catalog.entry || !this.catalog.clients.some((app: ArchiveObject) => app['id'] === id)) { return; }
    await this.load(id, '');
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
    Row() {
      Button({ type: ButtonType.Normal }) {
        Column({ space: 4 }) {
          Row({ space: PageMetrics.pair }) {
            if (item.group || item.pinned) {
              Image(item.group ? $r('app.media.rail_folder') : $r('app.media.rail_pin'))
                .width(PageMetrics.railIcon).height(PageMetrics.railIcon)
                .fillColor($r('app.color.subtle')).accessibilityLevel('no')
            }
            Text(item.listTitle()).fontSize(15)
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
              Text(item.group ? String(item.awaiting) + ' 待回应' : '待回应').fontSize(TypeScale.caption)
                .fontColor($r('app.color.waiting')).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                .padding({ left: 6, right: 6, top: 2, bottom: 2 }).borderRadius(13).backgroundColor('#18DE8A10')
                .constraintSize({ maxWidth: '36%' }).accessibilityLevel('no')
            }
            if (item.unread) {
              Row().width(8).height(8).borderRadius(4).backgroundColor($r('app.color.accent')).accessibilityLevel('no')
            }
            if (item.group) {
              Text(String(item.count)).fontSize(TypeScale.caption)
                .lineHeight(TypeScale.compactLine).fontFeature('tnum').fontColor($r('app.color.subtle'))
              Image($r('app.media.rail_disclosure')).width(14).height(14)
                .fillColor($r('app.color.subtle')).rotate({ angle: item.expanded ? 90 : 0 })
                .animation(Motion.timing(Motion.selection)).accessibilityLevel('no')
            }
          }.width('100%').alignItems(VerticalAlign.Center)
          if (item.subtitle) {
            Text(item.subtitle).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).wordBreak(WordBreak.BREAK_ALL)
              .fontColor($r('app.color.subtle')).width('100%').padding({ left: PageMetrics.railIcon + PageMetrics.railGap })
          }
        }.width('100%').alignItems(HorizontalAlign.Start)
      }.layoutWeight(1).constraintSize({ minHeight: 50 }).borderRadius(PageMetrics.corner)
        .padding({ top: PageMetrics.pair, bottom: PageMetrics.pair, left: 12, right: item.group ? 12 : 0 })
        .backgroundColor(Color.Transparent)
        .enabled(!this.transferring && !this.directoryBusy)
        .accessibilityText(item.title + (item.time ? '，' + this.stamp(item.time) : '') + (item.running ? '，运行中' + (item.group ? item.running : '') : '') +
          (item.awaiting ? '，待回应' + (item.group ? item.awaiting : '') : '') + (item.unread ? '，未读' : '') + (item.key === this.selection ? '，已选' : '') + (item.pinned ? '，已置顶' : '') + (item.group ? (item.expanded ? '，已展开' : '，已折叠') : ''))
        .onClick(() => {
          if (!item.group) { this.chooseSession(item.key); }
          else if (!this.search.trim() && !this.directoryFilter.active()) { this.model.toggle(item.key); this.filter(); }
        })
        .gesture(LongPressGesture({ repeat: false }).onAction((event: GestureEvent) => {
          this.showMenu(item, event.fingerList[0]?.globalY || this.heightVp / 2);
        }))
      if (!item.group) {
        Button({ type: ButtonType.Circle }) {
          MoreDots()
        }.width(48).height(48).backgroundColor(Color.Transparent).padding(0)
          .enabled(!this.transferring && !this.directoryBusy)
          .accessibilityText('会话操作，' + item.title)
          .onClick((event: ClickEvent) => this.showMenu(item, event.windowY || this.heightVp / 2))
      }
    }.width('100%').borderRadius(PageMetrics.corner)
      .backgroundColor(item.key === this.selection ? $r('app.color.selection') : Color.Transparent)
  }
  @Builder
  private applicationIcon(app: ArchiveObject) {
    Button({ type: ButtonType.Normal }) {
      Row({ space: PageMetrics.small }) {
        Image($rawfile('generated/client-icons/' + app['family'] + '.png'))
          .width(20).height(20).objectFit(ImageFit.Contain).accessibilityLevel('no')
        Text(this.applicationName(app)).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine)
          .fontWeight(this.catalog.entry === app['id'] ? FontWeight.Medium : FontWeight.Regular)
          .fontColor(this.catalog.entry === app['id'] ? $r('app.color.accent') : $r('app.color.ink'))
      }
    }.constraintSize({ minHeight: PageMetrics.touch, minWidth: PageMetrics.touch }).padding({ left: 10, right: 10, top: 4, bottom: 4 })
      .borderRadius(99).border({ width: 1, color: this.catalog.entry === app['id'] ? $r('app.color.accent') : Color.Transparent })
      .backgroundColor(this.catalog.entry === app['id'] ? $r('app.color.paper') : Color.Transparent)
      .accessibilitySelected(this.catalog.entry === app['id'])
      .accessibilityText(this.applicationName(app) + (this.catalog.entry === app['id'] ? '，已选择' : ''))
      .onClick(() => { this.switchApplication(app['id'] as string); })
  }
  @Builder
  private applications() {
    if (this.catalog.clients.length) {
      Scroll() {
        Row({ space: PageMetrics.small }) {
          ForEach(this.catalog.clients, (app: ArchiveObject) => {
            this.applicationIcon(app)
          }, (app: ArchiveObject) => JSON.stringify([app['id'], app['name'], app['family']]))
        }
      }.scrollable(ScrollDirection.Horizontal).width('100%').align(Alignment.Start).scrollBar(BarState.Off)
        .onTouch((event: TouchEvent) => { if (event.type === TouchType.Down) { event.stopPropagation(); } })
    }
    if (this.catalog.entry && this.catalog.host !== 'local' && this.catalog.host !== this.catalog.entry) {
      Text(this.catalog.host).fontSize(TypeScale.note).fontColor($r('app.color.subtle')).wordBreak(WordBreak.BREAK_ALL)
    }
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
  private sessionSearch() {
    Row() {
      Search({ value: this.search, placeholder: '搜索对话' }).id('sessions-search')
        .layoutWeight(1).constraintSize({ minHeight: 48 }).backgroundColor(Color.Transparent)
        .accessibilityText('搜索对话').accessibilityDescription('搜索已载入的对话')
        .onChange((term: string) => {
          this.search = term; clearTimeout(this.searchTimer);
          this.searchTimer = setTimeout(() => { this.filter(); }, 100);
        })
      Divider().vertical(true).height(20).color($r('app.color.separator')).accessibilityLevel('no')
      Button({ type: ButtonType.Circle }) {
        SymbolGlyph($r('sys.symbol.square_and_pencil')).fontSize(TypeScale.icon)
          .fontColor([$r('app.color.accent')]).accessibilityLevel('no')
      }.id('sessions-new').width(48).height(48).padding(0).backgroundColor(Color.Transparent)
        .accessibilityText('新建对话')
        .enabled(this.creationAvailable())
        .onClick(() => { this.openCreation(); })
    }.id('sessions-search-capsule').width('100%').constraintSize({ minHeight: 48 })
      .padding({ left: 2, right: 2 }).backgroundColor($r('app.color.paper'))
      .borderRadius(99).border({ width: 0.5, color: $r('app.color.separator') })
      .onTouch((event: TouchEvent) => { if (event.type === TouchType.Down) { event.stopPropagation(); } })
  }
  @Builder
  private archiveSheet() {
    ArchivedPanel({ entry: this.archiveEntry, host: this.archiveHost, reader: this.archiveReader, pending: this.archivePending,
      current: () => this.archiveCurrent(), reject: () => { this.closeArchives(false); this.reject(); },
      changed: () => { this.archiveDirty = true; }, writing: (busy: boolean) => { this.archiveBusy = busy; } })
  }
  @Builder
  private filterSheet() {
    SessionFilters({ initial: this.directoryFilter, sources: this.model.sources,
      hosts: this.catalog.hosts, host: this.catalog.host,
      apply: (filter, host) => this.applyFilter(filter, host) })
  }
  @Builder
  private navigationHead() {
    Row({ space: PageMetrics.small }) {
      Image($r('app.media.activity_command')).width(20).height(20).fillColor($r('app.color.accent')).accessibilityLevel('no')
      Text('Code Assitant').fontSize(17).fontWeight(FontWeight.Bold).fontColor($r('app.color.ink'))
        .layoutWeight(1).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
      if (this.catalog.entry) {
        Button({ type: ButtonType.Circle }) {
          Image($r('app.media.rail_filter')).width(22).height(22)
            .fillColor(this.directoryFilter.active() ? $r('app.color.accent') : $r('app.color.ink')).accessibilityLevel('no')
        }.width(48).height(48).padding(0).backgroundColor(Color.Transparent).id('sessions-filter')
          .accessibilityText(this.directoryFilter.active() ? '筛选对话，已应用' : '筛选对话')
          .enabled(!this.directoryBusy).onClick(() => this.openFilter())
          .bindSheet(this.filters, this.filterSheet(), {
            height: SheetSize.FIT_CONTENT, showClose: true, dragBar: true, backgroundColor: $r('app.color.paper'),
            onWillDismiss: (request: DismissSheetAction) => { this.filters = false; request.dismiss(); }
          })
      }
      ReadingAction({ label: '刷新列表', icon: $r('sys.symbol.arrow_clockwise'),
        spinning: this.directoryBusy && !this.viewing, available: !this.directoryBusy,
        action: () => this.load(this.catalog.entry, this.catalog.host, this.catalog.offset) })
    }.width('100%').padding({ left: 6 })
  }
  @Builder
  private navigationFoot() {
    Row() {
      Button({ type: ButtonType.Normal }) {
        Row({ space: 8 }) {
          Image($r('app.media.rail_computer')).width(20).height(20).fillColor($r('app.color.ink')).accessibilityLevel('no')
          Column({ space: 2 }) {
            Text(this.computer).fontSize(TypeScale.body).fontWeight(FontWeight.Medium).fontColor($r('app.color.ink'))
              .width('100%').maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
            Text('切换电脑').fontSize(TypeScale.caption).fontColor($r('app.color.subtle'))
              .width('100%').maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          }.layoutWeight(1).alignItems(HorizontalAlign.Start)
        }.width('100%')
      }.layoutWeight(1).constraintSize({ minHeight: 48 }).padding({ left: 6, right: 4 })
        .backgroundColor(Color.Transparent).accessibilityText('切换电脑，' + this.computer).onClick(() => this.choose())
      if (this.streamVisible()) {
        ReadingAction({ label: '应用串流', icon: $r('sys.symbol.square_grid_2x2'),
          available: !this.streamReason(), action: () => this.openStream() })
          .id('sessions-stream').accessibilityDescription(this.streamReason())
          .bindContentCover(this.viewing, this.streamPanel(), {
            enableSafeArea: true, backgroundColor: $r('app.color.paper'), transition: Motion.enter(Motion.cover, 0, 18),
            onWillDismiss: () => this.leaveStream()
          })
      }
      Stack({ alignContent: Alignment.TopEnd }) {
        ReadingAction({ label: this.newer() ? '设置，有更新' : '设置', icon: $r('sys.symbol.gearshape'),
          action: () => this.openPreferences() }).id('sessions-settings')
        if (this.newer()) {
          Circle().width(7).height(7).fill($r('app.color.accent')).margin({ top: 7, right: 7 })
            .hitTestBehavior(HitTestMode.None).accessibilityLevel('no')
        }
      }
      QuotaShortcut({ view: this.quota, busy: this.quotaBusy, open: () => this.openPreferences(true) })
    }.width('100%')
    if (this.streamVisible() && this.streamReason()) {
      Text('串流 · ' + this.streamReason()).fontSize(TypeScale.caption).fontColor($r('app.color.subtle'))
        .width('100%').textAlign(TextAlign.End)
    }
  }
  @Builder
  private navigation() {
    Column({ space: PageMetrics.pair }) {
      Scroll() {
        Column({ space: PageMetrics.pair }) {
          this.navigationHead()
          this.applications()
          if (this.catalog.entry) { this.sessionSearch() }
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
            Text(this.catalog.entry ? (this.search.trim() || this.directoryFilter.active() ? '没有匹配的对话' : '暂无对话') :
              (this.catalog.clients.length ? '选择上方应用查看会话' : '当前没有可浏览的应用'))
              .fontSize(TypeScale.body).fontColor($r('app.color.subtle')).padding(PageMetrics.control)
          }
        }
        LazyForEach(this.list, (item: DirectoryItem) => {
          ListItem() { this.row(item) }
            .padding({ top: item.group ? PageMetrics.pair : 2 })
        }, (item: DirectoryItem) => item.signature())
        if (this.catalog.more) {
          ListItem() {
            ActionButton({ label: '加载更多对话', secondary: true, quiet: true, available: !this.directoryBusy,
              action: () => this.load(this.catalog.entry, this.catalog.host, this.catalog.offset + 100) })
          }
        }
        if (this.archiveVisible()) {
          ListItem() {
            ActionButton({ label: '已归档对话', symbol: $r('sys.symbol.archivebox'), quiet: true,
              available: !this.directoryBusy, action: () => this.openArchives() })
          }
        }
      }.layoutWeight(1).width('100%').cachedCount(4)
        .bindSheet(this.archivesOpen, this.archiveSheet(), {
          height: SheetSize.MEDIUM, showClose: true, dragBar: true, backgroundColor: $r('app.color.paper'),
          onWillDismiss: (request: DismissSheetAction) => {
            if (!this.archiveBusy) { this.closeArchives(true); request.dismiss(); }
          }
        })
      Divider().color($r('app.color.separator'))
      this.navigationFoot()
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
        Column() {
          DisplayToggle({ title: '启动时连接上次的电脑', value: this.values['connect'] || '',
            available: this.canChangeDisplay(), changed: (v: string) => { this.modify('connect', v); } })
          DisplayToggle({ title: '启动时显示最近一屏', value: this.values['preview'] || '',
            available: this.canChangeDisplay(), changed: (v: string) => { this.modify('preview', v); } })
          DisplayOption({ title: '启动时', icon: $r('sys.symbol.clock'), value: this.values['startup'],
            choices: ['empty', 'recent'], labels: ['空白页', '最近活动的对话'],
            available: this.canChangeDisplay(), changed: (v: string) => { this.modify('startup', v); } })
          DisplayOption({ title: '后台保持', icon: $r('sys.symbol.moon'), value: this.values['background'] || '',
            choices: ['off', 'smart', 'always'], labels: ['关闭', '智能保持', '持久在线'],
            available: this.canChangeDisplay(), changed: (v: string) => { this.modify('background', v); } })
          DisplayOption({ title: '清除当前电脑的启动预览', icon: $r('sys.symbol.trash'),
            available: this.canChangeDisplay(), changed: () => { this.manageDisplay(false); } })
          DisplayOption({ title: '重置本机偏好', icon: $r('sys.symbol.arrow_counterclockwise'),
            available: this.canChangeDisplay() && !!this.values['background'] && !!this.values['connect'] && !!this.values['preview'],
            changed: () => { this.manageDisplay(true); } })
        }.width('100%')
        Text(!this.values['background'] ? '无法核对选择，已暂停后台保持。请重新选择。' :
          this.values['background'] === 'off' ? '离开应用后暂停连接，回来时同步。' :
          this.values['background'] === 'smart' ? '任务进行时尝试后台同步。当前系统限制后台联网，回到前台再同步。' :
          '系统允许时持续进行只读同步。当前系统限制后台联网，回到前台再同步。')
          .fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.subtle')).width('100%')
        if (this.backgroundResult) {
          Text('上次退到后台：' + this.backgroundResult)
            .fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.subtle')).width('100%')
        }
        if (!this.values['connect'] || !this.values['preview']) {
          Text('启动选项待核对，请重新打开应用后确认。').fontSize(TypeScale.note).lineHeight(TypeScale.noteLine)
            .fontColor($r('app.color.subtle')).width('100%')
        }
      }
    } else if (this.pageIndex() === 1) {
      if (this.values['theme']) {
        Column() {
          DisplayOption({ title: '主题', icon: $r('sys.symbol.moon'), value: this.values['theme'],
            choices: ['system', 'light', 'dark'], labels: ['跟随系统', '浅色', '深色'],
            available: this.canChangeDisplay(), changed: (v: string) => { this.modify('theme', v); } })
          DisplayOption({ title: '对话字号', icon: $r('sys.symbol.ellipsis_bubble'), value: this.values['fontSize'],
            choices: ['15', '17', '20'], labels: ['小', '标准', '大'],
            available: this.canChangeDisplay(), changed: (v: string) => { this.modify('fontSize', v); } })
        }.width('100%')
        Text('阅读预览').fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.ink'))
          .fontWeight(TypeScale.bodyWeight).margin({ top: PageMetrics.control })
        Text('切换分支时，保留当前的滚动位置。').fontSize(Number(this.values['fontSize'])).fontColor($r('app.color.ink'))
          .wordBreak(WordBreak.BREAK_ALL).padding(14).width('100%').backgroundColor($r('app.color.panel')).borderRadius(16)
        Column() {
          DisplayToggle({ title: '代码块自动换行', value: this.values['wrapBlocks'],
            available: this.canChangeDisplay(), changed: (v: string) => { this.modify('wrapBlocks', v); } })
          DisplayToggle({ title: '默认展开连续操作', value: this.values['expandActivities'],
            available: this.canChangeDisplay(), changed: (v: string) => { this.modify('expandActivities', v); } })
        }.width('100%')
      }
    } else if (this.pageIndex() === 2) {
      PreferenceRow({ label: '电脑管理', detail: this.computer,
        action: () => this.choose() })
      PreferenceRow({ label: '连接诊断', detail: '查看连接阶段、耗时和提醒状态',
        action: () => { this.section = '连接诊断'; } })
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
      QuotaPanel({ view: this.quota, busy: this.quotaBusy, refresh: () => { this.showQuota(true); },
        manage: () => this.selectCategory(3) })
    } else if (this.pageIndex() === WorkspacePreferences.storageIndex) {
      this.usageGroup('本机加密归档', 'archive')
      if (this.transfers) {
        PreferenceRow({ label: '批量保存离线记录', detail: '从当前已加载的对话中选择',
          available: this.canCapture(true) && !this.transferring, action: () => this.openCapture(true) })
      }
      PreferenceRow({ label: '管理离线记录', detail: '查看会话、草稿和清理选项',
        action: () => this.records() })
      if (this.cleanup) {
        PreferenceRow({ label: '清理本机数据', detail: '核对当前电脑与清理范围',
          available: !this.readingOnly && !this.awaitingConnection && !this.transferring,
          action: () => { if (this.foreground && !this.readingOnly && !this.transferring) { this.cleanup?.(); } } })
      }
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
      } else if (this.section === '本次运行耗时' || this.section === '连接诊断') {
        DiagnosticPanel({ metrics: this.metrics, alerts: this.alertReport,
          openSettings: () => {
            if (this.settings && !this.writing && !this.savingDelivery) {
              this.section = ''; this.content = ''; this.selectCategory(5);
            }
          } }).layoutWeight(1).width('100%')
      } else if (this.section) {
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
                  verifiedAttempt: () => this.attempt, canCreate: this.mayCreate(),
                  directorySubtitle: this.selectedItem?.key === key && this.selectedItem.project ?
                    this.name(key) + '  ·  ' + this.selectedItem.project : this.catalog.entry ? this.name(key) : '',
                  connectionNote: this.awaitingConnection ? (this.launchOffline ? '离线 · 显示本机记录' : '正在连接') :
                    (this.previewOffline ? '同步暂不可用 · 显示本机记录' : this.bodyPreview ? '正在读取完整正文' : '正在同步'),
                  connectionAction: this.awaitingConnection ? (this.launchOffline ? '重新连接' : '取消连接') :
                    (this.previewOffline ? '重试' : ''),
                  connectionTap: () => {
                    if (this.awaitingConnection) { this.connectionTap(); }
                    else if (this.previewOffline && this.selection) { this.read(this.selection, 'preview'); }
                    else if (this.previewOffline) { this.load(this.entry, this.host, this.requestedOffset, true); }
                  },
                  streamFocused: this.streamFocused, presented: !this.viewing && !this.covering() && !(this.panelOpen && !this.docked()) && !this.settings && !this.menuItem && !this.details && !this.transferring,
                  cachePage: (fresh: ReaderSnapshot, visible: ReadingRow[]) => {
                    if (!this.initialSession && this.selection === key) { this.cachePage(fresh, visible); }
                  },
                  display: this.startupPage?.display || this.values, watchQueue: this.watchQueue, journal: this.journal,
                  initialProof: this.verifiedReader(key),
                  openSessions: () => {
                    if (this.selection !== key) { return; }
                    if (this.sessionsVisible()) { this.hideSessions(); } else { this.showSessions(); }
                  },
                  canForkAnswer: this.selectedItem?.key === key && this.selectedItem.fork &&
                    !this.readingOnly && !this.awaitingConnection && !this.directoryBusy && !this.paneBusy,
                  forkAnswer: (target: AnswerBranch) => {
                    if (this.selectedItem?.key === key && target.session === key) {
                      this.showMenu(this.selectedItem, this.heightVp / 2, false, target);
                    }
                  },
                  openAgent: (task: string) => {
                    const current = this.workspaceProof();
                    if (this.selection !== key || !current?.tasks || current.webVersion || !this.canNavigate()) { return; }
                    this.reveal(); this.workspaceAction(key, 'agents', task);
                  },
                  openProject: () => {
                    if (this.selection !== key || !this.workspaceProof()) { return; }
                    if (this.panelOpen && this.panelIndex) { this.hideProject(); } else { this.reveal(); }
                  },
                  newChat: () => { if (this.selection === key) { this.openCreation(); } },
                  respond: this.respond, webAction: this.webAction, stopTask: this.stopTask, verifyEditor: this.verifyEditor, editable: this.editable, openComposer: this.openComposer, follow: this.follow, online: this.verifiedReader(key) ? this.online : null, metrics: this.metrics, initialAttempt: this.attempt,
                  registerBack: (back: () => void) => { if (this.selection === key) { this.childBack = back; } },
                  directoryTitle: this.selectedItem?.key === key ? this.selectedItem.title : '',
                  registerProjectReference: use => { if (this.selection === key) { this.addProjectReference = use; } },
                  registerOffline: (read: () => OfflineSelection | null) => {
                    if (this.selection === key) { this.readOffline = read; }
                  },
                  registerWorkspace: (current: () => ReaderSnapshot | null, command: (action: string) => boolean) => {
                    if (this.selection === key) { this.readerSnapshot = current; this.readerCommand = command; }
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
                      else if (this.selection && this.model.contains(this.selection)) { this.read(this.selection, this.readingIntent); }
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
              if (this.panelIndex) {
                WorkspaceIndex({ title: this.selectedItem?.title || this.proof?.page?.title || '',
                  project: this.selectedItem?.project || '', origin: this.name(key), records: this.showRecords,
                  presented: this.panelOpen && !this.readingOnly && !this.menuItem && !this.details && !this.viewing,
                  online: this.online, current: () => this.workspaceProof(), queue: this.readerCommand('can-queue'),
                  save: !!this.transfers && !!this.proof && !this.proof.temporary && !this.proof.sideParent,
                  menu: this.selectedItem?.key === key && this.model.contains(key), details: this.selectedItem?.key === key,
                  choose: (action: string) => this.workspaceAction(key, action), close: () => this.closeIndex() })
              }
              if (this.toolMounted) {
                ProjectPanel({ initialTool: this.firstTool, initialTask: this.firstTask,
                returnMain: () => { if (this.selection === key) { this.hideProject(); } },
                attachReference: (proof, path, directory, current) => this.attachFile(key, proof, path, directory, current),
                registerTool: (show: (tool: string, task: string) => void) => { if (this.selection === key) { this.changeTool = show; } },
                readingOnly: this.readingOnly, resumeAction: this.resumeAction, resumeTap: this.resumeTap, webAction: this.webAction, liveSideVersion: this.liveSideVersion, landscape: this.widthVp > this.heightVp, display: this.values, watchQueue: this.watchQueue, journal: this.journal, reader: this.projectReader, terminalSlot: this.terminalSlot,
                streamFocused: this.streamFocused, presented: !this.viewing && !this.panelIndex && this.panelOpen && !this.settings && !this.menuItem && !this.details && !this.transferring, proof: this.proof, bookmark: this.bookmark, download: this.download,
                sideLifecycle: this.sideLifecycle, followSide: this.followSide, sideTransfer: this.sideTransfer, editableRoot: this.editable,
                visible: () => !this.viewing && !this.panelIndex && this.selection === key && this.panelOpen && !this.settings && !this.menuItem && !this.details && !this.transferring,
                registerLock: (reader: OnlineReader | null, locked: () => boolean) => this.registerPaneLock(key, reader, locked),
                registerSuspend: (stop: () => void) => { if (this.selection === key) { this.suspendProject = stop; } },
                registerBack: (back: () => void) => { if (this.selection === key) { this.projectBack = back; } },
                close: () => { this.panelIndex = true; this.focus('workspace-close'); }, reject: () => this.reject(),
                expired: () => this.revoke(key) })
                .visibility(this.panelIndex ? Visibility.None : Visibility.Visible)
                .enabled(!this.panelIndex)
                .accessibilityLevel(this.panelIndex ? 'no-hide-descendants' : 'auto')
              }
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
        SessionMenu({ item: this.menuItem, answerBranch: this.menuBranch, anchor: this.menuAnchor, viewportHeight: this.heightVp, viewportWidth: this.widthVp,
          reader: this.menuReader, listOffset: this.catalog.offset, display: this.values,
          current: () => !!this.menuItem && !this.readingOnly && !this.awaitingConnection && !this.directoryBusy &&
            !this.paneLocked() && this.model.contains(this.menuItem.key) && (!this.menuBranch ||
              (this.menuItem.key === this.selection && this.menuBranch.matchesOwner(this.workspaceProof()))),
          register: (back: () => void) => { this.menuBack = back; },
          finish: (kind: string, value: string) => this.finishMenu(kind, value) })
      }
      if (this.settings || this.details) { WindowBackdrop() }
      if (this.settings) { this.preferences() }
      if (this.captureTicket) {
        WindowBackdrop()
        ForEach([this.captureTicket], (ticket: number) => {
          OfflinePanel({ online: this.online, transfers: this.transfers, batch: this.settings,
            selection: () => this.captureTicket === ticket ? this.offlineSelection() : null,
            candidates: this.captureOptions, current: () => ticket === this.captureTicket && this.captureGuard(),
            registerBack: (back: () => void) => { if (ticket === this.captureTicket) { this.captureBack = back; } },
            reject: () => { if (ticket === this.captureTicket) { this.reject(); } },
            close: () => this.closeCapture(ticket) })
        }, (ticket: number) => String(ticket))
      }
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
