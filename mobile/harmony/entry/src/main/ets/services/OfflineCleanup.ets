import { ArchiveAccount, OfflineArchive } from './OfflineArchive';
import { ArchiveValue } from './ArchiveDatabase';
import { bumpOfflineStamp, collectOfflineChunks, offlineStamp } from './OfflineStore';

// Carry the exact metadata seen before confirmation. Recompute it in the
// transaction, so changing membership, versions or identity cancels the action.
export class CleanupPlan {
  kind: string;
  start: number;
  end: number;
  session: string;
  synced: number;
  count: number = 0;
  bytes: number = 0;
  evidence: string = '';
  rows: ArchiveValue[][] = [];
  files: ArchiveValue[][] = [];
  jobs: ArchiveValue[][] = [];
  constructor(kind: string, start: number, end: number, session: string, synced: number) {
    this.kind = kind; this.start = start; this.end = end; this.session = session; this.synced = synced;
  }
}

export class OfflineCleanup {
  private archive: OfflineArchive;
  private account: ArchiveAccount;
  private visible: () => boolean;
  constructor(archive: OfflineArchive, account: ArchiveAccount, visible: () => boolean) {
    this.archive = archive; this.account = account; this.visible = visible;
  }
  private guard(): void {
    if (!this.visible() || this.archive.captures.has(this.account.id)) {
      throw new Error('本机记录正在使用或账号已变化');
    }
  }
  private async inspect(plan: CleanupPlan): Promise<CleanupPlan> {
    this.guard();
    const archive = this.archive, db = archive.db, account = this.account;
    const current = await archive.current(account, false);
    if (current.status !== account.status || current.revision !== account.revision ||
        !['valid', 'expired', 'unlinked', 'loggedOut'].includes(account.status)) { throw new Error('离线身份已变化'); }
    const id = current.id;
    if (plan.kind === 'previews') {
      plan.rows = await db.rows('SELECT key,tag,revision,epoch,size,used FROM preview_cache WHERE account=? ORDER BY key', [id]);
      plan.count = plan.rows.length;
      for (const row of plan.rows) { plan.bytes += Number(row[4]); }
    } else {
      const linked = 'EXISTS(SELECT 1 FROM attachment_keys k WHERE k.account=f.account AND k.version=f.version ' +
        'AND k.session=f.session AND k.turn=f.turn)';
      const files = 'SELECT f.version,f.session,f.turn,f.owner FROM offline_files f ';
      if (plan.kind === 'unfinished') {
        plan.files = await db.rows(files + 'WHERE f.account=? AND NOT ' + linked + ' ORDER BY f.version,f.session,f.turn', [id]);
        plan.jobs = await db.rows("SELECT session,owner,source,job FROM offline_jobs WHERE account=? AND length(job)=32 ORDER BY session", [id]);
        plan.count = plan.files.length + plan.jobs.length;
        plan.rows = await db.rows('SELECT c.version,COUNT(*),SUM(length(c.data)),MAX(c.part) FROM chunks c WHERE c.account=? ' +
          'AND EXISTS(SELECT 1 FROM offline_files f WHERE f.account=c.account AND f.version=c.version AND NOT ' + linked + ') ' +
          'AND NOT EXISTS(SELECT 1 FROM items i WHERE i.account=c.account AND i.version=c.version AND NOT EXISTS(' +
          'SELECT 1 FROM offline_files f WHERE f.account=i.account AND f.version=i.version AND f.session=i.session AND f.turn=i.turn ' +
          'AND NOT ' + linked + ')) GROUP BY c.version ORDER BY c.version', [id]);
        for (const row of plan.rows) { plan.bytes += Number(row[2]); }
      } else {
        const single = plan.kind === 'one';
        if (!['one', 'copies', 'range'].includes(plan.kind) || single && (!plan.session || !plan.synced) ||
            !Number.isSafeInteger(plan.start) || !Number.isSafeInteger(plan.end) || plan.start < 0 || plan.end <= plan.start) {
          throw new Error('保存时间范围无效');
        }
        const from = 'offline_scopes o JOIN sessions s ON s.account=o.account AND s.id=o.session AND s.synced=o.stamp ';
        const where = 'WHERE o.account=? AND o.session<>? AND length(o.owner)=64 AND s.synced>=? AND s.synced<? ' +
          (single ? 'AND s.id=? AND s.synced=? ' : '') +
          'AND EXISTS(SELECT 1 FROM records r WHERE r.account=o.account AND r.session=s.id) ';
        const values: ArchiveValue[] = [id, '', plan.start, plan.end];
        if (single) { values.push(plan.session, plan.synced); }
        plan.rows = await db.rows('SELECT s.id,s.synced,s.complete,o.owner,' +
          '(SELECT COUNT(*) FROM records r WHERE r.account=o.account AND r.session=s.id) FROM ' + from + where + 'ORDER BY s.id', values);
        plan.files = await db.rows(files + 'JOIN offline_scopes o ON f.account=o.account AND f.session=o.session AND f.owner=o.owner ' +
          'JOIN sessions s ON s.account=o.account AND s.id=o.session AND s.synced=o.stamp ' +
          where + 'AND ' + linked + ' ORDER BY f.version,f.session,f.turn', values);
        plan.count = plan.rows.length;
        if (single && plan.count !== 1) { throw new Error('本机副本已变化，请重新打开'); }
      }
    }
    this.guard();
    plan.evidence = JSON.stringify([current.id, current.gateway, current.identity, current.status, current.epoch, current.revision,
      await offlineStamp(archive, account), plan.kind, plan.start, plan.end, plan.session, plan.synced, plan.rows, plan.files, plan.jobs]);
    return plan;
  }
  async prepare(kind: string, start: number = 0, end: number = Number.MAX_SAFE_INTEGER, session: string = '',
    synced: number = 0): Promise<CleanupPlan> {
    return await this.archive.serial(() => this.inspect(new CleanupPlan(kind, start, end, session, synced))) as CleanupPlan;
  }
  async apply(confirmed: CleanupPlan): Promise<void> {
    const archive = this.archive, db = archive.db, account = this.account, id = account.id;
    if (!confirmed.count || !confirmed.evidence) { throw new Error('没有匹配的内容'); }
    await archive.serial(async () => {
      await archive.transaction(async () => {
        const plan = await this.inspect(new CleanupPlan(confirmed.kind, confirmed.start, confirmed.end, confirmed.session, confirmed.synced));
        if (!plan.count || plan.evidence !== confirmed.evidence) { throw new Error('清理范围已变化，请重新确认'); }
        this.guard();
        if (plan.kind === 'previews') {
          await db.run('DELETE FROM preview_cache WHERE account=?', [id]);
        } else {
          for (const job of plan.jobs) {
            await db.run('DELETE FROM offline_jobs WHERE account=? AND session=? AND owner=? AND source=? AND job=?', [id, job[0], job[1], job[2], job[3]]);
          }
          const versions = new Set<string>();
          for (const file of plan.files) {
            this.guard();
            await db.run('DELETE FROM items WHERE account=? AND version=? AND session=? AND turn=?', [id, file[0], file[1], file[2]]);
            versions.add(String(file[0]));
          }
          for (const version of versions) { await collectOfflineChunks(archive, account, version); }
          if (plan.kind !== 'unfinished') {
            for (const row of plan.rows) {
              this.guard();
              await db.run('DELETE FROM sessions WHERE account=? AND id=? AND synced=?', [id, row[0], row[1]]);
              await db.run('DELETE FROM offline_scopes WHERE account=? AND session=? AND owner=? AND NOT EXISTS(' +
                'SELECT 1 FROM composer WHERE account=? AND session=? AND (active<>0 OR pending<>0))',
                [id, row[0], row[3], id, OfflineArchive.copyDraftPrefix + String(row[0])]);
            }
          }
          await bumpOfflineStamp(archive, account);
        }
        this.guard();
      });
      return null;
    });
  }
}
