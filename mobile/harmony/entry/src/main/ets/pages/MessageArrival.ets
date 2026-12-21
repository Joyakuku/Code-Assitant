import { accessibility } from '@kit.AccessibilityKit';
import { deviceInfo } from '@kit.BasicServicesKit';
import { AnimatorResult, FrameCallback } from '@kit.ArkUI';

export function reducedMotion(): boolean {
  try { return deviceInfo.sdkApiVersion >= 23 && accessibility.isAnimationReduceEnabledSync(); }
  catch { return true; }
}

// Only a newly appended, visible message has a short admission window.
// Recycled cells, history restores and further chunks always render at rest.
@Component
export struct MessageArrival {
  take: () => boolean = () => false;
  @BuilderParam content: () => void;
  @State progress: number = 1;
  private animator: AnimatorResult | null = null;
  aboutToAppear(): void {
    if (!this.take()) { return; }
    try {
      if (reducedMotion()) { return; }
      const animation = this.getUIContext().createAnimator({
        duration: 180, easing: 'ease-out', delay: 0, fill: 'forwards',
        direction: 'normal', iterations: 1, begin: 0, end: 1
      });
      this.animator = animation; this.progress = 0;
      animation.onFrame = (p: number) => { if (animation === this.animator) { this.progress = p; } };
      animation.onFinish = () => { if (animation === this.animator) { this.animator = null; this.progress = 1; } };
      animation.play();
    } catch { this.progress = 1; this.animator = null; }
  }
  aboutToDisappear(): void {
    const previous = this.animator; this.animator = null; previous?.cancel();
  }
  build() {
    Column() { this.content() }.width('100%').opacity(0.85 + 0.15 * this.progress)
      .translate({ y: 4 * (1 - this.progress) })
  }
}

@Component
export struct ActivityPulse {
  @State private opacityValue: number = 1;
  private animator: AnimatorResult | null = null;
  private visible(active: boolean): void {
    if (!active || reducedMotion()) {
      this.animator?.cancel(); this.animator = null; this.opacityValue = 1; return;
    }
    if (this.animator) { return; }
    const pulse = this.getUIContext().createAnimator({ duration: 850, easing: 'ease-in-out', delay: 0,
      fill: 'forwards', direction: 'alternate', iterations: -1, begin: 1, end: 0.72 });
    this.animator = pulse;
    pulse.onFrame = (value: number) => { if (this.animator === pulse) { this.opacityValue = value; } };
    pulse.play();
  }
  aboutToDisappear(): void { this.visible(false); }
  build() {
    Row({ space: 3 }) {
      ForEach([0, 1, 2], (i: number) => {
        Row().width(4).height(4).borderRadius(2).backgroundColor($r('app.color.accent')).opacity(i === 1 ? 1.72 - this.opacityValue : this.opacityValue)
      })
    }.height(20).accessibilityLevel('no').onVisibleAreaChange([0], (visible: boolean) => this.visible(visible))
  }
}


// Wait for actual layout and the list's own follow motion. A detached or
// stalled list never holds a callback indefinitely.
class ParagraphFrame extends FrameCallback {
  step: () => void = () => {};
  onFrame(_nanos: number): void { this.step(); }
}

@Component
export struct ParagraphArrival {
  state: () => number = () => 0;
  entering: boolean = false;
  @BuilderParam content: () => void;
  @State private paragraphOpacity: number = 1;
  private frame: ParagraphFrame = new ParagraphFrame();
  aboutToAppear(): void {
    if (!this.entering || reducedMotion() || !this.state()) { return; }
    this.paragraphOpacity = 0.64;
    let frames = 0, settled = 0;
    const context = this.getUIContext();
    this.frame.step = () => {
      const state = this.state();
      if (!state || ++frames > 120) { this.paragraphOpacity = 1; return; }
      settled = state === 2 ? settled + 1 : 0;
      try {
        if (settled < 2) { context.postFrameCallback(this.frame); return; }
        context.animateTo({ duration: 165, curve: Curve.EaseOut }, () => { this.paragraphOpacity = 1; });
      } catch { this.paragraphOpacity = 1; }
    };
    try { context.postFrameCallback(this.frame); } catch { this.paragraphOpacity = 1; }
  }
  aboutToDisappear(): void { this.frame.step = () => {}; }
  build() {
    Column() { this.content() }.alignItems(HorizontalAlign.Start).width('100%').opacity(this.paragraphOpacity)
  }
}
