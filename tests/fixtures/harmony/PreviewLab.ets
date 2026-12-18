import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';
import { ReadingPreview } from './ReadingPreview';
import { ReadingBlock } from '../services/ArchiveReader';

function example(scene: number): ReadingBlock {
  const formula: string = '\\int_0^1 x^2\\,dx = \\frac{1}{3}';
  const diagram: string = 'flowchart LR\n  A[打开文档] --> B{选择格式}\n  B --> C[公式]\n  B --> D[图表]';
  const block = new ReadingBlock('code', scene === 1 ? formula : scene === 2 ? diagram :
    scene === 3 ? '\\frac{' : 'f(x) = ' + 'x_1 + x_2 + x_3 + x_4 + '.repeat(4) + 'x_n');
  block.preview = scene === 2 ? 'mermaid' : 'math';
  return block;
}

@Entry
@Component
struct Index {
  @State scene: number = 0;
  @State wide: boolean = false;
  @State night: boolean = false;
  @State large: boolean = false;
  @State widthVp: number = 0;
  @State heightVp: number = 0;
  @State textFactor: number = 1;
  private async switchDirection(): Promise<void> {
    const w = await window.getLastWindow(getContext(this) as common.UIAbilityContext);
    await w.setPreferredOrientation(this.wide ? window.Orientation.PORTRAIT : window.Orientation.LANDSCAPE);
    this.wide = !this.wide;
  }
  @Builder
  private control(label: string, action: () => void) {
    Button(label).fontSize(14).height(48).onClick(action)
  }
  build() {
    Column() {
      Row({ space: 4 }) {
        Text('LAB-P' + this.scene + ' ' + this.widthVp + '×' + this.heightVp + ' ' + this.textFactor)
          .fontSize(12).fontColor($r('app.color.ink')).layoutWeight(1)
        this.control('下一页', () => { this.scene = (this.scene + 1) % 5; })
        this.control('转向', () => { this.switchDirection(); })
        this.control('主题', () => {
          this.night = !this.night;
          (getContext(this) as common.UIAbilityContext).getApplicationContext().setColorMode(
            this.night ? ConfigurationConstant.ColorMode.COLOR_MODE_DARK : ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT);
        })
        this.control('字号', () => {
          this.large = !this.large;
          (getContext(this) as common.UIAbilityContext).getApplicationContext().setFontSizeScale(this.large ? 1.4 : 1);
          setTimeout(() => { const ui = this.getUIContext(); this.textFactor = Math.round(ui.px2vp(ui.fp2px(100))) / 100; }, 500);
        })
      }.width('100%').padding(4)
      Divider().color($r('app.color.separator'))
      ForEach([this.scene], (n: number) => {
        Column() {
          if (n === 0) {
            Text('视觉复核').fontColor($r('app.color.ink'))
          } else {
            ReadingPreview({ block: example(n), current: () => this.scene === n, close: () => { this.scene = 0; } })
          }
        }.width('100%').layoutWeight(1).backgroundColor($r('app.color.paper'))
      }, (n: number) => String(n))
    }.height('100%').width('100%').backgroundColor($r('app.color.panel'))
      .onAreaChange((_old, area) => { this.widthVp = Math.round(Number(area.width)); this.heightVp = Math.round(Number(area.height)); })
  }
}
