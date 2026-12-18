import { util } from '@kit.ArkTS';
import { ArchiveObject } from './OfflineArchive';

function fieldOf(row: ArchiveObject, key: string): string {
  return typeof row[key] === 'string' ? row[key] as string : '';
}

export class BranchPoint {
  nativeEnd: string = '';
  key: string;
  version: string;
  turn: string;
  title: string;
  constructor(row: ArchiveObject) {
    this.nativeEnd = fieldOf(row, 'forkMessageId');
    this.key = fieldOf(row, 'key'); this.version = fieldOf(row, 'version');
    this.turn = fieldOf(row, 'turnId');
    this.title = fieldOf(row, 'text').trim().replace(/\s+/g, ' ').slice(0, 90) || '附件回复';
  }
  static list(rows: ArchiveObject[], web: boolean = false): BranchPoint[] {
    const result: BranchPoint[] = [], turns = new Set<string>();
    for (const row of rows.slice().reverse()) {
      if (row['role'] !== 'assistant' || (web ? row['turnStatus'] !== 'completed' || !/^\d+$/.test(fieldOf(row, 'forkMessageId')) : row['forkable'] !== true) || row['interaction'] === 'response' ||
          row['phase'] === 'commentary' || row['turnStatus'] === 'inProgress') { continue; }
      const point = new BranchPoint(row);
      if (!point.key || !point.version || !point.turn || turns.has(point.turn)) { continue; }
      turns.add(point.turn); result.push(point);
    }
    return result;
  }
}

export function deletionMatches(data: ArchiveObject, id: string): boolean {
  const scope = data['scope'] as string[], rows = data['sessions'] as ArchiveObject[];
  if (data['id'] !== id || !Array.isArray(scope) || !scope.includes(id) || new Set(scope).size !== scope.length ||
      !scope.every((key: string) => typeof key === 'string' && /^[a-f0-9]{8}(-[a-f0-9]{4}){3}-[a-f0-9]{12}$/i.test(key)) ||
      !Array.isArray(rows) || !rows.length || (data['retry'] !== undefined &&
        (!Array.isArray(data['retry']) || (data['retry'] as string[]).length > 0))) { return false; }
  const listed = rows.map((row: ArchiveObject) => fieldOf(row, 'id'));
  return listed.includes(id) && listed.every((key: string) => scope.includes(key)) &&
    new Set(listed).size === listed.length && data['subagentCount'] === scope.length - listed.length;
}

// A menu is a display snapshot. Its target is never inferred from the open editor.
export class SessionAction {
  session: string;
  offset: number;
  cwd: string;
  title: string;
  pinned: boolean;
  kind: string;
  input: string = '';
  preview: ArchiveObject | null = null;
  branch: BranchPoint | null = null;
  constructor(session: string, offset: number, cwd: string, title: string, pinned: boolean, kind: string) {
    this.session = session; this.offset = offset; this.cwd = cwd; this.title = title; this.pinned = pinned; this.kind = kind;
  }
  allowed(row: ArchiveObject): boolean {
    const access = row['access'] as ArchiveObject;
    if (fieldOf(row, 'cwd').trim() !== this.cwd || !access || row['readOnly'] === true) { return false; }
    if (this.kind === 'pin') { return row['bridgePinned'] === this.pinned; }
    if (this.kind === 'rename') {
      return access['canConfigure'] === true && (fieldOf(row, 'title') || fieldOf(row, 'name') || '未命名对话') === this.title &&
        !!this.input.trim() && Array.from(this.input.trim()).length <= 120 && !/[\u0000-\u001f\u007f-\u009f\u2028\u2029]/.test(this.input);
    }
    if (this.kind === 'organization') { return true; }
    if (['running', 'inProgress', 'waiting'].includes(fieldOf(row, 'status')) || row['running'] === true) { return false; }
    if (this.kind === 'message-action') { return access['canEditMessages'] === true && !!this.branch; }
    return this.kind === 'archive' || this.kind === 'delete';
  }
  payload(id: string, fresh: ArchiveObject | null): ArchiveObject {
    if (this.kind === 'rename') { return { 'title': this.input.trim() }; }
    if (this.kind === 'pin') { return { 'pinned': !this.pinned }; }
    const request = util.generateRandomUUID();
    if (this.kind === 'archive') { return { 'id': request, 'archived': true }; }
    if (this.kind === 'message-action' && this.branch) {
      return { 'id': request, 'action': 'fork', 'key': 'sync.' + this.branch.key, 'version': this.branch.version, 'text': null };
    }
    if (this.preview && fresh && fresh['id'] === id && this.preview['id'] === id) {
      if (this.kind === 'delete' && deletionMatches(fresh, id) &&
          JSON.stringify(fresh) === JSON.stringify(this.preview)) {
        return { 'id': request, 'scope': fresh['scope'], 'confirmed': true };
      }
      if (this.kind === 'organization' && fresh['projectId'] === this.preview['projectId'] &&
          JSON.stringify(fresh['identity']) === JSON.stringify(this.preview['identity']) &&
          Array.isArray(fresh['projects']) && (!this.input ||
            (fresh['projects'] as ArchiveObject[]).some((row: ArchiveObject) => row['id'] === this.input))) {
        return { 'id': request, 'kind': 'project', 'expectedId': fresh['projectId'], 'targetId': this.input || null };
      }
    }
    throw new Error('会话范围已变化，请重新核对');
  }
  accepted(wire: ArchiveObject, id: string, host: string): boolean {
    if (wire['host'] !== host) { return false; }
    if (this.kind === 'message-action') {
      const source = wire['source'] as ArchiveObject;
      return wire['status'] === 'created' && wire['action'] === 'fork' && source?.['id'] === id &&
        source['turnId'] === this.branch?.turn && wire['id'] !== id &&
        /^[a-f0-9]{8}(-[a-f0-9]{4}){3}-[a-f0-9]{12}$/i.test(fieldOf(wire, 'id'));
    }
    if (wire['id'] !== id) { return false; }
    if (this.kind === 'rename') { return wire['title'] === this.input.trim(); }
    if (this.kind === 'pin') { return wire['bridgePinned'] === !this.pinned; }
    if (wire['status'] !== 'confirmed') { return false; }
    if (this.kind === 'organization') { return wire['projectId'] === (this.input || null); }
    if (this.kind === 'archive') { return wire['archived'] === true; }
    return this.kind === 'delete' && !!this.preview && JSON.stringify(wire['scope']) === JSON.stringify(this.preview['scope']);
  }
}
