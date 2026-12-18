import { NativeReadingPage } from './ReadingPage';
import { ArchiveAccount, OfflineArchive, ArchiveObject } from '../services/OfflineArchive';
import { RdbArchiveDatabase } from '../services/ArchiveDatabase';
import { ReadingPage, ReadingRoute } from '../services/ArchiveReader';
import { OnlineReader, ReaderSnapshot, pendingQuestions } from '../services/OnlineReader';
import { liveApprovals } from '../services/Approval';
import { SessionFrames } from '../services/SessionFrames';
import { NativeDraft } from '../services/NativeDraft';
import { DraftPanel } from './DraftPanel';

const root: string = '["codex","local","11111111-1111-4111-8111-111111111111"]';
const child: string = '["codex","local","22222222-2222-4222-8222-222222222222"]';
const digest: string = 'a'.repeat(24);
const questionId: string = '["request_user_input_async","demo",0]';
const question: string = '你想怎样处理这份文档？';

// This fixture is copied to an isolated build's Index. No database, network,
// desktop controller or write path is opened.
class LiveReader extends OnlineReader {
  count: number = 0;
  asking: boolean = false;
  answered: boolean = false;
  done: boolean = false;
  sideMode: boolean;
  grant: boolean = true;
  hint: (valid: boolean) => void = () => {};
  constructor(side: boolean) {
    super(new OfflineArchive(new RdbArchiveDatabase()), new ArchiveAccount(), '', () => false, false, false);
    this.sideMode = side;
  }
  invalidate(): void {
    const frames = new SessionFrames(1, (changed: number[]) => { if (changed.length) { this.hint(true); } });
    const line = 'data: {"changed":[0],"unavailable":[]}\n\n';
    const buffer = new Uint8Array(line.length);
    for (let i = 0; i < line.length; i++) { buffer[i] = line.charCodeAt(i); }
    frames.feed(buffer.buffer as ArrayBuffer);
  }
  projectReader(): OnlineReader { return this; }
  private timeline(): ArchiveObject[] {
    const rows: ArchiveObject[] = [];
    for (let i = 1; i <= 12; i++) {
      const ask = i % 2 === 1;
      rows.push({ 'role': ask ? 'user' : 'assistant', 'key': 'row-' + i, 'order': i, 'version': 'v1',
        'turnId': 'turn-' + Math.ceil(i / 2), 'turnStatus': 'completed', 'phase': ask ? '' : 'final_answer',
        'text': '第 ' + i + ' 条 · ' + (ask ? '这一页有哪些变化？' : '正文和文件链接已排好，可以打开预览查看。') } as ArchiveObject);
    }
    const status = this.done ? 'completed' : 'inProgress';
    rows.push({ 'role': 'user', 'key': 'prompt', 'version': '1', 'order': 13, 'turnId': 'turn', 'turnStatus': status,
      'turnStartedAt': 1797237120000, 'text': '请检查文档排版，整理一份预览。' } as ArchiveObject);
    rows.push({ 'role': 'assistant', 'key': 'note', 'order': 14, 'version': '2', 'turnId': 'turn', 'turnStatus': status,
      'phase': 'commentary', 'text': '我会先核对标题和正文，再检查图片与文件链接。' } as ArchiveObject);
    rows.push({ 'role': 'process', 'key': 'process-' + digest, 'order': 15, 'version': String(this.count) + status,
      'turnId': 'turn', 'turnStatus': status, 'processCount': 4 + this.count, 'reasoningCount': 0 } as ArchiveObject);
    if (this.answered) {
      rows.push({ 'role': 'user', 'key': 'receipt', 'version': 'r1', 'order': 16, 'turnId': 'turn',
        'turnStatus': status, 'interaction': 'response', 'text': question + '\n先看预览' } as ArchiveObject);
    }
    if (this.done) {
      rows.push({ 'role': 'assistant', 'key': 'answer', 'version': '3', 'order': 17, 'turnId': 'turn', 'turnStatus': status,
        'turnCompletedAt': 1797237185000, 'phase': 'final_answer',
        'text': '## 排版已更新\n\n标题与正文使用统一的基线。中文与 English 混排时，行间距保持一致。\n\n- 检查了 **两处标题** 和一张插图\n- 保留了 `README.md` 的原始链接' } as ArchiveObject);
      const files: ArchiveObject[] = [{ 'path': 'src/Document.ets', 'added': 2, 'removed': 1 } as ArchiveObject];
      rows.push({ 'role': 'fileChanges', 'kind': 'fileChanges', 'key': digest + '-3', 'order': 18, 'version': digest,
        'turnId': 'turn', 'turnStatus': status, 'fileSummary': { 'files': files, 'count': 1, 'added': 2, 'removed': 1,
          'basis': 'net' } as ArchiveObject } as ArchiveObject);
    }
    return rows;
  }
  sample(): ReaderSnapshot {
    const result = new ReaderSnapshot();
    const target = this.sideMode ? child : root;
    result.verifiedSession = target;
    result.sideParent = this.sideMode ? root : '';
    result.sideEditable = this.sideMode;
    result.canCompose = !this.sideMode;
    result.liveObservedAt = Date.now();
    result.liveLabel = this.done ? '' : '思考中';
    if (this.asking) {
      result.liveLabel = '等待你的确认';
      const options: ArchiveObject[] = [
        { 'label': '先看预览', 'description': '检查正文和文件引用的显示效果。' } as ArchiveObject,
        { 'label': '继续编辑', 'description': '保留当前进度，稍后再看预览。' } as ArchiveObject
      ];
      const questions: ArchiveObject[] = [{ 'id': questionId, 'question': question, 'options': options } as ArchiveObject];
      const requests: ArchiveObject[] = [{ 'id': 'demo', 'supported': true,
        'method': this.sideMode ? 'item/tool/requestUserInput' : 'bridge/requestUserInputAsync',
        'params': { 'questions': questions } as ArchiveObject } as ArchiveObject];
      const versions: ArchiveObject[] = [{ 'id': 'demo', 'scope': digest, 'version': 'b'.repeat(24) } as ArchiveObject];
      const meta: ArchiveObject = { 'requests': requests, 'approvalVersions': this.grant ? versions : [] as ArchiveObject[] };
      result.questionCount = pendingQuestions(meta);
      result.approvals = liveApprovals(meta);
    }
    result.page = new ReadingPage(new ReadingRoute('recent', target), { 'id': target, 'title': '文档排版复核',
      'rows': this.timeline(), 'turns': [] as ArchiveObject[], 'syncedAt': 1797237120000 });
    return result;
  }
  async read(route: ReadingRoute): Promise<ReaderSnapshot | null> {
    if (route.mode !== 'process') { return null; }
    const rows: ArchiveObject[] = [];
    const plan = '{"plan":[{"step":"核对标题与正文","status":"completed"},{"step":"检查图片链接","status":"' +
      (this.done ? 'completed' : 'in_progress') + '"}]}';
    rows.push({ 'role': 'activity', 'kind': 'storedToolEvent', 'toolName': 'update_plan', 'key': 'plan', 'turnId': 'turn',
      'version': this.done ? '2' : '1', 'text': plan } as ArchiveObject);
    for (let i = 0; i < this.count + 3; i++) {
      const cmd = i === 0 ? 'ls src' : i === 1 ? 'ls docs' : 'cat docs/part-' + (i - 1) + '.md';
      const actions: ArchiveObject[] = [{ 'type': i > 1 ? 'read' : 'listFiles' } as ArchiveObject];
      rows.push({ 'role': 'activity', 'kind': 'commandExecution', 'commandActions': actions, 'key': 'cmd-' + i,
        'turnId': 'turn', 'version': 'cmd', 'text': cmd + '\n\nDocument.ets', 'activityInputLength': cmd.length,
        'activityOutputOffset': cmd.length + 2 } as ArchiveObject);
    }
    const result = new ReaderSnapshot();
    result.page = new ReadingPage(route, { 'id': route.session, 'rows': rows });
    return result;
  }
  async turnPatch(_proof: ReaderSnapshot, key: string, version: string, fileIndex: number, offset: number): Promise<ArchiveObject | null> {
    return { 'key': key, 'version': version, 'fileIndex': fileIndex, 'offset': offset, 'next': null, 'available': true,
      'text': '@@ -5,2 +5,3 @@\n-title = "草稿"\n+title = "文档预览"\n+spacing = 12\n text = body\n' } as ArchiveObject;
  }
  async refresh(_prior: ReaderSnapshot): Promise<ReaderSnapshot | null> { return this.sample(); }
}

