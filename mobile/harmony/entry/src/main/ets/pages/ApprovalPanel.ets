import { Motion } from './Motion';
import { util } from '@kit.ArkTS';
import { image } from '@kit.ImageKit';
import { SketchBoard } from './SketchBoard';
import { LengthMetrics } from '@kit.ArkUI';
import { Approval, ApprovalDetail, ApprovalOption, ApprovalQuestion } from '../services/Approval';
import { ArchiveObject } from '../services/OfflineArchive';
import { ReadingRow } from '../services/ArchiveReader';
import { ReadingMessage } from './ReadingMessage';
import { ActionButton } from './ActionButton';
import { TypeScale, PageMetrics } from './TypeScale';

@Component
struct QuestionField {
  // The parent owns the response. A one-way @Prop would edit a deep copy.
  question: ApprovalQuestion | null = null;
  @Prop locked: boolean = false;
  @State choices: string[] = [];
  @State text: string = '';
  aboutToAppear(): void {
    this.choices = this.question!.choices.slice(); this.text = this.question!.text;
  }
  private choose(label: string): void {
    if (this.locked || !this.question) { return; }
    this.question.toggle(label);
    this.choices = this.question.choices.slice(); this.text = this.question.text;
  }
  private write(text: string): void {
    if (this.locked || !this.question) { return; }
    this.question.edit(text);
    this.text = this.question.text; this.choices = this.question.choices.slice();
  }
  build() {
    Column({ space: PageMetrics.pair }) {
      Text(this.question!.title).fontSize(TypeScale.reading).lineHeight(TypeScale.readingLine).fontWeight(TypeScale.bodyWeight)
        .fontColor($r('app.color.ink')).width('100%').wordBreak(WordBreak.BREAK_ALL)
      if (this.question!.multiple) {
        Text('可多选').fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.subtle'))
      }
      ForEach(this.question!.options, (option: ApprovalOption) => {
        Button({ type: ButtonType.Normal }) {
          Row({ space: PageMetrics.control }) {
            SymbolGlyph(this.choices.includes(option.label) ? $r('sys.symbol.checkmark_circle_fill') : $r('sys.symbol.circle'))
              .fontSize(TypeScale.icon).fontColor([this.choices.includes(option.label) ? $r('app.color.accent') : $r('app.color.subtle')])
            Column({ space: 4 }) {
              Text(option.label).fontSize(TypeScale.body).lineHeight(TypeScale.compactLine).fontColor($r('app.color.ink')).wordBreak(WordBreak.BREAK_ALL)
              if (option.description) {
                Text(option.description).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine)
                  .fontColor($r('app.color.subtle')).wordBreak(WordBreak.BREAK_ALL)
              }
            }.layoutWeight(1).alignItems(HorizontalAlign.Start)
          }.width('100%').padding(PageMetrics.control)
        }.width('100%').backgroundColor(this.choices.includes(option.label) ? $r('app.color.selection') : Color.Transparent)
          .borderRadius(PageMetrics.corner)
          .constraintSize({ minHeight: 48 }).enabled(!this.locked)
          .accessibilitySelected(this.choices.includes(option.label))
          .accessibilityText((this.choices.includes(option.label) ? '已选，' : '未选，') + option.label + '，' + option.description)
          .onClick(() => this.choose(option.label))
      }, (option: ApprovalOption) => option.label)
      if (this.question!.custom) {
        TextArea({ text: this.text, placeholder: this.question!.options.length ? '自行填写' : '输入回答' })
          .width('100%').constraintSize({ minHeight: PageMetrics.touch, maxHeight: PageMetrics.editorLimit }).padding(PageMetrics.control)
          .enterKeyType(EnterKeyType.NEW_LINE)
          .fontSize(TypeScale.body).lineHeight(TypeScale.compactLine).fontColor($r('app.color.ink')).backgroundColor($r('app.color.panel'))
          .borderRadius(PageMetrics.corner).enabled(!this.locked).accessibilityText(this.question!.title)
          .onChange((text: string) => this.write(text))
      }
    }.width('100%').alignItems(HorizontalAlign.Start)
      .onTouch((event: TouchEvent) => { if (event.type === TouchType.Down) { event.stopPropagation(); } })
  }
}

