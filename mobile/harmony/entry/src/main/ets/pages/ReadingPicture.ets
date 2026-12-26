import { Motion } from './Motion';
import { image } from '@kit.ImageKit';
import { TypeScale, PageMetrics } from './TypeScale';

// The owning page retains the decoded PixelMap and releases it on dismissal.
// Scroll owns both axes and the pinch focal point. No file or URL reaches Image.
@Component
export struct ReadingPicture {
  picture: image.PixelMap | null = null;
  @Prop label: string = '';
  @Prop tools: boolean = false;
  @Prop canMark: boolean = false;
  @Prop canSave: boolean = false;
  @Prop saving: boolean = false;
  @Prop interrupted: boolean = false;
  markPhoto: () => void = () => {};
  savePhoto: () => void = () => {};
  @State zoom: number = 1;
  @State failed: boolean = false;
  private scroller: Scroller = new Scroller();
  private targetX: number = 0;
  private targetY: number = 0;
  private positioning: boolean = false;
  private doubleTap(event: GestureEvent): void {
    if (this.zoom > 1) {
      this.positioning = false;
      this.zoom = 1;
      return;
    }
    const finger = event.fingerList[0];
    if (!finger || !Number.isFinite(finger.localX) || !Number.isFinite(finger.localY)) { return; }
    // At 2x the extra distance to the tapped point equals its original offset.
    this.targetX = Math.max(0, finger.localX);
    this.targetY = Math.max(0, finger.localY);
    this.positioning = true;
    this.zoom = 2;
  }
  private zoomed(scale: number): void {
    if (!Number.isFinite(scale) || scale < 1 || scale > 5) { return; }
    this.zoom = scale;
    if (!this.positioning) { return; }
    this.positioning = false;
    if (scale === 2) {
      this.scroller.scrollTo({ xOffset: this.targetX, yOffset: this.targetY, animation: false });
    }
  }
  private adjust(scale: number): void {
    this.positioning = false;
    this.zoom = Math.max(1, Math.min(5, scale));
  }
  build() {
    if (this.tools) {
      Column() {
        Stack() {
          this.viewport()
        }.width('100%').aspectRatio(1.18).constraintSize({ maxHeight: '78%' })
          .backgroundColor($r('app.color.panel')).borderRadius(PageMetrics.group).clip(true)
        Scroll() {
          Row() {
            this.tool('缩小', this.zoom > 1, () => this.adjust(this.zoom - 0.5))
            this.tool('适配', true, () => this.adjust(1))
            this.tool('放大', this.zoom < 5, () => this.adjust(this.zoom + 0.5))
            if (this.canMark) {
              this.tool('标注', !this.saving && !this.interrupted, this.markPhoto)
            }
            if (this.canSave) {
              this.tool(this.saving ? '正在另存' : '另存图片', !this.saving && !this.interrupted, this.savePhoto)
            }
          }
        }.width('100%').align(Alignment.Start).scrollable(ScrollDirection.Horizontal).scrollBar(BarState.Off)
      }.width('100%').height('100%').padding({ left: PageMetrics.group, right: PageMetrics.group })
    } else {
      this.viewport()
    }
  }
  @Builder
  private tool(label: string, available: boolean, run: () => void) {
    Button(label, { type: ButtonType.Normal }).fontSize(TypeScale.note).fontWeight(FontWeight.Normal)
      .fontColor($r('app.color.link')).backgroundColor(Color.Transparent).enabled(available)
      .constraintSize({ minWidth: PageMetrics.touch, minHeight: PageMetrics.touch })
      .padding({ left: PageMetrics.control, right: PageMetrics.control }).onClick(() => { if (available) { run(); } })
  }
  @Builder
  private viewport() {
    if (this.failed) {
      Scroll() {
        Text('无法显示图片，请返回后重新打开。').fontColor($r('app.color.subtle'))
          .fontSize(TypeScale.body).lineHeight(TypeScale.bodyLine).padding(PageMetrics.group).textAlign(TextAlign.Center)
      }.width('100%').height('100%')
    } else {
      Scroll(this.scroller) {
        if (this.picture) {
          Image(this.picture).width('100%').height('100%').objectFit(ImageFit.Contain)
            .draggable(false).accessibilityText(this.label)
            .transition(Motion.enter(Motion.cover, 0, 10))
            .onError(() => { this.failed = true; })
        }
      }.width('100%').height('100%').clip(true).scrollBar(BarState.Off)
        .scrollable(ScrollDirection.FREE).minZoomScale(1).maxZoomScale(5).zoomScale(this.zoom)
        .onDidZoom((scale: number) => this.zoomed(scale))
        .parallelGesture(TapGesture({ count: 2 }).onAction((event: GestureEvent) => this.doubleTap(event)))
        .onTouch((event: TouchEvent) => { if (event.type === TouchType.Down) { event.stopPropagation(); } })
    }
  }
}
