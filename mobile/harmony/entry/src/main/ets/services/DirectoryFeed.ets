import { ArchiveObject } from './OfflineArchive';
import { DirectorySnapshot, OnlineReader } from './OnlineReader';
import { SessionFrames } from './SessionFrames';
import { WorkspaceCatalog } from './WorkspaceCatalog';
import { GatewayHttp } from './GatewayHttp';

// One list subscription per visible rail, with serial activity reads. Never
// open individual conversations to infer status. Only keep ids in the scope.
export class DirectoryFeed {
  private epoch: number = 0;
  private timer: number = -1;
  private flush: number = -1;
  private watchdog: number = -1;
  private stream: OnlineReader | null = null;
  private listing: OnlineReader | null = null;
  private scope: string = '';
  private retries: number = 0;
  private model: WorkspaceCatalog;
  private update: () => void;
  private replace: (data: DirectorySnapshot) => void;
  private reject: () => void;
  constructor(model: WorkspaceCatalog, update: () => void, replace: (data: DirectorySnapshot) => void, reject: () => void) {
    this.model = model; this.update = update; this.replace = replace; this.reject = reject;
  }
  stop(): void {
    this.epoch++; this.scope = '';
    clearTimeout(this.timer); clearTimeout(this.flush); clearTimeout(this.watchdog);
    this.stream?.cancel(); this.listing?.cancel(); this.stream = null; this.listing = null;
  }
  open(online: OnlineReader, catalog: DirectorySnapshot): void {
    const entry = catalog.entry, host = catalog.host, offset = catalog.offset;
    const family = entry.split(':')[0], provider = family === 'wsl' ? 'codex' : family;
    const ids = provider === 'codex' && catalog.connected ? this.model.ids().sort() : [];
    const scope = JSON.stringify([entry, host, offset, catalog.connected, ids]);
    if (scope === this.scope) { return; }
    this.stop(); this.scope = scope;
    const epoch = this.epoch, current = (): boolean => epoch === this.epoch;
    const reader = online.projectReader(), listing = online.projectReader();
    this.stream = reader; this.listing = listing;
    const specs: ArchiveObject[] = [{ 'kind': 'list', 'provider': provider, 'entry': entry === provider ? '' : entry }];
    const groups: ArchiveObject[] = [];
    // Stay below the gateway's 60 KiB frame budget even for escaped hosts.
    for (let i = 0; i < ids.length; i += 500) {
      const hosts: ArchiveObject = {};
      hosts[host] = ids.slice(i, i + 500); groups.push(hosts);
      if (groups.length <= 2) { specs.push({ 'kind': 'activity', 'hosts': hosts }); }
    }
    const failed = (status: number): void => {
      if (!current()) { return; }
      this.stop(); this.model.clearActivity(); this.update();
      if (status === 401) { this.reject(); return; }
      if ([400, 403, 404, 405, 410, 422, 426, 501].includes(status)) { return; }
      const retry = this.epoch;
      this.timer = setTimeout(() => {
        if (retry === this.epoch) { this.open(online, catalog); }
      }, Math.min(30000, 1500 * Math.pow(2, Math.min(5, this.retries++))));
    };
    const watch = (): void => {
      clearTimeout(this.watchdog);
      this.watchdog = setTimeout(() => failed(0), 20000);
    };
    let reading = false, dirty = false, read: ((hosts: ArchiveObject) => Promise<ArchiveObject[]>) | null = null;
    const pending = new Set<number>();
    const drain = async (): Promise<void> => {
      if (reading || !current() || !read) { return; }
      reading = true;
      try {
        while (current() && (dirty || pending.size)) {
          if (dirty) {
            dirty = false;
            const fresh = await listing.directory(entry, host, offset);
            if (!current()) { return; }
            if (!fresh || fresh.denied || fresh.message || fresh.entry !== entry || fresh.host !== host) {
              failed(fresh?.identityRejected ? 401 : 0); return;
            }
            this.replace(fresh);
            if (!current()) { return; }
          }
          const index = Array.from(pending)[0];
          if (index === undefined) { continue; }
          pending.delete(index);
          const rows = await read(groups[index]);
          if (!current()) { return; }
          this.model.updateActivity(host, groups[index][host] as string[], rows); this.update();
        }
      } catch (error) {
        failed(/ 401$/.test((error as Error).message) || GatewayHttp.reason(error as Error) === 'revoked' ? 401 : 0);
      }
      finally { reading = false; }
    };
    let received = false, overflow = 2;
    const frames = new SessionFrames(specs.length, (changed: number[], unavailable: number[]) => {
      if (!current()) { return; }
      if (unavailable.length) { failed(0); return; }
      if (received) { this.retries = 0; }
      watch();
      for (const index of changed) {
        if (!index) { dirty = true; } else { pending.add(index - 1); }
      }
      // A large paginated catalogue refreshes one extra batch per heartbeat.
      if (groups.length > 2 && !changed.length) {
        pending.add(overflow); overflow = overflow + 1 < groups.length ? overflow + 1 : 2;
      }
      if (!received) {
        dirty = true;
        for (let i = 0; i < groups.length; i++) { pending.add(i); }
      }
      received = true;
      if (!dirty && !pending.size) { return; }
      clearTimeout(this.flush); this.flush = setTimeout(() => { drain(); }, 100);
    });
    watch();
    // RCP may deliver JSON for an HTTP refusal before returning its status.
    // Do not turn it into a transport failure or renew the frame watchdog.
    let invalid = false;
    reader.watchDirectory(entry, specs, (bytes: ArrayBuffer) => {
      if (!current() || invalid) { return; }
      try { frames.feed(bytes); } catch { invalid = true; }
    },
      (fetch: (hosts: ArchiveObject) => Promise<ArchiveObject[]>) => { read = fetch; })
      .then(failed).catch((error: Error) => failed(error.message === GatewayHttp.UPGRADE ? 426 :
        GatewayHttp.reason(error) === 'revoked' || / 401$/.test(error.message) ? 401 : / 403$/.test(error.message) ? 403 : 0));
  }
}
