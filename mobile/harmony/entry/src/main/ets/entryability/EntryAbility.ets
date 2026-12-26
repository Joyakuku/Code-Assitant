import { SessionRuntime } from '../services/SessionRuntime';
import { SessionWindow } from '../services/SessionWindow';
import { UIAbility, Want, AbilityConstant } from '@kit.AbilityKit';
import { webview } from "@kit.ArkWeb";
import { NotificationRoute } from '../services/NotificationRoute';
import { KeyboardAvoidMode, window } from '@kit.ArkUI';

export default class EntryAbility extends UIAbility {
  onCreate(want: Want, _launchParam: AbilityConstant.LaunchParam): void { webview.WebviewController.initializeWebEngine(); NotificationRoute.receive(want); }
  onNewWant(want: Want, _launchParam: AbilityConstant.LaunchParam): void {
    NotificationRoute.receive(want); this.context.eventHub.emit('bridge-notification');
  }
  onMemoryLevel(_level: AbilityConstant.MemoryLevel): void {
    this.context.eventHub.emit('bridge-memory');
  }
  onForeground(): void {
    SessionRuntime.shared.visibility(true);
    this.checkFocus();
    this.context.eventHub.emit('bridge-foreground', true);
  }
  onBackground(): void { SessionRuntime.shared.visibility(false); SessionWindow.current?.close(); this.context.eventHub.emit('bridge-foreground', false); }
  private stage: window.WindowStage | null = null;
  private mainWindow: window.Window | null = null;
  private removeSignals: (() => void) | null = null;
  private watchWindow(main: window.Window): void {
    const current = (): boolean => this.mainWindow === main && this.stage === SessionWindow.stage;
    const event = (value: window.WindowEventType): void => {
      if (!current()) { return; }
      if (value === window.WindowEventType.WINDOW_ACTIVE) { this.checkFocus(); }
      if (value === window.WindowEventType.WINDOW_INACTIVE || value === window.WindowEventType.WINDOW_HIDDEN) {
        SessionRuntime.shared.windowFocus(false);
      }
    };
    const keyboard = (height: number): void => {
      if (!current()) { return; }
      // The page can attach after WINDOW_ACTIVE and retire the old lease.
      // Verify this exact native window before accepting a newly open IME.
      if (height > 0) { this.checkFocus(); }
      SessionRuntime.shared.keyboardHeight(height);
    };
    this.mainWindow = main;
    this.removeSignals = () => {
      try { main.off('windowEvent', event); } catch {}
      try { main.off('keyboardHeightChange', keyboard); } catch {}
    };
    try {
      main.on('windowEvent', event);
      main.on('keyboardHeightChange', keyboard);
      this.checkFocus();
    } catch { this.detachWindow(); }
  }
  private checkFocus(): void {
    if (!this.mainWindow || this.stage !== SessionWindow.stage) { return; }
    try { if (this.mainWindow.isFocused()) { SessionRuntime.shared.windowFocus(true); } }
    catch { /* No positive window evidence. Wait for a user gesture. */ }
  }
  private detachWindow(): void {
    this.mainWindow = null;
    this.removeSignals?.(); this.removeSignals = null;
  }
  onWindowStageDestroy(): void {
    this.detachWindow();
    if (!this.stage || this.stage !== SessionWindow.stage) { return; }
    this.stage = null;
    SessionRuntime.shared.destroy(); SessionWindow.current?.close(); SessionWindow.stage = null;
  }
  onWindowStageCreate(windowStage: window.WindowStage): void {
    this.detachWindow();
    this.stage = windowStage; SessionWindow.stage = windowStage;
    windowStage.loadContent('pages/Index', (error) => {
      if (!error.code && SessionWindow.stage === windowStage) {
        // Keep the editor toolbar inside the viewport while the IME is open.
        const main = windowStage.getMainWindowSync();
        main.getUIContext().setKeyboardAvoidMode(KeyboardAvoidMode.RESIZE);
        this.watchWindow(main);
      }
    });
  }
}
