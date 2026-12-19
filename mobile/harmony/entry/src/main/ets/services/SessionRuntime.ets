import { DraftFields } from './NativeDraft';
import { ArchiveAccount } from './OfflineArchive';
import { ReaderSnapshot } from './OnlineReader';

class WindowEditor {
  window: number;
  key: string;
  fields: DraftFields;
  constructor(window: number, key: string, fields: DraftFields) {
    this.window = window; this.key = key; this.fields = fields;
  }
  freeze(): void {
    // Keep no reference to quotes, editor callbacks, commands or attachments.
    const text = new DraftFields();
    text.text = this.fields.text;
    text.select(this.fields.start, this.fields.end);
    this.fields = text;
  }
}

// The ability owns the lifetime. No controller, reader, token, or callback
// survives a window. A local check can never publish online authority.
export class SessionTargets {
  selected: string = '';
  root: string = '';
  side: string = '';
  // A subscription ID does not establish that a body is currently open.
  // Read the mounted proof synchronously, before cancelling its listener.
  rootView: (() => ReaderSnapshot | null) | null = null;
  sideView: (() => ReaderSnapshot | null) | null = null;
}

export class SessionRuntime {
  private active: SessionTargets = new SessionTargets();
  targets(window: number): SessionTargets {
    return this.owns(window) ? this.active : new SessionTargets();
  }
  static shared: SessionRuntime = new SessionRuntime();
  visible: boolean = true;
  blocked: boolean = true;
  generation: number = 0;
  private window: number = 0;
  private check: number = 0;

  // One live document per role. Only a freshly verified writer can bind a
  // replacement window, even when its predecessor was visible and online.
  private editors: Map<boolean, WindowEditor> = new Map();
  clearEditors(window: number): void {
    if (this.owns(window)) { this.editors.clear(); }
  }
  bindEditor(window: number, base: string, account: ArchiveAccount, proof: ReaderSnapshot,
    revision: number, fields: DraftFields, isolated: boolean): void {
    if (!this.owns(window) || !this.visible || this.blocked) { return; }
    const side = !!proof.sideParent;
    const previous = this.editors.get(side);
    this.editors.delete(side);
    if (!base || account.status !== 'valid' || !proof.binding || proof.denied || !proof.verifiedSession ||
        proof.page?.session !== proof.verifiedSession || !/^[a-f0-9]{64}$/.test(proof.writerScope) ||
        !proof.directory || !proof.draftAccount || !proof.draftGateway ||
        (side ? !proof.sideEditable || !proof.parentAccount : !proof.canCompose || proof.temporary)) { return; }
    const key = JSON.stringify([base, account.gateway, account.identity, account.id, account.epoch, account.revision,
      proof.verifiedSession, proof.writerScope, proof.directory, proof.draftAccount, proof.draftGateway, proof.sideParent,
      proof.parentAccount, proof.temporary, isolated, revision]);
    if (previous && previous.window !== window && previous.key === key) {
      fields.text = previous.fields.text;
      fields.select(previous.fields.start, previous.fields.end);
    }
    this.editors.set(side, new WindowEditor(window, key, fields));
  }
  private release: (() => void) | null = null;

  attach(release?: () => void): number {
    // ArkUI may attach a replacement before notifying the old page. Retire
    // its native listeners and shared transport before publishing a successor.
    this.destroy();
    this.release = release || null;
    return this.window;
  }
  owns(window: number): boolean { return window === this.window; }
  detach(window: number): void {
    if (this.owns(window)) { this.destroy(); }
  }
  destroy(): void {
    this.invalidate();
    for (const editor of this.editors.values()) {
      if (editor.window === this.window) { editor.freeze(); }
    }
    const release = this.release;
    this.release = null;
    // Keep the old keys available only for synchronous unsubscribe.
    try { release?.(); }
    finally { this.window++; this.active = new SessionTargets(); }
  }
  invalidate(): void {
    this.generation++; this.check++; this.blocked = true;
  }
  visibility(foreground: boolean): void {
    if (this.visible === foreground) { return; }
    this.visible = foreground;
    if (!foreground) { this.invalidate(); }
  }
  begin(): number {
    this.blocked = true;
    return ++this.generation;
  }
  current(window: number, generation: number): boolean {
    return this.owns(window) && this.visible && generation === this.generation;
  }
  verified(window: number, generation: number): boolean {
    if (!this.current(window, generation)) { return false; }
    this.check++; this.blocked = false;
    return true;
  }
  local(): number { return ++this.check; }
  acceptsLocal(window: number, check: number): boolean {
    return this.owns(window) && this.visible && this.blocked && check === this.check;
  }
}
