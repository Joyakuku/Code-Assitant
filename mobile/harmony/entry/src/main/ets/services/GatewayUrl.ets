import { url } from '@kit.ArkTS';

export class GatewayUrl {
  static privateRoutes: Set<string> = new Set();
  private static parse(value: string): url.URL {
    if (!value || /[\u0000-\u0020\u007f\\]/.test(value) || !/^https?:\/\//i.test(value)) {
      throw new Error('请填写完整的私网 HTTPS 地址');
    }
    const parsed = url.URL.parseURL(value);
    if (parsed.username || parsed.password || !parsed.hostname) {
      throw new Error('网关地址不应包含账号信息');
    }
    if (parsed.protocol !== 'https:' || parsed.port || !/^[a-z0-9-]+\.[a-z0-9-]+\.ts\.net$/.test(parsed.hostname)) {
      throw new Error('请填写 Tailscale 私网 HTTPS 地址');
    }
    return parsed;
  }

  static origin(value: string): string {
    const parsed = GatewayUrl.parse(value);
    const rawPath = value.replace(/^https?:\/\/[^/]+/i, '').split(/[?#]/)[0];
    if (/%|(?:^|\/)\.{1,2}(?:\/|$)/.test(rawPath) || parsed.search || parsed.hash ||
        parsed.pathname !== '/') {
      throw new Error('请使用网关根地址，不要附加查询参数或其他路径');
    }
    return parsed.origin + parsed.pathname.replace(/\/$/, '');
  }

  static httpOrigin(value: string): string { return GatewayUrl.parse(value).origin; }

  static apiPath(value: string, base: string): string {
    if (!GatewayUrl.sameOrigin(value, base)) { throw new Error('地址不属于当前网关'); }
    return GatewayUrl.parse(value).pathname.slice(GatewayUrl.parse(base).pathname.replace(/\/$/, '').length);
  }

  static connection(value: string): string {
    return GatewayUrl.origin(value.trim()) + '/';
  }

  static chat(base: string, thread: string, host: string): string {
    const desktop = /^desktop:(claude|deepseek)(:[a-f0-9]{32})?$/.test(host) || host === 'desktop:zcode' || host === 'desktop:antigravity';
    if (!thread || thread.length > 512 || host.length > 256 || /[\u0000-\u001f\u007f]/.test(thread + host) ||
      (!desktop && (host.startsWith('desktop:') || !/^[a-fA-F0-9]{8}(?:-[a-fA-F0-9]{4}){3}-[a-fA-F0-9]{12}$/.test(thread)))) { throw new Error('通知聊天地址无效'); }
    return GatewayUrl.origin(base) + '/#' + encodeURIComponent(thread).replace(/~/g, '%7E') + '~' + encodeURIComponent(host).replace(/~/g, '%7E');
  }

  static sameOrigin(value: string, base: string): boolean {
    try {
      const parsed = GatewayUrl.parse(value);
      const expected = GatewayUrl.parse(base);
      const rawPath = value.replace(/^https?:\/\/[^/]+/i, '').split(/[?#]/)[0];
      if (/%|(?:^|\/)\.{1,2}(?:\/|$)/.test(rawPath)) { return false; }
      const prefix = expected.pathname.replace(/\/$/, '');
      return parsed.origin === expected.origin && (parsed.pathname === prefix || parsed.pathname.startsWith(prefix + '/'));
    } catch { return false; }
  }
}
