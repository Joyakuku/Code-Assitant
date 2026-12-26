import { ArchiveObject } from './OfflineArchive';

// A presentation value contains no credentials, binding digest or wire objects.
export class QuotaWindow {
  label: string;
  remaining: number;
  unit: string;
  reset: string;
  constructor(label: string, remaining: number, unit: string, reset: string) {
    this.label = label; this.remaining = remaining; this.unit = unit; this.reset = reset;
  }
}

export class QuotaView {
  message: string;
  source: string = '';
  updated: string = '';
  lifetime: number = 0;
  balance: string = '';
  isKeyQuota: boolean = false;
  title(): string {
    return this.isKeyQuota ? '维构 AI · 密钥剩余额度' : this.balance ? '维构 AI · 账户钱包' : this.source || '当前接入';
  }
  windows: QuotaWindow[] = [];
  unsupported: boolean = false;
  constructor(message: string = '', unsupported: boolean = false) {
    this.message = message; this.unsupported = unsupported;
  }

  percent(): number {
    let least = -1;
    for (const window of this.windows) {
      if (window.unit === '%' && (least < 0 || window.remaining < least)) { least = window.remaining; }
    }
    return least;
  }
  shortLabel(): string {
    const percent = this.percent();
    if (percent >= 0) { return percent > 0 && percent < 1 ? '<1%' : Math.floor(percent) + '%'; }
    if (this.balance) { return this.balance.charAt(0); }
    return this.windows.length ? 'T' : '—';
  }
  description(): string {
    const text: string[] = [];
    if (this.message) { text.push(this.message); }
    if (this.balance) { text.push(this.title() + ' ' + this.balance); }
    for (const window of this.windows) {
      text.push(window.label + ' 剩余 ' + window.remaining + ' ' + window.unit +
        (window.reset ? '，重置于 ' + window.reset : ''));
    }
    if (this.updated) { text.push(this.source + ' · 更新于 ' + this.updated); }
    return text.join('，');
  }

  static read(raw: ArchiveObject, entry: string, wallet: boolean, keyQuota: boolean = false): QuotaView {
    const missing = new QuotaView('暂时无法读取额度');
    const time = raw['updatedAt'], source = raw['source'], binding = raw['binding'];
    if (raw['status'] === 'unsupported') { return new QuotaView('当前服务商不支持额度查询', true); }
    const key = raw['kind'] === 'keyQuota';
    if (key && !keyQuota) { return missing; }
    const money = raw['kind'] === 'wallet' || key;
    if (money) {
      if (!wallet || raw['entry'] !== entry || source !== 'Wegoo') { return missing; }
      if (key && raw['status'] !== 'ok') {
        const failure = new QuotaView(raw['status'] === 'unbound' ? '当前接入已变化，请刷新额度' :
          raw['status'] === 'unauthorized' ? '请检查当前 Wegoo API 密钥及访问权限' :
          raw['status'] === 'unitUnknown' ? 'Wegoo 额度的计量单位待核对' : '暂时无法读取 Wegoo 密钥额度，请稍后重试');
        failure.isKeyQuota = true;
        return failure;
      }
      if (raw['status'] === 'unbound') { return new QuotaView('请在电脑端配置或重新核对 Wegoo 钱包'); }
      if (raw['status'] === 'unauthorized') { return new QuotaView('请在电脑端重新授权 Wegoo 钱包'); }
      if (raw['status'] === 'unitUnknown') { return new QuotaView('Wegoo 钱包的计量单位待核对'); }
      if (raw['status'] !== 'ok') { return new QuotaView('暂时无法读取 Wegoo 钱包，请稍后重试'); }
    } else if (raw['kind'] !== undefined || source === 'Wegoo') { return missing; }
    if (typeof binding !== 'string' || !/^[a-f0-9]{64}$/.test(binding) ||
      typeof source !== 'string' || !source || typeof time !== 'number' || !Number.isInteger(time) ||
      time <= 0 || time > 253402300799 || (raw['status'] !== 'ok' && raw['status'] !== 'exhausted')) { return missing; }
    const supplied = raw['validFor'];
    if ((money || supplied !== undefined) && (typeof supplied !== 'number' || !Number.isInteger(supplied) ||
      supplied < 1 || supplied > 300)) { return missing; }
    const view = new QuotaView();
    view.source = source;
    view.updated = new Date(time * 1000).toLocaleString();
    view.lifetime = typeof supplied === 'number' ? supplied : 300;
    if (money) {
      view.isKeyQuota = key;
      if (raw['unlimited'] !== undefined) {
        if (!key || raw['unlimited'] !== true || raw['amount'] !== undefined) { return missing; }
        view.message = 'Wegoo 密钥未设上限，实际可用额度取决于账户余额';
        return view;
      }
      const amount = raw['amount'], currency = raw['currency'];
      if ((currency !== 'CNY' && currency !== 'USD') || typeof amount !== 'string' ||
        !/^-?(0|[1-9][0-9]{0,15})\.[0-9]{2,12}$/.test(amount) ||
        amount.split('.')[1].length !== raw['precision']) { return missing; }
      view.balance = (currency === 'CNY' ? '¥' : '$') + amount + ' ' + currency;
      return view;
    }
    if (!Array.isArray(raw['windows'])) { return missing; }
    const windows = raw['windows'] as ArchiveObject[];
    for (const item of windows) {
      if (!item || typeof item !== 'object') { continue; }
      const remaining = item['remaining'], unit = item['unit'], reset = item['resetAt'], label = item['label'];
      if (supplied === undefined && typeof reset === 'number' && Number.isInteger(reset)) {
        view.lifetime = Math.min(view.lifetime, reset - time);
      }
      if (typeof remaining !== 'number' || !Number.isFinite(remaining) || remaining < 0 ||
          (unit !== '%' && unit !== 'tokens') || (unit === '%' && remaining > 100)) { continue; }
      view.windows.push(new QuotaWindow(typeof label === 'string' && label ? label : '额度', remaining, unit as string,
        typeof reset === 'number' && Number.isInteger(reset) && reset > time && reset <= 253402300799 ?
          new Date(reset * 1000).toLocaleString() : ''));
    }
    if (!view.windows.length || view.lifetime <= 0) { return missing; }
    if (raw['status'] === 'exhausted' && windows.length === view.windows.length &&
        view.windows.every((window: QuotaWindow) => window.remaining === 0)) { view.message = '额度已用尽'; }
    return view;
  }
}