@Entry
@Component
struct Index {
  @State scene: number = 0;
  @State replies: number = 0;
  @State editing: boolean = false;
  private leave: () => void = () => {};
  private local: LiveReader = new LiveReader(false);
  private draft: NativeDraft = new NativeDraft(new OfflineArchive(new RdbArchiveDatabase()), new ArchiveAccount(), root, '文档排版复核');
  aboutToAppear(): void {
    this.draft.canPlan = true; this.draft.canAttach = true; this.draft.canUpload = true;
    this.draft.currentModel = 'Codex'; this.draft.currentEffort = 'high';
    this.draft.modes = ['send'];
  }
  onBackPress(): boolean { if (this.editing) { this.editing = false; } else { this.leave(); } return true; }
  @Builder
  private control(label: string, action: () => void) {
    Button(label).fontSize(14).height(44).onClick(action)
  }
  build() {
    Column() {
      Row({ space: 4 }) {
        Text('LAB-L' + this.scene + ' · ' + this.replies).fontSize(12).fontColor($r('app.color.ink')).layoutWeight(1)
        this.control('追加', () => { this.local.count++; this.local.invalidate(); })
        this.control('询问', () => { this.local.asking = !this.local.asking; this.local.answered = !this.local.asking; this.local.invalidate(); })
        this.control('权限', () => { this.local.grant = !this.local.grant; this.local.invalidate(); })
        this.control('结束', () => { this.local.answered = false; this.local.asking = false; this.local.done = !this.local.done; this.local.invalidate(); })
        this.control('切换', () => {
          this.local = new LiveReader(this.scene === 0); this.scene = (this.scene + 1) % 2;
        })
      }.width('100%').padding(4)
      Divider().color($r('app.color.separator'))
      ForEach([this.scene], (n: number) => {
        Column() {
          NativeReadingPage({ initialProof: this.local.sample(), side: n === 1, online: this.local, composing: this.editing,
            compose: () => { this.editing = true; }, editable: () => true, follow: (_key, hint) => { this.local.hint = hint; return () => {}; },
            respond: async (_proof, card, reply) => {
              if (!this.local.asking || card.id !== 'demo' || !reply['answers']) { return 'blocked'; }
              this.local.asking = false; this.local.answered = true; this.replies++; return 'requested';
            }, registerBack: (back: () => void) => { this.leave = back; } })
            .width(n === 1 ? 360 : '100%').layoutWeight(1)
          if (this.editing) {
            DraftPanel({ model: this.draft, finish: () => { this.editing = false; } })
          }
        }.width('100%').layoutWeight(1).backgroundColor($r('app.color.paper'))
      }, (n: number) => String(n))
    }.height('100%').width('100%').backgroundColor($r('app.color.panel'))
  }
}
