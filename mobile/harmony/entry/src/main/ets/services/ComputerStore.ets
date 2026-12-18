import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import { GatewayUrl } from './GatewayUrl';

export class ComputerStore {
  private prefs: preferences.Preferences | undefined = undefined;

  async init(context: common.Context): Promise<void> {
    this.prefs = await preferences.getPreferences(context, 'bridge_experimental_addresses');
  }

  async requiresHandoff(origin: string, previousBinding: boolean = false): Promise<boolean> {
    if (!this.prefs || GatewayUrl.origin(origin) !== origin) { return true; }
    const key = "native-owner-v1:" + origin;
    if (this.prefs.hasSync(key)) { return this.prefs.getSync(key, "legacy") !== "native"; }
    const legacy = previousBinding || this.list().includes(origin) || this.last() === origin ||
      this.prefs.hasSync('name:' + origin);
    this.prefs.putSync(key, legacy ? "legacy" : "native");
    await this.prefs.flush();
    return legacy;
  }
  list(): string[] {
    if (!this.prefs) { return []; }
    try {
      const values = JSON.parse(this.prefs.getSync('origins', '[]') as string) as string[];
      if (!Array.isArray(values)) { return []; }
      const result: string[] = [];
      for (const value of values) {
        if (typeof value !== 'string') { continue; }
        try {
          const origin = GatewayUrl.origin(value);
          if (!result.includes(origin)) { result.push(origin); }
        } catch { /* Malformed addresses never become bindings. */ }
      }
      return result;
    } catch { return []; }
  }

  last(): string {
    return this.prefs?.getSync('lastConnectedOrigin', '') as string || '';
  }
  async verified(base: string): Promise<void> {
    if (!this.prefs || !this.list().includes(base) || this.last() === base) { return; }
    this.prefs.putSync('lastConnectedOrigin', base);
    await this.prefs.flush();
  }
  label(base: string): string {
    const value = this.name(base);
    return value === base ? base.slice(8).split('.')[0] : value;
  }

  async save(values: string[]): Promise<void> {
    if (!this.prefs) { throw new Error('地址存储尚未就绪'); }
    const origins = values.map((value: string) => GatewayUrl.origin(value));
    if (!origins.includes(this.last())) { this.prefs.deleteSync('lastConnectedOrigin'); }
    this.prefs.putSync('origins', JSON.stringify(origins));
    await this.prefs.flush();
  }

  name(origin: string): string {
    return this.prefs?.getSync('name:' + GatewayUrl.origin(origin), '') as string || origin;
  }
  async rename(origin: string, value: string): Promise<void> {
    if (!this.prefs || !this.list().includes(GatewayUrl.origin(origin)) || value.trim().length > 80) {
      throw new Error('无法保存电脑名称');
    }
    this.prefs.putSync('name:' + GatewayUrl.origin(origin), value.trim()); await this.prefs.flush();
  }
}
