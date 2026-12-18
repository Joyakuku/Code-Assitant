import { Motion } from './Motion';
import { common } from '@kit.AbilityKit';
import { image } from '@kit.ImageKit';
import { reducedMotion } from './MessageArrival';
import { AnimatorResult, LengthMetrics, LengthMetricsUnit } from '@kit.ArkUI';
import { PageMetrics, TypeScale } from './TypeScale';
import { Sketch, Stroke } from '../services/Sketch';
import { SelectedAttachment } from '../services/SelectedAttachment';
import { ActionButton } from './ActionButton';

@Component
export struct SketchBoard {
  initial: ArrayBuffer | null = null;
  resume: Sketch | null = null;
  remember: ((doc: Sketch) => void) | null = null;
  @State restoreFailed: boolean = false;
  picture: image.PixelMap | null = null;
  finish: (png: ArrayBuffer) => void = () => {};
  attach: ((png: ArrayBuffer) => Promise<boolean>) | null = null;
  close: () => void = () => {};
  back: (handler: () => void) => void = () => {};
  private doc: Sketch = new Sketch();
  private ctx: CanvasRenderingContext2D = new CanvasRenderingContext2D(new RenderingContextSettings(true));
  private base: image.PixelMap | null = null;
  @State baseVersion: number = 0;
  private active: boolean = false;
  private canvasReady: boolean = false;
  private ownedBase: image.PixelMap | null = null;
  private multi: boolean = false;
  private pinchInk: image.PixelMap | null = null;
  private releaseInk(): void {
    this.pinchInk?.release(); this.pinchInk = null;
  }
  private cacheInk(): void {
    const d = this.doc;
    this.releaseInk();
    if (!d.strokes.length) { return; }
    try {
      // Cache only ink for the duration of a pinch. Repaint from vectors on
      // release so the exported picture and zoomed strokes retain precision.
      const layer = new OffscreenCanvasRenderingContext2D(d.width,d.height,new RenderingContextSettings(true),LengthMetricsUnit.PX);
      for (const line of d.strokes) { this.line(layer,line,false); }
      this.pinchInk = layer.getPixelMap(0,0,d.width,d.height);
    } catch { this.releaseInk(); }
  }
  private pen: boolean = false;
  private lastPen: number = 0;
  private cx: number = 0;
  private cy: number = 0;
  private distance: number = 0;
  @State busy: boolean = false;
  @State count: number = 0;
  @State redo: number = 0;
  @State color: string = '#152437';
  @State widthPx: number = 6;
  @State note: string = '';
  private colors: string[] = ['#152437', '#1366D6', '#C72938', '#008455', '#FFAF00', '#FFFFFF'];
  private sizes: number[] = [2, 6, 12, 22, 36];
  private lastColor: string = '#152437';
  aboutToAppear(): void {
    this.active = true; this.back(() => this.cancel());
    if (this.resume) {
      this.doc = this.resume;
      this.doc.pending = null;
      if (this.doc.underlay) { this.load(this.doc.underlay, true); }
    } else if (this.initial) { this.load(this.initial, false, true); }
    else if (this.picture) {
      this.openPicture(this.picture);
    }
  }
  private openPicture(picture: image.PixelMap): void {
    try { this.setBase(picture, null, false, false); this.note = ''; }
    catch { this.restoreFailed = true; this.note = '无法打开这张底图，请重新读取或更换底图'; }
  }
  private retryBase(): void {
    if (this.busy || !this.active) { return; }
    if (this.doc.underlay) { this.load(this.doc.underlay, true); }
    else if (this.initial) { this.load(this.initial, false, true); }
    else if (this.picture) { this.openPicture(this.picture); }
  }
  aboutToDisappear(): void {
    this.active = false; this.stopFit(); this.doc.pending = null; this.releaseInk();
    this.canvasReady = false;
    this.base = null; this.ownedBase?.release(); this.ownedBase = null;
  }
  private async confirm(title: string, label: string): Promise<boolean> {
    try {
      const result = await this.getUIContext().getPromptAction().showDialog({ title: title,
        buttons: [{ text: '返回', color: $r('app.color.accent') }, { text: label, color: $r('app.color.danger') }] });
      return this.active && result.index === 1;
    } catch { return false; }
  }
  private async cancel(): Promise<void> {
    if (!this.busy && ((!this.count && !this.base) || await this.confirm('放弃本次标注？', '放弃'))) { this.close(); }
  }
  private setBase(map: image.PixelMap, data: ArrayBuffer | null = null, restoring: boolean = false, owned: boolean = true): void {
    const size = map.getImageInfoSync().size;
    if (size.width < 1 || size.height < 1 || size.width * size.height > 4000000 ||
        Math.max(size.width, size.height) > 4096) { throw new Error('size'); }
    if (restoring && (this.doc.width !== size.width || this.doc.height !== size.height)) { throw new Error('size'); }
    const previous = this.ownedBase;
    this.ownedBase = owned ? map : null;
    this.base = map; this.baseVersion++;
    previous?.release();
    if (!restoring) {
      this.doc = new Sketch();
      this.doc.width = size.width; this.doc.height = size.height;
      if (this.remember) { this.doc.underlay = data; this.remember(this.doc); }
    }
    this.restoreFailed = false; this.fit();
  }
  private async load(data: ArrayBuffer, restoring: boolean = false, initial: boolean = false): Promise<void> {
    this.busy = true;
    let src: image.ImageSource | null = null;
    try {
      src = image.createImageSource(data);
      if (!src) { throw new Error('source'); }
      const info = await src.getImageInfo();
      const w = info.size.width, h = info.size.height;
      if (w * h > 64000000 || Math.max(w,h) > 32768) { throw new Error('size'); }
      const ratio = Math.min(1, Math.sqrt(4000000 / (w*h)), 4096 / Math.max(w,h));
      if (!restoring && ratio < 1 && !await this.confirm('图片较大，缩小到 400 万像素以内再标注？', '缩小')) { return; }
      let orientation = '1';
      try { orientation = await src.getImageProperty(image.PropertyKey.ORIENTATION); } catch {}
      const map = await src.createPixelMap({ editable: true, desiredPixelFormat: image.PixelMapFormat.RGBA_8888, desiredSize: {
        width: Math.max(1, Math.floor(w * ratio)), height: Math.max(1, Math.floor(h * ratio)) } });
      try {
        const labels = ['Top-left','Top-right','Bottom-right','Bottom-left','Left-top','Right-top','Right-bottom','Left-bottom'];
        const code = labels.indexOf(orientation) + 1 || Number(orientation);
        if ([2,4,5,7].includes(code)) { await map.flip(true,false); }
        if ([3,4].includes(code)) { await map.rotate(180); }
        if ([6,7].includes(code)) { await map.rotate(90); }
        if ([5,8].includes(code)) { await map.rotate(270); }
        if (this.active) { this.setBase(map, data, restoring); this.note = ''; }
      } finally { if (map !== this.ownedBase) { map.release(); } }
    } catch {
      if (!this.active) { return; }
      if (restoring || initial) { this.restoreFailed = true; }
      this.note = restoring || initial ? '未能打开底图，请重新读取或更换底图' : '图片无法解码或尺寸过大，请换一张底图';
    }
    finally { src?.release(); this.busy = false; }
  }
  private async pick(): Promise<void> {
    if ((this.base || this.count || this.restoreFailed) && !await this.confirm('更换底图会清除现有笔迹', '继续')) { return; }
    this.busy = true;
    try {
      const file = await SelectedAttachment.pick(getContext(this) as common.UIAbilityContext, 20971520, () => this.active, () => {});
      if (file?.data) { await this.load(file.data); }
      else if (file) { this.note = '请选择 20 MB 以内的图片'; }
    } catch { this.note = '无法读取底图'; }
    finally { this.busy = false; }
  }
  private fitting: AnimatorResult | null = null;
  private stopFit(): void {
    const old = this.fitting;
    if (!old) { return; }
    this.fitting = null; old.cancel(); this.releaseInk();
  }
  private fit(animated: boolean = false): void {
    if (!this.active || !this.canvasReady || !(this.ctx.width > 0 && this.ctx.height > 0)) { return; }
    this.stopFit(); this.releaseInk(); this.multi = false;
    const d = this.doc, x = d.left, y = d.top, scale = d.scale;
    d.fit(this.ctx.width, this.ctx.height);
    const dx = d.left-x, dy = d.top-y, ds = d.scale-scale;
    if (!animated || reducedMotion() || Math.abs(dx)+Math.abs(dy)+Math.abs(ds)*d.width < 1) { this.paint(); return; }
    this.cacheInk();
    if (d.strokes.length && !this.pinchInk) { this.paint(); return; }
    try {
      const anim = this.getUIContext().createAnimator({ duration: Motion.page, easing: Motion.glide,
        delay: 0, fill: 'forwards', direction: 'normal', iterations: 1, begin: 0, end: 1 });
      this.fitting = anim;
      anim.onFrame = (t: number) => {
        if (this.fitting !== anim) { return; }
        d.left = x+dx*t; d.top = y+dy*t; d.scale = scale+ds*t; this.paint();
      };
      anim.onFinish = () => { if (this.fitting === anim) { this.fitting = null; this.fit(); } };
      anim.play();
    } catch { this.fitting = null; this.releaseInk(); d.fit(this.ctx.width,this.ctx.height); this.paint(); }

  }
  private line(c: CanvasRenderer, line: Stroke, latest: boolean): void {
    if (line.clear) { c.clearRect(0,0,this.doc.width,this.doc.height); return; }
    c.globalCompositeOperation = line.color ? 'source-over' : 'destination-out';
    c.strokeStyle = line.color || '#000000'; c.lineCap = 'round';
    const pts = line.points;
    for (let i = latest ? pts.length - 1 : 0; i < pts.length; i++) {
      const a = pts[Math.max(i-1,0)], b = pts[i];
      c.lineWidth = b.width; c.beginPath(); c.moveTo(a.x,a.y);
      c.lineTo(b.x + 0.001,b.y); c.stroke();
    }
  }
  private paint(latest: boolean = false): void {
    const d = this.doc, c = this.ctx;
    if (!latest) { this.viewX = d.left; this.viewY = d.top; this.vw = d.width*d.scale; this.vh = d.height*d.scale; }
    this.count = d.strokes.length; this.redo = d.undone.length;
    if (!latest) { c.clearRect(0,0,c.width,c.height); }
    c.save(); c.translate(d.left,d.top); c.scale(d.scale,d.scale);
    c.beginPath(); c.rect(0,0,d.width,d.height); c.clip();
    if (!latest) {
      if ((this.multi || this.fitting) && this.pinchInk) { c.drawImage(this.pinchInk,0,0,d.width,d.height); }
      else { for (const stroke of d.strokes) { this.line(c,stroke,false); } }
    }
    if (d.pending) { this.line(c,d.pending,latest); }
    c.restore();
  }
  private touch(e: TouchEvent): void {
    e.stopPropagation();
    if (this.fitting) { this.stopFit(); this.paint(); }
    if (this.busy || this.restoreFailed) { return; }
    const d = this.doc, t = e.touches, pen = e.sourceTool === SourceTool.Pen;
    if (e.type === TouchType.Cancel) { d.pending = null; this.pen = this.multi = false; this.releaseInk(); this.paint(); return; }
    if (!pen && (this.pen || Date.now() - this.lastPen < 350)) { return; }
    if (pen) { this.lastPen = Date.now(); }
    if (e.type === TouchType.Up) {
      if (!this.multi) { d.commit(); if (d.strokes.length) { this.remember?.(d); } this.count = d.strokes.length; this.redo = d.undone.length; }
      if (this.multi && t.length < 2) {
        this.multi = false; this.releaseInk(); this.paint();
      }
      if (!t.length || pen) { this.multi = this.pen = false; }
      return;
    }
    if (!t.length) { return; }
    if (t.length > 1 && !pen) {
      const x = (t[0].x+t[1].x)/2, y = (t[0].y+t[1].y)/2;
      const distance = Math.max(1, Math.hypot(t[0].x-t[1].x,t[0].y-t[1].y));
      d.pending = null;
      if (this.multi) { d.pinch(this.cx,this.cy,x,y,distance/this.distance); }
      else { this.cacheInk(); }
      this.multi = true; this.distance = distance; this.cx = x; this.cy = y; this.paint(); return;
    }
    if (e.type === TouchType.Down) {
      if (this.count >= 512) { this.note = '已达到 512 笔，请完成后继续标注副本'; return; }
      if (d.pending) { d.pending = null; this.paint(); }
      this.releaseInk(); this.pen = pen; this.multi = false; d.pending = new Stroke(this.color);
    }
    if (this.multi || !d.pending) { return; }
    const point = pen ? e.changedTouches[0] || t[0] : t[0];
    if (d.add(point.x,point.y,this.widthPx * (this.color ? 1 : 5),pen ? e.pressure : 0)) { this.paint(true); }
    else { this.note = '画布已满，请完成后继续标注副本'; }
  }
  private async exportPng(): Promise<void> {
    if (this.busy || this.restoreFailed || (!this.base && !this.count)) { return; }
    this.busy = true;
    const d = this.doc;
    let packer: image.ImagePacker | null = null;
    try {
      packer = image.createImagePacker();
      const out = new OffscreenCanvasRenderingContext2D(d.width,d.height,new RenderingContextSettings(true),LengthMetricsUnit.PX);
      for (const line of d.strokes) { this.line(out,line,false); }
      out.globalCompositeOperation = 'destination-over';
      if (this.base) { out.drawImage(this.base,0,0,d.width,d.height); }
      out.fillStyle = '#FFFFFF'; out.fillRect(0,0,d.width,d.height);
      const map = out.getPixelMap(0,0,d.width,d.height);
      try {
        const png = await packer.packToData(map,{ format: 'image/png', quality: 100, bufferSize: 20971520 });
        if (png.byteLength > 20971520) { this.note = '超过 20 MB，请缩小底图'; return; }
        if (!this.active) { return; }
        if (this.attach) {
          this.note = '正在加入附件…';
          const added = await this.attach(png);
          if (!this.active) { return; }
          if (added) { this.close(); }
          else { this.note = '附件尚未确认，画布已保留。请核对容量、会话和待确认的上传。'; }
        } else { this.finish(png); }
      } finally { map.release(); }
    } catch { this.note = '无法导出 PNG，请保留画布并检查可用内存'; }
    finally { packer?.release(); this.busy = false; }
  }
  private async clearInk(): Promise<void> {
    if (this.count >= 512) { this.note = '已到笔画上限，请先撤销一笔'; return; }
    if (await this.confirm('清空笔迹并保留底图？','清空')) {
      this.stopFit(); this.doc.pending = new Stroke('',true); this.doc.commit(); this.remember?.(this.doc); this.paint();
    }
  }
  @State viewX: number = 0;
  @State viewY: number = 0;
  @State vw: number = 0;
  @State vh: number = 0;
  build() {
    Column() {
      Row() {
        ActionButton({ label: '取消', quiet: true, action: () => this.cancel() }).layoutWeight(1)
        Blank().layoutWeight(0.35)
        ActionButton({ label: '撤销', quiet: true, available: this.count > 0,
          action: () => { this.stopFit(); this.doc.undo(false); this.paint(); } }).layoutWeight(1)
        ActionButton({ label: '重做', quiet: true, available: this.redo > 0,
          action: () => { this.stopFit(); this.doc.undo(true); this.paint(); } }).layoutWeight(1)
        Blank().layoutWeight(0.35)
        ActionButton({ label: '完成', available: !this.restoreFailed && !!this.vw && (this.baseVersion > 0 || this.count > 0),
          action: () => this.exportPng() }).layoutWeight(1.15)
      }.width('100%').constraintSize({ maxWidth: PageMetrics.roster })
        .padding({ left: PageMetrics.pair, right: PageMetrics.pair, top: PageMetrics.pair, bottom: PageMetrics.pair })
      if (this.restoreFailed) {
        ActionButton({ label: '重新读取底图', secondary: true,
          action: () => this.retryBase() })
      }
      if (this.note) { Text(this.note).fontColor($r('app.color.danger')).fontSize(14) }
      Stack({ alignContent: Alignment.TopStart }) {
        Image(this.baseVersion > 0 && this.base ? this.base : '').objectFit(ImageFit.Fill).backgroundColor('#FFFFFF')
          .width(this.vw).height(this.vh).position({ x: this.viewX, y: this.viewY })
        Canvas(this.ctx).width('100%').height('100%').onReady(() => { this.canvasReady = true; this.fit(); })
          .onAreaChange((oldArea, area) => {
            if (oldArea.width !== area.width || oldArea.height !== area.height) { this.fit(); }
          }).onTouch((event: TouchEvent) => this.touch(event))
          .accessibilityText('草图画布，单指或手写笔绘制，双指缩放和平移')
      }.width('100%').layoutWeight(1).clip(true).backgroundColor($r('app.color.separator'))
      Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.Center, space: { main: LengthMetrics.vp(PageMetrics.small), cross: LengthMetrics.vp(PageMetrics.small) }, alignItems: ItemAlign.Center }) {
        Row() {
          ForEach(this.colors, (value: string, i: number) => {
            Button({ type: ButtonType.Normal }) {
              Text(this.color === value ? '✓' : '').fontSize(TypeScale.icon).fontWeight(FontWeight.Bold)
                .fontColor(i >= 4 ? Color.Black : Color.White).textAlign(TextAlign.Center)
                .width(32).height(32).borderRadius(16).backgroundColor(value)
                .border({ width: 1, color: $r('app.color.separator') })
            }.width(48).height(48).padding(0).backgroundColor(Color.Transparent)
              .animation(Motion.timing(Motion.selection))
              .accessibilityText(['黑','蓝','红','绿','黄','白'][i] + '色').accessibilitySelected(this.color === value)
              .onClick(() => { this.lastColor = value; this.color = value; })
          })
        }
        Row() {
          ForEach(this.sizes, (size: number) => {
            Button({ type: ButtonType.Normal }) {
              Circle().width(3 + size * 0.55).height(3 + size * 0.55)
                .fill(this.widthPx === size ? $r('app.color.accent') : $r('app.color.ink'))
            }.width(48).height(48).padding(0).borderRadius(PageMetrics.corner)
              .backgroundColor(this.widthPx === size ? $r('app.color.selection') : Color.Transparent)
              .border({ width: this.widthPx === size ? 2 : 0, color: $r('app.color.accent') })
              .animation(Motion.timing(Motion.selection))
              .accessibilityText('笔画粗细 ' + size + ' 像素').accessibilitySelected(this.widthPx === size)
              .onClick(() => { this.widthPx = size; })
          })
        }
      }.width('100%').constraintSize({ maxWidth: PageMetrics.roster }).padding({ top: PageMetrics.small })
      Row() {
        ActionButton({ label: '画笔', quiet: true, action: () => { this.color = this.lastColor; } })
          .layoutWeight(1).borderRadius(PageMetrics.corner).accessibilitySelected(!!this.color)
          .backgroundColor(this.color ? $r('app.color.selection') : Color.Transparent).animation(Motion.timing(Motion.selection))
        ActionButton({ label: '橡皮', quiet: true, action: () => { this.color = ''; } })
          .layoutWeight(1).borderRadius(PageMetrics.corner).accessibilitySelected(!this.color)
          .backgroundColor(!this.color ? $r('app.color.selection') : Color.Transparent).animation(Motion.timing(Motion.selection))
        ActionButton({ label: '底图', quiet: true, action: () => this.pick() }).layoutWeight(1)
        ActionButton({ label: '适配', quiet: true, action: () => this.fit(true) }).layoutWeight(1)
        ActionButton({ label: '清空', quiet: true, danger: true, available: this.count > 0,
          action: () => this.clearInk() }).layoutWeight(1)
      }.width('100%').constraintSize({ maxWidth: PageMetrics.roster })
        .padding({ left: PageMetrics.pair, right: PageMetrics.pair, top: PageMetrics.small, bottom: PageMetrics.pair })
    }.width('100%').height('100%').backgroundColor($r('app.color.paper')).enabled(!this.busy)
  }
}
