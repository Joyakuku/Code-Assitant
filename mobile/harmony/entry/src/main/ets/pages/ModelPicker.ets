import { LengthMetrics } from '@kit.ArkUI';
import { effortName, ModelCatalog, ModelOption } from '../services/NativeDraft';
import { ActionButton } from './ActionButton';
import { PageMetrics, TypeScale } from './TypeScale';

@Component
struct ModelChoiceRow {
  @Prop label: string = '';
  @Prop detail: string = '';
  @Prop selected: boolean = false;
  choose: () => void = () => {};

  build() {
    Button({ type: ButtonType.Normal }) {
      Row({ space: PageMetrics.control }) {
        Column({ space: PageMetrics.small }) {
          Text(this.label).fontSize(TypeScale.body).lineHeight(TypeScale.bodyLine)
            .fontWeight(this.selected ? TypeScale.bodyWeight : FontWeight.Regular)
            .fontColor(this.selected ? $r('app.color.accent') : $r('app.color.ink'))
            .wordBreak(WordBreak.BREAK_ALL)
          if (this.detail) {
            Text(this.detail).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine)
              .fontColor($r('app.color.subtle')).wordBreak(WordBreak.BREAK_ALL)
          }
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)
        SymbolGlyph(this.selected ? $r('sys.symbol.checkmark_circle_fill') : $r('sys.symbol.circle'))
          .fontSize(TypeScale.icon).fontColor([this.selected ? $r('app.color.accent') : $r('app.color.subtle')])
          .accessibilityLevel('no')
      }.width('100%')
    }.width('100%').constraintSize({ minHeight: PageMetrics.touch })
      .padding({ left: PageMetrics.control, right: PageMetrics.control, top: PageMetrics.pair, bottom: PageMetrics.pair })
      .borderRadius(PageMetrics.corner).backgroundColor(Color.Transparent)
      .accessibilitySelected(this.selected).accessibilityText(this.label + (this.detail ? '，' + this.detail : ''))
      .onClick(() => this.choose())
  }
}

@Component
export struct ModelPicker {
  effortFirst: boolean = false;
  @State showEfforts: boolean = false;
  currentModel: string = '';
  currentEffort: string = '';
  applyLabel: string = '应用';
  onStepChange: (efforts: boolean) => void = () => {};
  readModels: ((refresh: boolean) => Promise<ModelCatalog>) | null = null;
  applyModel: (catalog: ModelCatalog, model: string, effort: string) => void = () => {};
  private active: boolean = false;
  aboutToAppear(): void { this.active = true; this.showEfforts = this.effortFirst; this.findModels(); }
  aboutToDisappear(): void {
    this.active = false; this.modelRequest++; this.catalog = null; this.option = null; this.modelRows = [];
  }
  @State modelLoading: boolean = false;
  @State modelError: string = '';
  @State catalog: ModelCatalog | null = null;
  @State option: ModelOption | null = null;
  @State strength: string = '';
  @State filter: string = '';
  @State modelRows: ModelOption[] = [];
  @State modelOffset: number = 0;
  private modelRequest: number = 0;

  private filterModels(text: string): void {
    this.filter = text; this.modelOffset = 0;
    const key = text.trim().toLowerCase();
    this.modelRows = this.catalog?.rows.filter((row: ModelOption) =>
      !key || (row.id + ' ' + row.name).toLowerCase().includes(key)) || [];
  }
  private setStep(efforts: boolean): void {
    if (!this.active) { return; }
    this.showEfforts = efforts && !!this.option;
    this.onStepChange(this.showEfforts);
  }
  private selectModel(row: ModelOption): void {
    const match = this.catalog?.rows.find((item: ModelOption) => item.id === row.id);
    if (!this.active || !this.catalog || !match) { return; }
    const desired = this.option?.id === match.id ? this.strength : this.catalog.effort;
    this.option = match;
    this.strength = match.efforts.includes(desired) ? desired : match.preferred;
  }
  private chooseModel(row: ModelOption): void {
    if (this.modelLoading || !this.modelRows.some((item: ModelOption) => item.id === row.id)) { return; }
    this.selectModel(row);
    if (this.option?.id === row.id) { this.setStep(true); }
  }
  private chooseEffort(value: string): void {
    if (this.active && this.showEfforts && !this.modelLoading && this.option?.efforts.includes(value)) {
      this.strength = value;
    }
  }
  private confirm(): void {
    if (this.active && !this.modelLoading && this.catalog && this.option && this.catalog.allows(this.option.id, this.strength)) {
      this.applyModel(this.catalog, this.option.id, this.strength);
    }
  }
  private async findModels(refresh: boolean = false): Promise<void> {
    if (!this.active || !this.readModels) { return; }
    const request = ++this.modelRequest;
    const previous = this.option?.id, effort = this.strength;
    this.modelLoading = true; this.modelError = ''; this.option = null; this.catalog = null; this.modelRows = [];
    try {
      const catalog = await this.readModels(refresh);
      if (!this.active || request !== this.modelRequest) { return; }
      this.catalog = catalog;
      const selected = catalog.rows.find((item: ModelOption) => item.id === (previous || catalog.model));
      if (selected) {
        this.selectModel(selected);
        if (previous && selected.efforts.includes(effort)) { this.strength = effort; }
      }
      this.filterModels(catalog.rows.length > 8 ? this.filter : '');
      const position = this.modelRows.findIndex((item: ModelOption) => item.id === selected?.id);
      if (position >= 0) { this.modelOffset = Math.floor(position / 8) * 8; }
      this.setStep(this.showEfforts);
      if (!catalog.fresh) { this.modelError = '目录尚未更新，请刷新后再应用'; }
    } catch {
      if (this.active && request === this.modelRequest) { this.modelError = '无法核对模型，请刷新后重试'; }
    } finally { if (request === this.modelRequest) { this.modelLoading = false; } }
  }

