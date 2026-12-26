import { SessionWindow } from '../services/SessionWindow';
import { NativeReadingPage } from './ReadingPage';
import { ActionButton } from './ActionButton';
import { TypeScale, PageMetrics } from './TypeScale';

@Entry
@Component
struct ConversationWindow {
  private view: SessionWindow | null = SessionWindow.current;
  private back: () => void = () => { this.view?.close(); };
  onBackPress(): boolean { this.back(); return true; }
  build() {
    Column() {
      Row() {
        Text('只读 · 此窗口不会切换主聊').fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.subtle')).layoutWeight(1)
        ActionButton({ label: '关闭', quiet: true, action: () => this.view?.close() })
      }.width('100%').padding({ left: PageMetrics.inset, right: PageMetrics.pair })
      Divider().color($r('app.color.separator'))
      if (this.view) {
        Column() {
          NativeReadingPage({ readingOnly: true, auxiliary: true, initialProof: this.view.proof,
            windowCurrent: () => !!this.view && this.view === SessionWindow.current,
            online: this.view.reader, display: this.view.display, registerBack: (handler) => { this.back = handler; },
            close: () => this.view?.close(), unavailable: () => this.view?.close(), reject: () => this.view?.close() })
        }.layoutWeight(1).width('100%')
      }
    }.width('100%').height('100%').backgroundColor($r('app.color.paper')).borderRadius(20).clip(true)
  }
}
