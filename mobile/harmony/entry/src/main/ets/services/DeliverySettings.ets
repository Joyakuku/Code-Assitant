import { ArchiveObject } from './OfflineArchive';

export class DeliveryChannel {
  id: string;
  title: string;
  configured: boolean;
  enabled: boolean;
  constructor(data: ArchiveObject) {
    const id = data['id'], name = data['name'];
    if (typeof id !== 'string' || typeof data['configured'] !== 'boolean' || typeof data['enabled'] !== 'boolean' ||
        (data['enabled'] && !data['configured'])) { throw new Error('渠道状态无效'); }
    this.id = id;
    this.configured = data['configured'] as boolean;
    this.enabled = data['enabled'] as boolean;
    if (['bark', 'ntfy', 'pushplus'].includes(id)) {
      this.title = id === 'bark' ? 'Bark' : id === 'pushplus' ? 'PushPlus' : 'ntfy';
    } else {
      if (!/^webhook:(legacy|[a-f0-9]{32})$/.test(id) || typeof name !== 'string' ||
          !name.trim() || name.length > 160 || /[\u0000-\u001f\u007f]/.test(name)) { throw new Error('渠道名称无效'); }
      this.title = name === '默认 Webhook' ? name : 'Webhook · ' + name;
    }
  }
}

export class DeliverySettings {
  static readonly fields: string[] = ['requests', 'completion', 'thirdPartyEnabled', 'securityEnabled',
    'addressEnabled', 'includeTitle', 'includeAnswer'];
  revision: string;
  flags: Record<string, boolean> = {};
  channels: DeliveryChannel[];
  constructor(data: ArchiveObject) {
    const raw = data['channels'], flags = data['flags'] as ArchiveObject, revision = data['revision'];
    if (typeof revision !== 'string' || !/^[a-f0-9]{64}$/.test(revision) || !Array.isArray(raw) ||
        raw.length < 4 || raw.length > 24 || !flags || Array.isArray(flags)) { throw new Error('网关通知设置不可用'); }
    this.revision = revision;
    for (const key of DeliverySettings.fields) {
      if (typeof flags[key] !== 'boolean') { throw new Error('通知选项不可用'); }
      this.flags[key] = flags[key] as boolean;
    }
    this.channels = (raw as ArchiveObject[]).map((item: ArchiveObject) => new DeliveryChannel(item));
    const titles = this.channels.map((item: DeliveryChannel) => item.title);
    this.channels.forEach((item: DeliveryChannel, index: number) => {
      if (titles.indexOf(item.title) !== titles.lastIndexOf(item.title)) {
        item.title += item.id === 'webhook:legacy' ? '（默认渠道）' : '（自定义 ' +
          this.channels.slice(0, index + 1).filter((row: DeliveryChannel) =>
            row.id.startsWith('webhook:') && row.id !== 'webhook:legacy').length.toString() + '）';
      }
    });
    const keys = new Set(this.channels.map((item: DeliveryChannel) => item.id));
    if (keys.size !== this.channels.length || ['ntfy', 'pushplus', 'bark', 'webhook:legacy'].some((key: string) => !keys.has(key))) {
      throw new Error('渠道列表不完整');
    }
  }
  state(key: string): boolean | undefined {
    if (DeliverySettings.fields.includes(key)) { return this.flags[key]; }
    return this.channels.find((item: DeliveryChannel) => item.id === key && item.configured)?.enabled;
  }
}
