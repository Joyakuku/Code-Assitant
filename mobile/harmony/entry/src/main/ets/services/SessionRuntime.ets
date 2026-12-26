import { DraftFields } from './NativeDraft';
import { ArchiveAccount } from './OfflineArchive';
import { ReaderSnapshot } from './OnlineReader';

class WindowEditor {
  window: number;
  key: string;
  revision: number;
  fields: DraftFields;
  constructor(window: number, key: string, revision: number, fields: DraftFields) {
    this.window = window; this.key = key; this.revision = revision; this.fields = fields;
  }
  freeze(): void {
    // Keep no reference to quotes, editor callbacks, commands or attachments.
    const text = new DraftFields();
    text.text = this.fields.text;
    text.select(this.fields.start, this.fields.end);
    this.fields = text;
  }
}

// One mounted editor can own the IME. Never persist focus or carry it to a
// new window. The existing WindowEditor already binds the account and writer.
class EditorFocus {
  id: number;
  side: boolean;
  owner: WindowEditor;
  restore: () => void;
  phase: string = 'editing';
  touched: boolean = false;
  scope: string = '';
  constructor(id: number, side: boolean, owner: WindowEditor, restore: () => void) {
    this.id = id; this.side = side; this.owner = owner; this.restore = restore;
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
    if (this.owns(window)) { this.focus = null; this.editors.clear(); }
  }
  bindEditor(window: number, base: string, account: ArchiveAccount, proof: ReaderSnapshot,
    revision: number, fields: DraftFields, isolated: boolean): void {
    if (!this.owns(window) || !this.visible || this.blocked) { return; }
    const side = !!proof.sideParent;
    const previous = this.editors.get(side);
    // A detached desktop can own a local text editor. Focus is not an
    // activation grant and cannot follow a change of writer or role.
    const detached = !side && proof.prepareDesktop;
    if (!base || account.status !== 'valid' || !proof.binding || proof.denied || !proof.verifiedSession ||
        proof.page?.session !== proof.verifiedSession || !/^[a-f0-9]{64}$/.test(proof.writerScope) ||
        !proof.directory || !proof.draftAccount || !proof.draftGateway ||
        (side ? !proof.sideEditable || !proof.parentAccount : (!proof.canCompose && !detached) || proof.temporary)) {
      if (this.focus?.side === side) { this.focus = null; }
      this.editors.delete(side); return;
    }
    const key = JSON.stringify([base, account.gateway, account.identity, account.id, account.epoch, account.revision,
      proof.verifiedSession, proof.writerScope, proof.directory, proof.draftAccount, proof.draftGateway, proof.sideParent,
      proof.parentAccount, proof.temporary, isolated, detached ? proof.desktopComparison : '']);
    // Saving in the same mounted editor advances the local revision. A
    // revision change after leaving that editor still cancels the handoff.
    if (previous && previous.window === window && previous.key === key && previous.fields === fields &&
        (previous.revision === revision || (this.focus?.owner === previous && this.focus.phase === 'editing'))) {
      previous.revision = revision; return;
    }
    if (this.focus?.side === side) { this.focus = null; }
    if (previous && previous.window !== window && previous.key === key && previous.revision === revision) {
      fields.text = previous.fields.text;
      fields.select(previous.fields.start, previous.fields.end);
    }
    this.editors.set(side, new WindowEditor(window, key, revision, fields));
  }
  private focus: EditorFocus | null = null;
  private focusSequence: number = 0;
  private windowActive: boolean = false;
  private keyboard: boolean = false;
  private scope: ((side: boolean) => string) | null = null;
  private nextFrame: ((action: () => void) => void) | null = null;

