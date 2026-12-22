import { StreamPreferences, StreamStyle } from '../services/StreamPreferences';
import { PageHeading } from './VisualFrame';
import { Motion } from './Motion';
import { reducedMotion } from './MessageArrival';
import { WindowBackdrop } from './WindowBackdrop';
import { SessionWindow } from '../services/SessionWindow';
import thermal from '@ohos.thermal';
import { common } from '@kit.AbilityKit';
import { image } from '@kit.ImageKit';
import { systemDateTime } from '@kit.BasicServicesKit';
import { OnlineReader } from '../services/OnlineReader';
import { WindowLink, WindowChoice, StreamApp } from '../services/WindowLink';
import { ActionButton } from './ActionButton';
import { SketchBoard } from './SketchBoard';
import { TypeScale, PageMetrics } from './TypeScale';

interface MouseCommand { kind: string; x: number; y: number; at: number; }

@Component
export struct WindowPanel {
  reader: OnlineReader | null = null;
  visible: () => boolean = () => false;
  close: () => void = () => {};
  capture: (png: ArrayBuffer, gateway: string) => void = () => {};
  private pictureGateway: string = '';
  back: (callback: () => void) => void = () => {};
  private leave: () => void = () => {};
  private link: WindowLink | null = null;
  private surface: XComponentController = new XComponentController();
  private active: boolean = false;
  private timer: number = -1;
  @State pointerSupported: boolean = true;
  @State resizeSupported: boolean = true;
  private epoch: number = 0;
  private last: number = 0;
  private next: number = 0;
  private renewing: boolean = false;
  @State loadingFrame: boolean = false;
  @State busy: boolean = false;
  @State playing: boolean = false;
  @State frame: boolean = false;
  @State private videoWidth: number = 1;
  @State private videoHeight: number = 1;
  @State private zoom: number = 1;
  private viewHeight: number = 0;
  private shape: number = 0;
  private fitVideo(): void {
    if (this.viewWidth <= 0 || this.viewHeight <= 0) { return; }
    const ratio = 16/9;
    const aspect = this.shape ? Math.floor(this.shape/65536)/(this.shape%65536) : ratio;
    // Keep the decoder surface 16:9. Scale only the picture inside the
    // black viewport, accounting for padding already added by the encoder.
    const width = Math.min(this.viewWidth, this.viewHeight * ratio);
    const x = this.viewWidth / (width * Math.min(1, aspect / ratio));
    const y = this.viewHeight / (width / ratio * Math.min(1, ratio / aspect));
    this.videoWidth = width;
    this.videoHeight = width / ratio;
    this.zoom = this.mode === 2 ? this.pixelWidth / width :
      this.mode === 1 ? Math.max(x,y) : Math.min(x,y);
  }
  private updateShape(value: number): void {
    if (!Number.isSafeInteger(value) || value <= 0 || value === this.shape ||
      Math.floor(value/65536) < 1 || Math.floor(value/65536) > 32768 ||
      value%65536 < 1 || value%65536 > 32768) { return; }
    this.shape = value; this.fitVideo();
  }
  @State controls: boolean = false;
  @State mouse: boolean = false;
  @State confirming: boolean = false;
  @State canRestore: boolean = false;
  @State feedback: string = '';
  private pointerEpoch: number = 0;
  private sending: boolean = false;
  private nextMotion: number = 0;
  private pending: MouseCommand[] = [];
  private finger: number = -1;
  private downX: number = 0;
  private downY: number = 0;
  private downAt: number = 0;
  private moving: boolean = false;
  private dragging: boolean = false;
  private wheel: boolean = false;
  private wheelY: number = 0;