@Component
export struct ApprovalPanel {
  card: Approval | null = null;
  targetTitle: string = '';
  loadBase: (card: Approval) => Promise<ArrayBuffer | null> = async () => null;
  private expiryTimer: number = -1;
  @State expired: boolean = false;
  private checkExpiry(): void {
    const card = this.card;
    if (!this.active || !card?.sketch) { return; }
    const remaining = card.expires * 1000 - Date.now();
    if (remaining > 0) {
      this.expiryTimer = setTimeout(() => this.checkExpiry(), Math.min(remaining, 30000));
      return;
    }
    this.expired = true; this.drawing = false; this.underlay = null;
    card.clearSketch();
    this.preview?.release(); this.preview = null;
    this.message = '草图请求已过期，可用文字回答';
  }
  private underlay: ArrayBuffer | null = null;
  @State loadingBase: boolean = false;
  private async draw(): Promise<void> {
    const owner = this.card;
    if (!owner || this.loadingBase || this.locked || !this.active) { return; }
    this.message = ''; this.underlay = null;
    if (owner.annotateLast && !owner.png && !owner.sketchDraft) {
      this.loadingBase = true;
      try { this.underlay = await this.loadBase(owner); }
      catch { this.underlay = null; }
      finally { this.loadingBase = false; }
      if (!this.underlay) {
        this.message = '无法核对上张图片，请在画布中自行选择底图。';
        try { this.getUIContext().getPromptAction().showToast({ message: this.message }); } catch {}
      }
    }
    if (this.active && this.card === owner && !this.locked && owner.expires*1000 > Date.now()) { this.drawing = true; }
    else { this.message = '请求已变化或过期'; }
  }
  @State drawing: boolean = false;
  @State preview: image.PixelMap | null = null;
  @State detail: string = '';
  private leaveBoard: () => void = () => {};
  private active: boolean = true;
  private async showPng(png: ArrayBuffer): Promise<void> {
    let source: image.ImageSource | null = null;
    try {
      source = image.createImageSource(png);
      const map = await source.createPixelMap();
      if (this.active && this.card?.png === png) { this.preview?.release(); this.preview = map; }
      else { map.release(); }
    } catch { this.message = '无法预览，请重新绘制'; }
    finally { source?.release(); }
  }
  aboutToDisappear(): void { this.active = false; clearTimeout(this.expiryTimer); this.underlay = null; this.preview?.release(); this.preview = null; }
  private sendSketch(decline: boolean): void {
    const card = this.card;
    if (!card || this.locked || !this.active) { return; }
    const answers: ArchiveObject = {};
    if (!decline && card.sketchDraft) { this.message = '还有未完成的笔迹，请先继续绘制或放弃修改'; return; }
    const withPicture = !decline && !!card.png;
    if (withPicture && (!this.preview || Date.now() >= card.expires * 1000)) {
      this.message = '草图已过期或预览尚未就绪，请核对原问题'; return;
    }
    if (!decline && !withPicture && !this.detail.trim()) { this.message = '请绘图或填写文字说明'; return; }
    answers[card.questions[0].id] = [decline ? '暂不提供' :
      (withPicture ? '请根据关联草图 ' + card.sketch + ' 继续原任务。' : '') + this.detail.trim()];
    const response: ArchiveObject = { 'answers': answers };
    if (withPicture) { response['sketch'] = card.sketch; response['submission'] = card.submission; }
    this.submit(card,response);
  }
  embeddedTitle: boolean = false;
  @Prop bodySize: number = 17;
  @Prop codeSize: number = 13;
  @Prop leading: number = 1.65;
  @Prop locked: boolean = false;
  submit: (card: Approval, response: ArchiveObject) => void = () => {};
  @State message: string = '';
  @Prop planVisible: boolean = false;
  @State revising: boolean = false;
  @State editingPlan: boolean = false;
  @State planText: string = '';
  private openPlan(edit: boolean): void {
    if (!this.card?.plan || this.locked) { return; }
    this.editingPlan = edit; this.message = '';
    this.planText = this.card.plan;
    this.revising = true;
  }
  @State feedback: string = '';
  aboutToAppear(): void {
    this.active = true; this.detail = this.card?.questions[0]?.text || '';
    this.expired = false; this.checkExpiry();
    if (this.card?.png) { this.showPng(this.card.png); }
    this.feedback = this.card?.feedback || '';
    this.revising = false;
  }
  private revise(text: string): void {
    if (!this.card?.plan || this.locked) { return; }
    this.feedback = text; this.card.feedback = text;
  }
  private skip(question: ApprovalQuestion): void {
    if (!this.card?.asynchronous || this.locked || !this.card.questions.some((q: ApprovalQuestion) => q.id === question.id)) { return; }
    this.submit(this.card, { 'action': 'skip', 'questionId': question.id });
  }
  private respond(choice: string, editedPlan: string | null = null): void {
    if (!this.card || this.locked) { return; }
    try {
      const response = this.card.reply(choice, editedPlan);
      this.message = ''; this.submit(this.card, response);
    } catch (e) { this.message = (e as Error).message; }
  }
  build() {
    Column({ space: PageMetrics.control }) {
      if (this.card) {
        if (!this.embeddedTitle && !this.card.plan) {
          Text(this.card.title).fontSize(this.card.plan || this.card.questions.length ? TypeScale.note : TypeScale.section)
            .fontWeight(TypeScale.bodyWeight).lineHeight(this.card.plan || this.card.questions.length ?
              TypeScale.noteLine : TypeScale.headerLine)
            .fontColor(this.card.plan || this.card.questions.length ? $r('app.color.subtle') : $r('app.color.ink'))
            .width('100%').wordBreak(WordBreak.BREAK_ALL)
        }
        if (this.card.plan && !this.planVisible) {
          Scroll() {
            ReadingMessage({ bodySize: this.bodySize, codeSize: this.codeSize, leading: this.leading, item: new ReadingRow({ 'role': 'assistant', 'text': this.card.plan }) })
          }.width('100%').constraintSize({ maxHeight: 320 }).align(Alignment.Start)
            .nestedScroll({ scrollForward: NestedScrollMode.SELF_FIRST, scrollBackward: NestedScrollMode.SELF_FIRST })
        }
        ForEach(this.card.details, (detail: ApprovalDetail) => {
          Column({ space: 4 }) {
            Text(detail.label).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.subtle'))
            if (detail.paths.length) {
              ForEach(detail.paths, (path: string) => {
                Row({ space: PageMetrics.pair }) {
                  Text('•').fontSize(TypeScale.note).lineHeight(TypeScale.compactLine)
                    .fontColor($r('app.color.subtle')).accessibilityLevel('no')
                  Text(path).fontSize(TypeScale.body).lineHeight(TypeScale.compactLine).fontFamily('monospace')
                    .fontColor($r('app.color.ink')).copyOption(CopyOptions.LocalDevice)
                    .layoutWeight(1).wordBreak(WordBreak.BREAK_ALL)
                }.width('100%').alignItems(VerticalAlign.Top)
              }, (path: string, index: number) => String(index) + ':' + path)
            } else {
              Text(detail.text).fontSize(TypeScale.body).lineHeight(TypeScale.bodyLine)
                .fontColor($r('app.color.ink')).copyOption(CopyOptions.LocalDevice)
                .width('100%').wordBreak(WordBreak.BREAK_ALL)
            }
          }.width('100%').alignItems(HorizontalAlign.Start)
        }, (detail: ApprovalDetail) => detail.label)
        ForEach(this.card.questions, (question: ApprovalQuestion) => {
          Column({ space: PageMetrics.pair }) {
            if (this.card?.sketch) {
              Text(this.targetTitle).fontColor($r('app.color.subtle')).fontSize(14)
              Text(question.title).fontColor($r('app.color.ink')).fontSize(17)
              if (this.preview) { Image(this.preview).width('100%').height(160).objectFit(ImageFit.Contain).accessibilityText('草图回答预览') }
              ActionButton({ label: this.loadingBase ? '核对底图' : this.card.sketchDraft ? '继续未完成的草图' : this.preview ? '继续标注' : this.card.annotateLast ? '标注本会话上张图片' : '绘制回答',
                secondary: true, available: !this.expired && !this.locked && !this.loadingBase, action: () => this.draw() })
                .bindContentCover(this.drawing, this.board(), {
                  enableSafeArea: true, backgroundColor: $r('app.color.paper'), transition: Motion.enter(Motion.cover, 0, 18),
                  onWillDismiss: () => this.leaveBoard()
                })
              TextArea({ text: this.detail, placeholder: '文字说明' }).maxLength(16000).constraintSize({ minHeight: 48, maxHeight: 128 })
                .enabled(!this.locked).onChange((text: string) => { this.detail = text; question.edit(text); })
              if (this.card.sketchDraft && !this.drawing) {
                Text('已保留上次中断的笔迹。继续绘制后可完成或取消本次修改。')
                  .fontSize(TypeScale.note).fontColor($r('app.color.subtle'))
              }
              if (this.preview && !this.card.sketchDraft) {
                ActionButton({ label: '移除草图，改用文字', quiet: true, available: !this.locked,
                  action: () => {
                    this.card?.clearSketch();
                    this.preview?.release(); this.preview = null;
                  } })
                Text(this.card.asynchronous ? '图片将作为关联消息发送至本对话。' : '图片将在本对话排队，结束提问等待后继续。')
                  .fontColor($r('app.color.subtle')).fontSize(14)
              }
            } else { QuestionField({ question: question, locked: this.locked }) }
            if (this.card?.asynchronous && (!this.embeddedTitle || this.card.questions.length > 1)) {
              ActionButton({ label: '跳过此题', secondary: true, available: !this.locked, action: () => this.skip(question) })
            }
          }.alignItems(HorizontalAlign.Start).width('100%')
        }, (question: ApprovalQuestion) => question.id)
        if (this.message && !this.revising) {
          Text(this.message).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.danger')).width('100%')
        }
        if (this.locked) {
          Text('正在核对请求').fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.subtle'))
        } else if (this.card.plan) {
          Row({ space: PageMetrics.pair }) {
            ActionButton({ label: '编辑计划', quiet: true, secondary: true, available: !this.feedback.trim(),
              action: () => this.openPlan(true) })
            Blank()
            ActionButton({ label: '继续修改', secondary: true, action: () => this.openPlan(false) })
            ActionButton({ label: '执行计划', available: !this.feedback.trim(), action: () => this.respond('implement') })
          }.width('100%')
            .bindSheet(this.revising, this.feedbackSheet(), {
              height: this.editingPlan ? '78%' : 292, showClose: false, dragBar: false, backgroundColor: $r('app.color.paper'),
              onWillDismiss: (request: DismissSheetAction) => { this.revising = false; request.dismiss(); }
            })
        } else {
          Flex({ wrap: FlexWrap.Wrap, alignItems: ItemAlign.Center,
            space: { main: LengthMetrics.vp(PageMetrics.pair), cross: LengthMetrics.vp(PageMetrics.pair) } }) {
            if (this.card.sketch) {
              ActionButton({ label: '暂不提供', secondary: true, action: () => this.sendSketch(true) })
              ActionButton({ label: '发送回答', action: () => this.sendSketch(false) })
            } else if (this.card.questions.length) {
              if (this.embeddedTitle && this.card.asynchronous && this.card.questions.length === 1) {
                ActionButton({ label: '跳过此题', secondary: true, action: () => this.skip(this.card!.questions[0]) })
              }
              ActionButton({ label: '提交回答', action: () => this.respond('answer') })
            }
            ForEach(this.card.decisions, (choice: string) => {
              ActionButton({ label: choice === 'accept' ? '本次允许' : choice === 'decline' ? '拒绝' : '取消请求',
                secondary: choice !== 'accept', quiet: choice === 'cancel', action: () => this.respond(choice) })
            }, (choice: string) => choice)
          }.width('100%')
        }
      }
    }.width('100%').alignItems(HorizontalAlign.Start)
      .onTouch((event: TouchEvent) => { if (event.type === TouchType.Down) { event.stopPropagation(); } })
  }
  @Builder
  private board() {
    SketchBoard({ initial: this.card?.png ?? this.underlay, resume: this.card?.sketchDraft ?? null,
      remember: doc => {
        if (this.active && this.drawing && this.card && this.card.expires * 1000 > Date.now()) { this.card.sketchDraft = doc; }
      }, back: handler => { this.leaveBoard = handler; },
      close: () => {
        if (this.card) { this.card.sketchDraft = null; }
        this.drawing = false; this.underlay = null;
      }, finish: data => {
        if (!this.card || !this.active || !this.drawing || this.card.expires * 1000 <= Date.now()) { return; }
        this.preview?.release(); this.preview = null; this.underlay = null;
        this.card.sketchDraft = null; this.card.png = data; this.card.submission = util.generateRandomUUID().toLowerCase();
        this.card.uploading = false; this.drawing = false; this.showPng(data);
      } })
  }
  @Builder
  private feedbackSheet() {
    Scroll() {
      Column({ space: PageMetrics.control }) {
        Text(this.editingPlan ? '编辑并执行计划' : '修改计划').fontSize(TypeScale.section).fontWeight(TypeScale.bodyWeight)
          .lineHeight(TypeScale.headerLine).fontColor($r('app.color.ink')).width('100%')
        if (this.editingPlan) {
          TextArea({ text: this.planText, placeholder: '计划正文' }).width('100%').height('72%')
            .padding(PageMetrics.control).enterKeyType(EnterKeyType.NEW_LINE).fontSize(TypeScale.body)
            .lineHeight(TypeScale.bodyLine).fontColor($r('app.color.ink')).backgroundColor($r('app.color.panel'))
            .borderRadius(PageMetrics.corner).enabled(!this.locked).accessibilityText('计划正文')
            .onChange((text: string) => { this.planText = text; })
          if (this.message) {
            Text(this.message).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.danger')).width('100%')
          }
          Row() {
            ActionButton({ label: '取消', secondary: true, quiet: true, action: () => { this.revising = false; } })
            Blank()
            ActionButton({ label: '执行计划', available: !this.locked && !!this.planText.trim() && this.planText.length <= 99000,
              action: () => {
                if (!this.card || this.locked) { return; }
                this.respond('implement', this.planText);
              } })
          }.width('100%')
        } else {
          TextArea({ text: this.feedback, placeholder: '希望怎样修改计划？' })
            .width('100%').height(122).padding(PageMetrics.control).enterKeyType(EnterKeyType.NEW_LINE)
            .fontSize(TypeScale.body).lineHeight(TypeScale.compactLine).fontColor($r('app.color.ink'))
            .backgroundColor($r('app.color.panel')).borderRadius(PageMetrics.corner)
            .enabled(!this.locked).accessibilityText('计划修改意见').onChange((text: string) => this.revise(text))
          if (this.message) {
            Text(this.message).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.danger')).width('100%')
          }
          Row({ space: PageMetrics.pair }) {
            ActionButton({ label: '取消', secondary: true, quiet: true, action: () => {
              this.revise(''); this.message = ''; this.revising = false;
            } })
            Blank()
            ActionButton({ label: '提交修改意见', available: !this.locked && !!this.feedback.trim(),
              action: () => this.respond('revise') })
          }.width('100%')
        }
      }.width('100%').padding(PageMetrics.group)
    }.width('100%').align(Alignment.TopStart)
  }
}