  focusEditor(side: boolean, fields: DraftFields, restore: () => void): number {
    this.focus = null;
    const owner = this.editors.get(side);
    if (!this.visible || !owner || owner.window !== this.window || owner.fields !== fields) { return 0; }
    const scope = this.editorScope(side);
    if (!scope) { return 0; }
    this.focus = new EditorFocus(++this.focusSequence, side, owner, restore);
    this.focus.scope = scope;
    return this.focusSequence;
  }
  releaseFocus(id: number): void {
    if (this.focus?.id === id) { this.focus = null; }
  }
  blurEditor(id: number): void {
    // Blur after the whole window was hidden is a consequence of the mask.
    // A blur while still active is a voluntary end, even if Home follows.
    if (this.focus?.phase === 'editing') { this.releaseFocus(id); }
  }
  cancelPendingFocus(window: number, dismiss: boolean = false): void {
    if (!this.owns(window) || !this.focus) { return; }
    if (!dismiss && this.focus.phase === 'editing') { this.focus.touched = true; }
    else { this.focus = null; }
  }
  acceptSelection(id: number): boolean {
    return this.visible && (!this.focus || (this.focus.id === id && this.focus.phase === 'editing'));
  }
  canRestoreSelection(id: number): boolean {
    const focus = this.focus;
    return this.visible && this.windowActive && !!focus && focus.id === id && !focus.touched &&
      focus.phase === 'editing' && this.editors.get(focus.side) === focus.owner &&
      this.editorScope(focus.side) === focus.scope;
  }
  keyboardHeight(height: number): void {
    if (this.visible && this.windowActive) { this.keyboard = height > 0; }
  }
  windowFocus(active: boolean): void {
    if (!active) {
      if (this.visible && (this.focus?.phase === 'returning' || this.focus?.phase === 'posted')) {
        this.focus = null;
      }
      this.freezeFocus();
      this.keyboard = false;
    } else if (this.focus?.phase === 'inactive') {
      // Losing focus to a popup or notification shade is not a round trip.
      this.focus = null;
    }
    this.windowActive = active;
    if (active) { this.restoreEditor(this.window); }
  }
  private editorScope(side: boolean): string {
    try { return this.scope?.(side) || ''; }
    catch { return ''; }
  }
  private freezeFocus(): void {
    const focus = this.focus;
    if (!focus || focus.phase !== 'editing') { return; }
    const scope = this.windowActive && this.keyboard && this.visible ? this.editorScope(focus.side) : '';
    if (scope !== focus.scope) { this.focus = null; return; }
    focus.phase = 'inactive';
  }
  restoreEditor(window: number): void {
    const focus = this.focus;
    if (!this.owns(window) || !this.visible || !this.windowActive ||
        !focus || focus.phase !== 'returning' || !this.nextFrame) { return; }
    const scope = this.editorScope(focus.side);
    if (!scope) { return; }
    if (scope !== focus.scope) { this.releaseFocus(focus.id); return; }
    focus.phase = 'posted';
    try {
      this.nextFrame(() => {
        if (this.focus !== focus) { return; }
        this.focus = null;
        if (this.owns(window) && this.visible && this.windowActive && this.editorScope(focus.side) === focus.scope &&
            this.editors.get(focus.side) === focus.owner) {
          focus.restore();
        }
      });
    } catch { this.releaseFocus(focus.id); }
  }
  private release: (() => void) | null = null;

  attach(release?: () => void, scope?: (side: boolean) => string, nextFrame?: (action: () => void) => void): number {
    // ArkUI may attach a replacement before notifying the old page. Retire
    // its native listeners and shared transport before publishing a successor.
    this.destroy();
    this.release = release || null;
    this.scope = scope || null; this.nextFrame = nextFrame || null;
    return this.window;
  }
  owns(window: number): boolean { return window === this.window; }
  detach(window: number): void {
    if (this.owns(window)) { this.destroy(); }
  }
  destroy(): void {
    this.invalidate();
    this.scope = null; this.nextFrame = null;
    this.keyboard = false; this.windowActive = false;
    for (const editor of this.editors.values()) {
      if (editor.window === this.window) { editor.freeze(); }
    }
    const release = this.release;
    this.release = null;
    // Keep the old keys available only for synchronous unsubscribe.
    try { release?.(); }
    finally { this.window++; this.active = new SessionTargets(); }
  }
  private block(): void {
    this.generation++; this.check++; this.blocked = true;
  }
  invalidate(): void { this.focus = null; this.block(); }
  visibility(foreground: boolean): void {
    if (this.visible === foreground) { return; }
    if (!foreground) {
      this.freezeFocus();
      if (this.focus?.phase === 'inactive') { this.focus.phase = 'hidden'; }
      else { this.focus = null; }
      this.keyboard = false; this.windowActive = false;
      this.block();
    } else if (this.focus?.phase === 'hidden') { this.focus.phase = 'returning'; }
    this.visible = foreground;
    if (foreground) { this.restoreEditor(this.window); }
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
