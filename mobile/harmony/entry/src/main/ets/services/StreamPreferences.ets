import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';

export class StreamStyle {
  pinned: boolean = false;
  recent: number = 0;
  quality: number = 0;
  fit: number = 0;
  sensitivity: number = 2;
  askMouse: boolean = false;
  windowMode: number = 0;
}

// Fixed data-only schema. A saved choice cannot grant access or launch a window.
export class StreamPreferences {
  private data: preferences.Preferences;
  private scope: string;
  constructor(context: common.Context, scope: string) {
    if (!scope || scope.length > 128) { throw new Error('gateway'); }
    this.scope = scope;
    this.data = preferences.getPreferencesSync(context, { name: 'bridge_stream_style' });
  }
  private key(app: string): string { return JSON.stringify([this.scope,app]); }
  read(app: string): StreamStyle {
    const style = new StreamStyle();
    try {
      const raw = this.data.getSync(this.key(app),'');
      if (typeof raw !== 'string' || !raw || raw.length > 256) { return style; }
      const row = JSON.parse(raw) as number[];
      if (!Array.isArray(row) || (row.length !== 5 && row.length !== 7) || !row.every(v => Number.isSafeInteger(v))) { return style; }
      style.pinned = row[0] === 1;
      style.recent = row[1] > 0 && row[1] <= Date.now() ? row[1] : 0;
      style.quality = [0,1,2].includes(row[2]) ? row[2] : 0;
      style.fit = [0,1,2].includes(row[3]) ? row[3] : 0;
      style.sensitivity = [1,2,3].includes(row[4]) ? row[4] : 2;
      if (row.length === 7 && [0,1].includes(row[5]) && [0,1,2,3].includes(row[6])) {
        style.askMouse = row[5] === 1;
        style.windowMode = row[6];
      }
    } catch {}
    return style;
  }
  async save(app: string, style: StreamStyle): Promise<void> {
    this.data.putSync(this.key(app), JSON.stringify([Number(style.pinned),style.recent,style.quality,style.fit,style.sensitivity,
      Number(style.askMouse === true),style.windowMode || 0]));
    await this.data.flush();
  }
}
