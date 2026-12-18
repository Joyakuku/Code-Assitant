import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';
import { NativeReadingPage } from './ReadingPage';
import { ArchiveAccount, OfflineArchive, ArchiveObject } from '../services/OfflineArchive';
import { RdbArchiveDatabase } from '../services/ArchiveDatabase';
import { ReadingPage, ReadingRoute } from '../services/ArchiveReader';
import { OnlineReader, ReaderSnapshot } from '../services/OnlineReader';
const root: string = '["codex","local","11111111-1111-4111-8111-111111111111"]';
const child: string = '["codex","local","22222222-2222-4222-8222-222222222222"]';
function sample(n: number): ReaderSnapshot {
  const side = n === 2;
  const result = new ReaderSnapshot();
  const target = side ? child : root;
  result.verifiedSession = target;
  result.sideParent = side ? root : '';
  const rows: ArchiveObject[] = [];
  const count = [0, 100, 100, 10, 500, 1001][n];
  for (let i = 0; i < count; i++) {
    const question = i % 2 === 0;
    const hit = i === 1 || i === Math.floor(count / 2) || i === count - 3;
    const prefix = hit ? '第 7 章 · ' : '';
    const id = String(i + 1).replace(/7/g, '七');
    const body = question ? '请检查这一段的排版。' : '保留正文的自然换行，让标题、引文和列表共用稳定的左边距。连续阅读时，切换工具后仍可回到刚才的位置。';
    rows.push({ 'role': question ? 'user' : 'assistant', 'text': prefix + '段落 ' + id + ' · ' + body,
      'key': 'row-' + i, 'version': 'v1', 'turnId': 'turn-' + Math.floor(i / 2),
      'order': i, 'turnStatus': 'completed', 'phase': question ? '' : 'final_answer',
      'timestamp': '2026-12-14T08:32:00Z' } as ArchiveObject);
  }
  result.page = new ReadingPage(new ReadingRoute('recent', target), { 'id': target, 'rows': rows,
    'turns': [] as ArchiveObject[], 'title': side ? '侧聊排版复核' : '平板阅读与排版复核', 'syncedAt': 1797237120000 });
  return result;
}
class LocalReader extends OnlineReader {
  n: number = 0;
  constructor(n: number) {
    super(new OfflineArchive(new RdbArchiveDatabase()), new ArchiveAccount(), '', () => false, false, false);
    this.n = n;
  }
  projectReader(): OnlineReader { return this; }
  async refresh(_prior: ReaderSnapshot): Promise<ReaderSnapshot | null> { return sample(this.n); }
}
@Entry
@Component
struct Index {
  @State scene: number = 0;
  private leave: () => void = () => {};
  onBackPress(): boolean { this.leave(); return true; }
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
        Text('LAB-Q' + this.scene + ' ' + this.widthVp + '×' + this.heightVp + ' ' + this.textFactor)
          .fontSize(12).fontColor($r('app.color.ink')).layoutWeight(1)
        this.control('下一页', () => { this.scene = (this.scene + 1) % 6; })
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
            NativeReadingPage({ initialProof: sample(n), side: n === 2, online: new LocalReader(n),
              registerBack: (back: () => void) => { this.leave = back; } })
              .width(n === 2 ? 360 : '100%').layoutWeight(1)
          }
        }.width('100%').layoutWeight(1).backgroundColor($r('app.color.paper'))
      }, (n: number) => String(n))
    }.height('100%').width('100%').backgroundColor($r('app.color.panel'))
      .onAreaChange((_old, area) => { this.widthVp = Math.round(Number(area.width)); this.heightVp = Math.round(Number(area.height)); })
  }
}
