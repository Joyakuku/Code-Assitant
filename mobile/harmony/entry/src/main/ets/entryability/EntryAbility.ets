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
  onForeground(): void { this.context.eventHub.emit('bridge-foreground', true); }
  onBackground(): void { SessionWindow.current?.close(); this.context.eventHub.emit('bridge-foreground', false); }
  onWindowStageDestroy(): void {
    SessionWindow.current?.close(); SessionWindow.stage = null;
  }
  onWindowStageCreate(windowStage: window.WindowStage): void {
    SessionWindow.stage = windowStage;
    windowStage.loadContent('pages/Index', (error) => {
      if (!error.code) {
        // Keep the editor toolbar inside the viewport while the IME is open.
        windowStage.getMainWindowSync().getUIContext().setKeyboardAvoidMode(KeyboardAvoidMode.RESIZE);
      }
    });
  }
}