  private cancelPad(): void {
    this.finger = -1; this.wheel = false; this.moving = false; this.dragging = false;
  }
  private releaseMouse(reason: string): void {
    this.pointerEpoch++; this.nextMotion = 0; this.pending = []; this.sending = false; this.cancelPad();
    if (this.mouse) { this.link?.release(); }
    this.mouse = false; this.feedback = reason;
  }
  @State private trackingSize: boolean = false;
  @State private resizing: boolean = false;
  private sizeTimer: number = -1;
  private fitted: string = '';
  private stopTracking(): void {
    if (this.sizeTimer >= 0) { clearTimeout(this.sizeTimer); this.sizeTimer = -1; }
    if (this.trackingSize) { this.link?.unfollow(); }
    this.trackingSize = false; this.fitted = '';
  }
  private scheduleSize(): void {
    if (this.sizeTimer >= 0) { clearTimeout(this.sizeTimer); this.sizeTimer = -1; }
    const w = Math.round(this.viewWidth), h = Math.round(this.viewHeight);
    const key = w + '/' + h, id = this.epoch, link = this.link;
    if (!this.trackingSize || this.resizing || this.confirming || !link || !this.frame ||
        !w || !h || this.fitted === key || this.loadingFrame) { return; }
    this.sizeTimer = setTimeout(async () => {
      this.sizeTimer = -1;
      if (!this.valid(id) || !this.playing || !this.trackingSize || this.confirming || this.loadingFrame ||
          link !== this.link || !link.current() || !link.healthy()) { return; }
      this.intercept(); this.resizing = true;
      try {
        await link.resize(w,h);
        if (this.valid(id) && this.trackingSize) { this.fitted = key; this.canRestore = !!link.restoreSize; }
      } catch {
        if (this.valid(id) && this.trackingSize) {
          this.stopTracking(); this.feedback = '持续适配已停止，尺寸变更未确认'; this.showControls(true);
        }
      } finally {
        if (this.valid(id)) { this.resizing = false; this.scheduleSize(); }
      }
    }, 550);
  }
  // The only source of this one-shot intent is a user-selected app. The
  // active window and the presence challenge are verified again for each grant.
  private pendingStart: boolean = false;
  @State private askMouse: boolean = false;
  @State private windowMode: number = 0;
  private async applyStart(): Promise<void> {
    const link = this.link, id = this.epoch;
    if (!this.pendingStart || !this.frame || !this.playing || !link || !this.valid(id) ||
        !this.viewWidth || !this.viewHeight) { return; }
    this.pendingStart = false;
    const current = (): boolean => this.valid(id) && this.playing && this.frame && this.link === link &&
      link.current() && link.healthy() && !this.controls && !this.loadingFrame;
    if (!current() || this.confirming || this.resizing) { return; }
    const resize = ['','fit','follow','restore'][this.windowMode];
    const mouse = this.askMouse;
    if (resize === 'restore' && !this.canRestore) {
      this.notifyStart('当前窗口没有可恢复的原始尺寸');
    } else if (resize) {
      const confirmed = await this.authorize(resize, true);
      if (!current()) { return; }
      if (!confirmed) { this.notifyStart(this.feedback || '未调整窗口'); return; }
    }
    if (mouse && current() && !this.mouse) {
      const confirmed = await this.authorize('mouse', true);
      if (current() && !confirmed) { this.notifyStart(this.feedback || '未开启鼠标'); }
    }
  }
  private notifyStart(message: string): void {
    try { this.getUIContext().getPromptAction().showToast({ message: message }); } catch {}
  }
  private async authorize(scope: string, starting: boolean = false): Promise<boolean> {
    const link = this.link;
    if (!link || this.resizing || this.loadingFrame || !this.frame || !this.playing || this.confirming ||
        (!starting && !this.controls) || (scope === 'mouse' && this.mouse)) { return false; }
    this.confirming = true; this.feedback = '';
    const id = this.epoch;
    const w = scope === 'fit' || scope === 'follow' ? Math.round(this.viewWidth) : 0;
    const h = scope === 'fit' || scope === 'follow' ? Math.round(this.viewHeight) : 0;
    try {
      const result = await link.interact(scope,w,h);
      if (!this.valid(id) || this.link !== link || !this.playing) { return false; }
      this.feedback = result;
      if (result === '已取消') { return false; }
      if (scope === 'mouse' && link.controlling()) {
        this.mouse = true; this.showControls(false);
      } else if (scope !== 'mouse') {
        this.trackingSize = scope === 'follow';
        this.fitted = this.trackingSize ? w + '/' + h : '';
        this.canRestore = !!link.restoreSize || scope === 'fit' || this.trackingSize;
        this.fitVideo();
      } else { return false; }
      return true;
    } catch {
      if (this.valid(id)) {
        if (scope !== 'mouse') { this.stopTracking(); this.canRestore = true; }
        this.feedback = scope === 'mouse' ? '鼠标连接未确认，仍可观看。请检查电脑焦点与网络。' : '未确认操作，请核对电脑窗口。不会自动重试。';
      }
      return false;
    } finally { if (this.valid(id)) { this.confirming = false; this.scheduleSize(); } }
  }
  private enqueue(kind: string, x: number = 0, y: number = 0): void {
    const last = this.pending[this.pending.length-1];
    if (kind === 'move' && last && last.kind === kind) {
      last.x += x; last.y += y;
      if (!last.x && !last.y) { this.pending.pop(); }
    } else {
      this.pending.push({ kind: kind, x: x, y: y, at: Date.now() });
    }
    if (this.pending.length > 6) {
      this.releaseMouse('输入积压，已关闭鼠标'); this.showControls(true); return;
    }
    this.flushPad();
  }
  private async flushPad(): Promise<void> {
    if (this.sending || !this.mouse || !this.link) { return; }
    this.sending = true;
    const epoch = this.pointerEpoch;
    const link = this.link;
    try {
      while (epoch === this.pointerEpoch && this.mouse && this.pending.length) {
        const head = this.pending[0];
        const motion = head.kind === 'move' || head.kind === 'scroll';
        const now = this.now();
        const delay = motion ? this.nextMotion-now : 0;
        if (delay > 0 || !link.canSend(head.kind)) {
          // Keep the head in the queue while waiting so the latest touch
          // can merge with it. An overlay or resize can still discard it.
          await new Promise<void>(resolve => setTimeout(resolve,delay > 0 ? Math.ceil(delay) : 3));
          continue;
        }
        const cmd = this.pending.shift()!;
        const period = 1000/link.inputHz();
        this.nextMotion = motion ? Math.max(this.nextMotion+period,now+period-0.8) : 0;
        await link.gesture(cmd.kind,cmd.x,cmd.y,cmd.at);
      }
    } catch {
      if (this.pointerEpoch === epoch) {
        this.releaseMouse('鼠标已停用，请检查窗口焦点和网络'); this.showControls(true);
      }
    } finally { if (epoch === this.pointerEpoch) { this.sending = false; } }
  }
  private pad(event: TouchEvent): void {
    const pt = event.changedTouches[0];
    // A finger that landed during a transition must lift before input can resume.
    if (event.type === TouchType.Down && event.touches.length === 1) {
      this.gestureBlocked = this.controls || this.resizing || !this.frame;
    }
    if (this.gestureBlocked || !this.playing || !this.mouse || this.controls || this.resizing || !this.frame || !pt ||
        event.type === TouchType.Cancel || event.touches.length > 2) { this.cancelPad(); return; }
    if (event.type === TouchType.Down) {
      if (pt.x < 20 || pt.x >= this.viewWidth-20) { this.cancelPad(); return; }
      if (event.touches.length === 2) {
        if (this.finger < 0 || this.moving) { this.cancelPad(); return; }
        this.wheel = true; this.wheelY = (event.touches[0].y+event.touches[1].y)/2; return;
      }
      this.cancelPad(); this.finger = pt.id; this.downAt = this.now(); this.downX = pt.x; this.downY = pt.y;
      return;
    }
    if (this.finger < 0) { return; }
    if (this.wheel) {
      if (event.type !== TouchType.Move || event.touches.length !== 2) { this.cancelPad(); return; }
      const y = (event.touches[0].y+event.touches[1].y)/2;
      const steps = Math.max(-8,Math.min(8,Math.trunc((this.wheelY-y)/22)));
      if (steps) { this.wheelY -= steps*22; this.enqueue('scroll',0,steps); }
      return;
    }
    if (pt.id !== this.finger) { this.cancelPad(); return; }
    const dx = pt.x-this.downX, dy = pt.y-this.downY;
    const duration = this.now()-this.downAt;
    if (!this.moving && Math.hypot(dx,dy) >= 5) { this.moving = true; this.dragging = duration >= 450; }
    if (this.moving && (!this.dragging || event.type === TouchType.Up)) {
      const x = Math.round(dx*this.sensitivity), y = Math.round(dy*this.sensitivity);
      if (x || y) { this.enqueue(this.dragging ? 'drag' : 'move',x,y); }
      this.downX += x/this.sensitivity; this.downY += y/this.sensitivity;
    }
    if (event.type === TouchType.Up) {
      if (!this.moving) { this.enqueue(duration >= 450 ? 'right' : 'left'); }
      this.cancelPad();
    }
  }
  private viewWidth: number = 0;
  private barUpdates: Promise<void> = Promise.resolve();
  private bars(show: boolean): void {
    const main = SessionWindow.stage?.getMainWindowSync();
    if (!main) { return; }
    this.barUpdates = this.barUpdates.then(async () => {
      if (!show && !this.playing) { return; }
      try { await main.setSpecificSystemBarEnabled('status', show, false); } catch {}
      try { await main.setSpecificSystemBarEnabled('navigationIndicator', show, false); } catch {}
    }).catch(() => {});
  }
  private exitPlayer(): void {
    if (this.playing) { this.stop('已停止观看'); }
  }
  focusStream: (active: boolean) => void = () => {};
  private focused: boolean = false;
  private focusViewing(value: boolean): void {
    if (this.focused !== value) { this.focused = value; this.focusStream(value); }
  }
  @State private editingApp: StreamApp | null = null;
  private gestureBlocked: boolean = false;
  @State private details: boolean = false;
  @State private group: string = '交互控制';
  @State private sensitivity: number = 2;
  @State private solid: boolean = false;
  @State private displaySize: string = '';
  private intercept(): void {
    // Remote drag is an atomic down/move/up on the host. Drop all
    // unsent commands without revoking an already confirmed mouse lease.
    this.pending = []; this.cancelPad();
  }
  private surfaceClick(source: SourceType): void {
    if (this.controls || this.confirming) { return; }
    // API 21 reports keyboard and accessibility activations as Unknown.
    // Reserve pointer events for the touchpad even on newer runtimes.
    if (this.mouse && (source === SourceType.Mouse || source === SourceType.TouchScreen)) { return; }
    this.showControls(true);
  }
  private showControls(open: boolean): void {
    if (!this.playing) { return; }
    this.intercept(); this.gestureBlocked = true;
    if (open) { this.pendingStart = false; }
    this.controls = open; this.details = false;
    try { this.getUIContext().getFocusController().requestFocus(open ? 'stream-close' : 'stream-surface'); } catch {}
  }
  private returnStep(): void {
    if (this.picture) { this.leave(); }
    else if (this.confirming) { return; }
    else if (this.editingApp) { this.closeOptions(); }
    else if (this.details) { this.details = false; }
    else if (this.controls) { this.showControls(false); }
    else if (this.playing) { this.exitPlayer(); }
    else if (this.windows.length || this.busy) { this.stop(); }
    else { this.dismiss(); }
  }
  private editOptions(app: StreamApp): void {
    if (!this.active || !this.visible() || this.busy || this.confirming || this.playing ||
        this.editingApp || !this.apps.some(row => row.app === app.app && row.pin === app.pin)) { return; }
    const row = this.styles.get(app.app);
    this.preference = row?.quality || 0; this.mode = row?.fit || 0; this.sensitivity = row?.sensitivity || 2;
    this.askMouse = row?.askMouse === true; this.windowMode = row?.windowMode || 0;
    this.feedback = ''; this.editingApp = app;
  }
  private closeOptions(): void {
    this.editingApp = null; this.feedback = '';
  }
  private setOption(field: string, value: number): void {
    const app = this.editingApp;
    if (!this.active || !this.visible() || this.playing || !app || !Number.isInteger(value) || value < 0 || value > (field === 'window' ? 3 : 2)) { return; }
    if (field === 'window') { this.windowMode = value; }
    else if (field === 'askMouse' && value <= 1) { this.askMouse = value === 1; }
    else if (field === 'quality') { this.preference = value; }
    else if (field === 'fit') { this.mode = value; }
    else if (field === 'sensitivity') { this.sensitivity = value + 1; }
    else { return; }
    this.rememberStyle();
  }
  @State mode: number = 0;
  @State private preference: number = 0;
  @State private changingQuality: boolean = false;
  @State private query: string = '';
  @State private shownApps: StreamApp[] = [];
  @State private recentApp: string = '';
  private prefs: StreamPreferences | null = null;
  private styles: Map<string, StreamStyle> = new Map();
  private catalogOffset: number = 0;
  private catalogScroll: Scroller | null = null;
  private ordered(): void {
    const term = this.query.trim().toLowerCase();
    const rows = this.apps.filter((app: StreamApp) => !term || app.name.toLowerCase().includes(term) || app.app.includes(term));
    let recent = 0;
    this.recentApp = '';
    for (const item of this.apps) {
      const at = this.styles.get(item.app)?.recent || 0;
      if (at > recent) { recent = at; this.recentApp = item.app; }
    }
    this.shownApps = rows.sort((a: StreamApp,b: StreamApp) => {
      const x = this.styles.get(a.app), y = this.styles.get(b.app);
      return Number(!!y?.pinned)-Number(!!x?.pinned) || (y?.recent || 0)-(x?.recent || 0) || a.name.localeCompare(b.name);
    });
  }
  private saveStyle(app: string, style: StreamStyle): void {
    this.styles.set(app,style);
    const id = this.epoch;
    this.prefs?.save(app,style).catch(() => {
      if (this.valid(id)) { this.feedback = '偏好未确认保存'; if (!this.playing) { this.note = this.feedback; } }
    });
  }
  private rememberStyle(used: boolean = false): void {
    const key = this.playing ? this.selected?.app : this.editingApp?.app;
    if (!key) { return; }
    const row = this.styles.get(key) || this.prefs?.read(key) || new StreamStyle();
    if (!this.prefs) { this.feedback = '当前偏好仅在本次打开清单期间有效'; }
    if (used) { row.recent = Date.now(); }
    if (!this.playing) { row.askMouse = this.askMouse; row.windowMode = this.windowMode; }
    row.sensitivity = this.sensitivity; row.quality = this.preference; row.fit = this.mode;
    this.saveStyle(key,row);
  }
  private async changeQuality(): Promise<void> {
    const link = this.link, id = this.epoch;
    if (!link || !this.playing || !this.frame || this.changingQuality) { return; }
    const next = (this.preference+1)%3;
    this.changingQuality = true;
    try {
      await link.prefer(['auto','clarity','motion'][next]);
      if (this.valid(id)) { this.preference = next; this.feedback = ''; this.rememberStyle(); }
    } catch {
      if (this.valid(id)) { this.feedback = '未确认画质变更，请核对网关版本'; }
    } finally { if (this.valid(id)) { this.changingQuality = false; } }
  }
  private async manage(app: StreamApp): Promise<void> {
    if (this.busy || this.confirming || this.playing || this.editingApp || !this.active) { return; }
    const id = this.epoch;
    this.confirming = true;
    try {
      const ui = this.getUIContext().getPromptAction();
      const row = this.styles.get(app.app) || new StreamStyle();
      const choice = await ui.showDialog({ title: app.name, buttons: [
        { text: '取消', color: $r('app.color.subtle') },
        { text: row.pinned ? '取消置顶' : '置顶', color: $r('app.color.accent') },
        { text: '移除', color: $r('app.color.danger') }] });
      if (!this.valid(id)) { return; }
      if (choice.index === 1) {
        row.pinned = !row.pinned; this.saveStyle(app.app,row); this.ordered();
      } else if (choice.index === 2) {
        const confirm = await ui.showDialog({ title: '从清单移除' + app.name + '？', message: '电脑上的应用会保留。',
          buttons: [{ text: '取消', color: $r('app.color.subtle') }, { text: '移除', color: $r('app.color.danger') }] });
        if (this.valid(id) && confirm.index === 1) { await this.list(app); }
      }
    } catch {} finally { if (this.valid(id)) { this.confirming = false; } }
  }
  @State pixelWidth: number = 0;
  private priorAt: number = 0;
  private priorCount: number = 0;
  private priorArrival: number = 0;
  private priorBytes: number = 0;
  private priorDecoded: number = 0;
  private priorDrops: number = 0;
  private firstAt: number = 0;
  private appliedPreference: boolean = false;
  // Keep the native ArrayBuffer outside ArkUI's state proxy. ImageKit needs
  // the actual buffer, even when a wrapped value exposes a byteLength.
  private picture: ArrayBuffer | null = null;
  @State annotating: boolean = false;
  @State note: string = '';
  @State apps: StreamApp[] = [];
  @State windows: WindowChoice[] = [];
  @State selected: StreamApp | null = null;
  @State private metricNames: string[] = [];
  @State private metricValues: string[] = [];
  private reportMetrics(source: string, input: string, display: string, network: string): void {
    const names: string[] = [], values: string[] = [];
    const group = (title: string, data: string): void => {
      if (!data) { return; }
      names.push('#' + title); values.push('');
      for (const entry of data.split(' · ')) {
        if (!entry) { continue; }
        const split = entry.search(/ (?:-?[0-9]|—|暂无数据)/);
        names.push(split > 0 ? entry.slice(0, split) : '状态');
        values.push(split > 0 ? entry.slice(split + 1) : entry);
      }
    };
    group('画面与解码', display);
    group('采集与编码', '目标档位 ' + source.replace(' · ', ' · 目标码率 '));
    group('连接', network);
    group('鼠标', input);
    if (names.length !== this.metricNames.length || names.some((name: string, i: number) => name !== this.metricNames[i])) {
      this.metricNames = names;
    }
    if (values.length !== this.metricValues.length || values.some((value: string, i: number) => value !== this.metricValues[i])) {
      this.metricValues = values;
    }
  }
  private now(): number { return systemDateTime.getUptime(systemDateTime.TimeType.STARTUP); }
  private foreground = (shown: boolean): void => { if (!shown) { this.dismiss(); } };
  aboutToAppear(): void {
    this.active = true; this.catalogScroll = new Scroller();
    this.back(() => this.returnStep());
    (getContext(this) as common.UIAbilityContext).eventHub.on('bridge-foreground', this.foreground);
    this.list();
  }
  aboutToDisappear(): void {
    (getContext(this) as common.UIAbilityContext).eventHub.off('bridge-foreground', this.foreground);
    this.stop(); this.clear(); this.active = false;
  }
  private clear(): void { this.focusViewing(false); this.annotating = false; this.picture = null; this.pictureGateway = ''; }
  private dismiss(): void {
    if (!this.active) { return; }
    this.stop(); this.active = false; this.close();
  }
  private stop(reason: string = '', keepFocus: boolean = false): void {
    if (this.timer >= 0) { clearInterval(this.timer); this.timer = -1; }
    this.previousAge = -1;
    if (this.playing) { this.bars(true); }
    this.stopTracking(); this.resizing = false; this.releaseMouse(''); this.confirming = false; this.canRestore = false;
    this.pendingStart = false; this.askMouse = false; this.windowMode = 0;
    this.closeOptions(); this.controls = false; this.group = '交互控制';
    this.details = false; this.loadingFrame = false; this.changingQuality = false;
    this.displaySize = ''; this.solid = false; this.gestureBlocked = false; this.appliedPreference = false;
    if (this.selected && this.apps.length) { this.ordered(); }
    if (!keepFocus) { this.focusViewing(false); }
    this.playing = false; this.frame = false; this.busy = false; this.metricNames = []; this.metricValues = []; this.mode = 0; this.shape = 0; this.zoom = 1; this.priorAt = 0; this.priorCount = 0;
    this.link?.stop(); this.link = null; this.epoch++; this.renewing = false;
    this.note = reason; this.selected = null; this.windows = [];
  }
  private valid(id: number): boolean { return this.active && this.epoch === id && this.visible(); }
  private async list(change?: StreamApp): Promise<void> {
    if (!this.reader || this.busy || this.playing || this.editingApp) { return; }
    this.stop(); this.busy = true;
    const id = this.epoch;
    try {
      const link = await this.reader.windowLink(() => this.valid(id));
      const apps = await link.catalog(change);
      if (!this.valid(id)) { return; }
      try { this.prefs = new StreamPreferences(getContext(this),link.preferenceScope()); } catch { this.prefs = null; }
      this.styles.clear();
      for (const app of apps) { this.styles.set(app.app, this.prefs?.read(app.app) || new StreamStyle()); }
      this.pointerSupported = link.pointerSupported; this.resizeSupported = link.resizeSupported;
      this.apps = apps; this.ordered(); this.note = '';
    } catch (error) {
      if (this.valid(id)) {
        const reason = (error as Error).message;
        this.note = reason === 'stream-host' ? '这台电脑的系统暂不支持应用串流' :
          reason === 'stream-components' ? '电脑缺少串流组件，请检查网关安装' :
          reason === 'stream-version' ? '串流版本不兼容，请更新电脑网关和平板应用' : '清单未核实，请刷新后查看';
        this.apps = []; this.shownApps = [];
      }
    }
    finally { if (this.valid(id)) { this.busy = false; } }
  }
  private async open(app: StreamApp, windowId: string = ''): Promise<void> {
    if (!this.reader || this.editingApp || !app.available || this.confirming || this.busy || this.playing || !this.visible()) { return; }
    this.stop('', true); this.focusViewing(true);
    const select = (): void => {
      this.busy = true; this.selected = app; this.note = '正在核对应用与设备';
    };
    try { this.getUIContext().animateTo(Motion.timing(Motion.cover), select); } catch { select(); }
    const id = this.epoch;
    try {
      const link = await this.reader.windowLink(() => this.valid(id));
      if (!this.valid(id)) { return; }
      this.link = link;
      const style = this.styles.get(app.app);
      this.preference = style?.quality || 0; this.sensitivity = style?.sensitivity || 2; this.mode = style?.fit || 0;
      const ready = await link.choose(app,windowId,this.preference === 2);
      if (!this.valid(id)) { link.stop(); return; }
      this.busy = false;
      if (!ready) {
        this.focusViewing(false); this.windows = link.windows;
        this.note = this.windows.length ? '选择一个窗口，仅共享所选窗口' : '已取消';
        return;
      }
      this.pointerSupported = link.pointerSupported; this.resizeSupported = link.resizeSupported;
      this.askMouse = this.pointerSupported && style?.askMouse === true;
      this.windowMode = this.resizeSupported ? style?.windowMode || 0 : 0;
      this.pendingStart = this.askMouse || this.windowMode > 0;
      this.canRestore = !!link.restoreSize;
      this.displaySize = '';
      this.pixelWidth = this.getUIContext().px2vp(link.width); this.firstAt = this.now(); this.note = '等待首帧'; this.last = this.now(); this.next = this.last + 900; this.playing = true; this.bars(false);
      this.timer = setInterval(() => { if (id === this.epoch) { this.tick(); } }, 150);
    } catch {
      if (!this.valid(id)) { return; }
      let reason = '';
      try { reason = await this.link?.status() || ''; } catch {}
      if (this.valid(id)) { this.stop(reason ||
        '未能确认观看状态，已请求停止。请检查电脑、设备授权和硬解能力。'); }
    }
  }
  private surfaceClosed(id: number): void {
    if (id === this.epoch && this.playing) { this.stop('显示表面已关闭'); }
  }
  private start(id: number): void {
    if (!this.playing || !this.valid(id)) { return; }
    try {
      if (this.link?.play(this.surface.getXComponentSurfaceId())) { this.next = this.now()+850; return; }
    } catch {}
    this.stop('未能打开硬件解码器');
  }
  private previousAge: number = -1;
  private tick(): void {
    if (!this.active) { return; }
    if (!this.visible() || (this.link && !this.link.current())) { this.dismiss(); return; }
    if (!this.playing || !this.link) { return; }
    const now = this.now();
    if (now-this.last > 3200) { this.stop('观看授权已到期'); return; }
    if (!this.link.healthy()) { this.stop('画面已中断，请重新选择应用'); return; }
    if (this.mouse && !this.link.controlling()) {
      this.releaseMouse('鼠标授权已结束'); this.showControls(true);
    }
    this.updateShape(this.link.geometry());
    // Geometry is published only after a successful Surface submission.
    // Do not wait a full renewal interval to reveal the first image.
    if (!this.frame && this.shape && !this.appliedPreference) { this.next = Math.min(this.next, now); }
    if (now < this.next || this.renewing) { return; }
    const stats = this.link.stats();
    if (stats.length !== 15 && stats.length !== 19) { this.stop('画面已中断，请重新选择应用'); return; }
    if (!this.frame && stats[2] > 0) {
      this.rememberStyle(true);
      if (!this.appliedPreference && this.preference > 0) {
        this.appliedPreference = true;
        const current = this.epoch;
        this.changingQuality = true;
        this.link.prefer(this.preference === 1 ? 'clarity' : 'motion').catch(() => {
          if (this.valid(current)) { this.feedback = '网关未确认画质偏好'; }
        }).finally(() => { if (this.valid(current)) { this.changingQuality = false; } });
      }
    }
    this.frame = stats[2] > 0;
    if (!this.frame && now - this.firstAt > 7500) { this.stop('未收到可显示的首帧，请检查电脑采集和编码条件'); return; }
    let heat: number = -1;
    try { heat = thermal.getLevel(); } catch {}
    if (heat >= thermal.ThermalLevel.WARNING) { this.stop('设备过热，已停止观看'); return; }
    const rate = (count: number): number => Math.round(count * 1000 / Math.max(1, now-this.priorAt));
    const arrivals = stats[0]-this.priorArrival, submissions = stats[2]-this.priorCount;
    const age = stats.length === 19 && arrivals >= 20 ? stats[17] : -1;
    if (this.priorAt && age >= 40000 && (stats[15] >= 6000 ||
        (this.previousAge >= 0 && age - this.previousAge >= 12000) || age >= 70000)) { stats[6] = 1; }
    this.previousAge = age;
    // Compare actual access units, so an unchanged document never counts as frame loss.
    if ((this.priorAt && arrivals > 0 && stats[10] > 80000) ||
        (this.priorAt && arrivals >= 20 && stats[12] > 12000 && stats[11] > 65000) ||
        heat >= thermal.ThermalLevel.HOT || (this.priorAt && arrivals >= 20 && submissions < arrivals * 0.95 &&
        (stats[3] > this.priorDrops || stats[4] >= 2))) { stats[6] = 1; }
    const ms = (value: number): string => value < 0 ? '—' : (value/1000).toFixed(1) + ' ms';
    const metrics = !this.details ? '' : (heat >= thermal.ThermalLevel.HOT ? ' · 温控降载' : '') + (this.priorAt ?
      ' · 接收 ' + rate(arrivals) + ' 帧/秒 · 解码 ' + rate(stats[1]-this.priorDecoded) + ' 帧/秒 · 提交 ' + rate(submissions) +
      ' 帧/秒 · 视频 ' + ((stats[9]-this.priorBytes)*0.008/Math.max(1,now-this.priorAt)).toFixed(1) +
      ' Mbps · 到达偏移 ' + Math.round(stats[8]/1000) + ' ms · 解码耗时 ' + Math.round(stats[5]/1000) + ' ms · 队列 ' + stats[4] + ' · 累计丢弃 ' + stats[3] +
      ' · 最老在解帧 ' + Math.round(stats[10]/1000) + ' ms · 输出最大相对帧龄 ' + Math.round(stats[11]/1000) +
      ' ms · 输入槽最长等待 ' + Math.round(stats[12]/1000) + ' ms · 过期或被替代 ' + stats[13] +
      ' · 关键帧恢复 ' + stats[14] + (stats.length === 19 ? ' · 输入槽等待 P95 ' + ms(stats[15]) +
      ' · 解码 P95 ' + ms(stats[16]) + ' · 相对帧龄 P95 ' + ms(stats[17]) +
      ' · 最近提交源帧号 ' + stats[18] : '') : '');
    this.priorAt = now; this.priorCount = stats[2]; this.priorArrival = stats[0]; this.priorBytes = stats[9];
    this.priorDecoded = stats[1]; this.priorDrops = stats[3];
    if (this.frame) { this.note = ''; }
    this.renewing = true; this.next = now+1000;
    const id = this.epoch;
    this.link.renew(stats).then((quality: string) => {
      if (this.valid(id)) { this.last = now;
        if (this.mouse && !this.link!.controlling()) {
          this.releaseMouse('鼠标授权已结束'); this.showControls(true);
        }
        this.pixelWidth = this.getUIContext().px2vp(this.link!.width); this.fitVideo();
        this.solid = heat >= thermal.ThermalLevel.HOT || !!stats[6];
        this.displaySize = this.link!.width + ' × ' + Math.round(this.link!.width * 9/16);
        if (this.details && metrics) {
          this.reportMetrics(quality, this.link!.inputSummary(),
            '屏幕 ' + this.link!.refresh + ' Hz · 实际呈现 暂无数据' + metrics,
            '续租往返 ' + Math.round(this.now()-now) + ' ms · 直连或中继 暂无数据');
        }
        this.renewing = false;
        if (this.pendingStart && this.frame) { this.applyStart(); }
      }
    }).catch(() => { if (this.valid(id)) { this.stop('连接已中断，观看已停止'); } });
  }
  private async freezeFrame(): Promise<void> {
    const link = this.link, id = this.epoch;
    if (this.loadingFrame || this.confirming || !this.controls || !this.playing ||
        !this.frame || !link || !link.draftGateway || !this.valid(id) || !link.current() || !link.healthy()) { return; }
    const gateway = link.draftGateway, surfaceId = this.surface.getXComponentSurfaceId();
    const current = (): boolean => this.valid(id) && this.playing && this.link === link &&
      link.current() && link.healthy() && link.draftGateway === gateway &&
      this.surface.getXComponentSurfaceId() === surfaceId;
    this.loadingFrame = true;
    this.feedback = '正在读取当前画面…';
    let map: image.PixelMap | null = null;
    let packer: image.ImagePacker | null = null;
    try {
      map = await image.createPixelMapFromSurface(surfaceId);
      if (!current()) { return; }
      const size = map.getImageInfoSync().size;
      if (size.width < 1 || size.height < 1 || size.width * size.height > 4000000 ||
          Math.max(size.width, size.height) > 4096) { throw new Error('size'); }
      // Finish copying while the decoder surface is alive. Never hand a surface
      // buffer to a different component or use @State object identity as ownership.
      packer = image.createImagePacker();
      const png = await packer.packToData(map, { format: 'image/png', quality: 100, bufferSize: 20971520 });
      if (!current()) { return; }
      if (!png.byteLength || png.byteLength > 20971520) { throw new Error('size'); }
      this.stop('', true);
      this.pictureGateway = gateway;
      this.picture = png; this.annotating = true;
    } catch {
      if (this.valid(id)) {
        this.feedback = map ? '无法复制视频帧，请稍后重新截帧' : '无法读取当前视频帧，请检查画面是否受保护';
      }
    } finally {
      packer?.release().catch(() => {});
      map?.release().catch(() => {});
      if (this.epoch === id) { this.loadingFrame = false; }
    }
  }
  @Builder
  private icon(app: StreamApp, size: number) {
    if (app.icon) {
      Image(app.icon).width(size).height(size).objectFit(ImageFit.Contain).accessibilityLevel('no')
    } else {
      SymbolGlyph($r('sys.symbol.square_grid_2x2')).fontSize(size*0.72).width(size).height(size)
        .fontColor([$r('app.color.subtle')]).accessibilityLevel('no')
    }
  }
  @Builder
  private tile(app: StreamApp) {
    Button({ type: ButtonType.Normal }) {
      Column({ space: PageMetrics.pair }) {
        Column() { this.icon(app, 64) }
          .geometryTransition(reducedMotion() ? '' : 'launcher-' + app.app)
        Text(app.name).fontSize(TypeScale.body).lineHeight(TypeScale.bodyLine).fontColor($r('app.color.ink')).fontWeight(TypeScale.bodyWeight)
          .textAlign(TextAlign.Center).wordBreak(WordBreak.BREAK_WORD)
        Text(!app.available ? (app.reason || '请核对安装') : this.styles.get(app.app)?.pinned ? '已置顶' :
          this.recentApp === app.app ? '最近使用' : '可观看').fontSize(TypeScale.caption)
          .fontColor(app.available ? $r('app.color.subtle') : $r('app.color.danger')).textAlign(TextAlign.Center)
      }.width('100%').padding({ top: PageMetrics.inset, bottom: PageMetrics.group, left: PageMetrics.pair, right: PageMetrics.pair })
    }.width('100%').padding(0).borderRadius(PageMetrics.bubble).backgroundColor($r('app.color.navigation'))
      .enabled(!this.busy && !this.confirming).accessibilityText(app.name + (app.available ? '，观看' : '，不可用') + '，长按管理')
      .onClick(() => { if (app.available) { this.open(app); } else { this.manage(app); } })
      .gesture(LongPressGesture({ repeat: false }).onAction(() => this.manage(app)))
  }
  @Builder
  private catalog() {
    if (this.busy && this.selected) {
      Column({ space: PageMetrics.group }) {
        Column() { this.icon(this.selected, 76) }
          .geometryTransition(reducedMotion() ? '' : 'launcher-' + this.selected.app)
        Text(this.selected.name).fontSize(TypeScale.title).lineHeight(TypeScale.titleLine).fontColor($r('app.color.ink'))
        this.hint(this.note)
        ActionButton({ label: '取消连接', secondary: true, action: () => this.stop() })
      }.layoutWeight(1).width('100%').justifyContent(FlexAlign.Center).transition(Motion.enter(Motion.page, 0, 8))
    } else if (this.windows.length) {
      Scroll() {
        Column({ space: PageMetrics.control }) {
          ForEach(this.windows, (win: WindowChoice) => {
            ActionButton({ label: win.title || '无标题窗口', secondary: true, available: !this.busy,
              action: () => { if (this.selected) { this.open(this.selected,win.window); } } })
          })
          ActionButton({ label: '返回清单', quiet: true, action: () => this.stop() })
        }.width('100%')
      }.layoutWeight(1).align(Alignment.Top).transition(Motion.enter(Motion.page, 12))
    } else {
      if (this.apps.length >= 6 || this.query) {
        TextInput({ text: this.query, placeholder: '搜索应用' }).height(PageMetrics.touch).borderRadius(PageMetrics.corner)
          .backgroundColor($r('app.color.panel')).onChange(value => { this.query = value; this.ordered(); this.catalogOffset = 0; })
      }
      Scroll(this.catalogScroll || undefined) {
        Column({ space: PageMetrics.group }) {
          if (this.busy && !this.apps.length) { this.hint('正在核对清单…') }
          else if (!this.apps.length && !this.note) { this.hint('暂无可用应用，请让电脑上的 Agent 添加应用') }
          else if (!this.shownApps.length && this.query) { this.hint('没有匹配的应用') }
          else if (this.apps.length) {
            GridRow({ columns: { xs: 2, sm: 3, md: 4, lg: 5 }, gutter: PageMetrics.control }) {
              ForEach(this.shownApps, (app: StreamApp) => {
                GridCol() {
                  Column({ space: PageMetrics.small }) {
                    this.tile(app)
                    ActionButton({ label: '串流设置', quiet: true, available: !this.busy && !this.confirming,
                      action: () => this.editOptions(app) })
                  }.width('100%')
                }
              }, (app: StreamApp) => JSON.stringify([app.app,app.pin,app.available,app.name,app.reason,app.icon,!!this.styles.get(app.app)?.pinned,this.recentApp === app.app]))
            }.width('100%')
            this.hint('点按应用进入串流，长按可置顶或移除。观看时轻点画面打开本次控制，系统返回断开。')
          }
        }.width('100%').padding({ top: PageMetrics.control })
      }.layoutWeight(1).width('100%').align(Alignment.Top)
        .onDidScroll(() => { this.catalogOffset = this.catalogScroll?.currentOffset().yOffset || 0; })
        .onAppear(() => { if (this.catalogOffset > 0) { this.catalogScroll?.scrollTo({ xOffset: 0, yOffset: this.catalogOffset }); } })
      ActionButton({ label: '刷新清单', symbol: $r('sys.symbol.arrow_clockwise'), quiet: true,
        available: !this.busy && !this.confirming, action: () => this.list() })
    }
  }
  @Builder
  private section(name: string) {
    Button({ type: ButtonType.Normal }) {
      Row({ space: PageMetrics.pair }) {
        Text(name).fontSize(TypeScale.body).lineHeight(TypeScale.bodyLine).fontColor($r('app.color.ink')).fontWeight(TypeScale.bodyWeight).layoutWeight(1)
        SymbolGlyph($r('sys.symbol.chevron_down')).fontSize(TypeScale.inlineIcon).fontColor([$r('app.color.subtle')])
          .rotate({ angle: this.group === name ? 180 : 0 }).animation(Motion.timing(Motion.selection))
      }.width('100%')
    }.width('100%').constraintSize({ minHeight: PageMetrics.touch }).padding(PageMetrics.control)
      .borderRadius(PageMetrics.corner).backgroundColor(this.group === name ? $r('app.color.selection') : Color.Transparent)
      .accessibilityText(name + (this.group === name ? '，已展开' : '，已折叠'))
      .onClick(() => { this.getUIContext().animateTo(Motion.timing(Motion.reveal), () => { this.group = this.group === name ? '' : name; }); })
  }
  @Builder
  private hint(value: string) {
    Text(value).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).width('100%')
      .fontColor($r('app.color.subtle')).wordBreak(WordBreak.BREAK_WORD).padding(PageMetrics.pair)
  }
  @Builder
  private performanceRows() {
    Column() {
      ForEach(this.metricNames, (name: string, index: number) => {
        if (name.startsWith('#')) {
          Text(name.slice(1)).fontSize(TypeScale.body).lineHeight(TypeScale.bodyLine)
            .fontWeight(TypeScale.bodyWeight).fontColor($r('app.color.ink')).width('100%')
            .margin({ top: PageMetrics.control, bottom: PageMetrics.small })
        } else {
          Row({ space: PageMetrics.control }) {
            Text(name).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine)
              .fontColor($r('app.color.subtle')).layoutWeight(1)
            Text(this.metricValues[index]).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine)
              .fontColor($r('app.color.ink')).fontFeature('tnum').textAlign(TextAlign.End)
              .constraintSize({ maxWidth: '52%' }).wordBreak(WordBreak.BREAK_WORD)
          }.width('100%').padding({ top: PageMetrics.small, bottom: PageMetrics.small })
            .borderWidth({ bottom: 0.5 }).borderColor($r('app.color.separator'))
        }
      }, (name: string, index: number) => index + '/' + name)
    }.width('100%').padding({ left: PageMetrics.pair, right: PageMetrics.pair })
  }
  @Builder
  private tools() {
    if (this.feedback) { this.hint(this.feedback) }
    if (this.details) {
      ActionButton({ label: '返回控制', quiet: true, action: () => { this.details = false; } })
      if (this.metricNames.length) {
        this.performanceRows()
      } else {
        this.hint('正在收集性能数据')
      }
      this.hint('提交表示交给显示表面。静止时可能没有新帧，往返时间不代表画面延迟。')
    } else {
      this.section('交互控制')
      if (this.group === '交互控制') {
        Column({ space: PageMetrics.small }) {
          if (this.pointerSupported) {
            ActionButton({ label: this.mouse ? '关闭电脑鼠标' : '开启电脑鼠标', secondary: true,
              available: this.frame && !this.resizing && !this.confirming && !this.loadingFrame, action: () => {
                if (this.mouse) { this.releaseMouse('电脑鼠标已关闭'); } else { this.authorize('mouse'); }
              } })
            this.hint('会聚焦窗口并移动系统鼠标，可能点到其他窗口。单指移动，轻点左键，长按右键，按住再滑动拖拽，双指滚动。双指轻点打开本次控制。')
            if (this.mouse) {
              ActionButton({ label: '窗口与光标居中', secondary: true, action: () => this.enqueue('center') })
              ActionButton({ label: '灵敏度 · ' + ['低','标准','高'][this.sensitivity-1], quiet: true,
                action: () => { this.sensitivity = this.sensitivity % 3 + 1; this.rememberStyle(); } })
            }
          }
          this.hint('当前电脑未提供键盘和直接触控授权。')
        }.width('100%').transition(Motion.enter(Motion.reveal, 0, -5))
      }
      this.section('窗口')
      if (this.group === '窗口') {
        Column({ space: PageMetrics.small }) {
          if (this.resizeSupported) {
            ActionButton({ label: '适配平板', secondary: true, available: this.frame && !this.resizing && !this.confirming && !this.loadingFrame,
              action: () => this.authorize('fit') })
            ActionButton({ label: this.trackingSize ? '停止持续适配' : '本次观看持续适配', secondary: true,
              available: this.frame && !this.resizing && !this.confirming && !this.loadingFrame,
              action: () => { if (this.trackingSize) { this.stopTracking(); this.feedback = '已停止持续适配'; }
                else { this.authorize('follow'); } } })
            ActionButton({ label: '恢复尺寸' + (this.canRestore ? ' ' + (this.link?.restoreSize || '') : ''), secondary: true,
              available: this.frame && !this.resizing && this.canRestore && !this.confirming && !this.loadingFrame, action: () => this.authorize('restore') })
          }
          ActionButton({ label: '画面 · ' + ['适配','铺满','实际比例'][this.mode], quiet: true,
            action: () => { this.mode = (this.mode+1)%3; this.fitVideo(); this.rememberStyle(); } })
          this.hint('平板旋转时先调整本地画面。仅开启持续适配后，电脑窗口才会跟随变化。')
        }.width('100%').transition(Motion.enter(Motion.reveal, 0, -5))
      }
      this.section('画面')
      if (this.group === '画面') {
        Column({ space: PageMetrics.small }) {
          ActionButton({ label: '画质 · ' + ['自动','清晰优先','流畅优先'][this.preference], secondary: true,
            available: this.frame && !this.changingQuality, action: () => this.changeQuality() })
          ActionButton({ label: '截帧标注', available: this.frame && !this.resizing && !this.loadingFrame && !this.confirming && !!this.link?.draftGateway,
            action: () => this.freezeFrame() })
          ActionButton({ label: '性能信息', quiet: true, action: () => { this.metricNames = []; this.metricValues = []; this.details = true; } })
        }.width('100%').transition(Motion.enter(Motion.reveal, 0, -5))
      }
    }
  }
  // Read reactive state from each button. A builder argument captures the
  // initial selection and leaves reused ForEach children showing stale colors.
  private optionIndex(field: string): number {
    if (field === 'askMouse') { return this.askMouse ? 1 : 0; }
    if (field === 'sensitivity') { return this.sensitivity - 1; }
    if (field === 'window') { return this.windowMode; }
    if (field === 'quality') { return this.preference; }
    if (field === 'fit') { return this.mode; }
    return -1;
  }
  @Builder
  private choices(title: string, field: string, labels: string[]) {
    Column({ space: PageMetrics.pair }) {
      Text(title).fontSize(TypeScale.conversationTitle).lineHeight(TypeScale.headerLine).fontWeight(TypeScale.bodyWeight)
        .fontColor($r('app.color.ink')).width('100%')
      Row({ space: PageMetrics.small }) {
        ForEach(labels, (label: string, index: number) => {
          Button({ type: ButtonType.Normal }) {
            Text(label).fontSize(TypeScale.body).lineHeight(TypeScale.bodyLine).fontWeight(TypeScale.bodyWeight).textAlign(TextAlign.Center)
              .fontColor(this.optionIndex(field) === index ? $r('app.color.on_accent') : $r('app.color.ink')).wordBreak(WordBreak.BREAK_ALL)
          }.layoutWeight(1).constraintSize({ minHeight: PageMetrics.touch }).padding(PageMetrics.pair)
            .borderRadius(PageMetrics.corner)
            .backgroundColor(this.optionIndex(field) === index ? $r('app.color.accent') : Color.Transparent)
            .animation(Motion.timing(Motion.selection)).accessibilityText(label)
            .accessibilitySelected(this.optionIndex(field) === index)
            .onClick(() => this.setOption(field, index))
        }, (label: string) => field + label)
      }.width('100%').padding(PageMetrics.small).backgroundColor($r('app.color.navigation')).borderRadius(PageMetrics.bubble)
    }.width('100%')
  }
  @Builder
  private options(app: StreamApp) {
    Column({ space: PageMetrics.group }) {
      PageHeading({ title: '串流设置', dismissLabel: '返回', dismiss: () => this.closeOptions() })
      Scroll() {
        Column({ space: PageMetrics.inset }) {
          Row({ space: PageMetrics.control }) {
            this.icon(app, 52)
            Column({ space: PageMetrics.small }) {
              Text(app.name).fontSize(TypeScale.section).lineHeight(TypeScale.sectionLine).fontWeight(TypeScale.bodyWeight).fontColor($r('app.color.ink'))
              Text('仅对这台电脑上的该应用生效').fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.subtle'))
            }.layoutWeight(1).alignItems(HorizontalAlign.Start)
          }.width('100%')
          Divider().color($r('app.color.separator'))
          if (this.pointerSupported) {
            this.choices('电脑鼠标', 'askMouse', ['关闭','开始时开启'])
            if (this.askMouse) {
              this.hint('会聚焦所选窗口并控制系统鼠标，可能点击到其他窗口。双指轻点打开控制面板。')
            }
            this.choices('鼠标灵敏度', 'sensitivity', ['低','标准','高'])
          }
          if (this.resizeSupported) {
            this.choices('电脑窗口', 'window', ['不调整','适配一次','持续适配','恢复原尺寸'])
            if (this.windowMode === 2) { this.hint('本次观看中，平板旋转或分屏后，电脑窗口会跟随调整。') }
            if (this.windowMode === 3) { this.hint('仅恢复同一窗口首次适配前的尺寸。没有记录时保持现状。') }
          }
          this.choices('画质', 'quality', ['自动','清晰优先','流畅优先'])
          this.choices('画面比例', 'fit', ['适配','铺满','实际比例'])
          if (this.feedback) { this.hint(this.feedback) }
          this.hint('返回清单点应用开始。调窗和鼠标分别确认，取消后跳过剩余操作。画面比例仅影响平板显示。')
          this.hint('观看时轻点画面可截帧标注或查看性能，鼠标开启后用双指轻点。系统返回断开。')
        }.width('100%').constraintSize({ maxWidth: PageMetrics.form }).padding({ bottom: PageMetrics.inset })
      }.layoutWeight(1).width('100%').align(Alignment.Top)
    }.width('100%').height('100%').padding(PageMetrics.group).transition(Motion.enter(Motion.page, 12))
  }
  @Builder
  private liveControls() {
    Stack() {
      Column().width('100%').height('100%').backgroundColor($r('app.color.video_scrim'))
        .accessibilityText('继续观看').onClick(() => { if (!this.confirming) { this.showControls(false); } })
      Column({ space: PageMetrics.pair }) {
        Row({ space: PageMetrics.pair }) {
          Column({ space: PageMetrics.small }) {
            Text(this.selected?.name || '本次控制').fontSize(TypeScale.conversationTitle).lineHeight(TypeScale.headerLine).fontWeight(TypeScale.bodyWeight)
              .fontColor($r('app.color.ink')).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
            Text(this.frame ? '已连接  ' + this.displaySize : '等待首帧').fontSize(TypeScale.caption).lineHeight(TypeScale.captionLine).fontColor($r('app.color.subtle'))
          }.layoutWeight(1).alignItems(HorizontalAlign.Start)
          ActionButton({ label: '继续观看', quiet: true, focusKey: 'stream-close', action: () => this.showControls(false) })
        }.width('100%')
        Divider().color($r('app.color.separator'))
        Scroll() {
          Column({ space: PageMetrics.pair }) { this.tools() }.width('100%')
        }.layoutWeight(1).width('100%').align(Alignment.Top)
        Divider().color($r('app.color.separator'))
        ActionButton({ label: '断开串流', danger: true, action: () => this.exitPlayer() })
      }.width('92%').height('88%').constraintSize({ maxWidth: PageMetrics.form, maxHeight: 680 })
        .padding(PageMetrics.group).borderRadius(PageMetrics.bubble)
        .backgroundColor(this.solid ? $r('app.color.paper') : $r('app.color.overlay_surface'))
        .enabled(!this.confirming).hitTestBehavior(HitTestMode.Default)
    }.width('100%').height('100%')
  }
  @Builder
  private player(id: number) {
    Stack({ alignContent: Alignment.Center }) {
      XComponent({ id: 'windowView', type: XComponentType.SURFACE, controller: this.surface })
        .width(this.videoWidth).height(this.videoHeight)
        .scale({ x: this.zoom, y: this.zoom }).hitTestBehavior(HitTestMode.None)
        .onLoad(() => this.start(id)).onDestroy(() => this.surfaceClosed(id))
      if (!this.frame) {
        Column({ space: PageMetrics.group }) {
          if (this.selected) { this.icon(this.selected, 76) }
          Text(this.selected?.name || '').fontSize(TypeScale.title).lineHeight(TypeScale.titleLine).fontColor(Color.White)
          Text(this.note || '等待首帧').fontSize(TypeScale.body).lineHeight(TypeScale.bodyLine).fontColor(Color.White)
        }.width('100%').height('100%').justifyContent(FlexAlign.Center).backgroundColor(Color.Black)
          .transition(Motion.enter(Motion.selection)).hitTestBehavior(HitTestMode.None)
      }
      Column().width('100%').height('100%').backgroundColor(Color.Transparent).id('stream-surface').focusable(true)
        .accessibilityText(this.mouse ? '电脑触控板，双指轻点打开本次控制' : '轻点打开本次控制')
        .accessibilityLevel(this.controls ? 'no' : 'yes')
        .onTouch((event: TouchEvent) => this.pad(event))
        .onClick((event: ClickEvent) => { this.surfaceClick(event.source); })
        .parallelGesture(TapGesture({ count: 1, fingers: 2 }).onAction(() => {
          if (this.mouse && !this.confirming && !this.controls && !this.resizing) { this.showControls(true); }
        }))
      if (this.controls) { this.liveControls() }
    }.width('100%').height('100%').backgroundColor(Color.Black).clip(true)
      .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM, SafeAreaEdge.START, SafeAreaEdge.END])
      .onAreaChange((_, area) => {
        this.intercept(); this.viewWidth = Number(area.width); this.viewHeight = Number(area.height); this.fitVideo(); this.scheduleSize();
      })
  }
  build() {
    Stack() {
      if (!this.playing) { WindowBackdrop() }
      if (this.annotating && this.picture) {
        SketchBoard({ initial: this.picture, back: cb => { this.leave = cb; }, close: () => this.clear(),
          finish: png => { if (this.active && this.visible()) { this.capture(png, this.pictureGateway); this.dismiss(); } } })
      } else if (this.playing) {
        this.player(this.epoch)
      } else if (this.editingApp) {
        this.options(this.editingApp)
      } else {
        Column({ space: PageMetrics.pair }) {
          PageHeading({ title: '应用串流', dismiss: () => this.dismiss() })
          if (this.note && !this.busy) { this.hint(this.note) }
          this.catalog()
        }.width('100%').height('100%').padding(PageMetrics.group)
      }
    }.width('100%').height('100%').backgroundColor(this.playing ? Color.Black : $r('app.color.paper'))
  }
}
