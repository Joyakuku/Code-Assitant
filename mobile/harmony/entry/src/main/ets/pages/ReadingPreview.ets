import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { webview } from '@kit.ArkWeb';
import { ReadingShell } from '../services/ReadingShell';
import { ReadingBlock } from '../services/ArchiveReader';
import { PageHeading } from './VisualFrame';
import { PageMetrics, TypeScale } from './TypeScale';

@Component
export struct ReadingPreview {
  block: ReadingBlock = new ReadingBlock('', '');
  bodySize: number = 17;
  close: () => void = () => {};
  current: () => boolean = () => false;
  @State state: string = 'loading';
  private shell: ReadingShell | null = null;
  private controller: webview.WebviewController = new webview.WebviewController();
  private started: boolean = false;
  private mounted: boolean = false;
  private timeout: number = -1;
  private foreground = (active: boolean): void => { if (!active) { this.dismiss(); } };
  aboutToAppear(): void {
    this.mounted = true;
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    context.eventHub.on('bridge-foreground', this.foreground);
    this.shell = new ReadingShell(context, this.block.preview === 'mermaid');
    this.timeout = setTimeout(() => this.fail(), this.block.preview === 'mermaid' ? 15000 : 6000);
  }
  aboutToDisappear(): void {
    this.mounted = false; clearTimeout(this.timeout);
    (this.getUIContext().getHostContext() as common.UIAbilityContext).eventHub.off('bridge-foreground', this.foreground);
  }
  private dismiss(): void {
    if (!this.mounted) { return; }
    this.mounted = false; clearTimeout(this.timeout); this.close();
  }
  private fail(): void {
    if (!this.mounted) { return; }
    clearTimeout(this.timeout); this.state = 'failed';
  }
  private ready(title: string): void {
    if (!this.mounted || !this.started || this.state !== 'loading') { return; }
    if (!this.current()) { this.dismiss(); return; }
    if (title === 'preview-failed') { this.fail(); }
    if (title === 'preview-ready') { clearTimeout(this.timeout); this.state = 'ready'; }
  }
  private async render(): Promise<void> {
    if (!this.mounted || this.started || this.state !== 'loading') { return; }
    if (!this.current()) { this.dismiss(); return; }
    this.started = true;
    try {
      if (this.controller.getUrl() !== ReadingShell.PAGE) { this.fail(); return; }
      const ui = this.getUIContext();
      const size = Math.max(10, Math.min(80, ui.px2vp(ui.fp2px(this.bodySize))));
      const dark = (ui.getHostContext() as common.UIAbilityContext).config.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
      const result = await this.controller.runJavaScript('location.href===' + JSON.stringify(ReadingShell.PAGE) +
        '&&window.startPreview?.(' + JSON.stringify(this.block.preview) + ',' + JSON.stringify(this.block.text) + ',' + size + ',' + dark + ')');
      if (result !== 'true') { this.fail(); }
    } catch { this.fail(); }
  }
  build() {
    Column({ space: PageMetrics.control }) {
      Scroll() {
        PageHeading({ title: this.block.preview === 'math' ? '公式' : 'Mermaid 图表',
          dismissLabel: '返回', dismiss: () => this.dismiss() }).width('100%')
      }.width('100%').constraintSize({ maxHeight: '32%' })
      if (this.state === 'failed') {
        Scroll() {
          Column({ space: PageMetrics.pair }) {
            Text(this.block.preview === 'math' ? '无法显示公式' : '无法显示图表')
              .fontSize(TypeScale.section).fontColor($r('app.color.ink')).fontWeight(TypeScale.bodyWeight)
            Text('返回后可以查看或复制源码。').textAlign(TextAlign.Center)
              .fontSize(TypeScale.body).lineHeight(TypeScale.bodyLine).fontColor($r('app.color.subtle'))
          }.padding(PageMetrics.group)
        }.width('100%').layoutWeight(1)
      } else {
        Stack() {
          Web({ src: ReadingShell.PAGE, controller: this.controller, incognitoMode: true })
            .height('100%').width('100%').javaScriptAccess(true).domStorageAccess(false).fileAccess(false)
            .multiWindowAccess(false).allowWindowOpenMethod(false).mixedMode(MixedMode.None)
            .geolocationAccess(false).blockNetwork(true).zoomAccess(true)
            .onLoadIntercept(event => !event || !this.shell?.navigation(event.data.getRequestUrl(), event.data.isMainFrame()))
            .onInterceptRequest(event => this.shell!.response(event?.request.getRequestUrl() || '', event?.request.getRequestMethod() || ''))
            .onPageEnd(() => { this.render(); })
            .onTitleReceive(event => { if (event) { this.ready(event.title); } })
            .onErrorReceive(event => { if (event?.request.isMainFrame()) { this.fail(); } })
            .onRenderExited(() => this.fail())
            .onPermissionRequest(event => { event?.request.deny(); })
            .onSslErrorEventReceive(event => { event?.handler.handleCancel(); this.fail(); })
            .onShowFileSelector(() => true).onDownloadStart(() => this.fail())
            .enabled(this.state === 'ready').accessibilityLevel(this.state === 'ready' ? 'auto' : 'no-hide-descendants')
          if (this.state === 'loading') {
            Column({ space: PageMetrics.pair }) {
              LoadingProgress().width(32).height(32).color($r('app.color.accent'))
              Text('正在生成预览').fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.subtle'))
            }.width('100%').height('100%').backgroundColor($r('app.color.paper')).justifyContent(FlexAlign.Center)
          }
        }.width('100%').layoutWeight(1)
      }
    }.width('100%').height('100%').padding(PageMetrics.control).backgroundColor($r('app.color.paper'))
  }
}