  build() {
    Column() {
      if (this.modelLoading || this.modelError) {
        Text(this.modelLoading ? '正在核对模型' : this.modelError).width('100%')
          .fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.subtle'))
          .padding({ top: PageMetrics.pair, bottom: PageMetrics.pair })
      }
      if (this.catalog) {
        if (this.showEfforts && this.option) {
          Button({ type: ButtonType.Normal }) {
            Row({ space: PageMetrics.pair }) {
              SymbolGlyph($r('sys.symbol.chevron_down')).rotate({ angle: 90 })
                .fontSize(TypeScale.inlineIcon).fontColor([$r('app.color.subtle')]).accessibilityLevel('no')
              Text(this.option.name).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine)
                .fontColor($r('app.color.subtle')).wordBreak(WordBreak.BREAK_ALL).layoutWeight(1)
            }.width('100%')
          }.width('100%').constraintSize({ minHeight: PageMetrics.touch })
            .padding({ left: PageMetrics.control, right: PageMetrics.control, top: PageMetrics.pair, bottom: PageMetrics.pair })
            .backgroundColor(Color.Transparent).borderRadius(PageMetrics.corner)
            .accessibilityText('返回模型列表，' + this.option.name).onClick(() => this.setStep(false))
          if (this.option.efforts.length) {
            ForEach(this.option.efforts, (value: string) => {
              ModelChoiceRow({ label: effortName(value) || value, selected: this.strength === value,
                choose: () => this.chooseEffort(value) })
            }, (value: string) => value)
          } else {
            Text('思考强度由原客户端决定').width('100%').fontSize(TypeScale.note).lineHeight(TypeScale.noteLine)
              .fontColor($r('app.color.subtle')).padding(PageMetrics.control)
          }
        } else {
          if (this.catalog.rows.length > 8) {
            Search({ value: this.filter, placeholder: '搜索模型名称或编号' }).width('100%').constraintSize({ minHeight: PageMetrics.touch })
              .onChange((text: string) => this.filterModels(text))
          }
          if (!this.modelRows.length) {
            Text(this.catalog.rows.length ? '没有匹配的模型' : '当前接入没有提供可用模型').width('100%')
              .fontSize(TypeScale.body).lineHeight(TypeScale.bodyLine).fontColor($r('app.color.subtle')).padding(PageMetrics.control)
          }
          ForEach(this.modelRows.slice(this.modelOffset, this.modelOffset + 8), (row: ModelOption) => {
            ModelChoiceRow({ label: row.name, detail: row.name === row.id ? '' : row.id,
              selected: this.option?.id === row.id, choose: () => this.chooseModel(row) })
          }, (row: ModelOption) => JSON.stringify([this.catalog?.stamp, row.id]))
          if (this.modelRows.length > 8) {
            Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.SpaceBetween, space: { main: LengthMetrics.vp(PageMetrics.pair) } }) {
              ActionButton({ label: '上一页', secondary: true, quiet: true, available: this.modelOffset > 0,
                action: () => { this.modelOffset = Math.max(0, this.modelOffset - 8); } })
              ActionButton({ label: '下一页', secondary: true, quiet: true, available: this.modelOffset + 8 < this.modelRows.length,
                action: () => { if (this.modelOffset + 8 < this.modelRows.length) { this.modelOffset += 8; } } })
            }.width('100%')
          }
        }
      }
      Divider().color($r('app.color.separator')).margin({ top: PageMetrics.pair, bottom: PageMetrics.pair })
      Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.SpaceBetween, alignItems: ItemAlign.Center,
        space: { main: LengthMetrics.vp(PageMetrics.pair), cross: LengthMetrics.vp(PageMetrics.pair) } }) {
        ActionButton({ label: '刷新', symbol: $r('sys.symbol.arrow_clockwise'), quiet: true, available: !this.modelLoading,
          action: () => { this.findModels(true); } })
        ActionButton({ label: this.applyLabel, available: !this.modelLoading && !!this.catalog && !!this.option &&
          this.catalog.allows(this.option.id, this.strength), action: () => this.confirm() })
      }.width('100%')
    }.width('100%').alignItems(HorizontalAlign.Start)
  }
}
