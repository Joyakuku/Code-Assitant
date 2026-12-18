import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';
import { ApprovalPanel } from './ApprovalPanel';
import { Approval } from '../services/Approval';
import { AssistantWelcome } from './AssistantWelcome';
import { PageMetrics } from './TypeScale';
import { NativeReadingPage } from './ReadingPage';
import { ArchiveAccount, OfflineArchive, ArchiveObject } from '../services/OfflineArchive';
import { RdbArchiveDatabase } from '../services/ArchiveDatabase';
import { ReadingPage, ReadingRoute } from '../services/ArchiveReader';
import { OnlineReader, ReaderSnapshot } from '../services/OnlineReader';
const root: string = '["codex","local","11111111-1111-4111-8111-111111111111"]';
const prompt: string = '/goal\n请核对阅读体验。\n' + '长对话中，标题应帮助快速辨认内容。保留用户原文、阅读位置与代码缩进。'.repeat(12);
const computer: string = 'Studio · 设计工作室';
const issue: string = '暂时无法连接这台电脑。请确认电脑已开机，且两台设备均已接入私网。';
function card(n: number): Approval {
  const proof: ArchiveObject = { 'id': 'sample', 'version': 'a'.repeat(24) };
  let method = 'item/fileChange/requestApproval';
  let params: ArchiveObject = { 'reason': '将主题颜色应用到聊天正文与标题。', 'grantRoot': 'CodeAssistant/ui/theme',
    'changes': ['theme/palette.json', 'theme/typography.json'] };
  if (n === 5) {
    method = 'item/tool/requestUserInput';
    const choices: ArchiveObject[] = [
      { 'label': '只调整正文', 'description': '保留当前标题样式。' } as ArchiveObject,
      { 'label': '同时调整标题和正文', 'description': '统一主聊和侧聊的阅读体验。' } as ArchiveObject
    ];
    const question: ArchiveObject = { 'id': 'scope', 'question': '本次调整需要覆盖哪些内容？', 'options': choices };
    params = { 'questions': [question] };
  } else if (n === 6) {
    method = 'item/plan/requestImplementation';
    params = { 'planContent': '## 平板阅读体验\n\n1. 核对标题与正文基线。\n2. 调整列表与代码间距。\n3. 复测横屏和深色主题。\n\n> 保留原始内容和阅读位置。' };
  }
  const result = new Approval({ 'method': method, 'params': params, 'id': 'sample', 'supported': true }, proof);
  if (n === 5) { result.questions[0].toggle('只调整正文'); }
  return result;
}
function sample(): ReaderSnapshot {
  const result = new ReaderSnapshot();
  result.verifiedSession = root;
  const rows: ArchiveObject[] = [
    { 'role': 'user', 'text': prompt, 'key': 'prompt', 'version': '1', 'order': 0, 'turnId': 'one',
      'turnStatus': 'completed', 'timestamp': '2026-12-14T08:32:00Z' } as ArchiveObject,
    { 'role': 'assistant', 'text': '以下是核对结果。\n\n| 内容 | 默认 | 放大 |\n| --- | ---: | ---: |\n| 正文 | 17 | 20 |\n| 行距 | 1.65 | 1.65 |',
      'key': 'reply', 'version': '1', 'order': 1, 'turnId': 'one', 'turnStatus': 'completed',
      'phase': 'final_answer', 'timestamp': '2026-12-14T08:32:00Z' } as ArchiveObject
  ];
  result.page = new ReadingPage(new ReadingRoute('recent', root), { 'id': root, 'rows': rows,
    'turns': [] as ArchiveObject[], 'title': prompt, 'syncedAt': 1797237120000 });
  return result;
}
class LocalReader extends OnlineReader {
  constructor() {
    super(new OfflineArchive(new RdbArchiveDatabase()), new ArchiveAccount(), '', () => false, false, false);
  }
  projectReader(): OnlineReader { return this; }
  async refresh(_prior: ReaderSnapshot): Promise<ReaderSnapshot | null> { return sample(); }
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
        Text('LAB-V' + this.scene + ' ' + this.widthVp + '×' + this.heightVp + ' ' + this.textFactor)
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
        Column() {
          if (n === 0) {
            Text('视觉复核').fontColor($r('app.color.ink'))
          } else if (n < 4) {
            AssistantWelcome({ ready: true, name: n === 1 ? '' : computer, error: n === 3 ? issue : '' })
          } else if (n < 7) {
            Scroll() {
              ApprovalPanel({ card: card(n) })
            }.width('100%').height('100%').padding(PageMetrics.inset).align(Alignment.TopStart)
          } else {
            NativeReadingPage({ initialProof: sample(), online: new LocalReader() }).width('100%').layoutWeight(1)
          }
        }.width('100%').layoutWeight(1).backgroundColor($r('app.color.paper'))
      }, (n: number) => String(n))
    }.height('100%').width('100%').backgroundColor($r('app.color.panel'))
      .onAreaChange((_old, area) => { this.widthVp = Math.round(Number(area.width)); this.heightVp = Math.round(Number(area.height)); })
  }
}
