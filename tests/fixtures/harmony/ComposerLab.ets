import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { DraftPanel } from './DraftPanel';
import { SideComposer } from './SideComposer';
import { ModelPicker } from './ModelPicker';
import { PageMetrics, TypeScale } from './TypeScale';
import { ActionButton } from './ActionButton';
import { ArchiveAccount, OfflineArchive, ArchiveObject } from '../services/OfflineArchive';
import { RdbArchiveDatabase } from '../services/ArchiveDatabase';
import { ReadingPage, ReadingRoute } from '../services/ArchiveReader';
import { OnlineReader, ReaderSnapshot } from '../services/OnlineReader';
import { DraftFields, DraftFile, ModelCatalog, NativeDraft } from '../services/NativeDraft';
import { SideTransfer } from '../services/SideTransfer';

const root: string = '["codex","local","11111111-1111-4111-8111-111111111111"]';
const child: string = '["codex","local","22222222-2222-4222-8222-222222222222"]';
const sampleAccount: ArchiveAccount = new ArchiveAccount();
const sampleStore: OfflineArchive = new OfflineArchive(new RdbArchiveDatabase());
function proof(): ReaderSnapshot {
  const result = new ReaderSnapshot();
  result.verifiedSession = child; result.sideParent = root; result.sideEditable = true;
  result.draftGateway = 'a'.repeat(64); result.draftAccount = 'b'.repeat(64);
  result.parentAccount = 'c'.repeat(64);
  result.page = new ReadingPage(new ReadingRoute('recent', child), { 'id': child, 'rows': [] as ArchiveObject[], 'turns': [] as ArchiveObject[] });
  return result;
}
function fields(n: number): DraftFields {
  const result = new DraftFields();
  result.text = n === 2 || n === 4 ? '请核对以下三项：\n一、标题与正文的间距\n二、中文和 English 的基线\n三、长段落的阅读节奏\n请给出具体建议。\n保留代码示例。\n谢谢。' : '请核对标题和正文的间距。';
  result.select(result.text.length, result.text.length);
  if (n === 5 || n === 7) { result.quotes = [{ 'text': '引用的段落应与正文保持清晰的层次。', 'source': 'demo' } as ArchiveObject]; }
  return result;
}
function files(n: number): DraftFile[] {
  if (n !== 5 && n !== 7) { return []; }
  return [new DraftFile({ 'name': '阅读排版与布局建议-2026.pdf', 'id': '33333333-3333-4333-8333-333333333333', 'size': 131072, 'status': 'ready' })];
}
async function catalog(_refresh: boolean): Promise<ModelCatalog> {
  const items: ArchiveObject[] = [
    { 'id': 'demo-small', 'name': '轻量模型', 'efforts': ['low','medium'] } as ArchiveObject,
    { 'id': 'demo-standard', 'name': '通用模型', 'efforts': ['low','medium','high','xhigh'] } as ArchiveObject,
    { 'id': 'demo-long-context', 'name': '长上下文与代码分析模型', 'efforts': ['high','xhigh'] } as ArchiveObject
  ];
  return new ModelCatalog({ 'models': items, 'model': 'demo-standard', 'effort': 'high', 'catalog': 'a'.repeat(24),
    'version': 'v1', 'account': 'demo', 'fresh': true }, 'v1', 'demo', 'demo-standard', 'high');
}
class LocalDraft extends NativeDraft {
  constructor(n: number) {
    super(sampleStore, sampleAccount, root, '阅读体验与布局建议');
    this.fields = fields(n); this.files = files(n);
    this.canAttach = true; this.canUpload = true; this.canPlan = true;
    this.modes = n === 2 ? ['queue', 'steer'] : ['send'];
    this.readModels = catalog; this.currentModel = 'demo-standard'; this.currentEffort = 'high';
  }
  online(): boolean { return true; }
  onlineModes(): string[] { return this.modes; }
  canQueue(): boolean { return !this.files.length; }
  async store(queue: boolean = false): Promise<void> {
    if (queue) { throw new Error('仅限本机排版'); }
  }
}
class LocalSide extends SideTransfer {
  constructor(n: number) {
    super('', 'demo', new OnlineReader(sampleStore, sampleAccount, '', () => false, false, false),
      proof(), () => false, sampleStore, sampleAccount);
    this.fields = fields(n); this.files = files(n);
    this.modes = n === 4 ? ['queue', 'steer'] : ['send'];
    this.readModels = catalog; this.currentModel = 'demo-standard'; this.currentEffort = 'high';
  }
  async save(): Promise<boolean> { return true; }
  async submit(_mode: string): Promise<string> { return 'blocked'; }
}
@Entry
@Component
struct Index {
  @State scene: number = 0;
  @State heightVp: number = 0;
  @State large: boolean = false;
  @State night: boolean = false;
  @State factor: number = 1;
  build() {
    Column() {
      Row({ space: 4 }) {
        Text('LAB-C' + this.scene + ' ' + this.heightVp + ' ' + this.factor).fontSize(12).layoutWeight(1).fontColor($r('app.color.ink'))
        Button('下一页').height(48).onClick(() => { this.scene = (this.scene + 1) % 8; })
        Button('回首页').height(48).onClick(() => { this.scene = 0; })
        Button('主题').height(48).onClick(() => {
          this.night = !this.night;
          (getContext(this) as common.UIAbilityContext).getApplicationContext().setColorMode(
            this.night ? ConfigurationConstant.ColorMode.COLOR_MODE_DARK : ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT);
        })
        Button('字号').height(48).onClick(() => {
          this.large = !this.large;
          (getContext(this) as common.UIAbilityContext).getApplicationContext().setFontSizeScale(this.large ? 1.4 : 1);
          setTimeout(() => { const ui = this.getUIContext(); this.factor = Math.round(ui.px2vp(ui.fp2px(100))) / 100; }, 500);
        })
      }.width('100%').padding(4)
      Divider().color($r('app.color.separator'))
      ForEach([this.scene], (n: number) => {
        if (n === 0) {
          Text('输入排版样例').fontColor($r('app.color.ink')).layoutWeight(1)
        } else if (n === 3 || n === 4 || n === 7) {
          Column() {
            SideComposer({ model: new LocalSide(n) }).layoutWeight(1).width('100%')
          }.width(360).layoutWeight(1).padding(PageMetrics.control).backgroundColor($r('app.color.paper'))
        } else if (n === 6) {
          Scroll() {
            ModelPicker({ currentModel: 'demo-standard', currentEffort: 'high', readModels: catalog })
          }.width(360).layoutWeight(1).padding(PageMetrics.control).backgroundColor($r('app.color.paper'))
        } else {
          Column({ space: PageMetrics.group }) {
            Scroll() {
              Row({ space: PageMetrics.control }) {
                ActionButton({ label: '完成', secondary: true })
                Text('阅读体验与布局建议').layoutWeight(1).fontSize(TypeScale.body).fontWeight(TypeScale.bodyWeight)
                  .wordBreak(WordBreak.BREAK_ALL).fontColor($r('app.color.ink'))
              }.width('100%')
            }.constraintSize({ maxHeight: '28%' }).width('100%')
            Scroll() {
              Column({ space: PageMetrics.control }) {
                DraftPanel({ model: new LocalDraft(n) })
              }.width('100%')
            }.width('100%').layoutWeight(1).align(Alignment.Bottom)
          }.width(n === 2 ? 360 : '100%').layoutWeight(1).padding(PageMetrics.inset).backgroundColor($r('app.color.paper'))
        }
      }, (n: number) => String(n))
    }.width('100%').height('100%').backgroundColor($r('app.color.panel'))
      .onAreaChange((_old, area) => { this.heightVp = Math.round(Number(area.height)); })
  }
}
