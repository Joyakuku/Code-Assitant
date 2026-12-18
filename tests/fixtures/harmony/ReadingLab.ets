import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';
import { NativeReadingPage } from './ReadingPage';
import { ArchiveAccount, OfflineArchive, ArchiveObject } from '../services/OfflineArchive';
import { RdbArchiveDatabase } from '../services/ArchiveDatabase';
import { ReadingPage, ReadingRoute } from '../services/ArchiveReader';
import { OnlineReader, ReaderSnapshot, activityLabel } from '../services/OnlineReader';
const root: string = '["codex","local","11111111-1111-4111-8111-111111111111"]';
const child: string = '["codex","local","22222222-2222-4222-8222-222222222222"]';
function sample(n: number): ReaderSnapshot {
  const side = n % 2 === 1, progress = n === 2 || n === 3 || n === 6 || n === 7;
  const result = new ReaderSnapshot();
  const target = side ? child : root;
  result.verifiedSession = target;
  result.sideParent = side ? root : '';
  result.sideEditable = side; result.canCompose = !side;
  const rows: ArchiveObject[] = [];
  const add = (role: string, text: string, phase: string, kind: string = ''): void => {
    rows.push({ 'role': role, 'text': text, 'key': 'row-' + rows.length, 'version': 'v1', 'turnId': 'one',
      'order': rows.length, 'turnStatus': progress ? 'inProgress' : 'completed', 'phase': phase, 'kind': kind,
      'timestamp': '2026-12-14T08:32:00Z' } as ArchiveObject);
  };
  add('user', '如何让长文在平板上更易读？', '');
  if (n !== 6 && n !== 7) { add('assistant', '先看标题和正文的间距。', 'commentary'); }
  if (!progress) {
    add('assistant', '## 阅读节奏\n\n正文采用 **17 fp**，英文与中文共用基线。让 `ArkUI` 根据窗口宽度重新排版。', 'final_answer');
    add('assistant', '1. 保持段落留白，避免重复的卡片。\n2. 代码单独横向滚动。\n\n```ts\nconst lineHeight = 28;\n```\n\n> 重点是稳定的阅读位置。', 'final_answer');
  }
  result.page = new ReadingPage(new ReadingRoute('recent', target), { 'id': target, 'rows': rows,
    'turns': [] as ArchiveObject[], 'title': side ? '侧聊 · 排版复核' : '阅读体验与布局建议', 'syncedAt': 1797237120000 });
  const live: ArchiveObject = { 'phase': 'thinking', 'turnId': 'one' };
  const meta: ArchiveObject = { 'connected': true, 'status': progress ? 'active' : 'idle', 'liveActivity': live };
  result.liveObservedAt = Date.now();
  result.liveLabel = activityLabel(meta, result.page);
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
        Text('LAB-' + this.scene + ' ' + this.widthVp + '×' + this.heightVp + ' ' + this.textFactor)
          .fontSize(12).fontColor($r('app.color.ink')).layoutWeight(1)
        this.control('下一页', () => { this.scene = (this.scene + 1) % 8; })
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
        NativeReadingPage({ initialProof: sample(n), side: n % 2 === 1, online: new LocalReader(n),
          editable: (_session: string) => true, follow: (_session: string, hint: (valid: boolean) => void) => {
            if (n < 6) { hint(true); }
            return () => {};
          } })
          .width(n % 2 === 1 ? 360 : n === 4 ? 600 : '100%').layoutWeight(1)
          .backgroundColor($r('app.color.paper'))
      }, (n: number) => String(n))
    }.height('100%').width('100%').backgroundColor($r('app.color.panel'))
      .onAreaChange((_old, area) => { this.widthVp = Math.round(Number(area.width)); this.heightVp = Math.round(Number(area.height)); })
  }
}
