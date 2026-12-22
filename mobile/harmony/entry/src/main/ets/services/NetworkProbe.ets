import { systemDateTime } from '@kit.BasicServicesKit';
import { util } from '@kit.ArkTS';
import { GatewayHttp, GatewayReadBatch } from './GatewayHttp';
import { PrivateNetwork } from './PrivateNetwork';

interface ProbeReply { ok?: boolean; }

// One explicit settings action. Use a separate read batch so cancelling a
// probe never closes an active conversation or changes a login.
export class NetworkProbe {
  private http: GatewayHttp = new GatewayHttp(2000);
  private route: number = PrivateNetwork.revision;
  private stopped: boolean = false;
  private wake: (() => void) | null = null;

  sameRoute(): boolean { return this.route === PrivateNetwork.revision; }
  cancel(): void {
    this.stopped = true;
    this.wake?.();
    this.http.cancel();
  }
  private wait(ms: number): Promise<number> {
    return new Promise<number>((resolve) => {
      const done = (): void => {
        clearTimeout(timer); this.wake = null; resolve(-1);
      };
      const timer = setTimeout(done, ms);
      this.wake = done;
    });
  }
  private async sample(base: string, cookie: string, reads: GatewayReadBatch): Promise<number> {
    const start = systemDateTime.getUptime(systemDateTime.TimeType.STARTUP);
    const response = await this.http.request(base, '/api/network/probe', cookie, 256,
      undefined, undefined, {}, undefined, reads);
    const elapsed = systemDateTime.getUptime(systemDateTime.TimeType.STARTUP) - start;
    if (response.status === 401 || response.status === 403) { throw new Error('当前登录无权测试，请重新连接电脑'); }
    if (response.status === 404 || response.status === 426) { throw new Error(GatewayHttp.UPGRADE); }
    if (response.status === 408 || response.status === 429 || response.status >= 500) { return -1; }
    if (response.status !== 200) { throw new Error('电脑网关的测试响应无效'); }
    const body = JSON.parse(util.TextDecoder.create('utf-8').decodeToString(response.data)) as ProbeReply;
    if (body?.ok !== true || Object.keys(body).length !== 1) { throw new Error('电脑网关的测试响应无效'); }
    return elapsed >= 0 && elapsed <= 2000 ? elapsed : -1;
  }
  static summary(samples: number[]): string {
    let total = 0, difference = 0;
    for (let i = 0; i < samples.length; i++) {
      total += samples[i];
      if (i > 0) { difference += Math.abs(samples[i] - samples[i - 1]); }
    }
    const mean = samples.length ? total / samples.length : 0;
    const jitter = samples.length > 1 ? difference / (samples.length - 1) : 0;
    const quality = !samples.length ? '无法连通' : samples.length < 5 ? '不稳定或较慢' :
      mean <= 150 && jitter <= 50 ? '流畅' : mean <= 400 && jitter <= 120 ? '一般' : '不稳定或较慢';
    return quality + ' · 成功 ' + samples.length + '/5\n平均往返 ' +
      (samples.length ? Math.round(mean) + ' ms' : '—') + ' · 波动 ' +
      (samples.length > 1 ? Math.round(jitter) + ' ms' : '—');
  }
  async run(base: string, cookie: string, selected: () => boolean, progress: (step: number) => void): Promise<string> {
    const reads: GatewayReadBatch = {}, samples: number[] = [];
    const current = (): boolean => !this.stopped && selected() && this.sameRoute();
    try {
      for (let i = 0; i < 5; i++) {
        if (!current()) { return ''; }
        progress(i + 1);
        if (!current()) { return ''; }
        try {
          const elapsed = await Promise.race([this.sample(base, cookie, reads), this.wait(2000)]);
          if (elapsed < 0) { this.http.cancel(); }
          else { samples.push(elapsed); }
        } catch (error) {
          if (!current()) { return ''; }
          const message = (error as Error).message;
          if (message === GatewayHttp.UPGRADE || message === '当前登录无权测试，请重新连接电脑') { return message; }
          // Never present an invalid TLS proof, redirect, or malformed reply
          // as a radio signal problem, or repeat the same protocol error.
          if (!GatewayHttp.temporary(error as Error)) { return '无法核对电脑网关的测试响应，请检查连接'; }
        } finally { this.wake?.(); }
        if (!current()) { return ''; }
        if (i < 4) { await this.wait(150); }
      }
      return NetworkProbe.summary(samples);
    } finally { reads.finish?.(); this.cancel(); }
  }
}
