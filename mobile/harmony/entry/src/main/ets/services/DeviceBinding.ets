import { asset } from '@kit.AssetStoreKit';
import { util } from '@kit.ArkTS';
import { webview } from '@kit.ArkWeb';
import { Digest } from './Digest';
import { GatewayHttp } from './GatewayHttp';
import { GatewayUrl } from './GatewayUrl';

export interface BindingValue { name: string; token: string; }
interface BindingAuth { authenticated?: boolean; cookieName?: string; }

/** Stores only a server-issued, revocable session token; never a gateway password. */
export class DeviceBinding {
  // Asset operations are asynchronous. A slow capture must not recreate the
  // credential after logout, and a late clear must not erase the next sign-in.
  private static pending: Promise<void> = Promise.resolve();
  private static changes: number = 0;
  static get revision(): number { return DeviceBinding.changes; }
  private static mutate(operation: () => Promise<void>): Promise<void> {
    // Invalidate outstanding launch reads as soon as a mutation is queued.
    DeviceBinding.changes++;
    const write = DeviceBinding.pending.then(operation);
    DeviceBinding.pending = write.catch(() => {});
    return write;
  }
  private static encoder: util.TextEncoder = new util.TextEncoder();
  private static async alias(base: string): Promise<Uint8Array> {
    return DeviceBinding.encoder.encodeInto('bridge-binding-' + await Digest.sha256(DeviceBinding.encoder.encodeInto(GatewayUrl.origin(base))));
  }
  static cookies(base: string): string { return webview.WebCookieManager.fetchCookieSync(base + '/', false); }
  static credential(cookie: string, name: string): BindingValue | null {
    if (!/^codex_mobile_session(?:_[a-f0-9]{24})?$/.test(name)) { return null; }
    const matches = cookie.split(';').map(part => part.trim()).filter(part => part.startsWith(name + '='));
    if (matches.length !== 1) { return null; }
    const token = matches[0].slice(name.length + 1);
    return /^[A-Za-z0-9_-]{32,128}$/.test(token) ? { name, token } : null;
  }
  static async capture(base: string, cookie: string, name: string): Promise<void> {
    const saved = DeviceBinding.credential(cookie, name); if (!saved) { return; }
    await DeviceBinding.mutate(async () => {
      const attributes: asset.AssetMap = new Map();
      attributes.set(asset.Tag.ALIAS, await DeviceBinding.alias(base));
      attributes.set(asset.Tag.SECRET, DeviceBinding.encoder.encodeInto(JSON.stringify(saved)));
      attributes.set(asset.Tag.ACCESSIBILITY, asset.Accessibility.DEVICE_UNLOCKED);
      attributes.set(asset.Tag.CONFLICT_RESOLUTION, asset.ConflictResolution.OVERWRITE);
      await asset.add(attributes);
    });
  }
  static async clear(base: string): Promise<void> {
    await DeviceBinding.mutate(async () => {
      const query: asset.AssetMap = new Map();
      query.set(asset.Tag.ALIAS, await DeviceBinding.alias(base)); await asset.remove(query);
    });
  }
  static async load(base: string): Promise<BindingValue | null> {
    await DeviceBinding.pending;
    const query: asset.AssetMap = new Map(); query.set(asset.Tag.ALIAS, await DeviceBinding.alias(base)); query.set(asset.Tag.RETURN_TYPE, asset.ReturnType.ALL);
    try {
      const entries = await asset.query(query); if (entries.length !== 1) { return null; }
      const saved = JSON.parse(util.TextDecoder.create('utf-8', { ignoreBOM: true }).decodeToString(entries[0].get(asset.Tag.SECRET) as Uint8Array)) as BindingValue;
      return DeviceBinding.credential(saved.name + '=' + saved.token, saved.name);
    } catch { return null; }
  }
  static async install(base: string, issued: BindingValue): Promise<void> {
    const pair = issued.name + '=' + issued.token;
    if (GatewayUrl.origin(base) !== base || !DeviceBinding.credential(pair, issued.name)) { throw new Error('无效设备绑定'); }
    webview.WebCookieManager.configCookieSync(base + '/', pair + '; Path=/; HttpOnly; SameSite=Strict; Secure', false, true);
    await webview.WebCookieManager.saveCookieAsync();
  }
  static async restore(base: string, current: () => boolean): Promise<boolean> {
    if (!current() || /(?:^|;\s*)codex_mobile_session(?:_[a-f0-9]{24})?=/.test(DeviceBinding.cookies(base))) { return false; }
    const saved = await DeviceBinding.load(base); if (!saved || !current()) { return false; }
    const cookie = saved.name + '=' + saved.token;
    let proof: BindingAuth;
    try { proof = await new GatewayHttp(4000).json(base, '/api/auth', cookie) as BindingAuth; } catch { return false; }
    if (proof.authenticated !== true || (proof.cookieName || 'codex_mobile_session') !== saved.name) {
      if (current()) { await DeviceBinding.clear(base); } return false;
    }
    if (!current() || /(?:^|;\s*)codex_mobile_session(?:_[a-f0-9]{24})?=/.test(DeviceBinding.cookies(base))) { return false; }
    webview.WebCookieManager.configCookieSync(base + '/', cookie + '; Path=/; HttpOnly; SameSite=Strict; Secure', false, true);
    await webview.WebCookieManager.saveCookieAsync(); return true;
  }
}
