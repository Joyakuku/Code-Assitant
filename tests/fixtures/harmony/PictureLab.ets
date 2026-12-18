import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';
import { window } from '@kit.ArkUI';
import { NativeReadingPage } from './ReadingPage';
import { ArchiveAccount, OfflineArchive, ArchiveObject } from '../services/OfflineArchive';
import { RdbArchiveDatabase } from '../services/ArchiveDatabase';
import { ReadingFile, ReadingPage, ReadingRoute, ReadingRow } from '../services/ArchiveReader';
import { bindReadingFiles, OnlineReader, ReaderSnapshot, ReferenceContent } from '../services/OnlineReader';
const root: string = '["codex","local","11111111-1111-4111-8111-111111111111"]';
const child: string = '["codex","local","22222222-2222-4222-8222-222222222222"]';

// Original two-circle alignment target. No application file or remote content is opened.
const targetPng: string = 'iVBORw0KGgoAAAANSUhEUgAAAeAAAAEsBAMAAADp0H1pAAAAElBMVEXt8fhDT6T////Bzenxo0cfJESB2/17AAAFVUlEQVR42u2dS07kMBCGK4bexzeIIs1qpBESV5gDsOGUbDjAXAGJE0S5QbNvkZ4F5NX0I9Xt2I7z1SIJjVv44y+X7bLlZFbWZUYABjgpuxfZrgjX4tIAAwwwwAADHHbg8W3PsntNlXLAZvrPZPOULG/P1gJvukt6NmJrgZ8G19RsxLbWKL0Z3RL06O624m5JREQekx9qHAC/iYjIw3v7cwpPm4KhpchudEvLxmyrnTy8Dq6p2YjNDHXfpSnqiK1z6RdJd7Y0ZOu7pZc+nKdH3LOR8QAYYIABBhhggAEG2JFlttvj8Zgw5ud7u8dDbLcz7UHSf7KWNgwwwAADDDDAEsvqoVzcLCEiv7qf43hSpZdR+Ly9RYhw95s2DDDAAAMMsKwhp1VG2Q//qWV6Tuv+54dn9jyVUYr2+XZ5xxZtGGCAAQYYYIABBhhggAEGGGCAARZyWkJOS8hp0YYBlsUtiKusjYZZPvUbbYxo6uUB7z/6x63YKc5W9I+lVMsCHuB+i22n436LXS0H+BD3MvIh7nzIxhOvnD1s8BjvTN3+/Xyx6ucvTkWvk2Cl++hl/PGelL5USx8T8Fbt7KWIR2Ljk/cocamL3pEB79UFjOcaGh/x+YwLTBCwjBj4Q11misMW0QJv1V4wST2nzdj4bMA/ihn/lTSeHXpcbqp0RZQ5rennVLcjrunh6NyIK1ROa6/2fePIEQPltD7UZTWOWkTXhvfqwiZIPU0Igb9K60QrIgPeq4ubMBU1QQQW+VBLVkQFvFd/wQSqqQkj8DWCFSTiwwHv9Ut+oapqAnn0wxV/pYgG2IvAjupKG47Xo934tFmOR7upLC4dsUc78WmzII92Ulv2aYk6p6V/59r1J3cdy22xT2vmnJbHJuyiunRLEXdKTjomFAY4ppjloL4oHHfMuj1qobCwfdip/b1mI0xMCu+X5pK0YYABvrEbvtUKFAZ4Yj9893gk6XTsKTb7qvjZOn8eAyanFeO44+YaE7QABhhggAEGGGCAAQYYYIABBlhtmf8aN0JOi5yWcJ4WwNda7r3GNQoDDLBD4Gxh4w7vm1r+hR7B4NIAO++I30N2wyjsIUx/hgzSKAxwZFGrRmHvwF6jVsM+rQA5rVy93/L9wWkTJqc1c9Dy2IibOPphfx1TzcAjCLA3n25iGVr68umasXQgYE8+3cQzW/Lj03U8wF4kbpgPBwTOPfhnHROw2qezJoxHO3PpXF2+DiKwM+BMXbwJIrC7oJWrS9chBHYHnKkLNyEEdtgt5eqydQCBOSNeRK7dp2W3Sl6pSge8AXNaubpc7duh3QJn6mITQ1Ejka4tWZVDi8i0t6I5fa2W28lDri5T+3Vo18ATXulo1epVMS+XZuoCjc8GPMN82KpdoPLYgOdIAFi1y1c+eWfIeFh1E6888s6xE8+eOjDq5L+iOvXOrGoZezxOCGnVQlZLOUAsOyLy+WjWHBG5WtKJaYfIl8dgh8jV0o6IG8w7J75huqkW/YbpqUNr8SEriXiAhTPiReRCTiuUcUY8+7QIWgADDDDAAAMMMMAAAwwwwAADLOS0hJwWOS3aMMAAAwwwwBJ+QTzKkw92KHzOrP05Gkn3yVqCFsAAAwwwwADLQnJai7U+p8VIizYMMMAAAwwwwAADDLDcmJd+luI1VcoBm+k/k81Tsrw9Wwu86S7p2YitBX4aXFOzEdtao/RmdEvQo7vbWnNabRCrUnTi4uv+Igf7tERE3lJ06YKhZbeIvksRccy22snD6+Camo3YzFD3XZqijtg6l34R2aU6WxqyDdaW1mCWjAfAAAMMMMCRzYdRGGCAF2z/ARwIqAyE+JsPAAAAAElFTkSuQmCC';
const longName: string = '阅读与排版设计复核_Layout-Review_2026-12-14_横竖屏字号适配与基线标注_深色主题版本_对照图.png';
function sample(n: number): ReaderSnapshot {
  const side = n === 2 || n === 4 || n === 6;
  const result = new ReaderSnapshot();
  const target = side ? child : root;
  result.verifiedSession = target;
  result.sideParent = side ? root : '';
  const table = '## 阅读检查\n\n| 项目 | 状态 | 基线偏移 | 负责人 | 最近修改 | 下一步 |\n' +
    '| :--- | :---: | ---: | --- | --- | --- |\n' +
    '| 聊天正文 | 通过 | 0 px | 林默 | 2026-12-14 | 保持舒适行高，检查中英文标点和换行。 |\n' +
    '| 侧栏 | 复查 | 2 px | Alex | 2026-12-14 | 核对横屏下的操作位置。 |\n' +
    '| 输入区 | 通过 | 0 px | 许青 | 2026-12-13 | 完成 |\n\n表格末尾的说明。';
  const references = n >= 5;
  const message = '## 排版复核\n\n主聊和侧聊共用 **同一套排版**。\n\n' +
    '![新版对话页实机样例](/demo/visual/preview.png)\n\n' +
    '实现见 [ReadingPage.ets](src/ReadingPage.ets#L12)，可核对 `lineHeight`。\n\n' +
    '[查看对照记录](/demo/visual/index.html)\n\n[旧版截图](missing.png)';
  result.sourceVersion = 'a'.repeat(24);
  result.directory = '/demo';
  const rows: ArchiveObject[] = references ? [
    { 'role': 'user', 'text': '图片和文件链接可以打开了吗？', 'turnId': 'turn-1', 'order': 0, 'key': 'question', 'version': 'v1',
      'turnStatus': 'completed' } as ArchiveObject,
    { 'role': 'assistant', 'text': message, 'turnId': 'turn-1', 'order': 1, 'key': 'answer', 'version': 'v1',
      'turnStatus': 'completed', 'phase': 'final_answer' } as ArchiveObject
  ] : [{ 'role': 'assistant', 'text': n > 2 ? table : '对齐图的四个角各有一个圆点，中心为深色方块。',
    'key': 'art', 'version': 'v1', 'turnId': 'turn-1', 'order': 0, 'turnStatus': 'completed', 'phase': 'final_answer',
    'timestamp': '2026-12-14T08:32:00Z', 'attachments': n > 2 ? [] as ArchiveObject[] : [
      { 'type': 'image', 'onlineLabel': true, 'name': longName, 'desktopId': 'a'.repeat(64) } as ArchiveObject,
      { 'type': 'image', 'onlineLabel': true, 'name': '不可用.png', 'desktopId': 'b'.repeat(64) } as ArchiveObject
    ] } as ArchiveObject];
  result.page = new ReadingPage(new ReadingRoute('recent', target), { 'id': target, 'rows': rows,
    'turns': [] as ArchiveObject[], 'title': references ? '文件引用复核' : n > 2 ? '表格复核' : '图片复核', 'syncedAt': 1797237120000 });
  if (references) {
    const files: ArchiveObject[] = [
      { 'reference': '/demo/visual/preview.png', 'image': true, 'id': '1'.repeat(64), 'name': 'preview.png' } as ArchiveObject,
      { 'reference': 'src/ReadingPage.ets#L12', 'image': false, 'id': '2'.repeat(64), 'name': 'ReadingPage.ets' } as ArchiveObject,
      { 'reference': '/demo/visual/index.html', 'image': false, 'id': '3'.repeat(64), 'name': 'index.html' } as ArchiveObject
    ];
    bindReadingFiles(result.page, { 'files': files }, result.sourceVersion, result.directory);
  }
  return result;
}
class LocalReader extends OnlineReader {
  n: number = 0;
  constructor(n: number) {
    super(new OfflineArchive(new RdbArchiveDatabase()), new ArchiveAccount(), '', () => false, false, false);
    this.n = n;
  }
  projectReader(): OnlineReader { return this; }
  async previewReference(proof: ReaderSnapshot, row: ReadingRow, file: ReadingFile): Promise<ReferenceContent | null> {
    if (row.file(file.reference) !== file || file.session !== proof.verifiedSession) { return null; }
    const content = new ReferenceContent();
    if (file.image) { content.bytes = await new util.Base64Helper().decode(targetPng); content.mime = 'image/png'; }
    else if (file.name === 'index.html') { content.text = '<main>排版对照记录</main>'; }
    else { content.text = '// 示例文件\n'.repeat(11) + 'const lineHeight = 1.65;\n' + '// 版式记录\n'.repeat(50); }
    return content;
  }
  async previewImage(_proof: ReaderSnapshot, _row: ReadingRow, index: number): Promise<Uint8Array | null> {
    return index === 0 ? await new util.Base64Helper().decode(targetPng) : null;
  }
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
        Text('LAB-I' + this.scene + ' ' + this.widthVp + '×' + this.heightVp + ' ' + this.textFactor)
          .fontSize(12).fontColor($r('app.color.ink')).layoutWeight(1)
        this.control('下一页', () => { this.scene = (this.scene + 1) % 7; })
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
            NativeReadingPage({ initialProof: sample(n), side: n === 2 || n === 4 || n === 6, online: new LocalReader(n),
              registerBack: (back: () => void) => { this.leave = back; } })
              .width(n === 2 || n === 4 || n === 6 ? 360 : '100%').layoutWeight(1)
          }
        }.width('100%').layoutWeight(1).backgroundColor($r('app.color.paper'))
      }, (n: number) => String(n))
    }.height('100%').width('100%').backgroundColor($r('app.color.panel'))
      .onAreaChange((_old, area) => { this.widthVp = Math.round(Number(area.width)); this.heightVp = Math.round(Number(area.height)); })
  }
}
