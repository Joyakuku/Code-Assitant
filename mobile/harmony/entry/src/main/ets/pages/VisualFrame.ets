import { LengthMetrics } from '@kit.ArkUI';
import { PageMetrics, TypeScale } from './TypeScale';
import { ActionButton } from './ActionButton';

// Shared by launch, connection recovery and the empty workspace. The parent
// owns scrolling and actions, so changing state never moves a live reader.
@Component
export struct BrandHeading {
  @Prop contextLine: string = '';
  @Prop home: boolean = false;

  build() {
    Column({ space: PageMetrics.group }) {
      Image($r('app.media.startIcon')).width(PageMetrics.mark).aspectRatio(1).accessibilityLevel('no')
      Column({ space: PageMetrics.pair }) {
        Text('Code Assitant').id(this.home ? 'workspace-home' : 'welcome-heading').focusable(this.home)
          .fontSize(TypeScale.brand).fontWeight(FontWeight.Medium).fontColor($r('app.color.ink'))
          .textAlign(TextAlign.Center).wordBreak(WordBreak.BREAK_WORD)
        if (this.contextLine) {
          Text(this.contextLine).fontSize(TypeScale.body).lineHeight(TypeScale.bodyLine)
            .fontColor($r('app.color.subtle')).textAlign(TextAlign.Center).wordBreak(WordBreak.BREAK_WORD)
        }
      }.width('100%')
    }.width('100%')
  }
}

// Keep the title first in reading order. On a short line the action moves
// below it instead of squeezing the title or shrinking the touch target.
@Component
export struct PageHeading {
  @Prop title: string;
  @Prop dismissLabel: string = '关闭';
  @Prop available: boolean = true;
  dismiss: () => void = () => {};

  build() {
    Flex({ wrap: FlexWrap.Wrap, alignItems: ItemAlign.Center, justifyContent: FlexAlign.SpaceBetween,
      space: { main: LengthMetrics.vp(PageMetrics.control), cross: LengthMetrics.vp(PageMetrics.small) } }) {
      Text(this.title).fontSize(TypeScale.title).lineHeight(TypeScale.titleLine).fontWeight(TypeScale.bodyWeight)
        .fontColor($r('app.color.ink')).wordBreak(WordBreak.BREAK_WORD)
        .constraintSize({ maxWidth: '100%' })
      ActionButton({ label: this.dismissLabel, quiet: true, available: this.available, action: this.dismiss })
    }.width('100%').constraintSize({ minHeight: PageMetrics.bar })
  }
}

@Component
export struct SurfaceMessage {
  @Prop message: string;
  @Prop loading: boolean = false;
  @Prop error: boolean = false;

  build() {
    Row({ space: PageMetrics.control }) {
      if (this.loading) {
        LoadingProgress().width(TypeScale.icon).height(TypeScale.icon)
          .color($r('app.color.accent')).accessibilityLevel('no')
      } else if (this.error) {
        SymbolGlyph($r('sys.symbol.exclamationmark_circle')).fontSize(TypeScale.icon)
          .fontColor([$r('app.color.danger')]).accessibilityLevel('no')
      }
      Text(this.message).fontSize(TypeScale.body).lineHeight(TypeScale.bodyLine)
        .fontColor(this.error ? $r('app.color.danger') : $r('app.color.subtle'))
        .wordBreak(WordBreak.BREAK_WORD).flexShrink(1)
    }.constraintSize({ minHeight: PageMetrics.touch, maxWidth: '100%' })
      .accessibilityGroup(true).accessibilityText(this.message)
  }
}


// The launch view occupies the chat canvas; no fake editor or tappable
// controls before the account and the selected conversation are verified.
@Component
export struct ChatOpening {
  @State private shortViewport: boolean = false;
  @Prop title: string = '';
  @Prop status: string = '正在同步';
  cancel: (() => void) | null = null;
  build() {
    Column() {
      Row({ space: PageMetrics.control }) {
        Text(this.title || 'Code Assitant').fontSize(TypeScale.conversationTitle).fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.ink')).layoutWeight(1).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
      }.width('100%').constraintSize({ minHeight: PageMetrics.bar })
      Blank()
      Row({ space: PageMetrics.pair }) {
        Text(this.status).fontColor($r('app.color.subtle')).fontSize(TypeScale.note).layoutWeight(1)
        if (this.cancel) {
          ActionButton({ label: '取消连接', secondary: true, quiet: true, action: () => this.cancel?.() })
        }
      }.width('100%').constraintSize({ minHeight: PageMetrics.composerRest(this.shortViewport) })
        .padding({ left: PageMetrics.group, right: PageMetrics.pair })
        .backgroundColor($r('app.color.composer')).borderRadius(PageMetrics.inset)
        .borderWidth(1).borderColor($r('app.color.separator'))
    }.padding({ left: PageMetrics.inset, right: PageMetrics.inset, top: PageMetrics.small, bottom: PageMetrics.control })
      .width('100%').height('100%').backgroundColor($r('app.color.paper'))
      .onAreaChange((_old, area) => {
        const height = Number(area.height);
        if (height > 0) { this.shortViewport = height <= PageMetrics.shortReadingHeight; }
      })
  }
}
