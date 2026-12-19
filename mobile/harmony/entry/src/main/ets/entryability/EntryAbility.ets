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
  onForeground(): void { SessionRuntime.shared.visibility(true); this.context.eventHub.emit('bridge-foreground', true); }
  onBackground(): void { SessionRuntime.shared.visibility(false); SessionWindow.current?.close(); this.context.eventHub.emit('bridge-foreground', false); }
  private stage: window.WindowStage | null = null;
  onWindowStageDestroy(): void {
    if (!this.stage || this.stage !== SessionWindow.stage) { return; }
    this.stage = null;
    SessionRuntime.shared.destroy(); SessionWindow.current?.close(); SessionWindow.stage = null;
  }
  onWindowStageCreate(windowStage: window.WindowStage): void {
    this.stage = windowStage; SessionWindow.stage = windowStage;
    windowStage.loadContent('pages/Index', (error) => {
      if (!error.code && SessionWindow.stage === windowStage) {
        // Keep the editor toolbar inside the viewport while the IME is open.
        windowStage.getMainWindowSync().getUIContext().setKeyboardAvoidMode(KeyboardAvoidMode.RESIZE);
      }
    });
  }
}
