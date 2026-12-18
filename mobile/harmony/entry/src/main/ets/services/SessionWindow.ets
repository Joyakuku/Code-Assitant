import { window } from '@kit.ArkUI';
import { OnlineReader, ReaderSnapshot } from './OnlineReader';

// One auxiliary reader per ability. Never transfer the primary editor or its subscription.
export class SessionWindow {
  static stage: window.WindowStage | null = null;
  static current: SessionWindow | null = null;
  reader: OnlineReader;
  proof: ReaderSnapshot;
  display: Record<string, string>;
  private child: window.Window | null = null;
  constructor(reader: OnlineReader, proof: ReaderSnapshot, display: Record<string, string>) {
    this.reader = reader; this.proof = proof; this.display = display;
  }
  close(): void {
    if (SessionWindow.current === this) { SessionWindow.current = null; }
    this.reader.cancel();
    this.child?.destroyWindow().catch(() => {});
    this.child = null;
  }
  async open(active: () => boolean): Promise<void> {
    const stage = SessionWindow.stage;
    if (!stage || !active() || !this.proof.page) { throw new Error('无法打开窗口'); }
    SessionWindow.current?.close();
    SessionWindow.current = this;
    const check = (): void => {
      if (!active() || SessionWindow.current !== this) { throw new Error('窗口已关闭'); }
    };
    try {
      const main = stage.getMainWindowSync(), rect = main.getWindowProperties().windowRect;
      const child = await stage.createSubWindow('Conversation' + Date.now());
      this.child = child; check();
      const width = Math.floor(rect.width * 0.86), height = Math.floor(rect.height * 0.78);
      await child.resize(width, height); check();
      await child.moveWindowTo(rect.left + Math.floor((rect.width - width) / 2), rect.top + Math.floor((rect.height - height) / 2));
      check();
      await child.setUIContent('pages/ConversationWindow'); check();
      await child.showWindow(); check();
    } catch {
      this.close(); throw new Error('此窗口模式暂时无法打开新窗口');
    }
  }
}
