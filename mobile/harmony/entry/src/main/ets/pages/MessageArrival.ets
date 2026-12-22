import { accessibility } from '@kit.AccessibilityKit';
import { deviceInfo } from '@kit.BasicServicesKit';
import { ReadingMotion } from './ReadingMotion';
import { AnimatorResult } from '@kit.ArkUI';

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


// The block is already laid out at its final size. Only the window clock
// changes opacity; a hidden block cannot receive input or be read aloud.
@Component
export struct ParagraphArrival {
  motion: ReadingMotion | null = null;
  ticket: number = 0;
  @BuilderParam content: () => void;
  @State private paragraphOpacity: number = 0;
  aboutToAppear(): void {
    if (!this.motion) { this.paragraphOpacity = 1; return; }
    this.motion.paragraphs.connect(this.ticket, (alpha: number) => { this.paragraphOpacity = alpha; });
  }
  build() {
    Column() { this.content() }.alignItems(HorizontalAlign.Start).width('100%').opacity(this.paragraphOpacity)
      .hitTestBehavior(this.paragraphOpacity === 1 ? HitTestMode.Default : HitTestMode.None)
      .accessibilityLevel(this.paragraphOpacity === 1 ? 'auto' : 'no-hide-descendants')
      .onAreaChange((before, after) => {
        if (Number(after.height) > 0 && (before.height !== after.height || before.width !== after.width)) {
          this.motion?.paragraphs.layout(this.ticket);
        }
      })
  }
}
