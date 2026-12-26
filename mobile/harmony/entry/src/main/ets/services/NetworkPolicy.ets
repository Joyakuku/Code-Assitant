import { connection } from '@kit.NetworkKit';
import { util } from '@kit.ArkTS';

// A registration owns all of its callbacks, including a late success after
// stop(). Never use a callback from a previous registration to wake a new one.
class NetworkMonitor {
  link: connection.NetConnection = connection.createNetConnection();
  registered: boolean = false;
  sampled: boolean = false;
  close(): void {
    try { this.link.unregister(() => {}); } catch {}
  }
}

export class NetworkPolicy {
  available: boolean = false;
  unmetered: boolean = false;
  epoch: string = util.generateRandomUUID();
  route: string = '';
  private fingerprint: string = '';
  private monitor: NetworkMonitor | null = null;
  private revision: number = 0;
  private routeSequence: number = 0;
  get routeRevision(): number { return this.routeSequence; }
  private pending: Promise<number> | null = null;
  private wake: ((route: number) => void) | null = null;
  private deadline: number = -1;
  private changed: () => void;
  constructor(changed: () => void) { this.changed = changed; }
  private finish(route: number = 0): void {
    if (!this.pending) { return; }
    clearTimeout(this.deadline); this.deadline = -1;
    const wake = this.wake;
    this.pending = null; this.wake = null;
    wake?.(route);
  }
  // The first read can be superseded by a network event before it settles.
  // All starters wait for the first committed sample from this monitor.
  start(): Promise<number> {
    if (this.pending) { return this.pending; }
    if (this.monitor && this.available) { return Promise.resolve(0); }
    const pending = new Promise<number>(resolve => { this.wake = resolve; });
    this.pending = pending;
    this.deadline = setTimeout(() => {
      if (this.pending !== pending) { return; }
      if (!this.monitor?.registered) { this.stop(); return; }
      // Leave the monitor in place. A late sample may still report a real
      // route if nothing superseded it, but must use normal route debounce.
      this.monitor.sampled = true;
      this.finish();
    }, 4000);
    if (this.monitor) {
      this.refresh().catch(() => {});
      return pending;
    }
    try {
      const monitor = new NetworkMonitor(); this.monitor = monitor;
      const update = (): void => {
        if (this.monitor === monitor && monitor.registered) { this.refresh().catch(() => {}); }
      };
      monitor.link.on('netAvailable', update); monitor.link.on('netLost', update);
      monitor.link.on('netCapabilitiesChange', update); monitor.link.on('netConnectionPropertiesChange', update);
      let completed = false;
      monitor.link.register(error => {
        if (completed) { return; }
        completed = true;
        if (this.monitor !== monitor) { if (!error) { monitor.close(); } return; }
        if (error) { this.stop(); return; }
        monitor.registered = true;
        update();
      });
    } catch { if (this.pending === pending) { this.stop(); } }
    return pending;
  }
  stop(): void {
    const previous = this.monitor; this.monitor = null; this.revision++; this.routeSequence++;
    this.finish();
    previous?.close();
    this.available = false; this.unmetered = false; this.route = ''; this.fingerprint = ''; this.epoch = util.generateRandomUUID(); this.changed();
  }
  private async refresh(): Promise<void> {
    const monitor = this.monitor, revision = ++this.revision; let route = '', fingerprint = 'offline', available = false, unmetered = false;
    try {
      // A network service query can fail while the route is still up. Confirm
      // once locally before reporting loss, never reuse a previous capability.
      const handle = await connection.getDefaultNet().catch(() => connection.getDefaultNetSync());
      if (handle.netId > 0) {
        const caps = await connection.getNetCapabilities(handle).catch(() => connection.getNetCapabilitiesSync(handle));
        unmetered = caps.networkCap?.includes(connection.NetCap.NET_CAPABILITY_NOT_METERED) === true &&
          (caps.bearerTypes.includes(connection.NetBearType.BEARER_WIFI) || caps.bearerTypes.includes(connection.NetBearType.BEARER_ETHERNET));
        const bearers = caps.bearerTypes.slice().sort();
        fingerprint = JSON.stringify([handle.netId, caps.networkCap?.slice().sort(), bearers]);
        // Metering changes invalidate transfer consent without tearing down a healthy tunnel.
        try {
          const props = connection.getConnectionPropertiesSync(handle);
          const addresses = props.linkAddresses.map((a: connection.LinkAddress): string =>
            a.address.address + '/' + a.prefixLength).sort();
          route = JSON.stringify([handle.netId, bearers, props.interfaceName, addresses]);
        } catch { route = JSON.stringify([handle.netId, bearers]); }
        available = true;
      }
    } catch { unmetered = false; }
    if (this.monitor !== monitor || !monitor || revision !== this.revision) { return; }
    const moved = this.route !== route || this.available !== available;
    if (moved) { this.routeSequence++; }
    const changed = moved || this.unmetered !== unmetered || fingerprint !== this.fingerprint;
    if (fingerprint !== this.fingerprint) { this.fingerprint = fingerprint; this.epoch = util.generateRandomUUID(); }
    this.route = route; this.available = available; this.unmetered = unmetered;
    this.finish(available && !monitor.sampled ? this.routeSequence : 0);
    monitor.sampled = true;
    if (changed) { this.changed(); }
  }
}
