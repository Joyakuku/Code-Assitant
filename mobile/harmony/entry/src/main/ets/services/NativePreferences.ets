import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';

export class NativePreferences {
  private prefs: preferences.Preferences | undefined = undefined;
  async init(context: common.Context): Promise<void> {
    this.prefs = await preferences.getPreferences(context, 'bridge_phone_settings');
  }
  // Local rollback choices are deliberately outside the Web display API.
  // Missing keys preserve the upgrade behavior. A corrupt value grants nothing.
  private savingRecovery: boolean = false;
  private uncertain: Set<string> = new Set();
  private recoveryKey(name: string): string {
    if (!['preview', 'delta', 'compose'].includes(name)) { throw new Error('未知选项'); }
    return 'native-recovery-v1:' + name;
  }
  recoveryUnconfirmed(name: string): boolean { return this.uncertain.has(name); }
  enabled(name: string): boolean {
    if (!this.prefs || this.uncertain.has(name)) { return false; }
    try { return this.prefs.getSync(this.recoveryKey(name), true) === true; }
    catch { return false; }
  }
  async setEnabled(name: string, expected: boolean, enabled: boolean): Promise<void> {
    const key = this.recoveryKey(name);
    if (!this.prefs || this.savingRecovery || this.uncertain.has(name) || expected === enabled ||
        this.enabled(name) !== expected) { throw new Error('请重新核对选项'); }
    this.savingRecovery = true;
    // A changed value is already visible in the process cache before flush.
    // Never use that cache as a receipt after a timeout, even on a late success.
    this.uncertain.add(name);
    let timer: number = -1;
    try {
      this.prefs.putSync(key, enabled);
      const expiry = new Promise<void>((_resolve, reject) => {
        timer = setTimeout(() => { reject(new Error('保存超时')); }, 4000);
      });
      await Promise.race([this.prefs.flush(), expiry]);
      if (this.prefs.getSync(key, !enabled) !== enabled) { throw new Error('保存未确认'); }
      this.uncertain.delete(name);
    } catch {
      throw new Error('结果待确认，本次运行已停用该项。下次启动后请核对。');
    } finally {
      if (timer !== -1) { clearTimeout(timer); }
      this.savingRecovery = false;
    }
  }
  read(key: string, scope: string = ''): string {
    if (!['appearance', 'composer-preferences', 'theme', 'language'].includes(key) || !this.prefs) { return ''; }
    if (['appearance', 'composer-preferences'].includes(key)) {
      if (!scope) { return ''; }
      key = 'display:' + scope + ':' + key;
    }
    return this.prefs.getSync(key, '') as string;
  }
  async save(key: string, value: string, scope: string = ''): Promise<void> {
    if (!this.prefs || !['appearance', 'composer-preferences', 'theme', 'language'].includes(key) || value.length > 65536) {
      throw new Error('无法保存设置');
    }
    if (['appearance', 'composer-preferences'].includes(key)) {
      if (!scope) { throw new Error('请先验证电脑身份'); }
      key = 'display:' + scope + ':' + key;
    }
    // Legacy global bytes are retained, but cannot be attributed to a gateway.
    // The server's display-preferences contract restores the verified setting.
    this.prefs.putSync(key, value); await this.prefs.flush();
  }
}
