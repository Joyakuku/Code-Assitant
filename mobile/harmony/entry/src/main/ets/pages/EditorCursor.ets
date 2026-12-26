import { DraftFields } from '../services/NativeDraft';
import { SessionRuntime } from '../services/SessionRuntime';

// Owned by one mounted TextArea. The model keeps UTF-16 offsets, including
// the direction of a selection. Never replay text or IME composition.
export class EditorCursor {
  private runtime: SessionRuntime = SessionRuntime.shared;
  private lease: number = 0;
  private focused: boolean = false;
  private composing: boolean = false;
  private applying: boolean = false;
  private timer: number = -1;
  private echoedStart: number = -1;
  private echoedEnd: number = -1;

  focus(side: boolean, fields: DraftFields, controller: TextAreaController,
    eligible: () => boolean, request: () => void): void {
    this.focused = true;
    this.lease = this.runtime.focusEditor(side, fields, () => {
      if (this.focused || this.composing || !eligible()) { return; }
      const start = fields.start, end = fields.end, text = fields.text;
      this.applying = true;
      try { request(); } catch { this.cancel(); return; }
      // requestFocus is not evidence of focus. Wait for onFocus and discard
      // late callbacks after a touch, edit, blur or document replacement.
      if (!this.applying) { return; }
      this.timer = setTimeout(() => {
        try {
          if (!this.applying || !this.focused || this.composing || !this.runtime.canRestoreSelection(this.lease) ||
              !eligible() || fields.text !== text || fields.start !== start || fields.end !== end) { return; }
          const low = Math.min(start, end), high = Math.max(start, end);
          const current = controller.getSelection();
          if (current && current.start === low && current.end === high) { return; }
          if (low === high) { controller.caretPosition(low); }
          else {
            this.echoedStart = low; this.echoedEnd = high;
            controller.setTextSelection(low, high, { menuPolicy: MenuPolicy.HIDE });
          }
        } catch { /* The native node may already have been retired. */ }
        finally { this.applying = false; }
      }, 0);
    });
  }
  private cancel(): void {
    clearTimeout(this.timer); this.timer = -1; this.applying = false;
    this.echoedStart = -1; this.echoedEnd = -1;
  }
  touch(): void { this.cancel(); }
  initialSelection(): boolean {
    return this.focused && !this.composing && !this.applying &&
      (this.lease ? this.runtime.canRestoreSelection(this.lease) : this.runtime.acceptSelection(0));
  }
  edit(changed: boolean, preview?: PreviewText): void {
    this.composing = !!preview?.value;
    if (!changed && !this.composing) { return; }
    this.cancel();
    if (!this.focused || !this.runtime.acceptSelection(this.lease)) { this.runtime.releaseFocus(this.lease); }
  }
  selection(start: number, end: number): boolean {
    if (!this.focused || !this.runtime.acceptSelection(this.lease)) { return false; }
    const echo = this.echoedStart === start && this.echoedEnd === end;
    this.echoedStart = -1; this.echoedEnd = -1;
    return !echo && !this.applying;
  }
  stopEditing(): void { this.cancel(); this.runtime.blurEditor(this.lease); }
  blur(): void { this.focused = false; this.stopEditing(); }
  close(): void {
    this.cancel(); this.focused = false; this.runtime.releaseFocus(this.lease);
  }
}
