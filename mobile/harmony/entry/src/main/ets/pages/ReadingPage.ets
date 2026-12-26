import { ReadRecovery } from '../services/ReadRecovery';
import { SideHeader } from './SideChoice';
import { ReadingFrames } from '../services/ReadingProbe';
import { patchRows } from '../services/RowUpdates';
import { Motion } from './Motion';
import { ReadingMotion } from './ReadingMotion';
import { MessageArrival, ActivityPulse, reducedMotion } from './MessageArrival';
import { DocumentLines, ReadingDocument } from './ReadingDocument';
import { SurfaceMessage } from './VisualFrame';
import { QueuePanel } from './QueuePanel';
import { SidePosition } from '../services/ProjectTools';
import { PicturePreview } from '../services/PicturePreview';
import { ApprovalPanel } from './ApprovalPanel';
import { Approval, ApprovalQuestion } from '../services/Approval';
import { DraftPanel } from './DraftPanel';
import { sameWriter } from '../services/NativeCommands';
import { AnswerBranch } from '../services/AnswerBranch';
import { AnswerReference, answerReferences } from '../services/AnswerReferences';
import { AnswerFile } from '../services/AnswerFile';
import { HistoryImageGrant } from '../services/HistoryImageGrant';
import { common } from '@kit.AbilityKit';
import { ConversationInput } from './ConversationInput';
import { DraftTransfer } from '../services/DraftTransfer';
import { SideTransfer } from '../services/SideTransfer';
import { NativeDraft } from '../services/NativeDraft';
import { SketchBoard } from './SketchBoard';
import { image } from '@kit.ImageKit';
import { HistoryTransfer } from '../services/HistoryTransfer';
import { OfflineSelection } from '../services/OfflineCapture';
import { OfflineCleanup } from '../services/OfflineCleanup';
import { OfflineAttachments } from './OfflineAttachments';
import { ReadingMetrics } from '../services/ReadingMetrics';
import { OnlineReader, ReaderSnapshot, ReadingHint, SessionTarget } from '../services/OnlineReader';
import { AgentCapsule } from './AgentCapsule';
import { AgentNotice, AgentNoticeTracker } from '../services/AgentNotice';
import { TypeScale, PageMetrics } from './TypeScale';
import { LengthMetrics } from '@kit.ArkUI';
import { ArchiveAccount, ArchiveObject, OfflineArchive } from '../services/OfflineArchive';
import { pasteboard } from '@kit.BasicServicesKit';
import { ReadingPreview } from './ReadingPreview';
import { groupProcessSteps, processSummary, foldReadingTurns, ReadingBlock, ReadingSpan, readingLine, ReadingStyle, readingClock, ProcessChoices, ArchiveReader, ReadingPage, ReadingRoute, ReadingRow, ReadingWindow } from '../services/ArchiveReader';
import { ActionButton, ReadingAction } from './ActionButton';
import { ReadingMessage } from './ReadingMessage';
import { ReadingPicture } from './ReadingPicture';
import { ReadingProcess, ReadingProcessDetail, ProcessInspection, TurnDisclosure, ReadingFileSummary } from './ReadingProcess';
import { CommandRead } from '../services/CommandWindow';
import { TurnReview } from '../services/TurnReview';
import { TurnShelf, TurnDiffPanel } from './TurnShelf';

class ReadingSource implements IDataSource {
  private listeners: DataChangeListener[] = [];
  private items: ReadingRow[] = [];
  private nextId: number = 0;
  // A mounted mixed group follows the current page proof by display id.
  // Child headers survive a revision. Old tool rows never enter the new source.
  private watchers: Map<number, Set<(row: ReadingRow) => void>> = new Map();
  watchProcess(id: number, listener: (row: ReadingRow) => void): () => void {
    const observers = this.watchers.get(id) || new Set<(row: ReadingRow) => void>();
    this.watchers.set(id, observers); observers.add(listener);
    const current = this.items.find((row: ReadingRow) => row.renderId === id);
    if (current) { listener(current); }
    return () => {
      observers.delete(listener);
      if (!observers.size && this.watchers.get(id) === observers) { this.watchers.delete(id); }
    };
  }
  private publishProcess(row: ReadingRow): void {
    this.watchers.get(row.renderId)?.forEach((listener: (item: ReadingRow) => void) => listener(row));
  }
  processOwner(row: ReadingRow): ReadingRow {
    return row.role === 'process' ? this.items.find((item: ReadingRow) => item.renderId === row.renderId) || row : row;
  }
  layoutChanged: boolean = false;
  onPatch: ((oldCount: number, newCount: number, changed: number, rebound: number) => void) | null = null;
  // ReadingWindow can reuse the same row object while changing presentation
  // flags. Keep the last *rendered* values independently of its mutable rows.
  private rendered: Map<string, string> = new Map();
  // Built from the mounted window only. Discard on any non-continuous read.
  completedParts(): Map<string, ReadingRow[]> {
    const groups = new Map<string, ReadingRow[]>();
    for (const item of this.items) {
      if (!item.original?.completed || item.truncated) { continue; }
      const key = item.original.key;
      const group = groups.get(key);
      if (group) { group.push(item); } else { groups.set(key, [item]); }
    }
    return groups;
  }
  private stateOf(item: ReadingRow): string {
    return JSON.stringify([item.turnOpen, item.ended, item.laterQuestion, item.answer]);
  }
  private rememberState(rows: ReadingRow[]): void {
    this.rendered.clear();
    for (const row of rows) { this.rendered.set(row.key, this.stateOf(row)); }
  }
  // Carry only a count across a verified live-to-final prefix. Do not attach
  // transient animation state or a second copy of the text to a snapshot.
  private finalRow: ReadingRow | null = null;
  private finalOffset: number = -1;
  takeFinal(row: ReadingRow): number {
    if (row !== this.finalRow || !this.contains(row)) { return -1; }
    this.finalRow = null;
    return this.finalOffset;
  }
  private startFor(row: ReadingRow): number {
    const tail = this.items[this.items.length - 1];
    if (!tail || !row.canAnimateAnswer() || tail.turn !== row.turn) { return -1; }
    if (row.key === tail.key) { return tail.finalStart(row); }
    return this.containsKey(row.key) ? -1 : 0;
  }
  singleTail(row: ReadingRow): boolean {
    const tail = this.items[this.items.length - 1];
    return this.startFor(row) >= 0 || (!!tail && !tail.original && tail.completed && tail.key === row.key &&
      tail.turn === row.turn && tail.version === row.version && tail.text === row.text && row.canAnimateAnswer());
  }
  private arrivals: Set<number> = new Set();
  private expires: number = 0;
  takeArrival(item: ReadingRow): boolean {
    return this.arrivals.delete(item.renderId) && Date.now() <= this.expires && this.contains(item);
  }
  // Keep existing component objects for unchanged rows. LazyForEach retains
  // handlers by key, so those handlers must still refer to an owned row.
  bindOrigins(rows: ReadingRow[], originals: ReadingRow[]): void {
    if (!rows.some((row: ReadingRow) => !!row.original)) { return; }
    const current = new Map<string, ReadingRow>();
    for (const row of originals) { if (row.completed) { current.set(row.key, row); } }
    for (const row of rows) {
      if (row.original) { row.original = current.get(row.original.key) || row.original; }
    }
  }
  update(rows: ReadingRow[], keepFiles: boolean = true, animate: boolean = false): void {
    const rebound: ReadingRow[] = [];
    const last = rows[rows.length - 1];
    this.finalOffset = animate && keepFiles && last ? this.startFor(last) : -1;
    this.finalRow = this.finalOffset >= 0 ? last : null;
    const previous = new Map<string, ReadingRow>();
    for (const item of this.items) { previous.set(item.key, item); }
    const next = rows.map((row: ReadingRow, index: number) => {
      const old = previous.get(row.key);
      const tail = index === rows.length - 1;
      if (old && tail && keepFiles && old === this.items[index] && old.appendTail(row, animate)) { return old; }
      if (old && !!old.original === !!row.original && (old !== row || this.rendered.get(row.key) === this.stateOf(row)) && old.version === row.version && old.answer === row.answer && old.role === row.role &&
          old.turn === row.turn && (row.role === 'user' || old.turnStatus === row.turnStatus) && old.text === row.text && old.kind === row.kind && old.status === row.status &&
          old.timingOnly === row.timingOnly && old.turnOpen === row.turnOpen && old.completionKnown === row.completionKnown && old.turnError === row.turnError &&
          old.turnStartedAt === row.turnStartedAt && old.turnCompletedAt === row.turnCompletedAt &&
          old.activityType === row.activityType && old.toolName === row.toolName &&
          ((!old.commandActions.length && !row.commandActions.length) || JSON.stringify(old.commandActions) === JSON.stringify(row.commandActions)) &&
          old.stepsOnly === row.stepsOnly && old.planRevision === row.planRevision && old.ended === row.ended && old.laterQuestion === row.laterQuestion && old.alert === row.alert && old.count === row.count &&
          old.messageTime === row.messageTime && old.reasoningCount === row.reasoningCount && old.response === row.response && old.promptQuestion === row.promptQuestion &&
          (row.role !== 'assistant' || old.completed === row.completed) && old.phase === row.phase && old.truncated === row.truncated &&
          ((!row.files.length && !old.sections?.length) || keepFiles) && old.sameFiles(row) &&
          ((!old.attachments.length && !row.attachments.length) || JSON.stringify(old.attachments) === JSON.stringify(row.attachments)) &&
          ((!old.attachmentRefs.length && !row.attachmentRefs.length) || JSON.stringify(old.attachmentRefs) === JSON.stringify(row.attachmentRefs))) {
        // A global watch stamp advances for unrelated messages. Keep the
        // visual row but use only the newly confirmed descriptors on tap.
        // Completing an assistant turn changes the question's metadata, not
        // the user's bubble. Keep the row and its selection, with fresh flags.
        if (!tail) { old.finishTail(); }
        if (row.original) { old.original = row.original; }
        if (row.role === 'user') { old.turnStatus = row.turnStatus; old.completed = row.completed; }
        if (row.files.length) { old.files = row.files; }
        return old;
      }
      if (old && old !== row && row.role === 'process' && old.role === 'process' &&
          row.turn === old.turn && row.turnOpen === old.turnOpen && keepFiles) {
        row.renderId = old.renderId; rebound.push(row); return row;
      }
      const display = tail ? row.displayTail(animate && !old && !!this.items.length) : row;
      if (keepFiles && old && old !== display) { display.inheritMarkup(old); }
      // An earlier segment can change the full answer even if the last
      // segment keeps its server version. Rebind only the affected rows.
      display.renderId = ++this.nextId;
      return display;
    });
    const before = this.items;
    const changed: boolean[] = [];
    const states = new Map<string, string>();
    for (let i = 0; i < next.length; i++) {
      const row = next[i], state = this.stateOf(row);
      changed.push(previous.get(row.key)?.renderId !== row.renderId || this.rendered.get(row.key) !== state);
      states.set(row.key, state);
    }
    const structure = before.length !== next.length || before.some((row: ReadingRow, i: number) => row.key !== next[i].key);
    this.layoutChanged = !!rebound.length || structure || changed.some((change: boolean) => change);
    this.rendered = states;
    this.onPatch?.(before.length, next.length, changed.filter((v: boolean) => v).length, rebound.length);
    // Completion can replace the previous tail with a disclosure. Start the
    // fade only after the last shared key, never when replaying a whole page.
    let tail = next.length - 1;
    while (tail >= 0 && !previous.has(next[tail].key)) { tail--; }
    if (animate && (tail >= 0 || !before.length) && next.length > tail + 1) {
      this.arrivals.clear(); this.expires = Date.now() + 450;
      for (const item of next.slice(Math.max(tail + 1, next.length - 3))) {
        if (item !== this.finalRow && !item.enteringTail() && !previous.has(item.key) &&
            ['assistant', 'user'].includes(item.role) && !!item.text.trim()) {
          this.arrivals.add(item.renderId);
        }
      }
    }
    if (structure && this.listeners.length && before.length && before.some((row: ReadingRow, i: number) =>
        row.key !== next[i]?.key)) {
      this.items = before.slice();
      patchRows(this.items, next, this.listeners, before.map((row: ReadingRow) => row.key),
        next.map((row: ReadingRow) => row.key), changed, true);
      for (const row of rebound) { this.publishProcess(row); }
      return;
    }
    // ArkUI queries totalCount and getData inside each notification. The
    // next appended record must not exist until its own onDataAdd.
    const held = before.length;
    this.items = structure && this.listeners.length ? next.slice(0, held) : next;
    for (const row of rebound) { this.publishProcess(row); }
    for (let i = 0; i < this.items.length && i < held; i++) {
      if (changed[i]) { this.listeners.forEach((listener: DataChangeListener) => listener.onDataChange(i)); }
    }
    for (let i = this.items.length; i < next.length; i++) {
      this.items.push(next[i]);
      this.listeners.forEach((listener: DataChangeListener) => listener.onDataAdd(i));
    }
  }
  // Do this before the composer can rebind the list, including refreshes
  // which only change the user's ability to reply.
  retainProcesses(rows: ReadingRow[]): void {
    if (!rows.some((row: ReadingRow) => row.role === 'process')) { return; }
    const processes = new Map<string, ReadingRow>();
    for (const item of this.items) { if (item.role === 'process') { processes.set(item.key, item); } }
    for (const row of rows) {
      if (row.role !== 'process') { continue; }
      const prior = processes.get(row.key);
      if (prior) { row.retainProcess(prior); }
    }
  }
  indexOf(item: ReadingRow): number { return this.items.indexOf(item); }
  containsKey(key: string): boolean { return this.rendered.has(key); }
  hasChangeCard(item: ReadingRow): boolean {
    // A refresh can retain the displayed row even when the proof was replaced.
    // Match the whole loaded list, never the viewport or mounted LazyForEach cells.
    return this.items.some((row: ReadingRow) => row.role === 'event' && row.kind === 'fileChanges' &&
      row.key === item.key && row.version === item.version && row.turn === item.turn &&
      row.completed && row.changes.length > 0);
  }
  answerPaths(end: ReadingRow): AnswerReference[] { return answerReferences(this.items, end); }
  contains(item: ReadingRow): boolean {
    return this.items.includes(item) || this.items.some((group: ReadingRow) => group.sections?.includes(item));
  }
  partition(item: ReadingRow, rows: ReadingRow[]): boolean {
    if (!this.items.includes(item) || !item.splitProcess(rows)) { return false; }
    this.publishProcess(item);
    return true;
  }
  refreshItem(item: ReadingRow): void {
    const at = this.items.indexOf(item);
    if (at < 0) { return; }
    item.renderId = ++this.nextId;
    this.listeners.forEach((listener: DataChangeListener) => listener.onDataChange(at));
  }
  totalCount(): number { return this.items.length; }
  getData(index: number): ReadingRow { return this.items[index]; }
  registerDataChangeListener(listener: DataChangeListener): void {
    if (!this.listeners.includes(listener)) { this.listeners.push(listener); }
  }
  unregisterDataChangeListener(listener: DataChangeListener): void {
    this.listeners = this.listeners.filter((item: DataChangeListener) => item !== listener);
  }
  remember(route: ReadingRoute, first: number, offset: number): void { route.remember(this.items, first, offset); }
  locate(route: ReadingRoute): number { return route.locate(this.items); }
  beforeAnchor(item: ReadingRow, route: ReadingRoute): boolean {
    const at = this.items.indexOf(item);
    return at >= 0 && at < this.locate(route);
  }
  load(items: ReadingRow[]): void {
    this.onPatch?.(this.items.length, items.length, items.length, -1);
    this.layoutChanged = true;
    this.arrivals.clear(); this.finalRow = null;
    // New targets and explicit navigation replace the whole projection.
    const last = items.length - 1;
    if (last >= 0) {
      const tail = items[last].displayTail();
      if (tail !== items[last]) { items = items.slice(); items[last] = tail; }
    }
    for (const item of items) { item.renderId = ++this.nextId; }
    this.items = items; this.rememberState(items);
    this.listeners.forEach((listener: DataChangeListener) => listener.onDataReloaded());
  }
}

// Stable coordinates only. Evicting a page does not retain its text, proof
// or a display-list index which could silently point to another message.
class SearchMark {
  key: string;
  version: string;
  part: string;
  cursor: string;
  constructor(row: ReadingRow, cursor: string = '') {
    this.key = row.original?.key || row.key; this.version = row.version;
    this.part = row.key; this.cursor = cursor;
  }
  matches(row: ReadingRow): boolean {
    return row.key === this.part && row.version === this.version && (row.original?.key || row.key) === this.key;
  }
}

interface ReadingParent {
  route: ReadingRoute;
  proof: ReaderSnapshot;
  rows: ReadingRow[];
  title: string;
  more: string;
  previous: string;
}

interface FoldPosition {
  index: number;
  offset: number;
  current: () => boolean;
}

@Component
export struct NativeReadingPage {
  @Prop resumeAction: string = '';
  resumeTap: () => void = () => {};
  @Prop @Watch('readingAccessChanged') readingOnly: boolean = false;
  @Prop auxiliary: boolean = false;
  windowCurrent: () => boolean = () => false;
  @Prop connectionNote: string = '';
  @Prop connectionAction: string = '';
  connectionTap: () => void = () => {};
  watchQueue: (proof: ReaderSnapshot, hint: (valid: boolean) => void) => () => void = () => () => {};
  journal: (proof: ReaderSnapshot, operation: string, attempt: string, previous: ArchiveObject | null,
    next: ArchiveObject | null) => Promise<string> = async () => '';
  @Prop @Watch('styleChanged') display: Record<string, string> = {};
  @State bodySize: number = 17;
  @State codeSize: number = 14;
  @State leading: number = 1.65;
  @State processDefault: string = 'auto';
  @State inputOpen: boolean = false;
  @State outputOpen: boolean = false;
  @State codeWrap: boolean = false;
  private wide: boolean = false;
  private readingWidth: number = 0;
  // Seed the lazy list with the actual target before ArkUI builds its first
  // viewport. A deep conversation must never walk through its old messages.
  private firstLayoutIndex: number = 0;
  private startAtEnd: boolean = false;
  private listReady(): void {
    if (this.initialPage && !this.movement && this.source.totalCount()) {
      this.scroll.scrollToIndex(this.firstLayoutIndex, false, ScrollAlign.END);
      return;
    }
    if (!this.startAtEnd) { return; }
    this.startAtEnd = false;
    if (!this.attached || this.movement || this.finding || this.historyOpen || !this.canPrepend) { return; }
    this.endRoute = this.route;
    this.syncQuestion(); this.followBottom(true);
  }
  private endRoute: ReadingRoute | null = null;
  private trackEnd(): void {
    if (this.historyOpen && this.newer) { this.endRoute = null; return; }
    if (this.finding || this.loading || this.empty || this.catalog || this.failed) { return; }
    try {
      if (this.scroll.isAtEnd()) { this.endRoute = this.route; }
      else if (this.scrolling) { this.endRoute = null; }
    }
    catch { this.endRoute = null; }
  }
  private following(): boolean {
    return this.endRoute === this.route && !this.scrolling && !this.finding &&
      !this.historyOpen && this.canPrepend && this.route.mode === 'recent';
  }
  // An inline decision below a complete plan has no scrollable content.
  // File, command and partial-plan reviews must still start at their heading.
  private compactPlan(): boolean {
    return this.approvals.length === 1 && this.showsPlan(this.approvals[0]);
  }
  private canKeepEnd(): boolean {
    return this.endRoute === this.route && this.presented && !this.scrolling && !this.finding &&
      !this.loading && !this.failed && !this.empty && !this.checking && !this.paging && (!this.approvals.length || this.compactPlan()) &&
      !this.turnDiff && !this.imageName && !this.previewBlock && !this.queueOpen && !this.historyOpen && this.route.mode === 'recent';
  }
  private keepEnd(fontChanged: boolean = false, checks: number = 3): void {
    // Rotation can change only height inside a fixed-width side conversation.
    // A new gesture, search, route or approval always takes priority.
    const revision = this.revision, route = this.route, movement = this.movement;
    clearTimeout(this.restoreTimer);
    this.restoreTimer = setTimeout(() => {
      if (revision === this.revision && route === this.route && movement === this.movement && this.canKeepEnd()) {
        if (this.interrupted || this.readingOnly) { return; }
        if (this.motion.active() || this.motion.paragraphs.active()) { this.followBottom(); return; }
        // Newly measured lazy rows can invalidate the previous pixel extent.
        // Target the final row directly unless a live status follows it.
        const last = this.source.totalCount() - 1;
        if (fontChanged && !this.approvals.length && last >= 0 && !this.activity && !this.responseNotice) {
          this.scroll.scrollToIndex(last, false, ScrollAlign.END);
          if (checks > 0) {
            // A second layout can replace estimates with measured row heights.
            // Stop as soon as the end is visible, or on any manual movement.
            this.restoreTimer = setTimeout(() => {
              if (revision !== this.revision || route !== this.route || movement !== this.movement ||
                  !this.canKeepEnd() || this.source.totalCount() !== last + 1) { return; }
              try {
                if (!this.scroll.isAtEnd()) { this.keepEnd(true, checks - 1); }
              } catch { /* The list detached during navigation. */ }
            }, 80);
          }
        } else { this.scroll.scrollEdge(Edge.Bottom); }
      }
    }, 0);
  }
  @State gutter: number = 16;
  private measureReading(width: number, height: number): void {
    if (!Number.isFinite(width) || width <= 0 || !Number.isFinite(height) || height <= 0) { return; }
    if (width === this.readingWidth && height === this.readingHeight) { return; }
    const measured = this.readingWidth > 0;
    this.readingWidth = width; this.readingHeight = height;
    // Use the reader's width, so opening the keyboard never switches margins.
    const main = !this.auxiliary && !!(this.initialProof || this.initialPage);
    const gutter = this.side ? 0 : width < 600 ? 16 : main ? 40 : 24;
    const reflow = this.gutter !== gutter;
    const wide = width > 720;
    const pinned = measured && this.canKeepEnd();
    if (wide !== this.wide || reflow) {
      this.wide = wide;
      this.applyStyle(measured && !pinned && !this.scrolling && !this.finding && !this.approvals.length, gutter);
    }
    if (pinned) { this.keepEnd(); }
  }
  private fontScale: number = 0;
  private checkFontScale(): void {
    // An application or system font change can reflow rows without resizing the window.
    const ui = this.getUIContext();
    const scale = ui.px2vp(ui.fp2px(100));
    if (this.fontScale > 0 && this.fontScale !== scale && this.canKeepEnd()) { this.keepEnd(true); }
    this.fontScale = scale;
  }
  private styleChanged(): void {
    const body = this.bodySize, wrap = this.codeWrap, disclosure = this.processDefault;
    const pinned = this.canKeepEnd();
    this.applyStyle(!pinned);
    if (pinned && (body !== this.bodySize || wrap !== this.codeWrap || disclosure !== this.processDefault)) {
      this.keepEnd(true);
    }
  }
  private applyStyle(preserve: boolean, gutter: number = this.gutter): void {
    const style = new ReadingStyle(this.display, this.wide);
    const anchor = preserve && !this.loading && !this.catalog && !this.empty && !this.failed &&
      (this.gutter !== gutter || this.bodySize !== style.body || this.codeSize !== style.code || this.leading !== style.leading ||
        this.processPercent !== style.percent || this.inputOpen !== style.inputOpen || this.outputOpen !== style.outputOpen ||
        this.processDefault !== style.processDefault || this.codeWrap !== style.wrap);
    if (anchor) { this.remember(); }
    this.gutter = gutter;
    this.bodySize = style.body; this.codeSize = style.code; this.leading = style.leading;
    this.inputOpen = style.inputOpen; this.outputOpen = style.outputOpen;
    this.processDefault = style.processDefault; this.codeWrap = style.wrap;
    this.processPercent = style.percent;
    if (anchor) { this.restore(this.revision); }
  }
  allowDraft: boolean = false;
  allowCopyDraft: boolean = false;
  registerResume: (flush: () => Promise<boolean>, check: () => Promise<boolean>, copy?: () => boolean) => void = () => {};
  localAllowed: () => boolean = () => false;
  @State private copyStamp: number = 0;
  @State private savedFilesOpen: boolean = false;
  private savedFilesBack: () => void = () => {};
  private flushDraft: () => Promise<boolean> = async () => true;
  @State draft: NativeDraft | null = null;
  @State draftFailure: boolean = false;
  private saveDraft: () => Promise<boolean> = async () => true;
  private quoteDraft: (text: string, key: string) => boolean = () => false;
  private leaving: boolean = false;
  private async leaveDraft(next: () => void): Promise<void> {
    if (!this.draft) { next(); return; }
    if (this.leaving) { return; }
    this.leaving = true;
    const revision = this.revision;
    try {
      if (await this.saveDraft() && revision === this.revision) { next(); }
    } finally { this.leaving = false; }
  }
  private async openDraft(route: ReadingRoute, revision: number): Promise<void> {
    if ((!this.allowDraft && !this.allowCopyDraft) || !this.archive || this.account.status !== 'valid' || this.initialPage || this.initialProof ||
        this.snapshot || route.mode !== 'recent' || this.draft || revision !== this.revision) { return; }
    try {
      const archive = this.archive;
      const owner = await archive.serial(() => archive.copyOwner(this.account, route.session)) as string;
      if (owner ? !this.allowCopyDraft : !this.allowDraft) { return; }
      const editor = new NativeDraft(archive, this.account, route.session, this.title, false, owner);
      await editor.open();
      if (revision === this.revision && !this.snapshot && !this.checking) {
        this.draft = editor;
      }
    } catch { if (revision === this.revision) { this.draftFailure = true; } }
  }
  @State initialPage: ReadingPage | null = null;
  @Prop @Watch('acceptVerified') verified: boolean = false;
  verifiedProof: () => ReaderSnapshot | null = () => null;
  verifiedOnline: () => OnlineReader | null = () => null;
  verifiedAttempt: () => string = () => '';
  @Prop canCreate: boolean = false;
  @Prop canForkAnswer: boolean = false;
  forkAnswer: (target: AnswerBranch) => void = () => {};
  @Prop directorySubtitle: string = '';
  @State private atStart: boolean = false;
  cachePage: (proof: ReaderSnapshot, visible: ReadingRow[]) => void = () => {};
  @State initialProof: ReaderSnapshot | null = null;
  side: boolean = false;
  sidePosition: SidePosition | null = null;
  unavailable: () => void = () => { this.close(); };
  verifyEditor: (initial: ReaderSnapshot, fresh: ReaderSnapshot) => void = () => {};
  editable: (session: string) => boolean = () => false;
  openComposer: (proof: ReaderSnapshot) => Promise<DraftTransfer | null> = async () => null;
  newChat: (() => void) | null = null;
  openSide: (proof: ReaderSnapshot) => Promise<SideTransfer | null> = async () => null;
  @State connectingEditor: boolean = false;
  @State connectAvailable: boolean = false;
  @State connectionIssue: string = '';
  @State desktopLink: string = '';
  private async recoverInput(): Promise<void> {
    const proof = this.proof, generation = this.liveGeneration;
    if (this.connectingEditor || !this.online || !proof || !this.attached || !this.presented ||
        !this.canPrepend || this.finding || this.composeReady || this.sideReady) { return; }
    if (this.historyOpen || !this.connectAvailable || this.interrupted) { await this.refreshRecent('control'); return; }
    // A refresh may replace the proof object while the user is confirming.
    // Bind to the same live target and executor, never to the JS object address.
    const sameWindow = (): boolean => this.attached && this.presented && !this.side && this.canPrepend &&
      !this.finding && !this.historyOpen && !this.interrupted && this.liveGeneration === generation &&
      this.route.session === proof.verifiedSession;
    const current = (): boolean => sameWindow() && this.connectAvailable && proof.sameAttachment(this.proof);
    this.connectingEditor = true; this.connectionIssue = '';
    const reader = this.online.projectReader();
    let issue = '';
    try {
      if (!await reader.connectDesktop(proof, current)) { issue = '连接状态已变化，请重新核对'; }
    } catch (error) {
      const reason = (error as Error).message;
      issue = / 409$/.test(reason) ? '电脑端未能连接原会话，请检查 Codex 接入' :
        / (401|403)$/.test(reason) ? '请重新核对当前登录和访问权限' : '连接结果待核对，请检查电脑端状态';
    } finally {
      reader.cancel(); this.connectingEditor = false;
      if (sameWindow() && !this.composeReady) {
        this.connectionIssue = issue || '已请求连接，尚未取得发送权限';
        // Only a passive read can restore the editor. Never retry activation.
        this.hint(true, 'control');
      }
    }
  }
  private updateInput: () => void = () => {};
  private quoteInput: (text: string, key: string) => boolean = () => false;
  private inputBack: () => boolean = () => false;
  private draftInput(): ReaderSnapshot | null {
    if (this.connectAvailable && this.attached && !this.interrupted && !this.historyOpen &&
        this.proof?.prepareDesktop) { return this.proof; }
    return this.currentInput();
  }
  private currentInput(): ReaderSnapshot | null {
    return this.attached && (this.composeReady || this.sideReady) && !this.interrupted ? this.proof : null;
  }
  respond: (proof: ReaderSnapshot, card: Approval, response: ArchiveObject) => Promise<string> = async () => 'blocked';
  @State approvals: Approval[] = [];
  @State responding: string = '';
  @State responseNotice: string = '';
  @State questionVersion: string = '';
  @State questionCount: number = 0;
  @State turnRevision: number = 0;
  @State turnDiff: boolean = false;
  private reviewingQuestion(): boolean {
    return this.canPrepend && !this.finding && !this.historyOpen && !this.interrupted &&
      !this.questionVersion && !this.turnDiff && this.questionCount > 0;
  }
  private questionCards(): Approval[] {
    return this.approvals.filter((card: Approval) => card.questions.length > 0);
  }
  private postponed: Set<string> = new Set();
  private showQuestion(card: Approval): void {
    if (this.readingOnly || !card.questions.length || this.turnDiff || !this.presented || this.interrupted || this.responding || this.stopping || this.queueOpen || this.imageName ||
        this.previewBlock || this.finding || this.historyOpen || !this.canPrepend ||
        !this.approvals.some((entry: Approval) => entry.version === card.version && entry.id === card.id)) { return; }
    this.pendingReview = false;
    this.questionVersion = card.version;
    // Only an explicit tap can reach this point while editing.
    if (this.composing) {
      try { this.getUIContext().getFocusController().clearFocus(); } catch { /* Editor already detached. */ }
    }
  }
  private deferQuestion(): void {
    if (this.responding) { return; }
    this.postponed.add(this.questionVersion); this.questionVersion = '';
    if (!this.side && this.questionCards().length) { this.pendingReview = true; }
  }
  private readingAccessChanged(): void {
    if (this.readingOnly) { this.clearAgentNotices(); }
    if (!this.attached || this.readingOnly || this.interrupted || this.streamPaused) { return; }
    this.syncQuestion();
    if (this.presented && this.questionCount > this.questionCards().length && !this.liveBusy) {
      this.hint(true, 'control');
    }
  }
  private syncQuestion(): void {
    if (this.questionVersion && !this.approvals.some((item: Approval) => item.version === this.questionVersion)) {
      this.questionVersion = '';
    }
    if (this.composing || !this.presented || this.questionVersion || !this.following() ||
        this.loading || this.paging || this.checking) { return; }
    const question = this.approvals.find((item: Approval) => item.questions.length > 0 && !this.postponed.has(item.version));
    if (question) { this.showQuestion(question); }
  }
  private pendingForms: Approval[] = [];
  private sketchExpiryTimer: number = -1;
  private retainForms(next: Approval[]): void {
    clearTimeout(this.sketchExpiryTimer); this.sketchExpiryTimer = -1;
    for (const prior of this.pendingForms) {
      if (prior.sketch && !next.includes(prior)) { prior.clearSketch(); }
    }
    this.pendingForms = next;
    this.expireSketches();
  }
  private expireSketches(): void {
    let delay = 0;
    for (const card of this.pendingForms) {
      if (!card.sketch) { continue; }
      const remaining = card.expires * 1000 - Date.now();
      if (remaining <= 0) { card.clearSketch(); }
      else { delay = delay ? Math.min(delay, remaining) : remaining; }
    }
    if (delay && this.attached) {
      this.sketchExpiryTimer = setTimeout(() => this.expireSketches(), Math.min(30000, delay));
    }
  }
  private formScope: string = '';
  private reviewScope(proof: ReaderSnapshot): string {
    return JSON.stringify([proof.verifiedSession, proof.directory, proof.draftGateway, proof.draftAccount,
      proof.sideParent, proof.parentAccount, proof.temporary, proof.writerScope]);
  }
  private sameControl(proof: ReaderSnapshot): boolean {
    const current = this.currentInput();
    return !!current && !current.denied && !!proof.binding && proof.binding === current.binding &&
      this.reviewScope(proof) === this.reviewScope(current) && this.formScope === this.reviewScope(proof) &&
      proof.attachEpoch === current.attachEpoch && proof.activeTurn === current.activeTurn;
  }
  private reviewTitle(): string {
    const questions = this.questionCards();
    if (questions.length) {
      const card = questions.find((item: Approval) => !this.postponed.has(item.version)) || questions[0];
      return card.sketch ? '有待标注的草图' : '有待回答的问题';
    }
    return this.approvals.some((item: Approval) => !!item.plan) ? '计划已就绪' : '有待处理的审批';
  }
  private visibleReviewTurn(proof: ReaderSnapshot): string {
    const page = proof.page;
    if (proof.denied || proof.sideParent || !page || page.session !== proof.verifiedSession ||
        page.cursor || page.gaps || !page.rows.length) { return ''; }
    const last = page.rows[page.rows.length - 1], turn = last.turn || last.responseTurn;
    return !turn || turn === 'history' || proof.activeTurn && proof.activeTurn !== turn ? '' : turn;
  }
  private confirmedReviews: ArchiveObject[] = [];
  private rememberReview(proof: ReaderSnapshot, card: Approval, reply: ArchiveObject): void {
    const current = this.currentInput(), turn = this.visibleReviewTurn(proof);
    if (!current || !turn || this.visibleReviewTurn(current) !== turn ||
        (card.requestTurn || proof.activeTurn) !== turn || card.questions.length ||
        this.confirmedReviews.some((row: ArchiveObject) => row['version'] === card.version)) { return; }
    let title = '', text = '';
    if (card.plan && card.planTurn === turn) {
      title = reply['action'] === 'implement' ? '已提交执行计划' : '已提交修改意见';
      text = (reply['planContent'] || reply['text'] || card.plan) as string;
    } else if (!card.plan && card.decisions.includes(reply['decision'] as string)) {
      title = reply['decision'] === 'accept' ? '已提交 · 仅本次允许' :
        reply['decision'] === 'decline' ? '已提交 · 拒绝' : '已提交 · 取消请求';
      text = card.details.find(item => item.label === '命令')?.text || card.title;
    }
    if (!title) { return; }
    this.confirmedReviews.push({ 'turn': turn, 'version': card.version, 'title': title, 'text': text });
    if (this.confirmedReviews.length > 32) { this.confirmedReviews.shift(); }
    current.confirmedReviews = this.confirmedReviews.slice();
  }
  @State responsePending: boolean = false;
  private pendingReplyTurn: string = '';
  private replyRecheck: boolean = false;
  private recheckControl(reply: boolean): void {
    if (this.readingOnly || this.interrupted || this.responding || this.stopping || !this.presented ||
        !this.currentInput() || this.historyOpen || this.finding || !this.canPrepend) { return; }
    if (reply) { this.replyRecheck = true; }
    this.hint(true, 'control');
  }
  private formBinding: Object | null = null;
  private skippedForm: Approval | null = null;
  private skippedId: string = '';
  private submitted: Set<string> = new Set<string>();
  private showsPlan(card: Approval): boolean {
    return !!card.plan && !!card.planTurn && !!this.proof?.page?.rows.some((row: ReadingRow) =>
      row.turn === card.planTurn && row.kind === 'plan' && row.role === 'assistant' && !row.truncated && row.text === card.plan);
  }
  private async sketchBase(card: Approval): Promise<ArrayBuffer | null> {
    const proof = this.currentInput();
    if (!proof?.page || !this.online || !this.presented || !card.annotateLast || !card.sketch) { return null; }
    const row = proof.page.rows.slice().reverse().find((r: ReadingRow) =>
      r.role === 'user' && r.attachmentRefs.some((ref: ArchiveObject) => ref['onlineLabel'] === true));
    if (!row || row.attachmentRefs.length !== 1) { return null; }
    const reader = this.online.projectReader();
    try {
      const data = await reader.previewImage(proof, row, 0);
      const live = this.currentInput();
      if (!data || !this.presented || !live || live.verifiedSession !== proof.verifiedSession ||
          live.draftAccount !== proof.draftAccount || live.binding !== proof.binding ||
          !live.approvals.some((a: Approval) => a.sketch === card.sketch && a.version === card.version)) { return null; }
      return data.buffer.slice(data.byteOffset, data.byteOffset+data.byteLength);
    } finally { reader.cancel(); }
  }
  private async confirmReply(card: Approval, response: ArchiveObject): Promise<void> {
    const proof = this.proof, generation = this.liveGeneration;
    const current = (): boolean => !this.readingOnly && this.attached && this.presented && (this.composeReady || this.sideReady) && this.canPrepend &&
      !this.finding && !this.historyOpen && !this.queueOpen && !this.turnDiff && this.liveGeneration === generation &&
      !!proof && this.sameControl(proof) && this.approvals.some((row: Approval) =>
      row.version === card.version && row.id === card.id && (!card.sketch || card.sameSketch(row)));
    if (!proof || this.responding || this.stopping || !current() || this.submitted.has(card.version)) { return; }
    this.responding = card.version;
    try {
      const skip = response['action'] === 'skip';
      if (response['decision'] || response['action'] === 'implement' || skip) {
        const label = skip ? '跳过此题' : card.plan ? (response['planContent'] ? '执行修改后的计划' : '执行计划') : response['decision'] === 'accept' ? '本次允许' : response['decision'] === 'decline' ? '拒绝' : '取消请求';
        const choice = await this.getUIContext().getPromptAction().showDialog({
          title: label + '？', message: this.headerTitle + '\n' + (skip ?
            card.questions.find((q: ApprovalQuestion) => q.id === response['questionId'])?.title || card.title : card.title),
          buttons: [{ text: '返回查看', color: $r('app.color.accent') }, { text: label, color: $r('app.color.accent') }] });
        if (choice.index !== 1) { return; }
      }
      if (!current()) { return; }
      const scope = this.formScope;
      this.submitted.add(card.version);
      // Defer a pending refresh while a partial skip is being confirmed.
      if (skip) { this.liveGeneration++; this.liveRead?.cancel(); }
      let outcome = 'unknown';
      try { outcome = await this.respond(proof, card, response); } catch { /* No receipt. */ }
      if (!this.attached || scope !== this.formScope || proof.binding !== this.formBinding || !this.sameControl(proof)) { return; }
      this.responsePending = !['requested', 'blocked'].includes(outcome);
      this.pendingReplyTurn = this.responsePending ? this.visibleReviewTurn(proof) : ''; this.replyRecheck = false;
      if (outcome === 'blocked') {
        this.submitted.delete(card.version);
        this.responseNotice = card.uploading && response['sketch'] ?
          '回答尚未发出。再次点击发送回答将先核对原图。若上传未完成，可继续标注后重新确认。' : '请求已变化或过期，本次未发出，请核对最新请求';
      } else {
        if (card.questions.length && this.approvals.some((row: Approval) => row.version === card.version)) {
          this.questionCount = Math.max(0, this.questionCount - 1);
        }
        if (card.sketch) { card.clearSketch(); }
        this.approvals = this.approvals.filter((row: Approval) => row.version !== card.version);
        if (this.questionVersion === card.version) { this.questionVersion = ''; }
        const action = card.plan ? '计划操作' : card.questions.length ? (skip ? '跳过问题' : '回答') : '审批';
        this.responseNotice = outcome === 'requested' ? (skip ? '已跳过此题' : '已提交回应，等待确认') :
          action + (outcome === 'mismatch' ? '回执不匹配，请核对原请求' : '结果待确认，请核对原请求');
        if (outcome === 'requested') { this.rememberReview(proof, card, response); }
        if (outcome === 'requested' && skip) {
          this.skippedForm = card; this.skippedId = String(response['questionId']);
        }
        if (outcome !== 'requested' && card.feedback) { this.responseNotice += '\n' + card.feedback; }
        if (outcome !== 'requested' && !skip && card.questions.length) {
          this.responseNotice += '\n' + card.questions.map((q: ApprovalQuestion) =>
            q.title + '\n' + (card.sketch ? '草图请求，请核对原会话' : q.answer().join('、'))).join('\n');
        }
      }
      this.hint(true, 'control');
    } catch { /* A dismissed dialog cannot authorize an action. */ }
    finally { this.responding = ''; if (this.dirty) { this.hint(true, 'control'); } }
  }
  webAction: (proof: ReaderSnapshot, action: string, fields: ArchiveObject) => Promise<string> = async () => 'blocked';
  stopTask: (proof: ReaderSnapshot) => Promise<string> = async () => 'blocked';
  @State webEdit: string = '';
  @State webText: string = '';
  @State webBusy: boolean = false;
  private async changeQueue(operation: string, row: ArchiveObject | null = null): Promise<void> {
    const proof = this.proof;
    if (this.readingOnly || this.interrupted || !this.attached || !this.composeReady || this.webBusy || !proof?.webVersion || this.historyOpen ||
        !this.presented || this.finding || !this.canPrepend || this.stopping || this.responding) { return; }
    const fields: ArchiveObject = {};
    if (row) {
      fields['queueId'] = row['id']; fields['itemVersion'] = row['version']; fields['operation'] = operation;
      if (operation === 'edit') {
        if (!this.webText.trim() || this.webEdit !== row['version']) { return; }
        fields['text'] = this.webText;
      }
    }
    this.webBusy = true;
    try {
      if (operation === 'cancel') {
        const result = await this.getUIContext().getPromptAction().showDialog({
          title: '从队列移除这条消息？', message: String(row?.['text'] || '附件').slice(0, 160),
          buttons: [{ text: '取消', color: $r('app.color.accent') }, { text: '移除', color: $r('app.color.danger') }] });
        if (result.index !== 1 || this.proof?.verifiedSession !== proof.verifiedSession || !this.presented || !this.attached) { return; }
      }
      if (this.proof !== proof || this.readingOnly || this.interrupted) { return; }
      const outcome = await this.webAction(proof, row ? 'queue-action' : 'continue', fields);
      if (!this.attached || this.proof?.verifiedSession !== proof.verifiedSession) { return; }
      if (outcome === 'submitted') { this.webEdit = ''; this.webText = ''; }
      this.getUIContext().getPromptAction().showToast({ message: outcome === 'submitted' ? '已提交' :
        outcome === 'blocked' ? '会话或队列已变化，请重新核对' : '结果待核对，请在电脑端查看' });
      this.hint(true, 'control');
    } finally { this.webBusy = false; }
  }
  @State stopping: boolean = false;
  @State stopVersion: string = '';
  @State stopNotice: string = '';
  private attemptedStop: string = '';
  private async confirmStop(): Promise<void> {
    const proof = this.proof, version = this.stopVersion, generation = this.liveGeneration;
    if (this.stopping || this.responding || !version || !proof || version !== proof.stopVersion || !(this.composeReady || this.sideReady) ||
        !this.attached || this.readingOnly || !this.presented || !this.sameControl(proof) ||
        this.attemptedStop === version) { return; }
    this.stopping = true;
    try {
      const choice = await this.getUIContext().getPromptAction().showDialog({
        title: '停止当前任务？', message: this.title + (proof.webVersion ?
          '\n只停止本轮。队列中的 ' + proof.webQueue.length.toString() + ' 条消息仍会继续执行。' : ''),
        buttons: [{ text: '取消', color: $r('app.color.accent') }, { text: '停止任务', color: $r('app.color.danger') }] });
      if (generation !== this.liveGeneration || this.readingOnly || choice.index !== 1 || !this.attached || !(this.composeReady || this.sideReady) || this.historyOpen || this.stopVersion !== version ||
          !this.sameControl(proof) || !this.presented || this.queueOpen || this.turnDiff || !this.canPrepend || this.finding) { return; }
      this.attemptedStop = version;
      let outcome = 'unknown';
      try { outcome = await this.stopTask(proof); } catch { /* No receipt after confirmation. */ }
      if (!this.attached || !this.sameControl(proof)) { return; }
      this.stopVersion = '';
      this.stopNotice = outcome === 'requested' ? '已请求停止，等待任务状态更新' :
        outcome === 'blocked' ? '任务或连接已变化，请刷新核对' : '停止结果待确认，请核对最新任务';
      this.hint(true, 'control');
    } catch { /* Dismissing the system dialog never dispatches a command. */ }
    finally { this.stopping = false; }
  }
  @State sideReady: boolean = false;
  @State composeReady: boolean = false;
  private localOutbox: () => boolean = () => false;
  @State queueSection: string = 'gateway';
  @State queueOpen: boolean = false;
  @State queueAvailable: boolean = false;
  private queueOwner: ReaderSnapshot | null = null;
  private queueBack: () => void = () => {};
  private closeQueue(): void { this.queueOpen = false; this.queueOwner = null; this.syncQuestion(); }
  private ownsQueue(): boolean {
    const owner = this.queueOwner;
    return !this.readingOnly && !this.interrupted && !!owner && this.queueOpen && this.attached && this.queueAvailable &&
      this.editable(owner.sideParent || owner.verifiedSession) && this.proof?.verifiedSession === owner.verifiedSession &&
      this.proof.sideParent === owner.sideParent && this.proof.parentAccount === owner.parentAccount &&
      this.proof.temporary === owner.temporary && this.proof.queueVersion === owner.queueVersion &&
      this.proof.draftGateway === owner.draftGateway && this.proof.draftAccount === owner.draftAccount &&
      this.proof.directory === owner.directory && this.proof.binding === owner.binding && !this.proof.denied &&
      this.proof.writerScope === owner.writerScope && this.proof.attachEpoch === owner.attachEpoch;
  }
  private setComposer(proof: ReaderSnapshot | null): void {
    if (!this.side && this.attached && this.initialProof && proof && proof === this.proof) {
      this.verifyEditor(this.initialProof, proof);
    }
    const sideReady = this.side && !!proof?.sideEditable && !!this.initialProof?.sideParent &&
      this.editable(proof.sideParent) &&
      this.initialProof.sideParent === proof.sideParent && proof.verifiedSession === this.route.session && !proof.denied;
    this.sideReady = sideReady;
    const ready = !!this.initialProof && this.editable(this.route.session) && !!proof?.canCompose && !!proof.page && !proof.denied &&
      proof.verifiedSession === this.route.session && proof.page.session === this.route.session;
    let queueReady = sideReady && !!proof?.queueVersion && !!this.online;
    if (ready && proof && !this.side && !proof.sideParent && this.online) {
      const target = new SessionTarget(proof.verifiedSession);
      queueReady = target.provider === 'codex' && (target.host === 'local' || target.host.startsWith('codex:'));
    }
    this.queueAvailable = queueReady;
    // A lost heartbeat revokes writes. Keep unsaved text accessible while
    // reconnecting to the same identity, never across a changed owner.
    if (this.queueOpen && proof && !this.ownsQueue()) { this.closeQueue(); }
    this.questionCount = proof && !proof.denied && proof.verifiedSession === this.route.session &&
      proof.page?.session === this.route.session && !!proof.sideParent === this.side ? proof.questionCount || 0 : 0;
    if (!proof) { this.turnDiff = false; }
    const next: Approval[] = [];
    let returningForms: Approval[] | null = null;
    if ((ready || sideReady) && proof) {
      const scope = this.reviewScope(proof);
      if (this.returning && !!proof.binding && new SessionTarget(proof.verifiedSession).provider === 'codex') {
        if (scope === this.formScope && this.formBinding === proof.binding) {
          returningForms = this.pendingForms;
        } else if (this.previewHandoff && !this.formScope && !this.formBinding && !this.pendingForms.length) {
          // Local text cannot establish that a verified question was seen or deferred.
          returningForms = [];
        }
      }
      if (scope !== this.formScope || this.formBinding !== proof.binding) {
        this.formBinding = proof.binding;
        this.confirmedReviews = []; this.responsePending = false; this.replyRecheck = false;
        this.attemptedStop = ''; this.stopNotice = '';
        this.postponed.clear(); this.questionVersion = '';
        this.retainForms([]); this.approvals = []; this.skippedForm = null; this.submitted.clear(); this.responseNotice = ''; this.formScope = scope;
      }
      if (this.confirmedReviews.length || this.responsePending) {
        const turn = this.visibleReviewTurn(proof);
        if (turn && turn !== this.confirmedReviews[0]?.['turn']) { this.confirmedReviews = []; }
        proof.confirmedReviews = turn ? this.confirmedReviews.slice() : [];
        if (this.pendingReplyTurn && turn && turn !== this.pendingReplyTurn) {
          this.responseNotice = ''; this.responsePending = false;
        }
      }
      for (const card of proof.approvals) {
        if (this.submitted.has(card.version) && this.responding !== card.version) { continue; }
        const prior = this.pendingForms.find((row: Approval) => row.version === card.version && row.id === card.id);
        if (this.skippedForm && this.skippedForm.id === card.id && this.skippedForm.version !== card.version) {
          card.restoreAfterSkip(this.skippedForm, this.skippedId);
        }
        if (prior && (prior.sketch || card.sketch) && !prior.sameSketch(card)) {
          if (prior.scope === card.scope && prior.questions[0]?.text && card.questions[0]?.custom) {
            card.questions[0].edit(prior.questions[0].text);
          }
          next.push(card);
        } else { next.push(prior || card); }
      }
      if (this.skippedForm && !proof.approvals.some((item: Approval) => item.version === this.skippedForm?.version)) {
        this.skippedForm = null;
      }
      this.retainForms(next);
      if (!proof.approvals.length && proof.liveLabel !== '等待你的确认' && !this.questionCount) {
        if (!this.responsePending) { this.responseNotice = ''; this.submitted.clear(); }
        else if (this.replyRecheck) {
          this.responseNotice = '原请求已不再等待回应，请在原会话核对结果。'; this.responsePending = false;
        }
      }
      this.replyRecheck = false;
    } else if (proof) {
      this.confirmedReviews = []; this.responsePending = false; this.replyRecheck = false;
      this.retainForms([]); this.skippedForm = null; this.formScope = ''; this.formBinding = null; this.responseNotice = ''; this.submitted.clear();
    }
    if (this.approvals.length !== next.length || next.some((card: Approval, i: number) => this.approvals[i].version !== card.version || this.approvals[i].sketch !== card.sketch ||
        !!card.sketch && (this.approvals[i].scope !== card.scope || this.approvals[i].expires !== card.expires))) {
      this.approvals = next;
    }
    if (proof) {
      // A pending count without all the grants cannot prove that a deferred question is gone.
      if (this.questionCount <= this.questionCards().length) {
        for (const key of this.postponed) {
          if (!next.some((item: Approval) => item.version === key)) { this.postponed.delete(key); }
        }
      }
    }
    const answered = proof?.approvals.filter((card: Approval) =>
      card.questions.length > 0 && this.submitted.has(card.version)).length || 0;
    this.questionCount = Math.max(this.questionCount - answered, this.questionCards().length);
    if (proof && this.returning) {
      this.returning = false; this.previewHandoff = false;
      // Offer newly verified questions only when idle at the end.
      // Previously shown forms and approvals stay manual.
      for (const card of next) {
        if (!returningForms || !card.questions.length ||
            returningForms.some((prior: Approval) => prior.version === card.version && prior.id === card.id)) {
          this.postponed.add(card.version);
        }
      }
      this.pendingReview = next.length > 0 && !this.questionVersion;
    } else if (proof && !next.length) { this.pendingReview = false; }
    this.syncQuestion();
    this.stopVersion = (ready || sideReady) && proof && proof.stopVersion !== this.attemptedStop ? proof.stopVersion : '';
    if (proof && (!proof.activeTurn || this.stopVersion)) { this.stopNotice = ''; }
    this.composeReady = ready;
    if (ready || !proof || proof.denied) { this.connectionIssue = ''; }
    this.desktopLink = proof?.desktopLink || '';
    this.connectAvailable = !!proof?.canConnectDesktop && !proof.denied && !this.side &&
      proof.verifiedSession === this.route.session && proof.binding === this.initialProof?.binding;
    this.updateInput();
  }
  private mayQuote(): boolean {
    if (this.finding || this.interrupted || this.readingOnly || this.initialPage || this.historyOpen ||
        (this.snapshot && (!this.attached || this.auxiliary || this.proof?.denied))) { return false; }
    if (this.side) { return this.sideReady && this.canPrepend && !!this.proof?.sideEditable; }
    if (!this.snapshot) { return !!this.draft?.quotable(); }
    if (!this.composeReady || !this.canPrepend || !this.proof?.canCompose) { return false; }
    const family = new SessionTarget(this.proof.verifiedSession).provider.split(':')[0];
    return family === 'codex' || family === 'claude' || family === 'deepseek';
  }
  // A native text menu may outlive its page, background epoch or draft.
  // Renewed metadata is harmless only while the same editor owns this action.
  private quoteGuard(): () => boolean {
    const session = this.route.session, proof = this.currentInput(), draft = this.draft;
    const online = this.snapshot, side = this.side, epoch = proof?.attachEpoch;
    return (): boolean => {
      if (session !== this.route.session || online !== this.snapshot || side !== this.side ||
          !this.attached || !this.presented || !this.mayQuote()) { return false; }
      if (!online) { return !!draft && draft === this.draft; }
      const live = this.currentInput();
      return !!proof && !!live && epoch === live.attachEpoch && sameWriter(proof, live);
    };
  }
  private quoteRow(row: ReadingRow, text: string): boolean {
    if (!this.mayQuote() || !text.trim() || !row.key) { return false; }
    const key = row.original?.key || row.key;
    return this.snapshot ? !!this.proof && this.quoteInput(text, key) : this.quoteDraft(text, key);
  }
  private mayFork(row: ReadingRow): boolean {
    return this.canForkAnswer && this.snapshot && this.presented && !this.initialPage && this.attached &&
      !this.side && !this.auxiliary && !this.readingOnly && !this.interrupted && !this.finding && !this.historyOpen &&
      this.canPrepend && !!this.proof && this.proof.verifiedSession === this.route.session && !this.proof.denied &&
      !this.proof.temporary && !this.proof.sideParent && !!row.turn && !!row.version && !!row.key &&
      !!row.answer && row.completed && !row.truncated && !row.chunkFailure && this.source.contains(row);
  }
  private startFork(row: ReadingRow): void {
    if (!this.proof || !this.mayFork(row)) { return; }
    const target = new AnswerBranch(this.proof, row);
    if (target.matchesOwner(this.proof)) { this.forkAnswer(target); }
  }
  initialAttempt: string = '';
  @Prop @Watch('directoryTitleChanged') directoryTitle: string = '';
  private directoryTitleChanged(): void {
    if (this.proof?.page && this.route.mode === 'recent' && this.proof.page.session === this.route.session) {
      this.setReadingTitle(this.proof.page);
    }
  }
  registerWorkspace: (current: () => ReaderSnapshot | null, command: (action: string) => boolean) => void = () => {};
  registerOffline: (read: () => OfflineSelection | null) => void = () => {};
  private offlineSelection(): OfflineSelection | null {
    const proof = this.workspaceProof(), timeline = this.timeline, revision = this.revision;
    if (!proof || !timeline || this.route.mode !== 'recent' || this.initialPage || this.finding ||
        this.loading || this.checking || this.paging || proof.temporary || proof.sideParent) { return null; }
    // A mounted reader may outlive the original directory entry. Only this
    // exact authorized window can be copied, never the startup preview.
    const current = (): boolean => this.workspaceProof() === proof && timeline === this.timeline &&
      this.revision === revision && !this.loading && !this.paging && !this.checking;
    return new OfflineSelection(proof, timeline.rows(), timeline.olderCursor(), current);
  }
  registerProjectReference: (use: (proof: ReaderSnapshot, path: string, directory: boolean,
    active: () => boolean) => Promise<boolean>) => void = () => {};
  private addProjectReference: (proof: ReaderSnapshot, path: string, directory: boolean,
    active: () => boolean) => Promise<boolean> = async () => false;
  private async receiveReference(proof: ReaderSnapshot, path: string, directory: boolean, active: () => boolean): Promise<boolean> {
    const current = (): boolean => {
      const live = this.workspaceProof();
      return !!live && active() && this.canPrepend && this.composeReady && !this.initialPage && !this.finding &&
        !this.historyOpen && !this.turnDiff && !this.queueOpen && !this.previewBlock && !this.imageName &&
        !this.questionVersion && !this.stopping && !this.responding && !this.checking &&
        proof.attachEpoch === live.attachEpoch && sameWriter(proof, live);
    };
    return current() && await this.addProjectReference(proof, path, directory, current);
  }
  private workspaceProof(): ReaderSnapshot | null {
    const proof = this.proof, root = this.initialProof;
    return this.attached && !this.side && !this.auxiliary && !this.interrupted && !this.readingOnly &&
      !!root?.binding && !!proof?.page && !proof.denied && !root.denied && proof.binding === root.binding &&
      proof.verifiedSession === this.route.session && proof.page.session === this.route.session &&
      proof.draftAccount === root.draftAccount && proof.draftGateway === root.draftGateway &&
      proof.directory === root.directory && proof.writerScope === root.writerScope ? proof : null;
  }
  private canOpenSummary(item: ReadingRow, revision: number): boolean {
    if (revision !== this.turnRevision || !this.presented || this.readingOnly || this.interrupted || this.finding ||
        this.historyOpen || this.turnDiff || this.queueOpen || this.previewBlock || this.imageName ||
        this.questionVersion || !this.summaryOwner(item)) { return false; }
    const review = new TurnReview(this.proof);
    return !!review.patchKey && review.change?.key === item.key && review.change.version === item.version;
  }
  private summaryOwner(item: ReadingRow): boolean {
    const root = this.initialProof, proof = this.proof;
    return !!this.online && this.attached && this.canPrepend && !this.auxiliary && !!root?.binding && !root.denied &&
      !!proof?.page && !proof.denied && proof.binding === root.binding && proof.verifiedSession === this.route.session &&
      proof.sideParent === root.sideParent && proof.parentAccount === root.parentAccount &&
      proof.directory === root.directory && proof.draftAccount === root.draftAccount && proof.draftGateway === root.draftGateway &&
      proof.writerScope === root.writerScope && item.kind === 'fileChanges' && !!item.turn && item.completed &&
      proof.page.rows[proof.page.rows.length - 1]?.turn === item.turn;
  }
  // Only the latest verified, adjacent pair can share a footer. Neither
  // display keys, the answer owner nor the reader's anchor moves to the card.
  private answerBelowChange(item: ReadingRow, revision: number): ReadingRow[] {
    const page = this.proof?.page;
    if (revision !== this.turnRevision || !page || page.gaps || page.cursor || !this.snapshot || this.initialPage ||
        this.route.mode !== 'recent' || this.finding || this.historyOpen || (!item.answer && !item.changes.length)) { return []; }
    const order = this.source.indexOf(item);
    if (order < 0) { return []; }
    const at = item.role === 'event' ? order : order + 1;
    if (at < 1 || at >= this.source.totalCount()) { return []; }
    const answer = this.source.getData(at - 1), change = this.source.getData(at);
    if (!this.summaryOwner(change) || change.role !== 'event' || !change.changes.length || change.truncated ||
        change.chunkFailure || change.turnError || !change.completionKnown || answer.turn !== change.turn ||
        answer.role !== 'assistant' || answer.phase !== 'final_answer' || !answer.answer ||
        !answer.key || !answer.version || !answer.completed || !answer.completionKnown ||
        answer.turnError || answer.truncated || answer.chunkFailure) { return []; }
    const review = new TurnReview(this.proof);
    if (!review.patchKey || review.change?.key !== change.key || review.change.version !== change.version) { return []; }
    const i = page.rows.indexOf(review.change);
    const original = answer.original || answer, source = page.rows[i - 1];
    if (i < 1 || !source || source.key !== original.key || source.version !== original.version ||
        source.turn !== answer.turn || source.role !== 'assistant' || source.phase !== 'final_answer' ||
        !source.completed || source.truncated || source.chunkFailure || source.turnError || source.text !== original.text ||
        review.change.truncated || review.change.chunkFailure) { return []; }
    return [answer];
  }
  private ownsMessage(item: ReadingRow, after: ReadingRow | null): boolean {
    return this.source.contains(item) && (!after || (this.presented && !this.interrupted && !this.readingOnly &&
      this.answerBelowChange(after, this.turnRevision)[0] === item));
  }
  private workspaceCommand(action: string): boolean {
    const proof = this.workspaceProof();
    if (!proof || this.turnDiff || this.queueOpen || this.previewBlock || this.imageName ||
        this.questionVersion || this.historyOpen || this.finding || !this.online) { return false; }
    if (action === 'can-queue') { return this.queueAvailable; }
    if (action === 'queue' && this.queueAvailable) {
      this.queueSection = 'gateway'; this.queueOwner = proof;
      this.queueOpen = true;
      if (this.ownsQueue()) { return true; }
      this.closeQueue();
    } else if (action === 'changes' && new TurnReview(proof).patchKey) {
      this.turnDiff = true; return true;
    }
    return false;
  }
  follow: (session: string, changed: ReadingHint, proof: ReaderSnapshot, attempt: string,
    latest: () => ReaderSnapshot | null) => () => void = () => () => {};
  private unfollow: () => void = () => {};
  private releasePressure: () => void = () => {};
  private liveRead: OnlineReader | null = null;
  private liveGeneration: number = 0;
  @State interrupted: boolean = false;
  @State recoveryLabel: string = '';
  private recoveryTimer: number = -1;
  private recoveryPending: boolean = false;
  private recentRecovery: ReadRecovery = new ReadRecovery();
  private historyRecovery: ReadRecovery = new ReadRecovery();
  private returning: boolean = false;
  private previewHandoff: boolean = false;
  private motion: ReadingMotion = new ReadingMotion();
  @State private paragraphPending: boolean = false;
  private listHeight: number = 0;
  @State pendingReview: boolean = false;
  private showSideAction(action: string): void {
    if (!this.side || !this.sideReady || !this.attached || !this.presented || !this.currentInput() ||
        !this.canPrepend || this.historyOpen || this.queueOpen || this.questionVersion || this.turnDiff ||
        this.finding || this.stopping || this.responding || this.imageName || this.previewBlock || this.readingOnly) { return; }
    if (action === 'search') { this.beginFind(); return; }
    if (action === 'questions') {
      const questions = this.questionCards();
      if (questions.length) { this.showQuestion(questions.find(card => !this.postponed.has(card.version)) || questions[0]); }
      return;
    }
    if (action === 'approvals' && this.approvals.some(card => !card.questions.length)) {
      this.pendingReview = false; this.followBottom();
    }
  }
  private reviewReturned(): void {
    if (this.interrupted || this.readingOnly || !this.pendingReview || !this.presented) { return; }
    const cards = this.questionCards();
    const question = cards.find((item: Approval) => !this.postponed.has(item.version)) || cards[0];
    if (question) { this.showQuestion(question); }
    else if (this.approvals.length) { this.pendingReview = false; this.followBottom(); }
  }
  // Only a separated reading window has a second segment. It is a
  // conditional-read base, never a source of control or file permissions.
  private detachedTail: ReaderSnapshot | null = null;
  private latestMovement: number = -1;
  private liveBusy: boolean = false;
  private readingBody: boolean = false;
  private retryBody: ReadingRow | null = null;
  private bodyTimer: number = -1;
  private dirty: boolean = false;
  private liveTimer: number = -1;
  private renewalTimer: number = -1;
  private freshnessTimer: number = -1;
  @State historyOpen: boolean = false;
  @State finding: boolean = false;
  @State phrase: string = '';
  @State matches: number = 0;
  @State matchPosition: number = 0;
  @State activeResult: string = '';
  @State waitingForQuery: boolean = false;
  private hits: SearchMark[] = [];
  private searchEpoch: number = 0;
  private searchOriginMark: SearchMark | null = null;
  private searchPath: string[] = [];
  private searchWindow: ReadingWindow | null = null;
  private displayedCursor: string = '';
  @State searchCursor: string = '';
  @State searchBusy: boolean = false;
  @State searchNote: string = '';
  @State searchIssue: string = '';
  @State pageIssue: string = '';
  private retryHit: number = -1;
  private permitsPageRead(): boolean {
    if (!this.auxiliary) { return !this.readingOnly; }
    // This is an independent passive reader. A covered main window, a stale
    // subwindow and a reader without the original binding cannot opt in.
    const opened = this.initialProof, proof = this.proof;
    return this.readingOnly && this.windowCurrent() && this.attached && this.presented && !this.interrupted &&
      this.snapshot && !this.side && !this.initialPage && !!opened && !!proof && !opened.denied &&
      !!opened.binding && proof.binding === opened.binding && this.reviewScope(proof) === this.reviewScope(opened) &&
      this.route.session === opened.verifiedSession && !!this.online && this.online.ownsReading(proof);
  }
  private async refreshWindow(latest: boolean = false): Promise<void> {
    const proof = this.proof, reader = this.online;
    if (!this.auxiliary || !reader || !proof || !this.permitsPageRead() || !this.canPrepend ||
        this.checking || this.paging || this.finding || this.loading || this.scrolling) { return; }
    const revision = this.revision, movement = this.movement, route = this.route;
    const current = (): boolean => this.revision === revision && this.proof === proof && this.route === route &&
      this.online === reader && this.permitsPageRead();
    this.checking = true; this.notice = '';
    try {
      const result = await reader.refresh(proof);
      if (!current()) { return; }
      if (result?.denied) { this.accepted(result, revision); return; }
      if (!result?.page) { this.notice = '暂时无法刷新，已保留原内容'; return; }
      if (!reader.ownsReading(result) || result.binding !== proof.binding || result.page.cursor ||
          result.verifiedSession !== route.session || this.reviewScope(result) !== this.reviewScope(proof)) {
        this.rejectReading(false); return;
      }
      if (movement !== this.movement || this.scrolling || this.finding) { return; }
      this.remember();
      const next = new ReadingRoute('recent', route.session);
      const window = new ReadingWindow(result.page, next);
      const rows = this.projectRows(window, result, true);
      const end = latest || this.following() || !this.source.totalCount();
      const index = end ? Math.max(0, rows.length - 1) :
        rows.findIndex((item: ReadingRow) => item.key === route.anchorKey);
      if (index < 0) { this.notice = '最近页有更新，已保留阅读位置'; return; }
      if (rows.length) { next.remember(rows, index, end ? 0 : route.offset); }
      this.historyRecovery.reset(); this.pageIssue = ''; this.historyOpen = false;
      this.proof = result; this.timeline = window; this.route = next; this.first = index;
      this.more = window.olderCursor(); this.newer = false; this.empty = !rows.length;
      this.setReadingTitle(result.page); this.endRoute = end ? next : null;
      this.source.update(rows);
      if (rows.length && end) { this.scroll.scrollToIndex(index, false, ScrollAlign.END); }
      else if (rows.length) { this.restore(revision); }
    } catch {
      if (current()) { this.notice = '暂时无法刷新，已保留原内容'; }
    } finally { if (this.revision === revision) { this.checking = false; } }
  }
  private searchScope(): string {
    if (this.auxiliary) { return '搜索窗口内容'; }
    return this.side ? '搜索侧聊内容' : this.snapshot ? '搜索对话内容' : '查找离线内容';
  }
  private resetSearchPage(): void {
    this.searchEpoch++; this.searchBusy = false; this.searchNote = ''; this.searchIssue = ''; this.retryHit = -1;
    this.searchCursor = this.snapshot && !this.side ? this.timeline?.olderCursor() || '' : '';
    this.searchPath = this.timeline?.searchCursors() || [];
    if (this.searchWindow && this.timeline) {
      this.source.update(this.projectRows(this.timeline, this.proof, true));
    }
    this.searchWindow = null; this.displayedCursor = '';
  }
  private findTimer: number = -1;
  private searchOrigin: ReadingRoute | null = null;
  private queryFocusPending: boolean = false;
  private beginFind(): void {
    if (!this.permitsPageRead()) { return; }
    if (this.loading || this.paging || this.checking || this.finding || !this.canPrepend) { return; }
    this.onAgentNotices([]);
    this.remember();
    const origin = this.route.advance(this.route.cursor);
    origin.newer = this.route.newer.slice();
    this.source.remember(origin, this.first, this.route.offset);
    const original = this.source.getData(this.first);
    this.searchOriginMark = original ? new SearchMark(original) : null;
    this.resetSearchPage();
    this.motion.stop(); this.motion.paragraphs.skip(); this.endRoute = null; this.searchOrigin = origin; this.finding = true; this.movement++;
    if (this.timeline) { this.source.update(this.projectRows(this.timeline, this.proof, true)); }
    clearTimeout(this.restoreTimer);
    this.queryFocusPending = true;
  }
  private focusQuery(visible: boolean, ratio: number): void {
    if (!visible || ratio <= 0 || !this.queryFocusPending || !this.finding || !this.presented) { return; }
    // An IME resize or a later reveal must not refocus a dismissed keyboard.
    this.queryFocusPending = false;
    try {
      this.getUIContext().getFocusController().requestFocus(this.side ? 'side-query' : 'reading-query');
    } catch { /* A competing navigation may already have detached the field. */ }
  }
  private queryChanged(value: string): void {
    clearTimeout(this.findTimer);
    if (!this.finding) { return; }
    this.searchEpoch++; this.searchBusy = false; this.searchNote = ''; this.searchIssue = '';
    this.phrase = value; this.matches = 0; this.matchPosition = 0;
    this.activeResult = ''; this.hits = []; this.waitingForQuery = !!value.trim();
    if (this.waitingForQuery) { this.findTimer = setTimeout(() => this.find(value), 120); }
    else { this.resetSearchPage(); }
  }
  private collectHits(items: ReadingRow[], term: string, cursor: string): SearchMark[] {
    const found: SearchMark[] = [], seen = new Set<string>();
    for (let i = 0; i < items.length; i++) {
      const item = items[i], original = item.original, key = original?.key || item.key;
      if (!key || seen.has(key) || item.role === 'process' || item.noticeOnly ||
          !item.text.toLowerCase().includes(term)) { continue; }
      seen.add(key);
      let hit = item;
      // The fragment may share the whole original text. Aim at the block
      // which actually renders the term, and count each source just once.
      if (original) {
        for (let j = i; j < items.length && items[j].original === original; j++) {
          if (items[j].presentation().some((block: ReadingBlock) => block.text.toLowerCase().includes(term))) {
            hit = items[j]; break;
          }
        }
      }
      found.push(new SearchMark(hit, cursor));
    }
    return found;
  }
  private find(value: string): void {
    clearTimeout(this.findTimer);
    if (!this.finding) { return; }
    this.resetSearchPage(); this.waitingForQuery = false; this.activeResult = '';
    this.phrase = value; this.matchPosition = 0; this.matches = 0; this.hits = [];
    const term = value.trim().toLowerCase();
    if (!term) { return; }
    const items: ReadingRow[] = [];
    for (let i = 0; i < this.source.totalCount(); i++) { items.push(this.source.getData(i)); }
    this.hits = this.collectHits(items, term, '');
    this.matches = this.hits.length;
    if (this.matches) { this.locateHit(1); }
  }
  private changedHit(): void {
    this.searchIssue = 'changed'; this.searchNote = '消息已变化，请重新搜索。'; this.activeResult = '';
  }
  private async repeatFind(): Promise<void> {
    if (!this.finding || this.searchBusy || this.searchIssue !== 'changed' || !this.phrase.trim()) { return; }
    if (!this.snapshot || this.side) { this.find(this.phrase); return; }
    const reader = this.online, previous = this.proof, route = this.route;
    if (!reader || !previous?.page || !this.presented || this.interrupted || !this.permitsPageRead()) { return; }
    const epoch = ++this.searchEpoch, revision = this.revision, generation = this.liveGeneration;
    const current = (): boolean => this.finding && epoch === this.searchEpoch && this.online === reader &&
      this.revision === revision && this.liveGeneration === generation && this.route === route &&
      this.proof === previous && this.presented && !this.interrupted && this.permitsPageRead();
    this.searchBusy = true;
    try {
      // A rotated source invalidates all old page cursors. Recheck once only
      // after the user asks; never infer editor authority from a search.
      const latest = await reader.refresh(previous);
      if (!current()) { return; }
      if (latest?.denied) {
        this.searchWindow = null; this.searchOrigin = null; this.searchOriginMark = null;
        this.hits = []; this.finding = false; this.accepted(latest, revision); return;
      }
      if (!latest?.page || !latest.page.rows.length || latest.page.cursor || latest.page.session !== route.session ||
          !previous.binding || latest.binding !== previous.binding || latest.verifiedSession !== route.session ||
          latest.attachEpoch !== previous.attachEpoch || this.reviewScope(previous) !== this.reviewScope(latest)) {
        this.searchNote = '暂时无法核对原会话，请重试。'; return;
      }
      const window = new ReadingWindow(latest.page, new ReadingRoute('recent', route.session));
      const items = this.projectRows(window, latest);
      if (!items.length) { this.searchNote = '暂时无法读取消息，请重试。'; return; }
      this.setComposer(null); this.historyOpen = true; this.activity = ''; this.detachedTail = null;
      this.timeline = window; this.proof = latest; this.more = window.olderCursor(); this.newer = false;
      this.searchWindow = null; this.source.update(items); this.first = 0;
      this.find(this.phrase);
    } catch {
      if (current()) { this.searchNote = '暂时无法核对原会话，请重试。'; }
    } finally {
      if (epoch === this.searchEpoch) { this.searchBusy = false; }
    }
  }
  private showHit(at: number, window: ReadingWindow | null, rows?: ReadingRow[]): void {
    const hit = this.hits[at];
    if (!hit) { this.changedHit(); return; }
    let index = -1;
    const term = this.phrase.trim().toLowerCase();
    for (let i = 0; i < (rows ? rows.length : this.source.totalCount()); i++) {
      const row = rows ? rows[i] : this.source.getData(i);
      if (hit.matches(row) && row.text.toLowerCase().includes(term)) { index = i; break; }
    }
    if (index < 0) { this.changedHit(); return; }
    if (rows) { this.source.update(rows); }
    this.searchWindow = window; this.displayedCursor = hit.cursor;
    this.activeResult = hit.part; this.matchPosition = at + 1;
    this.first = index; this.movement++;
    this.scroll.scrollToIndex(this.first, false, ScrollAlign.START);
  }
  private locateHit(step: number): void {
    if (!this.finding || !this.matches || this.searchBusy || this.searchIssue === 'changed') { return; }
    const at = (this.matchPosition - 1 + step + this.matches) % this.matches;
    const hit = this.hits[at]; this.searchIssue = ''; this.searchNote = '';
    if (hit.cursor === this.displayedCursor) { this.showHit(at, this.searchWindow); }
    else if (!hit.cursor && this.timeline) { this.showHit(at, null, this.projectRows(this.timeline, this.proof, true)); }
    else { this.searchOlder(at); }
  }
  // Search older pages only on an explicit request. Retain the original
  // three-page reading window and at most one extra visible page. Revisiting
  // an evicted match checks its proof, cursor, version and term again.
  private async searchOlder(at: number = -1, returning: boolean = false): Promise<void> {
    const timeline = this.timeline, proof = this.proof, online = this.online, route = this.route;
    const term = this.phrase.trim().toLowerCase();
    if (!this.finding || this.searchBusy || !this.presented || this.interrupted || !this.permitsPageRead() ||
        !this.snapshot || this.side || !proof || !online || !timeline || !route.session ||
        (!returning && !term) || this.waitingForQuery) { return; }
    let cursor = at < 0 ? this.searchCursor : this.hits[at]?.cursor;
    if (!cursor) { return; }
    const epoch = ++this.searchEpoch, generation = this.liveGeneration, revision = this.revision, movement = this.movement;
    const current = (): boolean => this.finding && epoch === this.searchEpoch && generation === this.liveGeneration &&
      revision === this.revision && this.timeline === timeline && this.route === route && this.proof === proof &&
      online === this.online && this.presented && !this.interrupted && this.permitsPageRead();
    this.searchBusy = true; this.searchIssue = ''; this.searchNote = ''; this.retryHit = at;
    try {
      for (let n = 0; n < 10 && cursor; n++) {
        const index = this.searchPath.indexOf(cursor);
        if (at < 0 ? index >= 0 : index < 0) { this.changedHit(); return; }
        const request = new ReadingRoute('recent', route.session, '', '', cursor);
        const result = await online.read(request, proof);
        if (!current()) { return; }
        if (result?.denied) {
          this.searchWindow = null; this.searchOrigin = null; this.searchOriginMark = null;
          this.hits = []; this.finding = false; this.accepted(result, revision); return;
        }
        if (movement !== this.movement || this.scrolling) { return; }
        if (result?.cursorChanged || result?.sourceAdvanced) { this.changedHit(); return; }
        if (!result?.page) { throw new Error('page'); }
        const page = result.page;
        if (!page.rows.length || page.session !== route.session || page.cursor !== cursor ||
            page.synced !== timeline.syncedAt() || !page.rows.every((row: ReadingRow) => !!row.key && !!row.version) ||
            new Set(page.rows.map((row: ReadingRow) => row.key)).size !== page.rows.length ||
            (at < 0 ? !!page.next && (page.next === cursor || this.searchPath.includes(page.next)) :
              page.next !== (this.searchPath[index + 1] ?? this.searchCursor))) { this.changedHit(); return; }
        request.newer = at < 0 ? this.searchPath.slice() : this.searchPath.slice(0, index);
        const window = new ReadingWindow(page, request);
        if (at >= 0) { this.showHit(at, window, this.projectRows(window)); return; }
        const older = this.projectRows(window);
        this.searchPath.push(cursor); this.searchCursor = page.next;
        if (returning) {
          if (this.searchOriginMark && older.some((row: ReadingRow) => this.searchOriginMark?.matches(row))) {
            this.endFind(false, window); return;
          }
        } else {
          const found = this.collectHits(older, term, cursor);
          if (found.length) {
            if (found.some((hit: SearchMark) => this.hits.some((item: SearchMark) => item.key === hit.key))) {
              this.changedHit(); return;
            }
            this.hits = found.concat(this.hits); this.matches = this.hits.length;
            this.showHit(0, window, older); return;
          }
        }
        cursor = page.next;
      }
      this.searchIssue = returning ? 'origin' : '';
      this.searchNote = returning ? '未找到上次阅读的消息。' :
        cursor ? '每次最多读取 10 页，可继续查找。' : '已到达第一条消息';
    } catch {
      if (current()) {
        this.searchIssue = returning ? 'origin' : 'retry'; this.searchNote = '较早的消息暂时无法加载';
      }
    } finally {
      if (epoch === this.searchEpoch) { this.searchBusy = false; }
    }
  }
  private endFind(keep: boolean, recovered: ReadingWindow | null = null): void {
    const origin = this.searchOrigin, mark = this.searchOriginMark;
    const window = recovered || (keep ? this.searchWindow : null) || this.timeline;
    const chosen = keep && this.activeResult ? this.hits[this.matchPosition - 1] : null;
    const target = chosen || (keep ? null : mark);
    this.queryFocusPending = false;
    clearTimeout(this.findTimer); clearTimeout(this.restoreTimer);
    this.searchEpoch++; this.searchBusy = false; this.waitingForQuery = false;
    this.finding = false;
    let rows = window ? this.projectRows(window, this.proof, true) : [];
    if (window && chosen && !rows.some((row: ReadingRow) => chosen.matches(row))) {
      const active = this.source.getData(this.first);
      const summary = active && rows.find((row: ReadingRow) => row.role === 'turnSummary' && row.turn === active.turn);
      if (summary && !summary.turnOpen && !summary.timingOnly) {
        this.disclosures.chooseTurn(this.route.session, this.snapshot, summary, true);
        rows = this.projectRows(window, this.proof, true);
      }
    }
    const index = target ? rows.findIndex((row: ReadingRow) => target.matches(row)) : -1;
    if (target && window && index < 0 && (keep || this.searchIssue !== 'origin')) {
      this.finding = true;
      if (keep) { this.changedHit(); }
      else {
        this.searchIssue = 'origin'; this.searchNote = '未找到上次阅读的消息，每次最多读取 10 页，可继续查找。';
      }
      return;
    }
    if (window) {
      if (window !== this.timeline) {
        this.timeline = window; this.historyOpen = true; this.endRoute = null;
        this.more = window.olderCursor(); this.newer = window.hasNewer(); this.activity = '';
        clearTimeout(this.freshnessTimer); clearTimeout(this.renewalTimer);
      }
      this.source.update(rows);
      if (index >= 0) {
        const route = !keep && origin ? origin : this.route.advance(this.route.cursor);
        route.remember(rows, index, !keep && origin ? origin.offset : 0);
        window.bookmark(route, target?.key); this.route = route; this.first = index; this.movement++;
        this.restore(this.revision);
      }
    }
    this.activeResult = ''; this.phrase = ''; this.matchPosition = 0; this.matches = 0; this.hits = [];
    this.searchWindow = null; this.searchPath = []; this.searchOrigin = null; this.searchOriginMark = null;
    this.searchIssue = ''; this.searchNote = ''; this.displayedCursor = ''; this.searchCursor = '';
    if (this.attached && !this.historyOpen && !this.auxiliary) { this.hint(true); }
  }
  private attached: boolean = false;
  @State activity: string = '';
  @State notice: string = '';
  @State refreshing: boolean = false;
  openSessions: () => void = () => {};
  returnMain: () => void = () => {};
  sideNavigate: (action: string) => void = () => {};
  @Prop sideManaged: boolean = false;
  openProject: () => void = () => {};
  archive: OfflineArchive | null = null;
  metrics: ReadingMetrics | null = null;
  private frames: ReadingFrames | null = null;
  private measureFrames(): void {
    if (!this.frames || !this.presented) { return; }
    this.frames.request(this.getUIContext(), () => {
      if (!this.presented) { return; }
      const rect = this.scroll.getItemRect(this.first);
      this.metrics?.probe?.event(12, this.first, rect.y, rect.height, this.scroll.currentOffset().yOffset);
      this.metrics?.probe?.event(29, this.source.getData(this.first)?.renderId || 0,
        Number(this.following()), Number(this.scrolling), Number(!!this.questionVersion));
    });
  }
  private attempt: string = '';
  transfers: HistoryTransfer | null = null;
  registerInstall: (flush: () => Promise<boolean>) => void = () => {};
  acceptFrame: (use: (data: ArrayBuffer) => Promise<boolean>) => void = () => {};
  private addPicture: (data: ArrayBuffer) => Promise<boolean> = async () => false;
  private leaveSketch: () => void = () => {};
  @State marking: boolean = false;
  @State imageName: string = '';
  @State picture: image.PixelMap | null = null;
  @State imageFailure: boolean = false;
  @State filePath: string = '';
  @State fileNote: string = '';
  @State fileRetry: boolean = false;
  @State savingAnswer: boolean = false;
  private answerFile: AnswerFile | null = null;
  private historyImage: HistoryImageGrant | null = null;
  private documentCurrent: () => boolean = () => false;
  private fileSpan: ReadingSpan | null = null;
  private reopenPaths: (() => void) | null = null;
  private documentBack: () => boolean = () => false;
  @State document: DocumentLines | null = null;
  private imageRevision: number = 0;
  private imageReader: OnlineReader | null = null;
  private imageRow: ReadingRow | null = null;
  online: OnlineReader | null = null;
  account: ArchiveAccount = new ArchiveAccount();
  close: () => void = () => {};
  reject: () => void = () => {};
  registerBack: (callback: () => void) => void = () => {};
  private reader: ArchiveReader | null = null;
  private source: ReadingSource = new ReadingSource();
  private disclosures: ProcessChoices = new ProcessChoices();
  private agentTracker: AgentNoticeTracker | null = null;
  openAgent: (task: string) => void = () => {};
  @State private agentItems: AgentNotice[] = [];
  @State private agentRevision: number = 0;
  private onAgentNotices(events: AgentNotice[]): void {
    if (!events.length || !this.attached || !this.presented || this.interrupted || this.finding ||
        this.turnDiff || this.queueOpen || this.previewBlock || this.questionVersion || this.imageName ||
        this.historyOpen || !this.proof?.tasks || this.proof.webVersion) {
      if (this.agentItems.length) { this.agentRevision++; this.agentItems = []; }
      return;
    }
    const group = new Map<string, AgentNotice>();
    this.agentItems.forEach((event: AgentNotice) => { group.set(event.id, event); });
    let changed = false;
    for (const event of events) {
      if (group.get(event.id)?.version !== event.version) { changed = true; group.set(event.id, event); }
    }
    if (changed) { this.agentRevision++; this.agentItems = Array.from(group.values()); }
  }
  private visitAgents(revision: number): void {
    if (this.agentRevision !== revision || !this.agentItems.length || !this.attached || !this.presented ||
        !this.toolbarReady() || !this.workspaceProof()?.tasks || this.proof?.webVersion || this.finding ||
        this.turnDiff || this.queueOpen || this.questionVersion || this.previewBlock || this.imageName) { return; }
    const task = this.agentItems.length === 1 ? this.agentItems[0].id : '';
    this.onAgentNotices([]); this.openAgent(task);
  }
  private clearAgentNotices(): void {
    if (this.agentTracker) {
      this.agentTracker = null;
      this.onAgentNotices([]);
    }
  }
  private acceptAgentPage(proof: ReaderSnapshot, silent: boolean): void {
    const page = proof.page;
    if (!page || page.gaps || page.cursor || proof.denied || !proof.binding || !proof.draftGateway ||
        !/^[a-f0-9]{64}$/.test(proof.draftAccount) || proof.verifiedSession !== page.session ||
        this.route.session !== page.session || this.side || proof.sideParent || proof.temporary ||
        this.auxiliary || !this.attached || !this.presented || this.readingOnly || this.streamPaused ||
        this.streamFocused || this.initialPage || !this.online) {
      this.clearAgentNotices(); return;
    }
    const target = new SessionTarget(page.session);
    if (target.provider !== 'codex') { this.clearAgentNotices(); return; }
    const owner = JSON.stringify([proof.draftGateway, proof.binding, proof.draftAccount,
      proof.verifiedSession, proof.directory, proof.writerScope]);
    const tracker = this.agentTracker || new AgentNoticeTracker();
    const before = page.next ? page.rows.findIndex((item: ReadingRow) => item.key === page.next) : 0;
    const batch = tracker.accept(owner, target.id, before > 0 ? page.rows.slice(before) : page.rows, silent);
    const wasActive = !!this.agentTracker;
    this.agentTracker = tracker;
    if (batch.length || (wasActive && tracker.baseline)) { this.onAgentNotices(batch); }
  }
  private projectRows(timeline: ReadingWindow, proof: ReaderSnapshot | null = this.proof,
    continuous: boolean = false): ReadingRow[] {
    const rows = timeline.rows().filter((item: ReadingRow) => !item.noticeOnly);
    if (this.metrics?.probe) {
      const groups = rows.filter((row: ReadingRow) => row.role === 'process');
      this.metrics.probe.event(16, Number(!!proof?.proseSupported), groups.length,
        groups.filter((row: ReadingRow) => row.stepsOnly).length, rows.filter((row: ReadingRow) => row.truncated).length);
    }
    if (this.finding) { return this.readingItems(rows, false); }
    if (this.initialPage) { return rows; }
    const pending = !!proof && (!!proof.questionCount || !!proof.approvals.length || proof.liveLabel === '等待你的确认');
    return this.readingItems(foldReadingTurns(rows, this.disclosures, this.route.session, !!proof, pending), false, continuous);
  }
  private readingItems(rows: ReadingRow[], preview: boolean, continuous: boolean = false): ReadingRow[] {
    const prior = continuous ? this.source.completedParts() : null;
    const items: ReadingRow[] = [];
    const keys = new Set<string>(rows.map((row: ReadingRow) => row.key));
    for (const row of rows) {
      // A live tail already has one mounted layout. Keep it while delivering
      // its final blocks, including a long reply. Reopened history still uses
      // the grouped lazy layout and has no playback ticket.
      if (continuous && !preview && row === rows[rows.length - 1] && this.source.singleTail(row)) {
        items.push(row); continue;
      }
      const saved = prior?.get(row.key);
      const owner = saved?.[0].original;
      // Do not mutate a mounted row before the viewport and proof are accepted.
      const parts = saved && owner && saved[0].version === row.version && saved[0].text === row.text &&
        owner.version === row.version && owner.text === row.text &&
        row.sameLayout(owner) && saved[saved.length - 1].answer === row.answer ? saved : row.readingParts(preview);
      // Never let a display-only key mask a real record.
      if (parts.some((part: ReadingRow) => part.key !== row.key && keys.has(part.key))) { items.push(row); }
      else { items.push(...parts); }
    }
    return items;
  }
  private protectSelection(): void {
    this.motion.stop(); this.motion.paragraphs.skip();
    this.towardEnd = false; this.reachedEnd = false;
    this.anchorRoute = null; clearTimeout(this.reflowTimer); this.reflowTimer = -1;
    this.endRoute = null; this.movement++; clearTimeout(this.restoreTimer);
  }
  private toggleTurn(item: ReadingRow): void {
    if (!this.timeline || item.timingOnly || !this.source.contains(item) || this.finding || !this.canPrepend) { return; }
    this.remember(); this.protectSelection();
    this.disclosures.chooseTurn(this.route.session, this.snapshot, item, !item.turnOpen);
    const rows = this.projectRows(this.timeline);
    if (!rows.some((row: ReadingRow) => row.key === this.route.anchorKey)) {
      this.route.remember(rows, rows.findIndex((row: ReadingRow) => row.key === item.key), 0);
    }
    this.source.update(rows); this.restore(this.revision);
  }
  private displayDetail(items: ReadingRow[]): void {
    const visible = items.filter((item: ReadingRow) => !item.noticeOnly);
    this.source.load(visible); this.empty = !visible.length;
  }
  @State processPercent: number = 24;
  @State readingHeight: number = 750;
  private segmentHeight(): number {
    if (this.processPercent === 0) { return 0; }
    const percent = Number.isInteger(this.processPercent) && this.processPercent >= 20 && this.processPercent <= 60 ?
      this.processPercent : 24;
    return Math.max(72, Math.round(this.readingHeight * percent / 100));
  }
  private inspection: ProcessInspection | null = null;
  private ownsCommand(owner: ReadingRow, segment: ReadingRow): boolean {
    return !owner.pendingSections.length && this.source.contains(owner) && this.source.processOwner(owner) === owner &&
      !!segment.key && !!segment.turn && segment.turn === owner.turn && (owner === segment || owner.sections.includes(segment));
  }
  // Display continuity alone never authorizes a new read or a quote. A
  // transient interruption can leave the already verified text on screen.
  private commandIdentity(): () => boolean {
    const revision = this.revision, session = this.route.session;
    const proof = this.proof, snapshot = this.snapshot, account = this.account, reader = this.online;
    const epoch = proof?.attachEpoch, binding = proof?.binding, writer = proof?.writerScope;
    const owner = proof?.draftAccount, address = proof?.draftGateway, directory = proof?.directory;
    const parent = proof?.sideParent, parentOwner = proof?.parentAccount, temporary = proof?.temporary;
    const identity = account?.identity, gateway = account?.gateway, archiveEpoch = account?.epoch;
    return (): boolean => {
      if (!this.attached || !this.presented || this.initialPage || this.finding || this.streamFocused ||
          revision !== this.revision || snapshot !== this.snapshot || session !== this.route.session ||
          this.route.mode !== 'recent' || this.account !== account || (account && (account.identity !== identity ||
            account.gateway !== gateway || account.epoch !== archiveEpoch ||
            ['revoked', 'unknownRejected'].includes(account.status)))) { return false; }
      if (!snapshot) {
        return !!this.archive && !!account;
      }
      const live = this.proof;
      return reader === this.online && !!proof && !!live && !proof.denied && !live.denied &&
        !!binding && binding === live.binding && proof.page?.session === session && live.page?.session === session &&
        proof.verifiedSession === session && live.verifiedSession === session && epoch === live.attachEpoch &&
        address === live.draftGateway && owner === live.draftAccount &&
        directory === live.directory && writer === live.writerScope &&
        parent === live.sideParent && parentOwner === live.parentAccount && temporary === live.temporary;
    };
  }
  private commandGuard(): () => boolean {
    const identity = this.commandIdentity(), generation = this.liveGeneration;
    return () => identity() && generation === this.liveGeneration && !this.interrupted && (!this.snapshot || !this.readingOnly);
  }
  // Capture this exact verified selection while its group is mounted. The
  // list may later shrink, split or rebind. No other key, turn or version can
  // be supplied by the detached sheet, and it cannot renew a quote grant.
  private selectCommand(owner: ReadingRow, part: ReadingRow, step: ReadingRow): CommandRead | null {
    const reader = this.online, proof = this.proof;
    if (!reader || !proof || !this.snapshot || !this.ownsCommand(owner, part) || !this.commandGuard()() ||
        step.role !== 'activity' || !step.command || !step.truncated || !step.key || !step.version || step.turn !== part.turn ||
        step.attachments.length || step.files.length) { return null; }
    const access = reader.commandReadAccess(proof);
    if (!access || !access()) { return null; }
    const original = this.route.detail(step), revision = this.revision, identity = this.commandIdentity();
    let invalid = false;
    const selection = new CommandRead((): boolean => !invalid && identity() && access() && step.key === original.key &&
      step.turn === original.bodyTurn && step.version === original.version && step.kind === original.bodyKind &&
      step.status === original.bodyStatus && step.role === original.bodyRole && step.truncated && step.command);
    selection.read = async (cursor: string, register: (cancel: () => void) => void): Promise<ReadingPage | null> => {
      const guard = this.commandGuard();
      let cancelled = false;
      const current = (): boolean => !cancelled && guard() && selection.current();
      if (!current()) { return null; }
      const online = reader.projectReader(), request = original.advance(cursor);
      register(() => { cancelled = true; online.cancel(); });
      selection.reason = '';
      const parent = this.proof;
      if (!parent || !current()) { return null; }
      const result = await online.selectedCommand(request, parent);
      if (!current() || !result) { return null; }
      if (result.denied) { this.accepted(result, revision); return null; }
      if (result.commandInvalid) {
        invalid = true;
        if (this.inspection) {
          this.inspection.close();
          this.getUIContext().getPromptAction().showToast({ message: '原命令或读取权限已变化，请重新选择' });
        }
        return null;
      }
      if (!result.page) {
        selection.reason = result.cursorChanged ? '电脑正在更新执行记录，暂时未找到原命令' : result.message;
      }
      return result.page;
    };
    return selection;
  }
  // Only a selected command owns this independent reader. Neither a stale
  // response nor cancellation can advance the conversation's own cursor.
  private async readCommand(owner: ReadingRow, segment: ReadingRow, step: ReadingRow, cursor: string,
    register: (cancel: () => void) => void): Promise<ReadingPage | null> {
    const revision = this.revision, guard = this.commandGuard();
    const proof = this.proof, snapshot = this.snapshot, account = this.account, reader = this.online;
    const group = this.source.processOwner(owner), key = step.key, turn = step.turn, version = step.version;
    const segmentKey = segment.key, segmentVersion = segment.version;
    let cancelled = false;
    const current = (): boolean => !cancelled && guard() && group === this.source.processOwner(owner) &&
      this.source.contains(group) && !group.pendingSections.length && !!segmentKey &&
      segmentKey === segment.key && segmentVersion === segment.version &&
      (group === segment || group.sections.includes(segment)) && !!key && !!turn && !!version &&
      step.command && step.truncated && step.role === 'activity' && step.key === key && step.version === version &&
      step.turn === turn && turn === segment.turn && turn === group.turn;
    if (!current()) { return null; }
    const route = this.route.detail(step).advance(cursor);
    const online = snapshot ? reader?.projectReader() : null;
    const local = !snapshot && this.archive ? new ArchiveReader(this.archive, account) : null;
    register(() => { cancelled = true; online?.cancel(); local?.cancel(); });
    try {
      if (online && proof) {
        let result = await online.read(route, proof);
        if (!current() || !result) { return null; }
        const latest = this.proof;
        if (!result.denied && !result.cursorChanged && result.sourceAdvanced && !result.page &&
            latest && latest !== proof && latest.sourceVersion !== proof.sourceVersion) {
          // The selected command and containing segment have not changed.
          // One independent read uses the new proof and all normal guards.
          result = await online.read(route, latest);
          if (!current() || !result) { return null; }
        }
        if (result.denied) { this.accepted(result, revision); return null; }
        if (result.cursorChanged || result.sourceAdvanced) {
          if (this.proof === latest) { this.hint(true); }
          return null;
        }
        return result.page;
      }
      if (!local) { return null; }
      const page = await local.read(route);
      return current() && page && (!page.synced || page.synced === this.timeline?.syncedAt()) ? page : null;
    } catch { return null; }
  }
  private async readSegment(item: ReadingRow, register: (cancel: () => void) => void): Promise<ReadingRow[]> {
    const revision = this.revision, session = this.route.session, generation = this.liveGeneration;
    const route = new ReadingRoute('process', session, item.key, item.version);
    // One bounded projection replaces up to five authenticated round trips.
    // The independent detail screen retains its ordinary 20-step cursors.
    route.inlineProcess = this.snapshot && item.count > 20;
    let cancelled = false;
    const current = (): boolean => !cancelled && revision === this.revision && generation === this.liveGeneration &&
      this.route.mode === 'recent' && this.route.session === session && this.source.contains(item);
    // A suspended reader cannot distinguish that lookup from lost ownership.
    if ((this.snapshot && (this.interrupted || (this.attached && this.readingOnly))) || !current() || this.initialPage || item.role !== 'process') { return []; }
    this.metrics?.probe?.event(17, item.renderId, Number(item.stepsOnly), Number(item.turnOpen), item.count);
    let proof = this.proof;
    const online = this.snapshot ? this.online?.projectReader() : null;
    const local = !this.snapshot && this.archive ? new ArchiveReader(this.archive, this.account) : null;
    if (!local && (!online || !proof?.page || proof.page.session !== session)) { return []; }
    register(() => { cancelled = true; online?.cancel(); local?.cancel(); });
    const rows: ReadingRow[] = [], seen = new Set<string>();
    let cursor = '', backward = false;
    // A live process starts at its tail, a saved one at its head. Only
    // inspect the bounded previews of visible groups, never tool bodies.
    // A long active run can outgrow the five-page preview. Continue along
    // its cursor while existing commentary still needs reconciling.
    const pages = item.pendingSections.length ? Math.max(5, item.count) : 5;
    for (let i = 0; i < pages; i++) {
      const request = cursor ? route.advance(cursor) : route;
      let page: ReadingPage | null = null, previous = '';
      if (online) {
        let result = await online.read(request, proof);
        if (!current() || !result) { return []; }
        // An unrelated live update may advance the watch stamp during a
        // preview. Retry from the head only against the same confirmed group.
        const next = this.proof;
        if (!i && !result.denied && !result.page && next && next !== proof && !next.denied &&
            next.page?.session === session && next.page.rows.some((row: ReadingRow) =>
              row.key === item.key && row.turn === item.turn && row.version === item.version)) {
          proof = next;
          result = await online.read(request, proof);
          if (!current() || !result) { return []; }
        }
        if (result.denied) {
          this.clearAgentNotices();
          this.timeline = null; this.detachedTail = null; this.source.load([]); this.setComposer(null); this.activity = '';
          if (result.identityRejected) { this.reject(); } else { this.unavailable(); }
          return [];
        }
        if (result.cursorChanged && this.attached && this.proof === proof) { this.hint(true); return []; }
        page = result.page; previous = result.previous;
      } else if (local) {
        page = await local.read(request);
        if (page && page.synced !== this.timeline?.syncedAt()) { return []; }
      }
      if (!current() || !page || page.session !== session || !page.rows.length) { return []; }
      for (const row of page.rows) {
        if ((i > 0 && !row.key) || row.role === 'process' || (row.turn && row.turn !== item.turn) ||
            (row.response && row.responseTurn !== item.turn) || (row.key && seen.has(row.key))) { return []; }
        if (row.key) { seen.add(row.key); }
      }
      if (!i) { backward = !!previous; }
      if (backward) { rows.unshift(...page.rows); } else { rows.push(...page.rows); }
      cursor = backward ? previous : page.next;
      if (!cursor || rows.length >= item.count || item.count === item.reasoningCount ||
          (route.inlineProcess && rows.length >= 100 && (!item.pendingSections.length ||
            item.pendingSections.every((held: ReadingRow) => held.role === 'process' || seen.has(held.key))))) { break; }
    }
    if (!current()) { return []; }
    // A partial or stale page is not evidence that earlier prose vanished.
    if (item.pendingSections.length && rows.length !== item.count && !(route.inlineProcess && rows.length >= 100 &&
        item.pendingSections.every((held: ReadingRow) => held.role === 'process' || seen.has(held.key)))) { return []; }
    if (this.source.partition(item, rows)) {
      this.metrics?.probe?.event(8, item.renderId, item.count, rows.length, item.sections.length);
      // Row measurement owns live following. A second scrollEdge here
      // would snap through the in-progress change in the process height.
      return [];
    }
    if (item.pendingSections.length) {
      item.activityLabel = processSummary(groupProcessSteps(rows), item.ended);
      item.pendingSections = [];
      this.source.refreshItem(item);
    }
    return rows;
  }
  private scroll: Scroller = new Scroller();
  private route: ReadingRoute = new ReadingRoute();
  private timeline: ReadingWindow | null = null;
  @State paging: boolean = false;
  @State gapBusy: boolean = false;
  private gapReader: OnlineReader | null = null;
  @State snapshot: boolean = false;
  private proof: ReaderSnapshot | null = null;
  private localReturn: ReadingRoute | null = null;
  private parents: ReadingParent[] = [];
  private rememberParent(proof: ReaderSnapshot): void {
    this.remember();
    const rows: ReadingRow[] = [];
    // The recent window already owns its rows. Keep the displayed process
    // page and at most three preceding chunks of a long command in memory.
    if (this.route.mode !== 'recent') {
      for (let i = 0; i < this.source.totalCount(); i++) { rows.push(this.source.getData(i)); }
    }
    this.parents.push({ route: this.route, proof, rows, title: this.title, more: this.more, previous: this.previousStep });
    const first = this.parents.findIndex((frame: ReadingParent) => frame.route.mode === 'body');
    if (first >= 0 && this.parents.length - first > 3) { this.parents.splice(first, 1); }
  }
  @State previousStep: string = '';
  @State checking: boolean = false;
  @State newer: boolean = false;
  @State canPrepend: boolean = false;
  private movement: number = 0;
  @State private awayFromEnd: boolean = false;
  private returnToEnd(): void {
    if (!this.presented || this.checking || this.paging || this.finding || this.scrolling) { return; }
    if (this.historyOpen || this.notice) { this.refreshRecent('latest'); return; }
    this.endRoute = this.route; this.awayFromEnd = false;
    this.syncQuestion();
    const last = this.source.totalCount() - 1;
    if (last < 0 || this.approvals.length || reducedMotion()) { this.followBottom(); return; }
    // ArkUI cancels the native scroll animation on touch. No timed second
    // jump can reclaim the list after the user starts dragging.
    this.scroll.scrollToIndex(last, true, ScrollAlign.END);
  }
  private scrolling: boolean = false;
  private towardEnd: boolean = false;
  private reachedEnd: boolean = false;
  private settleEndTimer: number = -1;
  private scrollStarted(offset: number, source: ScrollSource): void {
    // Ignore anchor restoration, keyboard resize and cancelled horizontal drags.
    if (!offset || source === ScrollSource.SCROLLER || source === ScrollSource.SCROLLER_ANIMATION ||
        source === ScrollSource.EDGE_EFFECT) { return; }
    clearTimeout(this.settleEndTimer);
    this.motion.stop(); this.motion.paragraphs.skip(); this.towardEnd = offset > 0;
    if (!this.scrolling || !this.towardEnd) { this.reachedEnd = false; }
    this.anchorRoute = null; clearTimeout(this.reflowTimer); this.reflowTimer = -1;
    this.endRoute = null; this.scrolling = true; this.movement++; clearTimeout(this.restoreTimer);
  }
  private scrollFinished(): void {
    const manual = this.scrolling;

    if (manual && this.towardEnd) {
      this.trackEnd();
      if (this.reachedEnd && !this.finding && !(this.historyOpen && this.newer)) { this.endRoute = this.route; }
    }
    this.scrolling = false;
    if (this.attached && this.canPrepend && !this.finding && !this.historyOpen) {
      try {
        this.awayFromEnd = !this.scroll.isAtEnd();
        if (!manual && this.endRoute === this.route && !this.awayFromEnd) { this.syncQuestion(); }
      } catch { this.awayFromEnd = false; }
    }
    if (manual && this.attached && this.towardEnd && !this.endRoute && !this.finding && !this.historyOpen) {
      // isAtEnd can lag the last fling callback by a layout pass.
      const route = this.route, movement = this.movement;
      this.settleEndTimer = setTimeout(() => {
        if (!this.attached || this.scrolling || route !== this.route || movement !== this.movement || this.endRoute) { return; }
        this.trackEnd();
        if (this.following()) { this.awayFromEnd = false; this.syncQuestion(); this.followBottom(); }
      }, 32);
    }
    if (manual && this.endRoute && this.endRoute === this.route && this.attached) {
      if (this.historyOpen && !this.newer || (this.notice === '有新消息' || this.notice === '有待回答的问题')) { this.refreshRecent('latest'); return; }
      this.syncQuestion();
      if (this.reachedEnd && this.canKeepEnd()) { this.followBottom(); }
    }
    if (manual && !this.endRoute) { this.holdPosition(); }
    if (this.initialPage && this.verified) { this.acceptVerified(); }
    if (this.dirty && this.attached && !this.liveBusy) { this.hint(true); }
  }
  private stack: ReadingRoute[] = [];
  private revision: number = 0;
  private first: number = 0;
  private restoreTimer: number = -1;
  private remember(): void {
    if (this.loading || this.empty || this.failed || this.first >= this.source.totalCount()) { return; }
    let offset = 0;
    try { offset = -this.scroll.getItemRect(this.first).y; } catch { /* Layout may have detached the item. */ }
    this.source.remember(this.route, this.first, offset);
    if (this.route.mode === 'recent') { this.timeline?.bookmark(this.route, this.source.getData(this.first).original?.key || this.route.anchorKey); }
  }
  private anchorMovement: number = -1;
  private anchorRoute: ReadingRoute | null = null;
  private holdPosition(): void {
    if (!this.attached || this.following() || this.scrolling || this.finding || this.loading ||
        this.paging || this.checking || !this.presented || this.route.mode !== 'recent' ||
        !this.source.getData(this.first)) { return; }
    this.remember();
    this.anchorMovement = this.movement; this.anchorRoute = this.route;
  }
  // A late image or tool measurement may change the offset without changing
  // the first index. Compare the actual rectangle after layout, never add the
  // height delta blindly (List may already have compensated).
  private correctPosition(): void {
    const route = this.route, revision = this.revision, movement = this.movement;
    if (this.anchorRoute !== route || this.anchorMovement !== movement || !route.anchorKey ||
        this.reflowTimer !== -1 || this.scrolling || this.following()) { return; }
    const key = route.anchorKey, offset = route.offset;
    this.reflowTimer = setTimeout(() => {
      this.reflowTimer = -1;
      if (!this.attached || !this.presented || this.anchorRoute !== route || route !== this.route ||
          this.revision !== revision || this.movement !== movement || this.scrolling || this.following() ||
          this.loading || this.checking || this.paging || this.finding || this.turnDiff || this.imageName ||
          this.previewBlock || this.queueOpen || this.questionVersion || this.interrupted ||
          route.anchorKey !== key || route.offset !== offset) { return; }
      const at = this.source.locate(route);
      if (at < 0 || this.source.getData(at).key !== key) { return; }
      try {
        const rect = this.scroll.getItemRect(at);
        if (rect.height > 0 && Math.abs(rect.y + offset) > 0.5) {
          this.scroll.scrollToIndex(at, false, ScrollAlign.START, { extraOffset: LengthMetrics.vp(offset) });
        }
      } catch { /* The list detached during layout. */ }
    }, 16);
  }
  private listTouch: number = 0;
  private listPressed: boolean = false;
  // Automatic completion may remove the process at the top of the screen.
  // Only an already visible, unchanged public paragraph can replace it for
  // this layout pass. Signed offsets never become persistent bookmarks.
  private foldPosition(rows: ReadingRow[], summary: number, prior: ReaderSnapshot, next: ReaderSnapshot): FoldPosition | null {
    const height = this.listHeight, turn = rows[summary].turn, page = next.page;
    if (this.anchorRoute !== this.route || this.anchorMovement !== this.movement || !this.presented ||
        !this.attached || this.readingOnly || this.initialPage || this.finding || this.composing ||
        !Number.isFinite(height) || height <= 0 || !prior.binding || !prior.draftAccount || !prior.draftGateway ||
        !prior.verifiedSession || prior.verifiedSession !== this.route.session || !prior.writerScope ||
        prior.writerScope !== next.writerScope || prior.attachEpoch !== next.attachEpoch ||
        !prior.sourceVersion || !next.sourceVersion || prior.denied || next.denied ||
        !prior.page || prior.page.gaps || !page || page.gaps || page.session !== this.route.session) { return null; }
    const limit = Math.min(this.source.totalCount(), this.first + 13);
    for (let i = this.first + 1; i < limit; i++) {
      const old = this.source.getData(i);
      if (old.turn !== turn) { break; }
      if (old.role !== 'assistant' || old.original || old.truncated || old.chunkFailure ||
          !old.key || !old.version || !old.text.trim() || (old.kind && old.kind !== 'agentMessage') ||
          (old.phase !== 'final_answer' && old.phase !== 'commentary')) { continue; }
      let offset: number;
      try {
        const rect = this.scroll.getItemRect(i);
        if (!Number.isFinite(rect.y) || !Number.isFinite(rect.height) || rect.height <= 0 ||
            rect.y >= height || rect.y + rect.height <= 0) { return null; }
        offset = -rect.y;
      } catch { return null; }
      const end = Math.min(rows.length, summary + 13);
      for (let index = summary + 1; index < end && rows[index].turn === turn; index++) {
        const row = rows[index];
        if (row.key !== old.key) { continue; }
        if (row.version !== old.version || row.role !== old.role || row.phase !== old.phase || row.kind !== old.kind ||
            row.text !== old.text || row.truncated || row.chunkFailure || row.original) { return null; }
        const key = row.key, version = row.version, stamp = next.sourceVersion, touch = this.listTouch;
        // Reuse the read-only detail guard. It captures the owner before
        // the page handoff and rechecks it against the new proof at layout.
        const sameOwner = this.commandGuard(), text = row.text, phase = row.phase;
        const position: FoldPosition = { index: index, offset: offset, current: (): boolean => {
          const shown = this.source.getData(index);
          return sameOwner() && !this.listPressed && !this.composing && !this.paging && !this.checking && !this.following() &&
            !this.questionVersion && !this.turnDiff && !this.imageName && !this.previewBlock && !this.queueOpen &&
            this.listHeight === height && this.listTouch === touch && this.proof === next &&
            next.page === page && next.sourceVersion === stamp && shown?.key === key && shown.turn === turn &&
            shown.version === version && shown.role === 'assistant' && shown.text === text && shown.phase === phase;
        } };
        return position;
      }
    }
    return null;
  }
  private restore(revision: number, fold: FoldPosition | null = null): void {
    clearTimeout(this.restoreTimer);
    const index = fold ? fold.index : this.source.locate(this.route);
    if (index < 0) { return; }
    const offset = fold ? fold.offset : this.source.getData(index).key === this.route.anchorKey ? this.route.offset : 0;
    const route = this.route, movement = this.movement;
    this.restoreTimer = setTimeout(() => {
      if (revision !== this.revision || route !== this.route || movement !== this.movement ||
          this.scrolling || this.loading || this.empty || this.failed || (fold && !fold.current())) { return; }
      this.scroll.scrollToIndex(index, false, ScrollAlign.START, { extraOffset: LengthMetrics.vp(offset) });
    }, 0);
  }
  @State title: string = '本机记录';
  @State headerTitle: string = '';
  private setReadingTitle(page: ReadingPage): void {
    this.title = page.title;
    this.headerTitle = page.navigationTitle(this.side ? '侧聊' : this.initialProof ? '对话详情' : '对话',
      this.route.mode === 'recent' && page.session === this.route.session ? this.directoryTitle : '');
  }
  @State detail: string = '';
  private subtitle(): string {
    return this.recoveryLabel || (!this.notice ? this.detail : '') ||
      (this.directorySubtitle && this.mainToolbar() ? this.directorySubtitle : '');
  }
  @State more: string = '';
  @State loading: boolean = true;
  @State empty: boolean = false;
  @State failed: boolean = false;
  @State search: string = '';
  @State catalog: boolean = true;
  private sessions: ReadingRow[] = [];
  // Never replace a moving List. Re-read the parent's proof after the fling
  // finishes, so switching sessions or revocation invalidates the handoff.
  private acceptVerified(): void {
    if (!this.initialPage || !this.verified || this.scrolling || this.initialProof || this.revision !== 0) { return; }
    const proof = this.verifiedProof(), online = this.verifiedOnline();
    if (!online || !proof?.page || proof.denied || proof.sideParent || proof.verifiedSession !== this.route.session ||
        proof.page.session !== this.route.session || this.initialPage.session !== this.route.session) { return; }
    clearTimeout(this.restoreTimer); clearTimeout(this.settleEndTimer);
    const pinned = !this.movement || this.endRoute === this.route || (this.towardEnd && this.scroll.isAtEnd());
    if (!pinned) { this.remember(); }
    this.returning = true; this.previewHandoff = true;
    this.initialPage = null; this.online = online; this.initialProof = proof;
    this.initialAttempt = this.verifiedAttempt();
    this.bindReading(true, pinned);
  }
  private bindReading(continuing: boolean, pinned: boolean): void {
    if (!this.side && !this.auxiliary) {
      this.registerWorkspace(() => this.workspaceProof(), (action: string) => this.workspaceCommand(action));
      this.registerOffline((): OfflineSelection | null => this.offlineSelection());
      this.registerProjectReference((proof, path, directory, active) => this.receiveReference(proof, path, directory, active));
    }
    const proof = this.initialProof;
    if (!proof?.page) { return; }
    const page = proof.page; this.attempt = this.initialAttempt;
    this.registerBack(() => this.back());
    if (!continuing) { this.route = new ReadingRoute('recent', page.session); }
    this.snapshot = true; this.proof = proof; this.canPrepend = true; this.catalog = false;
    this.timeline = new ReadingWindow(page, this.route); this.setReadingTitle(page); this.more = page.next;
    this.detail = '';
    const items = this.projectRows(this.timeline);
    if (!this.side && this.online) { this.cachePage(proof, items); }
    this.empty = items.length === 0; this.loading = false;
    if (continuing) {
      const previous = this.first;
      this.source.update(items);
      this.first = Math.max(0, this.source.locate(this.route));
      // A changed prefix must be compensated in the same layout pass. A timer
      // would expose the wrong row before the anchor was restored.
      if (pinned && items.length) {
        this.scroll.scrollToIndex(items.length - 1, false, ScrollAlign.END);
      } else if (items.length && previous !== this.first) {
        const offset = items[this.first].key === this.route.anchorKey ? this.route.offset : 0;
        this.scroll.scrollToIndex(this.first, false, ScrollAlign.START, { extraOffset: LengthMetrics.vp(offset) });
      }
      this.endRoute = pinned ? this.route : null;
    } else {
      this.source.load(items);
      const position = this.sidePosition;
      if (this.side && position?.session === page.session && position.account === proof.draftAccount &&
          position.temporary === proof.temporary && position.anchor &&
          items.some((row: ReadingRow) => row.key === position.anchor || row.key === position.neighbor)) {
        this.route.anchorKey = position.anchor; this.route.neighbor = position.neighbor;
        this.route.offset = position.offset;
      } else {
        this.route.remember(items, 0, 0);
        this.startAtEnd = !!this.online;
      }
      this.first = Math.max(0, this.source.locate(this.route));
      this.firstLayoutIndex = this.startAtEnd ? Math.max(0, items.length - 1) : this.first;
      if (!this.startAtEnd) { this.restore(this.revision); }
    }
    if (this.online) {
      this.attached = true;
      if (this.auxiliary) { return; }
      this.acceptAgentPage(proof, true);
      this.liveRead = this.online.projectReader();
      this.releasePressure();
      this.releasePressure = this.online.onPressure(() => {
        this.detachedTail = null;
        this.cancelChunk();
      });
      this.unfollow = this.follow(page.session, (valid: boolean, reason?: string) => this.hint(valid, 'tail', reason), proof, this.initialAttempt,
        () => this.attached && this.initialProof === proof && !this.interrupted &&
          (!this.side || this.presented) ? this.detachedTail || (!this.historyOpen ? this.proof : null) : null);
      if (this.streamFocused) { this.syncStreamFocus(); return; }
      const age = Date.now() - proof.liveObservedAt;
      if (!this.interrupted && age >= 0 && age < 15000) { this.setComposer(proof); }
      this.observeActivity(proof);
      if (continuing && pinned) { this.syncQuestion(); this.followBottom(true); }
    }
  }
  private localRows(initial: ReadingPage): ReadingRow[] {
    const items: ReadingRow[] = [];
    for (const item of new ReadingWindow(initial, this.route).rows()) {
      if (item.noticeOnly) { continue; }
      // Keep the answer's origin independent of its preceding time label.
      if (item.previewElapsed) {
        const prior = items[items.length - 1];
        const key = prior?.role === 'user' ? 'turn-summary:' + prior.key : 'preview-time:' + item.key;
        const label = new ReadingRow({ 'key': key, 'text': item.previewElapsed } as ArchiveObject, 'turnSummary');
        label.timingOnly = !item.previewDisclosure;
        items.push(label);
      }
      items.push(item);
    }
    return this.readingItems(items, true);
  }
  aboutToAppear(): void {
    const probe = this.metrics?.probe;
    if (probe) {
      probe.event(5, Number(!!this.initialPage), Number(this.side));
      this.frames = probe.frames();
      this.source.onPatch = (before, after, changed, rebound) => {
        probe.event(7, before, after, changed, rebound); this.measureFrames();
      };
    }
    this.motion.paragraphs.changed = (active: boolean) => { this.paragraphPending = active; };
    this.applyStyle(false);
    if (this.initialProof?.page) { this.bindReading(false, false); return; }
    const initial = this.initialPage;
    if (initial) {
      this.route = new ReadingRoute('recent', initial.session);
      this.catalog = false; this.setReadingTitle(initial);
      this.detail = '';
      this.source.load(this.localRows(initial)); this.loading = false;
      this.firstLayoutIndex = Math.max(0, this.source.totalCount() - 1);
      return;
    }
    if (this.allowDraft || this.allowCopyDraft) {
      this.registerResume(() => this.flushDraft(), async () => {
        const editor = this.draft;
        return !editor || (await editor.unchanged() && this.draft === editor);
      }, () => !this.snapshot && !this.initialProof && !this.initialPage && this.draft?.copyOnly() === true);
    }
    this.reader = new ArchiveReader(this.archive!, this.account);
    this.registerBack(() => this.back());
    this.load(this.route);
  }
  private cancelBodyRecovery(): void {
    clearTimeout(this.bodyTimer); this.bodyTimer = -1;
  }
  private observeActivity(proof: ReaderSnapshot): void {
    this.cancelBodyRecovery();
    clearTimeout(this.freshnessTimer); clearTimeout(this.renewalTimer);
    const age = Date.now() - proof.liveObservedAt;
    proof.liveObservedAt = 0;
    if (!this.attached || this.interrupted || proof.denied || !proof.page || !proof.verifiedSession ||
        proof.verifiedSession !== this.route.session || proof.page.session !== this.route.session ||
        this.side !== !!proof.sideParent || !this.canPrepend || this.finding || this.historyOpen) { this.activity = ''; return; }
    // A completed turn can be silent after both attempts at the last
    // chunk failed. Give this visible snapshot one delayed read. Ordinary
    // refreshes and manual reads consume it, and it cannot schedule itself.
    if (proof.bodyInterrupted && !this.readingBody && proof.page.rows.some((row: ReadingRow) => row.truncated)) {
      const stamp = this.liveGeneration;
      this.bodyTimer = setTimeout(() => {
        this.bodyTimer = -1;
        if (!this.attached || !this.presented || this.proof !== proof || this.liveGeneration !== stamp ||
            this.interrupted || proof.denied || !this.canPrepend || this.finding || this.historyOpen ||
            this.paging || this.checking || this.liveBusy || this.dirty || this.liveTimer !== -1) { return; }
        this.refreshRecent('repair');
      }, 600);
    }
    if (age < 0 || age >= 15000) {
      this.activity = '';
      if (this.approvals.length || this.questionCount) { this.setComposer(null); this.notice = '状态待核对'; }
      if (proof.questionCount || proof.approvals.length || proof.liveLabel) { this.hint(true); }
      return;
    }
    this.activity = proof.liveLabel;
    if (!this.activity && !this.approvals.length && !this.questionCount) { return; }
    const generation = this.liveGeneration;
    // Renew a running turn before expiry too. A quiet tool can run much
    // longer than the freshness window without emitting another event.
    if (age < 12000) {
      this.renewalTimer = setTimeout(() => {
        if (generation === this.liveGeneration && this.attached && this.proof === proof && this.presented &&
            !this.historyOpen && !this.finding && this.canPrepend && !this.liveBusy) { this.hint(true); }
      }, 12000 - age);
    }
    this.freshnessTimer = setTimeout(() => {
      if (generation === this.liveGeneration && this.attached && this.proof === proof) {
        this.setComposer(null); this.activity = ''; this.notice = '状态待核对'; this.hint(true);
      }
    }, 15000 - age);
  }
  private hint(valid: boolean, intent: string = 'tail', reason?: string): void {
    if (!this.attached) { return; }
    if (!valid) {
      if (this.agentTracker) { this.clearAgentNotices(); }
      if (reason === 'hidden' || reason === 'denied') { this.inspection?.close(); }
      else { this.inspection?.suspend(); }
      this.liveRead?.interruptActions();
      this.recentRecovery.reset(); this.historyRecovery.reset();
      if (reason === 'denied') { this.rejectReading(false); return; }
      if (reason) { this.endRecovery(reason === 'hidden' ? '' : reason); }
      else { this.waitRecovery(); }
      if (this.interrupted && !this.liveBusy && !this.dirty && this.liveTimer === -1) { return; }
      this.cancelBodyRecovery(); this.interrupted = true; this.returning = true;
      this.motion.stop(); this.motion.paragraphs.skip(); clearTimeout(this.restoreTimer); this.closeBlock();
      if (this.imageReader) { this.closePicture(); }
      this.liveGeneration++; this.liveRead?.cancel(); this.dirty = false; this.retryBody = null;
      this.detachedTail = null; this.latestMovement = -1; this.cancelChunk();
      clearTimeout(this.liveTimer); this.liveTimer = -1;
      clearTimeout(this.freshnessTimer); clearTimeout(this.renewalTimer);
      // Revoke actions synchronously without unmounting text or its selection.
      this.approvals = []; this.questionVersion = ''; this.questionCount = 0;
      this.stopVersion = ''; this.connectAvailable = false;
      this.updateInput?.(); this.activity = ''; return;
    }
    if (this.streamPaused || this.streamFocused) { this.deferredStreamRead = true; return; }
    this.dirty = true;
    if (this.scrolling || this.liveBusy || this.liveTimer !== -1 || this.recentRecovery.pending) { return; }
    this.liveTimer = setTimeout(() => { this.liveTimer = -1; this.refreshRecent(intent); }, 80);
  }
  // Presentation only. Keep one clock across subscription retries, route
  // changes and the subsequent read. A heartbeat cannot end the interruption.
  private waitRecovery(): void {
    const owner = this.initialProof;
    if (this.recoveryPending || !owner || owner.denied || !this.proof?.verifiedSession) { return; }
    this.recoveryPending = true; this.recoveryLabel = '';
    const timer = setTimeout(() => {
      if (this.recoveryTimer !== timer) { return; }
      this.recoveryTimer = -1;
      if (this.attached && this.interrupted && owner === this.initialProof &&
          !owner.denied && this.proof?.verifiedSession === owner.verifiedSession) {
        this.recoveryLabel = '正在恢复连接';
      } else { this.recoveryPending = false; }
    }, 1000);
    this.recoveryTimer = timer;
  }
  private endRecovery(label: string = ''): void {
    clearTimeout(this.recoveryTimer); this.recoveryTimer = -1;
    this.recoveryPending = false; this.recoveryLabel = label;
  }
  private retryReading(): void {
    if (this.initialPage) { this.connectionTap(); return; }
    if (this.resumeAction) { this.resumeTap(); return; }
    if (this.attached && this.presented && this.interrupted && !this.readingOnly && !this.liveBusy) {
      this.recentRecovery.reset();
      this.waitRecovery();
      this.hint(true, 'control');
    }
  }
  // Process details, wrapped Markdown and images can finish measuring long
  // after the initial edge correction. Coalesce their callbacks per layout.
  private reflowTimer: number = -1;
  private rowResized(item: ReadingRow, before: number, after: number): void {
    if (!this.attached || after <= 0 || Math.abs(after - before) < 0.5 || !this.source.contains(item)) { return; }
    this.metrics?.probe?.event(9, item.renderId, before, after, Number(this.following()));
    this.measureFrames();
    if (!this.following()) {
      if (before > 0 && this.anchorRoute === this.route && this.source.beforeAnchor(item, this.route)) { this.correctPosition(); }
      return;
    }
    if (this.canKeepEnd()) { this.followBottom(); }
  }
  private offBottom(): boolean {
    try { return !this.scroll.isAtEnd(); }
    catch { return false; }
  }
  private followBottom(immediate: boolean = false): void {
    const revision = this.revision, movement = this.movement, generation = this.liveGeneration;
    clearTimeout(this.restoreTimer);
    this.motion.request(this.getUIContext(), (): number => {
      if (!this.attached || this.revision !== revision || movement !== this.movement ||
          generation !== this.liveGeneration || !this.following() || !this.presented ||
          this.loading || this.paging || this.checking || this.turnDiff || this.imageName ||
          this.queueOpen || this.previewBlock || this.interrupted || this.readingOnly) { return 0; }
      const actions = !this.pendingReview && (this.composeReady || this.sideReady);
      const cards = actions ? this.approvals.filter((entry: Approval) => !entry.questions.length).length : 0;
      if (cards && !this.compactPlan() && !this.questionVersion) {
        this.scroll.scrollToIndex(this.source.totalCount() + Number(this.empty), false, ScrollAlign.START);
        return 0;
      }
      if (this.scroll.isAtEnd()) { return 0; }
      if (immediate || reducedMotion()) {
        this.metrics?.probe?.event(10, Number(immediate), this.first, this.source.totalCount());
        this.scroll.scrollEdge(Edge.Bottom); return 0;
      }
      const status = !!this.activity && !((this.approvals.length || this.questionCount) && this.activity === '等待你的确认');
      const last = this.source.totalCount() - 1 + Number(this.empty) + cards +
        Number(actions && !!this.responseNotice) + Number(status);
      if (last < 0 || !(this.listHeight > 0)) { return 0; }
      const rect = this.scroll.getItemRect(last);
      if (!(rect.height > 0)) {
        // A large burst can put the target outside the lazy layout entirely.
        // Ask the native list to approach the item smoothly, never jump to an
        // estimated edge. Subsequent measurements refine the final target.
        this.scroll.scrollToIndex(last, true, ScrollAlign.END);
        return 0;
      }
      return rect.y + rect.height - this.listHeight;
    }, (dy: number) => { this.scroll.scrollBy(0, dy); });
  }
  private rejectReading(identity: boolean): void {
    this.inspection?.close();
    this.clearAgentNotices();
    this.recentRecovery.reset(); this.historyRecovery.reset();
    this.endRecovery();
    this.retryBody = null; this.dirty = false; this.cancelChunk(); this.motion.stop();
    this.closePicture(); this.closeBlock();
    this.activity = ''; this.source.load([]); this.motion.paragraphs.skip(); this.timeline = null; this.detachedTail = null;
    this.proof = null; this.parents = []; this.setComposer(null);
    if (identity) { this.reject(); } else { this.unavailable(); }
  }
  private repairVisible(timeline: ReadingWindow, probe: ReadingRoute, checked: ReaderSnapshot): void {
    const replacement = checked.page?.rows[0] || null;
    if ((!replacement && checked.removedKey !== probe.key) || !timeline.repair(probe, replacement)) { return; }
    const rows = this.projectRows(timeline, this.proof, true);
    this.source.update(rows);
    const at = this.source.locate(this.route);
    if (at >= 0) {
      const offset = rows[at].key === this.route.anchorKey ? this.route.offset : 0;
      this.route.remember(rows, at, offset);
      this.first = at; this.restore(this.revision);
    }
    if (this.previewRow && !this.source.contains(this.previewRow)) { this.closeBlock(); }
    if (this.imageRow && !this.source.contains(this.imageRow)) { this.closePicture(); }
  }
  // A recent page has no deletion proof. An empty placeholder, an
  // unfinished prefix of the same body or a strict prefix of this active
  // turn can be observed between two upstream projections. Keep the last
  // verified display until the reader sees a revision or a new tail.
  private missingRecentBody(before: ReadingPage, after: ReadingPage): boolean {
    const previous = before.rows, next = after.rows;
    if (!previous.length) { return false; }
    if (!next.length) { return true; }
    const last = previous[previous.length - 1];
    if (next.every((row: ReadingRow) => row.role === 'assistant' && !row.text.trim() &&
        !row.attachments.length && !row.files.length && !row.changes.length && !row.turnError)) { return true; }
    if (!last.turn || last.turnStatus !== 'inProgress') { return false; }
    const end = next[next.length - 1];
    if (end.turn !== last.turn || end.turnStatus !== 'inProgress') { return false; }
    if (last.key === end.key && last.role === 'assistant' && end.role === last.role) {
      return last.text.length > end.text.length && last.text.startsWith(end.text) &&
        (end.truncated || !end.text.trim()) && !end.attachments.length && !end.files.length;
    }
    return next.length < previous.length && next.every((row: ReadingRow, i: number) =>
      row.key === previous[i].key && row.turn === previous[i].turn && row.role === previous[i].role &&
      row.version === previous[i].version && row.text === previous[i].text);
  }
  private async refreshRecent(intent: string): Promise<void> {
    if (this.auxiliary) {
      if (intent === 'latest') { await this.refreshWindow(true); }
      return;
    }
    const explicit = intent === 'latest', body = intent === 'repair';
    if (this.streamPaused || this.streamFocused) { this.deferredStreamRead = true; return; }
    if (!this.attached || !this.liveRead || !this.proof || !this.proof.page) { return; }
    if (explicit) { this.recentRecovery.reset(); }
    if (this.recentRecovery.pending) { this.dirty = true; return; }
    if (this.liveBusy) {
      if (explicit) { this.latestMovement = this.movement; }
      return;
    }
    if (this.responding || (this.scrolling && !explicit)) { this.dirty = true; return; }
    this.cancelBodyRecovery();
    const tail = this.detachedTail;
    const ageAtTap = tail ? Date.now() - tail.liveObservedAt : -1;
    const useTail = explicit && !!tail && !this.dirty && !this.interrupted && ageAtTap >= 0 && ageAtTap < 15000;
    // This read already includes changes signalled before it started.
    clearTimeout(this.liveTimer); this.liveTimer = -1;
    this.dirty = false;
    if (this.finding || !this.canPrepend || this.paging || this.checking) {
      this.activity = ''; this.notice = '最近页可能有更新'; return;
    }
    const generation = this.liveGeneration, movement = this.movement, proof = this.proof, touch = this.listTouch;
    this.liveBusy = true; this.refreshing = explicit; this.readingBody = body;
    try {
      const result = useTail ? tail : await this.liveRead.refresh(tail || proof);
      if (generation !== this.liveGeneration || !this.attached || this.proof !== proof) { this.retryBody = null; return; }
      if (result?.validationEvent) {
        this.metrics?.probe?.event(30, result.validationEvent, this.source.totalCount(), Number(this.following()), Number(explicit));
      }
      if (result?.denied) { this.rejectReading(result.identityRejected); return; }
      if (!result?.page) {
        this.metrics?.probe?.event(15);
        if (result?.desktopLink) {
          // Use the interrupted editor's existing controls. A temporary
          // recent-page toolbar would resize the viewport during reconnect.
          this.hint(false, 'tail', result.desktopLink);
          return;
        }
        // The subscription can remain healthy and silent during a history
        // outage. Pause actions but keep the document, editor and selection.
        if (!explicit && result?.retryRecent && this.presented && !this.readingOnly) {
          if (!this.interrupted) { this.hint(false); }
          const stamp = this.liveGeneration;
          const current = (): boolean => stamp === this.liveGeneration && this.attached && this.presented &&
            !this.streamPaused && !this.readingOnly && this.proof === proof && !proof.denied;
          if (this.recentRecovery.schedule(current, () => { this.refreshRecent('retry'); }, result.retryBusy, true)) { return; }
          this.dirty = false;
        }
        if (this.interrupted && !explicit) { this.endRecovery(result?.message || '更新已中断'); return; }
        this.detachedTail = null; this.setComposer(null);
        this.activity = ''; this.detail = ''; this.notice = result?.message || '更新已中断'; return;
      }
      if (this.finding || !this.canPrepend || this.paging || this.checking) {
        this.activity = ''; this.notice = '最近页可能有更新'; return;
      }
      if (movement !== this.movement || this.scrolling) {
        // Coalesce fresh read hints until the user's scroll settles. A stale
        // projection cannot change the viewport, authority or live indicator.
        this.activity = ''; this.dirty = true; return;
      }
      this.remember();
      const page = result.page, route = new ReadingRoute('recent', page.session);
      const sameReader = proof.draftAccount === result.draftAccount && proof.draftGateway === result.draftGateway &&
        proof.binding === result.binding && proof.directory === result.directory && proof.sideParent === result.sideParent &&
        proof.parentAccount === result.parentAccount && proof.temporary === result.temporary &&
        proof.verifiedSession === result.verifiedSession && proof.page?.session === page.session;
      if (!sameReader || (proof.writerScope && result.writerScope && proof.writerScope !== result.writerScope &&
          !proof.acceptsDesktop(result))) {
        this.metrics?.probe?.event(30, sameReader ? 4 : 7, this.source.totalCount(), Number(this.following()), Number(explicit));
        this.rejectReading(false); return;
      }
      if (proof.page && !this.historyOpen && this.missingRecentBody(proof.page, page)) {
        this.metrics?.probe?.event(14, proof.page.rows.length, page.rows.length);
        this.detachedTail = null; this.setComposer(null); this.activity = ''; this.detail = '只读';
        this.notice = result.questionCount ? '有待回答的问题' : '消息列表正在更新';
        return;
      }
      this.recentRecovery.reset();
      const resumed = this.interrupted;
      const visible = this.source.getData(this.first), held = this.timeline;
      const origin = visible?.original || visible;
      if (!explicit && !this.following() && held && origin && /^[a-f0-9]{24}$/.test(result.sourceVersion) &&
          (resumed || (tail || proof).sourceVersion !== result.sourceVersion) &&
          !page.rows.some((row: ReadingRow) => row.key === origin.key)) {
        const probe = held.anchorProbe(origin);
        if (probe) {
          const checked = await this.liveRead.read(probe, result);
          if (generation !== this.liveGeneration || !this.attached || this.proof !== proof || this.timeline !== held) { return; }
          if (checked?.denied) { this.rejectReading(checked.identityRejected); return; }
          if (movement !== this.movement || this.scrolling || this.paging || this.checking || this.finding) {
            this.dirty = true; return;
          }
          if (checked) { this.repairVisible(held, probe, checked); }
        }
      }
      const continuous = !this.historyOpen;
      let timeline = new ReadingWindow(page, route);
      // A long completed turn can still exceed the recent window. Use at
      // most the two ordinary older pages that fit in the reading window.
      // Never install a partial prefix or treat a carried question as proof.
      const end = page.rows[page.rows.length - 1];
      let joinedTurn = false;
      if (continuous && this.following() && this.presented && !this.readingOnly && !this.composing &&
          (resumed || proof.sourceVersion !== result.sourceVersion) &&
          !result.liveLabel && !result.questionCount && !result.approvals.length &&
          /^[a-f0-9]{24}$/.test(result.sourceVersion) && new SessionTarget(page.session).provider === 'codex' &&
          page.next && !page.gaps && end?.turn && end.turn !== 'history' &&
          page.rows.every((row: ReadingRow) => row.turn === end.turn && row.turnStatus === 'completed' &&
            row.completionKnown && !row.originalQuestion) &&
          page.rows.some((row: ReadingRow) => row.completed && row.phase === 'final_answer' && !row.truncated)) {
        const candidate = new ReadingWindow(page, route);
        for (let i = 0; i < 2 && candidate.olderCursor(); i++) {
          const request = new ReadingRoute('recent', page.session, '', '', candidate.olderCursor());
          const older = await this.liveRead.read(request, result);
          if (generation !== this.liveGeneration || !this.attached || this.proof !== proof || this.timeline !== held) { return; }
          if (older?.denied) { this.rejectReading(older.identityRejected); return; }
          if (movement !== this.movement || !this.following() || !this.presented || this.paging || this.checking ||
              this.composing || this.readingOnly) { this.dirty = true; return; }
          const prefix = older?.page;
          if (!prefix || prefix.gaps || older?.sourceVersion !== result.sourceVersion ||
              !prefix.rows.length || prefix.rows[prefix.rows.length - 1].turn !== end.turn) { break; }
          try { candidate.extend(prefix, true); } catch { break; }
          if (prefix.rows.some((row: ReadingRow) => row.turn === end.turn && row.originalQuestion)) {
            timeline = candidate; joinedTurn = true; break;
          }
          if (prefix.rows[0].turn !== end.turn) { break; }
        }
      }
      if (!joinedTurn && continuous && !explicit && this.timeline) {
        const joined = timeline.retainBefore(this.timeline);
        if (this.metrics?.probe && page.partialTurn && (joined || page.rows[0]?.turn !== page.partialTurn ||
            proof.page?.partialTurn !== page.partialTurn)) {
          const count = page.rows.filter((row: ReadingRow) => row.turn === page.partialTurn).length;
          this.metrics.probe.event(31, page.rows.length, count, joined, Number(this.following()));
        }
      }
      const rows = this.projectRows(timeline, result, continuous);
      let anchor = rows.findIndex((row: ReadingRow) => row.key === this.route.anchorKey);
      const pinned = this.following();
      // Completing a turn can replace the exact row under the reader with
      // its disclosure. Keep this distinct from a disjoint recent window.
      const previous = this.source.getData(this.first);
      const recovered = anchor < 0 && previous?.key === this.route.anchorKey && previous.prefixStart > 0 &&
        !!previous.original && previous.truncated && !pinned;
      if (recovered) {
        // The same answer can change from literal slices into Markdown
        // groups. Map the old visible paragraph within this version only.
        const origin = previous.original!;
        const first = rows.findIndex((item: ReadingRow) => item.key === origin.key && item.turn === origin.turn &&
          item.version === origin.version && item.role === origin.role && !item.truncated && item.text.startsWith(origin.text));
        if (first >= 0) {
          anchor = first;
          const fresh = rows[first].original;
          let offset = 0;
          for (let i = first; fresh && i < rows.length && rows[i].original === fresh; i++) {
            for (const block of rows[i].presentation()) {
              if (!block.text) { continue; }
              const at = fresh.text.indexOf(block.text, offset);
              if (at < 0) { continue; }
              if (at <= previous.prefixStart) { anchor = i; }
              offset = at + block.text.length;
            }
            if (offset > previous.prefixStart) { break; }
          }
        }
      }
      const folded = anchor < 0 && previous && previous.key === this.route.anchorKey &&
        !!previous.turn && !previous.originalQuestion && previous.turn !== 'history' &&
        ['process', 'assistant', 'activity', 'event'].includes(previous.role);
      if (folded) {
        anchor = rows.findIndex((row: ReadingRow) => row.role === 'turnSummary' && !row.turnOpen &&
          row.turn === previous.turn && rows.some((q: ReadingRow) => q.originalQuestion && q.turn === row.turn &&
            row.key === 'turn-summary:' + q.key && this.source.containsKey(q.key)));
      }
      if (!explicit && (this.historyOpen || (!pinned && !this.empty && anchor < 0))) {
        this.detachedTail = result;
        this.acceptAgentPage(result, resumed || body);
        this.endRecovery();
        this.interrupted = false;
        if (!this.side && !result.liveLabel && (tail || proof).sourceVersion !== result.sourceVersion) {
          this.cachePage(result, rows);
        }
        // Do not replace the reader's window or its proof with a disjoint page.
        // Retire stale controls immediately. The recent-page button rechecks
        // the request and session together before exposing any choices.
        this.setComposer(null); this.activity = '';
        this.notice = result.questionCount ? '有待回答的问题' : '有新消息'; return;
      }
      const jump = explicit;
      const autoFold = folded && previous.role === 'process' && !jump && !pinned && anchor >= 0 && !rows[anchor].timingOnly;
      const touched = autoFold && (this.listPressed || this.listTouch !== touch ||
        (this.anchorMovement >= 0 && this.anchorMovement !== movement));
      const heldText = autoFold && !touched ? this.foldPosition(rows, anchor, proof, result) : null;
      this.detachedTail = null;
      if (!jump && anchor >= 0) { route.remember(rows, anchor, folded ? 0 : this.route.offset); }
      if (continuous) { this.source.retainProcesses(rows); }
      this.historyOpen = false; this.notice = ''; this.proof = result; this.timeline = timeline;
      this.turnRevision++;
      clearTimeout(this.reflowTimer); this.reflowTimer = -1;
      this.route = route; this.endRoute = pinned || jump ? route : null; this.more = timeline.olderCursor(); this.newer = false; this.setReadingTitle(page);
      this.anchorRoute = !heldText && !touched && continuous && !pinned && !jump && anchor >= 0 && this.anchorRoute &&
        this.anchorMovement === movement ? route : null;
      const priorActivity = this.activity, priorNotice = this.responseNotice;
      const priorForm = this.approvals[0]?.version;
      if (resumed) {
        this.endRecovery();
        this.interrupted = false;
        this.metrics?.mark('恢复正文已合并');
      }
      this.acceptAgentPage(result, resumed || body || explicit);
      const age = Date.now() - result.liveObservedAt;
      this.setComposer(age < 0 || age >= 15000 ? null : result);
      this.empty = rows.length === 0;
      const synced = readingClock(page.synced);
      this.detail = this.sideReady || this.composeReady ? '' : synced ? '只读 · ' + synced : '只读';
      if (continuous) { this.source.bindOrigins(rows, page.rows); }
      if (this.metrics?.probe) {
        const old = new Map<string, ReadingRow>();
        for (let i = 0; i < this.source.totalCount(); i++) {
          const mounted = this.source.getData(i); old.set(mounted.key, mounted);
        }
        let added = 0, text = 0, versions = 0, states = 0;
        for (const row of rows) {
          const held = old.get(row.key);
          if (!held) { added++; continue; }
          if (held.text !== row.text) { text++; }
          if (held.version !== row.version) { versions++; }
          if (held.turnStatus !== row.turnStatus || held.status !== row.status) { states++; }
        }
        this.metrics.probe.event(18, added, text, versions, states);
        if (previous) {
          const position = rows.findIndex((row: ReadingRow) => row.key === previous.key);
          if (position !== this.first) {
            this.metrics.probe.event(19, this.first, position, previous.renderId, Number(pinned));
          }
        }
      }
      this.source.update(rows, true,
        continuous && !resumed && pinned && !jump && this.presented && !this.questionVersion &&
        !this.imageName && !this.queueOpen && !this.previewBlock);
      this.inspection?.review();
      this.observeActivity(result);
      // The gateway version describes the upstream turn. A missing local
      // chunk can finish under that same version, even after a manual retry.
      if (!this.side && !result.liveLabel && (joinedTurn || proof.sourceVersion !== result.sourceVersion ||
          (sameReader && proof.page?.rows.some((old: ReadingRow) => old.truncated &&
            (old.originalQuestion || (old.role === 'assistant' && old.phase === 'final_answer')) &&
            page.rows.some((fresh: ReadingRow) => !fresh.truncated && fresh.key === old.key &&
              fresh.version === old.version && fresh.role === old.role && fresh.turn === old.turn))))) {
        this.cachePage(result, rows);
      }
      if (this.previewRow && (!this.source.contains(this.previewRow) || proof.draftAccount !== result.draftAccount ||
          proof.draftGateway !== result.draftGateway)) { this.closeBlock(); }
      if (this.imageRow && (!this.source.contains(this.imageRow) || proof.draftAccount !== result.draftAccount ||
          proof.draftGateway !== result.draftGateway || (!this.filePath && !this.picture && proof.sourceVersion !== result.sourceVersion))) {
        this.closePicture();
      }
      if (pinned && !jump && this.approvals.length && priorForm === this.approvals[0].version) {
        // A quiet refresh must not move the focused field.
        return;
      }
      if (jump || pinned) {
        this.awayFromEnd = false;
        // A live append is painted independently. Its measured row height
        // drives the edge correction, including delayed Markdown and images.
        if (jump || recovered || this.source.layoutChanged || priorActivity !== this.activity ||
            priorNotice !== this.responseNotice || priorForm !== this.approvals[0]?.version ||
            this.offBottom()) { this.followBottom(); }
      } else if (recovered || folded || anchor !== this.first || anchor < 0) {
        if (!touched) { this.restore(this.revision, heldText); }
      }
      else if (this.anchorRoute === route) { this.correctPosition(); }
    } catch {
      if (this.proof !== proof) { this.retryBody = null; }
      else if (this.attached && generation === this.liveGeneration) {
        if (this.interrupted && !explicit) { this.endRecovery('暂时无法更新'); return; }
        this.setComposer(null); this.activity = ''; this.detail = ''; this.notice = '暂时无法更新';
      }
    } finally {
      this.liveBusy = false; this.refreshing = false; this.readingBody = false;
      // A tap can race an earlier automatic read. Consume it once, only
      // if that exact message is still partial in the same visible window.
      const retry = this.retryBody, current = this.proof;
      this.retryBody = null;
      const latest = this.latestMovement;
      this.latestMovement = -1;
      if (latest === this.movement && generation === this.liveGeneration && this.attached && !this.scrolling &&
          !this.finding && current?.page) {
        this.refreshRecent('latest');
      } else if (retry && this.attached && generation === this.liveGeneration && current?.page &&
          current.verifiedSession === proof.verifiedSession && current.binding === proof.binding &&
          current.draftAccount === proof.draftAccount && current.draftGateway === proof.draftGateway &&
          current.directory === proof.directory && current.sideParent === proof.sideParent &&
          this.canPrepend && !this.finding && !this.historyOpen && !this.paging && !this.checking &&
          current.page.rows.some((row: ReadingRow) => row.truncated && row.key === retry.key &&
            row.version === retry.version && row.role === retry.role && row.turn === retry.turn)) {
        this.refreshRecent('repair');
      } else if (this.dirty) { this.hint(true); }
    }
  }
  @State composing: boolean = false;
  private composerChanged(): void {
    if (!this.composing && this.presented && this.following()) { this.syncQuestion(); this.followBottom(); }
  }
  @Prop @Watch('presentationChanged') streamFocused: boolean = false;
  private deferredStreamRead: boolean = false;
  private streamPaused: boolean = false;
  private syncStreamFocus(): void {
    if (this.streamFocused && !this.streamPaused) {
      this.streamPaused = true;
      // Preserve the owner, cursor, draft, approval expiry and denial channel.
      // Only the independent read transport is cancellable here.
      this.deferredStreamRead = true;
      this.recentRecovery.reset(); this.historyRecovery.reset(); this.liveGeneration++;
      clearTimeout(this.liveTimer); this.liveTimer = -1;
      clearTimeout(this.renewalTimer); clearTimeout(this.freshnessTimer);
      this.cancelBodyRecovery(); this.liveRead?.cancel(); this.cancelChunk();
      // Retain forms in their existing owner, but hide their write grants
      // until the first verified post-view update. Avoid rebuilding hidden rows.
      this.setComposer(null); this.activity = '';
      this.dirty = false;
    }
    if (!this.streamFocused && this.presented && this.streamPaused && this.attached) {
      this.streamPaused = false;
      if (this.deferredStreamRead && this.proof?.page && !this.readingOnly) {
        this.deferredStreamRead = false; this.hint(true);
      }
    }
  }
  @Prop @Watch('presentationChanged') presented: boolean = true;
  @State previewBlock: ReadingBlock | null = null;
  private previewRow: ReadingRow | null = null;
  private presentationChanged(): void {
    if (!this.presented) { this.listPressed = false; }
    if (!this.presented || this.streamFocused) {
      this.inspection?.close(); this.gapReader?.cancel(); this.gapReader = null; this.gapBusy = false;
    }
    if (!this.presented || this.streamFocused) {
      this.clearAgentNotices();
      if (this.searchBusy) { this.searchEpoch++; this.searchBusy = false; }
    }
    this.syncStreamFocus();
    if (!this.presented || this.streamPaused) { this.motion.stop(); this.motion.paragraphs.skip(); }
    if (this.streamPaused) { return; }
    if (!this.presented) { this.turnDiff = false; this.queryFocusPending = false; this.closeBlock(); this.closePicture(); }
    else if (this.following()) { this.awayFromEnd = false; this.syncQuestion(); this.followBottom(); }
  }
  private closeBlock(): void { this.previewBlock = null; this.previewRow = null; }
  private showBlock(row: ReadingRow, block: ReadingBlock): void {
    if (this.previewRow || this.imageName || this.queueOpen || this.initialPage || this.checking || this.paging ||
        this.loading || !this.presented || !this.source.contains(row) || !block.preview || !row.presentation().includes(block)) { return; }
    this.previewRow = row; this.previewBlock = block;
  }
  private closePicture(): void {
    this.imageRevision++;
    this.imageReader?.cancel(); this.imageReader = null; this.imageRow = null;
    this.filePath = ''; this.fileNote = ''; this.document = null;
    this.answerFile = null; this.fileSpan = null; this.fileRetry = false; this.savingAnswer = false; this.reopenPaths = null;
    this.historyImage = null;
    this.documentCurrent = () => false;
    const previous = this.picture;
    this.marking = false; this.picture = null; this.imageName = ''; this.imageFailure = false;
    previous?.release().catch(() => {});
  }
  private referenceAccess(row: ReadingRow): ReaderSnapshot | null {
    return this.snapshot && this.online && this.presented && !this.initialPage && !this.interrupted &&
      this.source.contains(row) && this.proof?.verifiedSession === this.route.session && !this.proof.denied ?
      this.proof : null;
  }
  private async copyPath(): Promise<void> {
    const path = this.filePath;
    if (!path) { return; }
    const prompt = this.getUIContext().getPromptAction();
    try {
      await pasteboard.getSystemPasteboard().setData(pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, path));
      prompt.showToast({ message: '已复制路径' });
    } catch { prompt.showToast({ message: '复制失败，请选择路径重试' }); }
  }
  private async openReference(row: ReadingRow, span: ReadingSpan, reopen: (() => void) | null = null): Promise<void> {
    if (!span.reference || this.imageName || this.previewBlock || this.queueOpen || this.initialPage || this.checking ||
        this.paging || this.loading || !this.presented || !this.source.contains(row)) { return; }
    const file = row.file(span.reference), proof = this.referenceAccess(row);
    this.imageRow = row; this.imageName = file?.name || span.text; this.filePath = span.reference;
    this.fileSpan = span; this.reopenPaths = reopen;
    if (!file || !proof || !this.online) {
      this.fileNote = !proof ? '当前只能查看路径。联网后请重新打开对话。' : '此链接没有可核验的会话文件。';
      return;
    }
    const ticket = ++this.imageRevision, revision = this.revision;
    const current = (): boolean => this.imageRevision === ticket && this.revision === revision &&
      !!this.referenceAccess(row) && !proof.denied;
    try {
      const reader = this.online.projectReader();
      this.imageReader = reader;
      const result = await reader.currentReference(proof, row, file,
        () => current() ? this.referenceAccess(row) : null);
      if (!current()) { return; }
      if (!result) {
        const reason = reader.referenceIssue;
        this.fileRetry = !reason.includes('UTF-8') && !reason.includes('超出预览大小限制');
        this.fileNote = reason.includes('已更新') || reason.includes('已失效') ?
          '答复已更新，请返回重新打开' : reason || '暂时无法预览文件，请确认文件仍在且可以访问。';
        return;
      }
      const project = result.project;
      if (!result.bytes && !project?.imageData) {
        const stamp = file.version;
        this.documentCurrent = (): boolean => {
          const live = this.referenceAccess(row), linked = row.file(span.reference);
          return !!live && !proof.denied && !!linked && file.sameTarget(linked) && linked.version === stamp &&
            live.sourceVersion === stamp && live.binding === proof.binding && live.writerScope === proof.writerScope &&
            live.draftGateway === proof.draftGateway && live.draftAccount === proof.draftAccount &&
            live.directory === proof.directory && live.sideParent === proof.sideParent &&
            live.parentAccount === proof.parentAccount && live.temporary === proof.temporary;
        };
        if ((result.artifactBytes || result.artifactSize) && !this.readingOnly && !this.auxiliary && !proof.temporary) {
          const grant = await AnswerFile.capture(proof, row, file, result).catch(() => null);
          if (!current()) { return; }
          this.answerFile = grant;
        }
        if (result.previewNote || (!result.text && !project)) {
          this.fileRetry = true;
          this.fileNote = result.previewNote ? result.previewNote + (this.answerFile ? '，可另存到本机' : '') : '空文件';
          return;
        }
        this.document = new DocumentLines(result.text, readingLine(span.reference), file.name, !proof.sideParent ? file.project : '');
        this.fileRetry = this.document.note.startsWith('文件中已没有第 ');
        return;
      }
      const picture = result.bytes ? await PicturePreview.decode(result.bytes, current, result.mime) :
        await PicturePreview.project(project!.imageData, project!.imageSize, project!.imageMime, current);
      if (!current()) { await picture?.release(); return; }
      if (picture) { this.picture = picture; } else { this.fileNote = '图片格式或尺寸不支持预览。'; }
    } catch { if (current()) { this.fileRetry = true; this.fileNote = '文件预览失败，请重新读取。'; } }
    finally {
      if (this.imageRevision === ticket && this.imageName && !this.document && !this.picture && !this.fileNote) {
        this.fileNote = '文件授权已变化，请返回原对话核对。';
      }
    }
  }
  private retryReference(): void {
    const row = this.imageRow, span = this.fileSpan, reopen = this.reopenPaths;
    if (!this.fileRetry || !row || !span || !this.referenceAccess(row) || this.loading || this.paging || this.checking) { return; }
    const changed = this.fileNote === '答复已更新，请返回重新打开';
    this.closePicture();
    if (changed) { this.hint(true, 'control'); return; }
    this.openReference(row, span, reopen);
  }
  private async saveAnswer(): Promise<void> {
    const row = this.imageRow, grant = this.answerFile, reader = this.imageReader, ticket = this.imageRevision;
    if (!row || !grant || !reader || this.savingAnswer || (!this.document && !this.fileNote)) { return; }
    const current = (): boolean => ticket === this.imageRevision && this.imageReader === reader &&
      !this.readingOnly && !this.auxiliary && this.answerFile === grant && grant.matches(this.referenceAccess(row), row);
    const ui = this.getUIContext();
    this.savingAnswer = true;
    try {
      const message = await grant.save(ui.getHostContext() as common.UIAbilityContext, async (download: boolean) => {
        const proof = this.referenceAccess(row), file = row.file(this.filePath);
        if (!proof || !file || !current()) { return null; }
        return reader.previewReference(proof, row, file, false, false, download);
      }, current);
      if (message && ticket === this.imageRevision) { ui.getPromptAction().showToast({ message }); }
    } catch {
      if (ticket === this.imageRevision) { ui.getPromptAction().showToast({ message: '未确认另存完成，请检查所选文件。' }); }
    } finally { if (ticket === this.imageRevision) { this.savingAnswer = false; } }
  }
  private documentActions(): MenuElement[] {
    const row = this.imageRow, document = this.document, ticket = this.imageRevision;
    if (!row || !document) { return []; }
    const current = (): boolean => this.imageRevision === ticket && this.document === document &&
      this.imageRow === row && this.documentCurrent() && !this.savingAnswer;
    const actions: MenuElement[] = [];
    if (document.text) {
      actions.push({ value: '复制完整答复', action: () => {
        if (current()) { this.copyDocument(document.text); }
      } });
      if (this.mayQuote()) {
        const owner = this.quoteGuard();
        actions.push({ value: '引用完整答复', action: () => {
          if (current() && owner() && this.quoteRow(row, document.text)) { this.closePicture(); }
        } });
      }
    }
    const reopen = this.reopenPaths;
    if (reopen) {
      actions.push({ value: '返回答复文件', action: () => {
        if (current()) { this.closePicture(); reopen(); }
      } });
    }
    return actions;
  }
  private async copyDocument(text: string): Promise<void> {
    const prompt = this.getUIContext().getPromptAction();
    try {
      await pasteboard.getSystemPasteboard().setData(pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, text));
      prompt.showToast({ message: '已复制答复' });
    } catch { prompt.showToast({ message: '复制失败，请选择文字重试' }); }
  }
  private async preview(row: ReadingRow, index: number): Promise<void> {
    if (this.imageName || this.checking || this.paging || !this.source.contains(row) || !row.attachmentRefs[index]) { return; }
    if (this.snapshot ? !this.online || !this.proof?.page : !this.transfers || !this.archive) { return; }
    const ref = row.attachmentRefs[index], generation = ++this.imageRevision, revision = this.revision;
    const current = (): boolean => this.imageRevision === generation && this.revision === revision && this.source.contains(row);
    const event: ArchiveObject = { 'sessionId': this.route.session, 'turnId': row.turn,
      'version': ref['version'] || '', 'attachmentKey': ref['attachmentKey'] || '' };
    this.imageName = row.attachments[index]; this.imageRow = row;
    const online = this.snapshot, proof = this.referenceAccess(row);
    try {
      let version = '';
      let data: Uint8Array | null = null;
      if (online) {
        this.imageReader = this.online!.projectReader();
        data = await this.imageReader.previewImage(this.proof!, row, index);
      } else {
        const meta = await this.archive!.serial(() => this.transfers!.attachment(this.account, event)) as ArchiveObject;
        version = meta['version'] as string;
        if (!current()) { return; }
        if (!version) { this.imageFailure = true; return; }
        data = await this.transfers!.previewImage(this.account, event, current, version);
      }
      if (!current()) { return; }
      if (!data) { this.imageFailure = true; return; }
      const picture = await PicturePreview.decode(data, current);
      if (!picture) { if (current()) { this.imageFailure = true; } return; }
      // A state wrapper can differ from the object returned by ImageKit.
      // Transfer ownership explicitly instead of comparing object identities.
      let handedOff = false;
      try {
        const retained = online ? current() : await this.transfers!.previewRetained(this.account, event, version, current);
        if (!current()) { return; }
        if (!retained) { this.imageFailure = true; return; }
        if (online && proof && !this.readingOnly && !this.auxiliary && !proof.temporary) {
          const grant = new HistoryImageGrant(proof, row, index);
          if (grant.matches(this.referenceAccess(row), row)) { this.historyImage = grant; }
        }
        this.picture = picture; handedOff = true;
      } finally {
        if (!handedOff) { await picture.release(); }
      }
    } catch { if (current()) { this.imageFailure = true; } }
  }
  private async saveHistoryImage(): Promise<void> {
    const row = this.imageRow, grant = this.historyImage, reader = this.imageReader, ticket = this.imageRevision;
    if (!row || !grant || !reader || this.savingAnswer || !this.picture || this.marking) { return; }
    const current = (): boolean => ticket === this.imageRevision && this.imageReader === reader &&
      !this.readingOnly && !this.auxiliary && !this.marking && this.historyImage === grant &&
      grant.matches(this.referenceAccess(row), row);
    const ui = this.getUIContext();
    this.savingAnswer = true;
    try {
      const message = await grant.save(ui.getHostContext() as common.UIAbilityContext, async () => {
        const proof = this.referenceAccess(row);
        if (!proof || !current()) { return null; }
        return reader.originalImage(proof, row, grant.index);
      }, current);
      if (message && ticket === this.imageRevision) { ui.getPromptAction().showToast({ message }); }
    } catch {
      if (ticket === this.imageRevision) { ui.getPromptAction().showToast({ message: '未确认另存完成，请检查所选文件。' }); }
    } finally { if (ticket === this.imageRevision) { this.savingAnswer = false; } }
  }
  aboutToDisappear(): void {
    this.gapReader?.cancel(); this.gapReader = null; this.gapBusy = false;
    this.inspection?.close();
    this.clearAgentNotices();
    this.endRecovery();
    this.metrics?.probe?.event(6, this.source.totalCount());
    this.frames?.stop(); this.frames = null; this.source.onPatch = null;
    this.releasePressure(); this.motion.paragraphs.changed = () => {}; this.motion.stop(); this.motion.paragraphs.skip(); this.retainForms([]); this.formBinding = null;
    const position = this.sidePosition;
    if (this.side && position && position.session === this.proof?.verifiedSession &&
        position.account === this.proof?.draftAccount && !this.proof?.denied) {
      if (this.route.mode === 'recent' && !this.finding) { this.remember(); }
      const route = this.route.mode === 'recent' ? this.route : this.parents[0]?.route;
      if (route && route.session === position.session && route.anchorKey) {
        position.anchor = route.anchorKey; position.neighbor = route.neighbor; position.offset = route.offset;
      }
    }
    this.parents = [];
    clearTimeout(this.settleEndTimer); clearTimeout(this.reflowTimer);
    this.queryFocusPending = false; clearTimeout(this.findTimer); this.finding = false;
    this.searchEpoch++; this.searchWindow = null; this.searchPath = []; this.hits = [];
    this.detachedTail = null; this.latestMovement = -1; this.cancelChunk();
    this.recentRecovery.reset(); this.historyRecovery.reset();
    this.anchorRoute = null; this.cancelBodyRecovery(); this.attached = false; this.retryBody = null; this.liveGeneration++; this.unfollow(); this.liveRead?.cancel();
    clearTimeout(this.liveTimer); clearTimeout(this.freshnessTimer); clearTimeout(this.renewalTimer);
    this.closePicture(); this.closeBlock();
    clearTimeout(this.restoreTimer); this.reader?.cancel(); if (!this.initialProof) { this.online?.cancel(); } this.revision++; this.registerBack(() => {});
  }
  private back(): void {
    if (this.savedFilesOpen) { this.savedFilesBack(); return; }
    if (this.turnDiff) { this.turnDiff = false; this.syncQuestion(); return; }
    if (this.questionVersion) { this.deferQuestion(); return; }
    if (this.previewRow) { this.closeBlock(); this.syncQuestion(); return; }
    if (this.queueOpen) { this.queueBack(); return; }
    if (this.imageName) { if (!this.documentBack()) { this.closePicture(); this.syncQuestion(); } return; }
    if (this.finding) { this.endFind(false); return; }
    if (this.inputBack()) { return; }
    if (this.snapshot) {
      if (this.paging || this.checking) {
        this.revision++; this.online?.cancel(); this.paging = false; this.checking = false; return;
      }
      const parent = this.parents.pop();
      if (!parent) {
        if (this.localReturn) { this.load(this.localReturn); } else { this.close(); }
        return;
      }
      const proof = this.proof;
      if (!proof?.page || proof !== parent.proof || !this.online?.ownsReading(proof) || !this.timeline ||
          this.route.session !== proof.verifiedSession || parent.route.session !== proof.verifiedSession) {
        this.rejectReading(!!proof?.identityRejected); return;
      }
      // Going back consumes an already displayed page, never a new version
      // probe. A moving upstream watch stamp must not trap the reader.
      this.route = parent.route; this.previousStep = parent.previous;
      this.canPrepend = this.route.mode === 'recent';
      if (this.canPrepend) {
        this.setReadingTitle(proof.page); this.more = this.timeline.olderCursor(); this.newer = this.timeline.hasNewer();
        this.displayDetail(this.projectRows(this.timeline));
      } else {
        this.title = parent.title; this.headerTitle = ''; this.more = parent.more; this.newer = false;
        this.displayDetail(parent.rows);
      }
      this.first = Math.max(0, this.source.locate(this.route)); this.restore(this.revision);
      if (this.attached && this.canPrepend) { this.hint(true); }
      return;
    }
    this.leaveDraft(() => {
      const previous = this.stack.pop();
      if (!previous) { this.close(); return; }
      this.load(previous);
    });
  }
  private chunkReader: OnlineReader | ArchiveReader | null = null;
  private cancelChunk(): void {
    this.chunkReader?.cancel(); this.chunkReader = null;
  }
  private async fillBody(item: ReadingRow, forward: boolean, retry: boolean = false): Promise<void> {
    const owner = item.original, proof = this.proof, timeline = this.timeline, route = this.route;
    if (!owner || !owner.bodyChunks.length || !timeline || !this.presented || this.streamPaused ||
        (this.snapshot ? !proof?.page || !this.online || this.interrupted || this.readingOnly || owner.savedWindow :
          !this.archive || !owner.savedWindow) ||
        this.chunkReader || this.paging || this.checking || this.finding || this.loading ||
        !this.source.contains(item) || !this.canPrepend || route.mode !== 'recent' || (!retry && item.chunkFailure)) { return; }
    const offset = owner.chunkCursor(item, forward);
    if (offset < 0) { return; }
    const remote = this.snapshot ? this.online!.projectReader() : null;
    const local = remote ? null : new ArchiveReader(this.archive!, this.account);
    const reader = remote || local!, generation = this.liveGeneration;
    this.chunkReader = reader;
    const current = (): boolean => this.chunkReader === reader && this.liveGeneration === generation &&
      this.proof === proof && this.route === route && this.timeline === timeline &&
      this.presented && (!remote || (!this.interrupted && !this.readingOnly)) && this.source.contains(item) && item.original === owner &&
      owner.chunkCursor(item, forward) === offset;
    const failed = (): void => {
      if (current()) { item.chunkFailure = forward ? 1 : -1; this.source.refreshItem(item); }
    };
    try {
      const request = route.detail(owner).advance(String(offset));
      request.wideChunk = owner.chunkWidth === 65536;
      const result = remote ? await remote.read(request, this.detachedTail || proof) : null;
      const page = local ? await local.savedChunk(request) : result?.page;
      if (!current()) { return; }
      if (result?.denied) { this.accepted(result, this.revision); return; }
      if (result?.cursorChanged && this.attached) { this.hint(true); return; }
      if (!page || page.session !== route.session || page.cursor !== request.cursor || page.rows.length !== 1 ||
          !owner.acceptChunk(page.rows[0], offset, forward)) { failed(); return; }
      this.remember();
      if (item.chunkFailure) { item.chunkFailure = 0; this.source.refreshItem(item); }
      const rows = this.projectRows(timeline, proof, true);
      this.source.update(rows);
      const index = this.source.locate(route);
      if (index >= 0 && index !== this.first && this.source.getData(index).key === route.anchorKey) {
        this.first = index;
        this.scroll.scrollToIndex(index, false, ScrollAlign.START, { extraOffset: LengthMetrics.vp(route.offset) });
      } else if (this.following()) { this.followBottom(); }
    } catch { failed(); }
    finally { if (reader === this.chunkReader) { this.chunkReader = null; } }
  }
  private open(item: ReadingRow): void {
    if (this.finding) { this.endFind(true); if (this.finding) { return; } }
    if (this.initialPage || this.loading || this.paging || this.checking || !this.source.contains(item)) { return; }
    if (item.original?.bodyChunks.length) {
      if (item.chunkFailure) { this.fillBody(item, item.chunkFailure > 0, true); }
      return;
    }
    if (this.snapshot) {
      if (item.truncated && this.liveRead && this.canPrepend && !this.historyOpen &&
          ['assistant', 'user', 'error'].includes(item.role)) {
        if (this.liveBusy) {
          if (!this.readingBody) { this.retryBody = item.original || item; }
        } else { this.refreshRecent('repair'); }
        return;
      }
      this.detailPage(this.route.detail(item), 'open');
      return;
    }
    if (this.copyStamp && item.truncated && !item.bodyChunks.length &&
        ['assistant', 'user', 'error'].includes(item.role)) {
      this.explainPartial(item); return;
    }
    this.leaveDraft(() => {
      if (!this.source.contains(item)) { return; }
      this.remember(); this.stack.push(this.route);
      if (item.role === 'session') { this.load(new ReadingRoute('recent', item.key)); }
      else { this.load(this.route.detail(item)); }
    });
  }
  private filter(): void {
    const term = this.search.trim().toLowerCase();
    const items = this.sessions.filter((item: ReadingRow) => !term || item.text.toLowerCase().includes(term));
    this.source.load(items); this.empty = !items.length;
  }
  private accepted(result: ReaderSnapshot | null, revision: number): boolean {
    if (!result || revision !== this.revision) { return false; }
    if (result.denied) {
      this.endRecovery();
      this.source.load([]); this.timeline = null; this.title = ''; this.headerTitle = ''; this.detail = '';
      this.proof = null; this.detachedTail = null; this.parents = []; this.snapshot = false;
      if (result.identityRejected) { this.reject(); return false; }
      this.unavailable();
      return false;
    }
    if (!result.page) {
      if (result.cursorChanged && this.attached && this.canPrepend) { this.hint(true); return false; }
      this.getUIContext().getPromptAction().showToast({ message: result.message }); return false;
    }
    return true;
  }
  private async detailPage(route: ReadingRoute, action: string): Promise<void> {
    if (this.interrupted || (this.attached && this.readingOnly) || this.paging || this.checking || !this.online || !this.proof) { return; }
    const revision = this.revision, movement = this.movement, generation = this.liveGeneration, proof = this.proof;
    this.checking = true;
    try {
      const result = await this.online.read(route, proof);
      if (generation !== this.liveGeneration || this.proof !== proof || !this.accepted(result, revision) || movement !== this.movement) { return; }
      if (!this.online.ownsReading(proof)) { this.rejectReading(proof.identityRejected); return; }
      if (action === 'open') { this.rememberParent(proof); }
      const page = result!.page!;
      this.activity = ''; clearTimeout(this.freshnessTimer); clearTimeout(this.renewalTimer);
      this.route = route; this.title = page.title; this.headerTitle = ''; this.canPrepend = false; this.newer = false;
      this.more = page.next; this.previousStep = result!.previous;
      this.first = 0; this.displayDetail(page.rows); this.restore(revision);
    } catch {
      if (revision === this.revision) { this.getUIContext().getPromptAction().showToast({ message: '读取失败，请重试' }); }
    } finally { if (revision === this.revision) { this.checking = false; } }
  }
  private continueDetail(cursor: string): void {
    const current = this.route;
    const next = current.advance(cursor);
    if (this.snapshot) {
      this.detailPage(next, current.mode === 'body' ? 'open' : 'replace'); return;
    }
    this.remember(); this.stack.push(current); this.load(next);
  }
  private canFillGap(): boolean {
    const previous = this.proof, tail = this.detachedTail;
    return !!this.online && this.snapshot && this.attached && this.presented && !this.initialPage && !this.side &&
      !this.auxiliary && this.canPrepend && !this.finding && !this.interrupted && !this.readingOnly && !this.streamPaused &&
      !this.streamFocused && this.route.mode === 'recent' && !!previous?.page && !previous.denied && !!tail?.page &&
      !tail.denied && !tail.sideParent && !previous.sideParent && !tail.temporary && !previous.temporary &&
      !!tail.binding && tail.binding === previous.binding && tail.verifiedSession === previous.verifiedSession &&
      tail.verifiedSession === this.route.session && tail.page.session === this.route.session &&
      !!tail.writerScope && tail.writerScope === previous.writerScope && tail.directory === previous.directory &&
      !!tail.draftAccount && tail.draftAccount === previous.draftAccount && !!tail.draftGateway &&
      tail.draftGateway === previous.draftGateway && /^[a-f0-9]{24}$/.test(tail.sourceVersion) &&
      !!this.timeline?.disjoint(tail.page);
  }
  private async fillGap(): Promise<void> {
    const tail = this.detachedTail, held = this.timeline, proof = this.proof, online = this.online;
    if (!tail?.page || !held || !online || this.gapBusy || this.loading || this.paging || this.checking ||
        this.liveBusy || this.scrolling || this.responding || this.stopping || !this.canFillGap()) { return; }
    const first = this.first, anchor = this.source.getData(first);
    const origin = anchor?.original || anchor;
    if (!origin?.key || !origin.version || !anchor) { return; }
    const revision = this.revision, movement = this.movement, generation = this.liveGeneration, original = this.route;
    const reader = online.projectReader();
    this.gapReader = reader; this.gapBusy = true;
    const current = (): boolean => this.gapReader === reader && this.online === online && this.revision === revision &&
      this.movement === movement && this.liveGeneration === generation && this.timeline === held &&
      this.detachedTail === tail && this.proof === proof && this.route === original && !this.liveBusy &&
      !this.paging && !this.checking && !this.loading && !this.scrolling && first === this.first &&
      this.source.getData(first) === anchor && this.canFillGap();
    try {
      // Only the detached snapshot and its own contiguous older pages enter
      // this candidate. Never join the old and new sets by guessed row order.
      const route = new ReadingRoute('recent', original.session);
      const candidate = new ReadingWindow(tail.page, route);
      for (let i = 0; i < 2 && candidate.olderCursor(); i++) {
        const request = new ReadingRoute('recent', route.session, '', '', candidate.olderCursor());
        request.bridgeGap = true;
        const checked = await reader.read(request, tail);
        if (!current()) { return; }
        if (checked?.denied) { this.rejectReading(checked.identityRejected); return; }
        if (!checked?.page || checked.page.gaps || checked.binding !== tail.binding ||
            checked.draftGateway !== tail.draftGateway || checked.sourceVersion !== tail.sourceVersion) { break; }
        candidate.extend(checked.page, true);
        if (!candidate.coversFrom(held, origin.key, origin.version)) { continue; }
        const items = this.projectRows(candidate, tail);
        const at = items.findIndex((row: ReadingRow) => row.key === anchor.key && row.version === anchor.version &&
          row.role === anchor.role && row.turn === anchor.turn);
        const offset = -this.scroll.getItemRect(first).y;
        if (at < 0 || !Number.isFinite(offset) || !current()) { break; }
        route.remember(items, at, offset);
        candidate.bookmark(route, origin.key);
        this.historyOpen = true; this.endRoute = null; this.anchorRoute = null;
        this.route = route; this.timeline = candidate; this.proof = tail; this.detachedTail = null;
        this.more = candidate.olderCursor(); this.newer = false; this.notice = ''; this.pageIssue = '';
        this.source.update(items); this.restore(revision); return;
      }
      if (current() && !tail.questionCount) { this.notice = '当前范围无法补齐，请查看最近页'; }
    } catch {
      if (current() && !tail.questionCount) { this.notice = '暂未补齐，请重试或查看最近页'; }
    } finally {
      reader.cancel();
      if (this.gapReader === reader) { this.gapReader = null; this.gapBusy = false; }
    }
  }
  private async extend(older: boolean, retry: boolean = false): Promise<void> {
    const timeline = this.timeline, revision = this.revision, movement = this.movement;
    if (!timeline || this.checking || this.paging || this.loading || (older ? !timeline.olderCursor() : !timeline.hasNewer())) { return; }
    if (!retry) { this.historyRecovery.reset(); this.pageIssue = ''; }
    this.paging = true;
    try {
      const cursor = older ? timeline.olderCursor() : timeline.newerCursor();
      const request = new ReadingRoute('recent', this.route.session, '', '', cursor);
      let page: ReadingPage | null = null;
      if (this.snapshot) {
        if (this.interrupted || (this.attached && !this.permitsPageRead())) { return; }
        const generation = this.liveGeneration, proof = this.proof, route = this.route;
        const owner = (): boolean => generation === this.liveGeneration && revision === this.revision &&
          this.timeline === timeline && this.route === route && this.proof === proof &&
          !this.interrupted && (!this.attached || this.permitsPageRead()) &&
          cursor === (older ? timeline.olderCursor() : timeline.newerCursor());
        const response = await this.online!.read(request, proof);
        if (!owner()) { return; }
        if (response && !response.denied && !response.page) {
          if (response.cursorChanged && this.auxiliary) { this.pageIssue = '分页已变化，请刷新只读窗口'; return; }
          if (response.cursorChanged && this.attached) { this.pageIssue = '分页已变化'; this.hint(true); return; }
          // Do not let a previous finger position or page own a later read.
          // Retain the anchor and all other live actions during this retry.
          if (response.retryRecent && this.historyRecovery.schedule(
            () => owner() && this.presented && movement === this.movement && !this.finding && !this.scrolling,
            () => { this.extend(older, true); }, response.retryBusy)) { return; }
        }
        this.historyRecovery.reset();
        if (!response?.denied && !response?.page && older) { this.pageIssue = '较早的消息暂时无法加载'; return; }
        if (!this.accepted(response, revision)) { return; }
        page = response!.page;
      } else { page = await this.reader!.read(request); }
      if (revision !== this.revision || movement !== this.movement || timeline !== this.timeline || this.finding) { return; }
      if (!page) { throw new Error('page'); }
      this.remember();
      timeline.extend(page, older); this.pageIssue = '';
      if (this.attached) { this.endRoute = null; this.historyOpen = true; this.activity = ''; clearTimeout(this.freshnessTimer); clearTimeout(this.renewalTimer); }
      const items = this.projectRows(timeline);
      this.empty = !items.length;
      this.source.update(items); this.more = timeline.olderCursor(); this.newer = timeline.hasNewer();
      if (!items.some((item: ReadingRow) => item.key === this.route.anchorKey)) {
        this.route.remember(items, older ? 0 : items.length - 1, 0);
      }
      this.restore(revision);
    } catch {
      if (revision === this.revision) {
        if (timeline !== this.timeline || this.finding) { return; }
        // An incomplete local page can be retried only by its original
        // offline owner. Revoked accounts still lose the mounted transcript.
        if (!this.snapshot && this.archive) {
          const archive = this.archive, owner = this.account;
          const current = await archive.serial(() => archive.current(owner, false)).catch(() => null) as ArchiveAccount | null;
          if (timeline !== this.timeline || revision !== this.revision || owner !== this.account || this.archive !== archive) { return; }
          if (!current || current.revision !== owner.revision || current.status !== owner.status) {
            this.failed = true; this.more = ''; this.newer = false; this.timeline = null;
            this.title = '本机记录'; this.headerTitle = ''; this.detail = ''; this.source.load([]); return;
          }
        }
        if (movement !== this.movement) { return; }
        if (older) { this.pageIssue = '较早的消息暂时无法加载'; }
        else { this.getUIContext().getPromptAction().showToast({ message: '较新的消息暂时无法加载，请重试' }); }
      }
    } finally { if (revision === this.revision) { this.paging = false; } }
  }
  private async explainPartial(item: ReadingRow): Promise<void> {
    const revision = this.revision;
    const online = !!this.online?.releaseScope() && this.account.status === 'valid';
    const result = await this.getUIContext().getPromptAction().showDialog({
      title: '离线正文已截断', message: '仅保存已加载内容，部分正文已截断。',
      buttons: online ? [{ text: '返回', color: $r('app.color.subtle') }, { text: '核对在线最近页', color: $r('app.color.accent') }] :
        [{ text: '返回', color: $r('app.color.accent') }]
    }).catch(() => null);
    if (online && result?.index === 1 && this.localAllowed() && this.revision === revision && this.source.contains(item)) {
      this.checkOnline();
    }
  }
  private async showSavedFiles(): Promise<void> {
    const revision = this.revision;
    if (!this.copyStamp || !this.localAllowed() || this.checking || this.paging || this.snapshot ||
        this.draft && !await this.flushDraft()) { return; }
    if (this.localAllowed() && revision === this.revision && !this.snapshot) {
      this.remember(); this.savedFilesBack = () => { this.savedFilesOpen = false; }; this.savedFilesOpen = true;
    }
  }
  private async removeCopy(): Promise<void> {
    const archive = this.archive, route = this.route, revision = this.revision, stamp = this.copyStamp;
    const current = (): boolean => this.localAllowed() && this.route === route && this.revision === revision &&
      this.copyStamp === stamp && !this.snapshot && !this.initialProof && !this.initialPage && !this.catalog;
    if (!archive || !current() || this.checking || this.paging || !stamp || route.mode !== 'recent') { return; }
    this.checking = true;
    try {
      if (this.draft && !await this.flushDraft() || !current()) { return; }
      const cleanup = new OfflineCleanup(archive, this.account, current);
      const plan = await cleanup.prepare('one', 0, Number.MAX_SAFE_INTEGER, route.session, stamp);
      if (!current()) { return; }
      const answer = await this.getUIContext().getPromptAction().showDialog({
        title: '删除本机副本？', message: '仅删除当前对话的本机副本和对应的离线附件。电脑上的对话、草稿和待核对内容都会保留。',
        buttons: [{ text: '取消', color: $r('app.color.accent') }, { text: '删除', color: $r('app.color.danger') }]
      }).catch(() => null);
      if (answer?.index !== 1 || !current() || this.draft && !await this.flushDraft()) { return; }
      await cleanup.apply(plan);
      if (current()) { this.stack = []; this.load(new ReadingRoute('list', '')); }
    } catch {
      if (current()) { this.getUIContext().getPromptAction().showToast({ message: '本机副本已变化或正在使用，未删除' }); }
    } finally { if (revision === this.revision) { this.checking = false; } }
  }
  private async checkOnline(): Promise<void> {
    if (!this.online || !this.timeline || this.checking || this.paging || this.snapshot) { return; }
    const revision = this.revision, movement = this.movement;
    this.checking = true;
    this.attempt = this.metrics?.begin('在线核对') || '';
    this.metrics?.mark('读取在线页', this.attempt);
    try {
      const archive = this.archive, reader = this.online, route = this.route;
      if (!archive || !this.localAllowed() || this.draft && !await this.flushDraft()) { return; }
      const savedOwner = await archive.serial(() => archive.copyOwner(this.account, route.session)) as string;
      if (revision !== this.revision || !this.localAllowed() || route !== this.route) { return; }
      const result = await reader.recent(route.session);
      if (revision !== this.revision || !this.localAllowed() || route !== this.route || this.online !== reader) { return; }
      if (result?.identityRejected) { this.reject(); return; }
      if (!result?.page || result.denied || result.page.session !== route.session || result.verifiedSession !== route.session ||
          savedOwner && savedOwner !== await reader.offlineOwner(result) ||
          savedOwner !== await archive.serial(() => archive.copyOwner(this.account, route.session))) {
        throw new Error('请重新核对原会话');
      }
      if (revision !== this.revision || !this.localAllowed() || route !== this.route || this.online !== reader) { return; }
      if (movement !== this.movement) {
        this.getUIContext().getPromptAction().showToast({ message: '已保留当前阅读位置，请再次核对' }); return;
      }
      this.remember();
      const page = result.page, onlineRoute = new ReadingRoute('recent', page.session);
      const timeline = new ReadingWindow(page, onlineRoute), items = this.projectRows(timeline, result);
      if (!items.some((row: ReadingRow) => row.key === this.route.anchorKey)) {
        this.getUIContext().getPromptAction().showToast({ message: '当前消息不在在线最近页，已保留本机位置' }); return;
      }
      this.metrics?.mark('在线页已核对', this.attempt);
      onlineRoute.remember(items, items.findIndex((row: ReadingRow) => row.key === this.route.anchorKey), this.route.offset);
      this.localReturn = this.route; this.route = onlineRoute; this.proof = result; this.timeline = timeline;
      this.draft = null; this.quoteDraft = () => false;
      this.snapshot = true; this.setReadingTitle(page); this.more = page.next; this.newer = false;
      this.detail = '在线只读快照 · ' + new Date(page.synced).toLocaleString() + (page.gaps ? ' · 仅最近页' : '');
      this.empty = false;
      this.source.load(items); this.restore(revision);
    } catch {
      if (revision === this.revision) { this.getUIContext().getPromptAction().showToast({ message: '无法核对，请稍后重试' }); }
    } finally { if (revision === this.revision) { this.checking = false; } }
  }
  private async load(route: ReadingRoute): Promise<void> {
    this.savedFilesOpen = false;
    this.copyStamp = 0;
    this.draft = null; this.draftFailure = false; this.flushDraft = async () => true; this.saveDraft = async () => true; this.quoteDraft = () => false;
    const revision = ++this.revision;
    this.online?.cancel(); this.snapshot = false; this.checking = false;
    this.previousStep = ''; this.proof = null; this.localReturn = null; this.parents = [];
    clearTimeout(this.restoreTimer); this.first = 0; this.awayFromEnd = false;
    this.timeline = null; this.newer = false; this.paging = false; this.pageIssue = ''; this.canPrepend = route.mode === 'recent';
    this.loading = true; this.failed = false; this.more = ''; this.detail = ''; this.empty = false;
    this.source.load([]); this.sessions = []; this.route = route; this.catalog = route.mode === 'list';
    this.title = '本机记录'; this.headerTitle = '';
    this.attempt = route.mode === 'recent' ? this.metrics?.begin('本机阅读') || '' : '';
    this.metrics?.mark('读取本机页', this.attempt);
    try {
      const page: ReadingPage | null = await this.reader!.read(route);
      if (!page || revision !== this.revision) { return; }
      this.metrics?.mark('本机页就绪', this.attempt);
      this.setReadingTitle(page);
      this.detail = page.synced ? '本机记录 · ' + new Date(page.synced).toLocaleString() + (page.gaps ? ' · 部分已保存' : '') : '';
      this.more = page.next;
      if (this.catalog) { this.sessions = page.rows; this.filter(); }
      else if (route.mode === 'recent') {
        const archive = this.archive;
        const owner = archive && await archive.serial(() => archive.copyOwner(this.account, route.session));
        if (revision !== this.revision) { return; }
        if (owner && page.rows.length) {
          this.copyStamp = page.synced;
          this.detail = '本机副本 · 只读' + (page.gaps ? ' · 部分已保存' : '');
        }
        this.timeline = new ReadingWindow(page, route); this.newer = this.timeline.hasNewer();
        const items = this.projectRows(this.timeline);
        this.source.load(items); this.empty = !items.length;
      }
      else { this.displayDetail(page.rows); }
      this.loading = false;
      if (!this.empty) { this.restore(revision); }
      this.openDraft(route, revision);
    } catch {
      if (revision === this.revision) { this.loading = false; this.failed = true; this.source.load([]); }
    }
  }
  build() {
    Stack() {
      Column({ space: PageMetrics.small }) {
        Scroll() {
          Row({ space: PageMetrics.small }) {
            if (this.finding) {
              Search({ value: this.phrase, placeholder: this.searchScope() }).id(this.side ? 'side-query' : 'reading-query')
                .layoutWeight(1).constraintSize({ minHeight: PageMetrics.touch }).maxLength(200)
                .backgroundColor($r('app.color.panel')).fontColor($r('app.color.ink'))
                .accessibilityText(this.searchScope())
                .onVisibleAreaChange([0.0], (visible: boolean, ratio: number) => this.focusQuery(visible, ratio))
                .onChange((text: string) => this.queryChanged(text)).onSubmit((text: string) => this.find(text))
              ActionButton({ label: '取消', quiet: true, action: () => this.endFind(false) })
            } else {
              if (this.mainToolbar()) {
                ReadingAction({ label: '对话列表', icon: $r('sys.symbol.list_bullet'), menuLines: true, available: this.toolbarReady(),
                  action: () => this.openSessions() }).id('reading-sessions')
              } else if (!this.initialPage && (!this.initialProof || !this.canPrepend || this.side)) {
                ActionButton({ label: this.side && this.canPrepend ? '侧聊列表' : '返回',
                  focusKey: this.side ? 'side-sessions' : 'reading-back', quiet: true, action: () => {
                    if (this.side && this.canPrepend) { this.openSessions(); }
                    else { this.back(); }
                  } })
              }
              if (this.initialPage || (this.initialProof && this.canPrepend && this.side)) {
                Column() { this.readerTitle() }.layoutWeight(1).constraintSize({ minHeight: PageMetrics.touch })
              } else if (this.initialProof && this.canPrepend && !this.side && !this.auxiliary) {
                Button({ type: ButtonType.Normal }) {
                  Column() { this.readerTitle() }.width('100%')
                }.id('reading-title').layoutWeight(1).constraintSize({ minHeight: PageMetrics.touch })
                  .padding(0).backgroundColor(Color.Transparent).enabled(this.toolbarReady())
                  .accessibilityText('会话详情与工作区，' + (this.headerTitle || this.title) +
                    (this.subtitle() ? '，' + this.subtitle() : '')).onClick(() => this.openProject())
              } else {
                Text(this.headerTitle || this.title).fontSize(this.side ? TypeScale.body : TypeScale.section).fontWeight(TypeScale.bodyWeight)
                  .layoutWeight(1).fontColor($r('app.color.ink')).wordBreak(WordBreak.BREAK_WORD)
              }
              if (this.mainToolbar()) {
                this.searchAction()
              } else if (this.auxiliary && this.canPrepend && !this.failed && !this.loading) {
                ReadingAction({ label: '搜索窗口内容', icon: $r('sys.symbol.magnifyingglass'),
                  available: this.permitsPageRead() && !this.empty && !this.paging && !this.checking,
                  action: () => this.beginFind() })
                ReadingAction({ label: '刷新只读窗口', icon: $r('sys.symbol.arrow_clockwise'), spinning: this.checking,
                  available: this.permitsPageRead() && !this.paging && !this.checking, action: () => { this.refreshWindow(); } })
              } else if (this.canPrepend && !this.failed && !this.loading) {
                Row({ space: PageMetrics.small }) {
                  this.readingActions()
                  if (!this.empty) { this.searchAction() }
                }.visibility(this.readingOnly ? Visibility.Hidden : Visibility.Visible).enabled(!this.readingOnly)
              }
            }
          }.width('100%').constraintSize({ minHeight: PageMetrics.touch })
            .padding({ left: this.mainToolbar() ? 4 : 0, right: this.mainToolbar() ? 4 : 0 })
        }.width('100%').constraintSize({
          minHeight: this.finding ? PageMetrics.touch : 0, maxHeight: this.finding ? '32%' : '24%'
        })
        Scroll() {
          Column({ space: PageMetrics.pair }) {
            if (this.side && this.initialProof && this.canPrepend && !this.finding && !this.historyOpen) {
              SideHeader({ temporary: this.initialProof.temporary, managed: this.sideManaged && this.sideReady,
                navigate: this.sideNavigate })
                .enabled(!this.readingOnly && this.presented && !this.interrupted && !this.paging && !this.checking &&
                  !this.stopping && !this.responding && !this.queueOpen && !this.questionVersion)
            }
            if (this.finding) {
              Flex({ wrap: FlexWrap.Wrap, alignItems: ItemAlign.Center, space: { main: LengthMetrics.vp(PageMetrics.small) } }) {
                ActionButton({ label: '上一条', quiet: true, available: this.matches > 0 && !this.searchBusy &&
                  this.searchIssue !== 'changed', action: () => this.locateHit(-1) })
                Text(this.matchPosition + ' / ' + this.matches).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine)
                  .fontColor($r('app.color.subtle')).fontFeature('"tnum" on').flexGrow(1).textAlign(TextAlign.Center)
                  .accessibilityText('第' + this.matchPosition + '条，共' + this.matches + '条')
                ActionButton({ label: '下一条', quiet: true, available: this.matches > 0 && !this.searchBusy &&
                  this.searchIssue !== 'changed', action: () => this.locateHit(1) })
                ActionButton({ label: '清空', quiet: true, available: !!this.phrase, action: () => this.queryChanged('') })
              }.width('100%')
              if (this.searchNote || (!this.matches && !this.waitingForQuery && !this.searchBusy)) {
                Text(this.searchNote || (this.phrase.trim() ? '未找到匹配消息' : '输入关键词查找'))
                  .fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.subtle')).width('100%')
              }
              Flex({ wrap: FlexWrap.Wrap, alignItems: ItemAlign.Center, space: { main: LengthMetrics.vp(PageMetrics.small) } }) {
                if (this.searchIssue === 'changed') {
                  ActionButton({ label: this.searchBusy ? '正在核对…' : '重新搜索', quiet: true,
                    available: !this.searchBusy && !this.interrupted && this.permitsPageRead(), action: () => this.repeatFind() })
                } else if (this.searchCursor || this.searchIssue === 'retry') {
                  ActionButton({ label: this.searchBusy ? '正在查找…' : this.searchIssue === 'retry' ? '重试' :
                    this.searchIssue === 'origin' ? '继续查找' : '加载更早的消息并搜索', quiet: true, secondary: true,
                    available: !this.searchBusy && !this.waitingForQuery && !this.interrupted && this.permitsPageRead() &&
                      (!!this.phrase.trim() || this.searchIssue === 'origin'),
                    action: () => this.searchOlder(this.searchIssue === 'retry' ? this.retryHit : -1, this.searchIssue === 'origin') })
                }
                ActionButton({ label: this.searchIssue === 'origin' ? '返回' : '返回查找前的位置', quiet: true,
                  action: () => this.endFind(false) })
                if (this.matches && this.activeResult) {
                  ActionButton({ label: '定位', quiet: true, secondary: true, available: !this.searchBusy,
                    action: () => this.endFind(true) })
                }
              }.width('100%')
            }
            if (this.detail && !this.finding && !this.initialProof && !this.initialPage && !this.notice) { Text(this.detail).fontSize(TypeScale.note).fontColor($r('app.color.subtle')).width('100%') }
            if (this.stopNotice && this.canPrepend && !this.finding) {
              Row({ space: PageMetrics.pair }) {
                Text(this.stopNotice).layoutWeight(1).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.subtle'))
                if (this.stopNotice.includes('核对') && !this.interrupted && !this.readingOnly) {
                  ActionButton({ label: '核对任务', quiet: true, secondary: true, action: () => this.recheckControl(false) })
                }
              }.width('100%')
            }
            if (this.catalog && !this.failed && !this.loading) {
              Search({ value: this.search, placeholder: '搜索本机对话' }).constraintSize({ minHeight: 48 })
                .onChange((value: string) => { clearTimeout(this.restoreTimer); this.search = value; this.filter(); })
            }
            if (this.initialProof && this.canPrepend && !this.finding && (this.notice || this.historyOpen || this.refreshing)) {
              Flex({ wrap: FlexWrap.Wrap, alignItems: ItemAlign.Center, justifyContent: FlexAlign.SpaceBetween,
                space: { main: LengthMetrics.vp(PageMetrics.pair) } }) {
                if (this.notice) {
                  Text(this.notice).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.subtle'))
                    .wordBreak(WordBreak.BREAK_WORD).constraintSize({ maxWidth: '100%' })
                }
                if (this.canFillGap()) {
                  ActionButton({ label: this.gapBusy ? '读取中…' : '补齐中间的消息', secondary: true, quiet: true, compact: true,
                    available: !this.gapBusy && !this.paging && !this.checking && !this.refreshing,
                    action: () => { this.fillGap(); } })
                }
                ActionButton({ label: this.refreshing ? '正在核对' : '查看最近页', secondary: true, quiet: true,
                  available: !this.paging && !this.checking && !this.refreshing && !this.gapBusy, action: () => { this.refreshRecent('latest'); } })
              }.width('100%')
            }
            if ((!this.draft || this.draft.copyOnly()) && !this.finding && !this.initialProof && !this.initialPage &&
              this.online && this.canPrepend && !this.empty && !this.failed && !this.loading) {
              ActionButton({ label: this.checking ? '正在核对' : (this.snapshot ? '返回本机记录' : '核对在线最近页'),
                available: !this.paging && !this.checking, secondary: true, action: () => {
                  if (this.snapshot && this.localReturn) { this.load(this.localReturn); } else { this.checkOnline(); }
                } })
            }
            if (this.presented && this.snapshot && !this.canPrepend && this.checking) { LoadingProgress().width(28).height(28) }
            if (this.previousStep) {
              ActionButton({ label: '更早的执行详情', secondary: true, available: !this.checking,
                action: () => this.continueDetail(this.previousStep) })
            }
            if (this.atStart && this.more && this.canPrepend && (this.auxiliary ? this.permitsPageRead() : this.toolbarReady()) && !this.finding) {
              if (this.pageIssue) {
                Text(this.pageIssue).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.subtle'))
              }
              ActionButton({ label: this.pageIssue ? '重试' : this.auxiliary ? '读取更早消息' : '加载更早消息', secondary: true, quiet: true,
                available: !this.paging && !this.checking, action: () => { this.extend(true); } })
            }
            if (this.presented && this.paging) {
              LoadingProgress().width(20).height(20).color($r('app.color.accent')).accessibilityText('正在读取消息')
            }
          }.width('100%')
        }.width('100%').constraintSize({ maxHeight: '30%' })
          .padding({ left: this.mainToolbar() ? this.gutter : 0, right: this.mainToolbar() ? this.gutter : 0 })
        if (!this.mainToolbar()) { Divider().color($r('app.color.separator')).strokeWidth(0.5) }
        // A List overlay owns the entire hit region, including transparent space.
        Stack({ alignContent: Alignment.BottomEnd }) {
          List({ scroller: this.scroll, initialIndex: this.firstLayoutIndex }) {
            if (this.loading) { ListItem() { SurfaceMessage({ loading: this.presented, message: '正在读取消息' }) } }
            if (this.failed) {
              ListItem() {
                Column({ space: 16 }) {
                  SurfaceMessage({ error: true, message: '本机记录已变化或未完整保存，请返回重新选择或联网查看。' })
                  ActionButton({ label: '重试', secondary: true, action: () => { this.load(this.route); } })
                }
              }
            }
            if (this.empty && this.initialProof) {
              ListItem() {
                SurfaceMessage({ message: this.side ? '这条侧聊还没有消息。' : '这条对话还没有消息。' })
              }
            } else if (this.empty) {
              ListItem() { SurfaceMessage({ message: this.catalog ? '没有匹配的对话' : '暂无已保存的正文' }) }
            }
            LazyForEach(this.source, (item: ReadingRow) => {
              ListItem() {
                MessageArrival({ take: () => this.following() && this.presented && this.source.takeArrival(item) }) {
                  Row() {
                    if (item.role === 'turnSummary') {
                      if (item.timingOnly) {
                        Text(item.text).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.subtle'))
                          .padding({ top: PageMetrics.group, bottom: PageMetrics.small })
                      } else if (this.initialPage) {
                        Text(item.text).fontSize(TypeScale.body).lineHeight(TypeScale.bodyLine).fontColor($r('app.color.subtle'))
                          .constraintSize({ minHeight: PageMetrics.touch }).margin({ top: PageMetrics.pair })
                      } else {
                        TurnDisclosure({ item: item, toggle: () => {
                          this.getUIContext().animateTo(Motion.timing(Motion.reveal),
                            () => this.toggleTurn(item));
                        } })
                      }
                    } else if (item.role === 'event' && item.changes.length) {
                      Column() {
                        ReadingFileSummary({ item: item, canOpen: this.canOpenSummary(item, this.turnRevision),
                          open: () => { if (this.canOpenSummary(item, this.turnRevision) && this.source.contains(item)) { this.turnDiff = true; } } })
                        ForEach(this.answerBelowChange(item, this.turnRevision), (answer: ReadingRow) => {
                          this.message(answer, item)
                        }, (answer: ReadingRow) => String(answer.renderId))
                      }.width('100%').alignItems(HorizontalAlign.Start)
                    } else if (item.role === 'process' && !this.initialPage && this.route.mode === 'recent') {
                      this.processPart(item, item)
                    } else {
                      if (item.response && item.role === 'user') {
                        Row() { this.message(item) }.width('100%').justifyContent(FlexAlign.End)
                          .padding({ top: PageMetrics.pair, bottom: PageMetrics.group })
                      } else if (item.role === 'user' && !item.response) {
                        Column({ space: PageMetrics.small }) {
                          if (item.messageTime) {
                            Text(item.messageTime).fontSize(TypeScale.caption).lineHeight(TypeScale.captionLine).fontColor($r('app.color.subtle')).fontFeature('"tnum" on')
                              .width('100%').textAlign(TextAlign.Center).margin({ bottom: PageMetrics.pair })
                          }
                          if (item.kind === 'functionCallOutput') {
                            Text('由 ChatGPT 发来').fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.subtle'))
                              .padding({ right: PageMetrics.small })
                          }
                          this.message(item)
                        }.width('100%').alignItems(HorizontalAlign.End).padding({ top: PageMetrics.inset, bottom: PageMetrics.control })
                      } else { this.message(item) }
                    }
                  }.width('100%').justifyContent(item.role === 'user' && !item.response ? FlexAlign.End : FlexAlign.Start)
                    .onSizeChange((previous, current) => this.rowResized(this.source.processOwner(item), Number(previous.height), Number(current.height)))
                    .onVisibleAreaChange([0.0], (visible: boolean, ratio: number) => {
                      if (visible && ratio > 0 && !this.loading && !this.checking && this.route.mode === 'recent' &&
                        ['user', 'assistant'].includes(item.role) && this.source.contains(item)) {
                        if (item.original?.bodyChunks.length && (item.chunkFirst || item.chunkLast)) {
                          this.fillBody(item, item.chunkLast && (!item.chunkFirst || this.towardEnd));
                        }
                        if (!item.text.trim()) { return; }
                        this.metrics?.probe?.event(13, item.renderId, Number(!!this.initialPage), this.first);
                        if (this.initialPage) { this.metrics?.mark('候选正文可见'); }
                        else { this.metrics?.mark('可见正文', this.attempt); }
                      }
                    })
                }
              }
            }, (item: ReadingRow) => JSON.stringify([this.route.session, this.snapshot, this.route.mode, this.route.mode === 'body' ? this.route.cursor : '', item.key, item.renderId]))
            if (!this.pendingReview && this.canPrepend && !this.historyOpen && !this.finding && (this.composeReady || this.sideReady)) {
              ForEach(this.approvals.filter((entry: Approval) => !entry.questions.length), (card: Approval) => {
                ListItem() {
                  ApprovalPanel({ card: card, loadBase: owner => this.sketchBase(owner), targetTitle: this.headerTitle, planVisible: this.showsPlan(card), bodySize: this.bodySize, codeSize: this.codeSize, leading: this.leading, locked: this.readingOnly || this.interrupted || !!this.responding || this.stopping,
                      submit: (item: Approval, reply: ArchiveObject) => { this.confirmReply(item, reply); } })
                      .padding({ top: PageMetrics.control, bottom: PageMetrics.control })
                }
              }, (card: Approval) => card.version)
              if (this.responseNotice) {
                ListItem() {
                  Row({ space: PageMetrics.pair }) {
                    Text(this.responseNotice).copyOption(CopyOptions.LocalDevice).fontSize(TypeScale.note)
                      .lineHeight(TypeScale.noteLine).fontColor($r('app.color.subtle')).layoutWeight(1)
                    if (this.responsePending && !this.interrupted && !this.readingOnly) {
                      ActionButton({ label: '核对原请求', quiet: true, secondary: true, action: () => this.recheckControl(true) })
                    }
                  }.width('100%')
                }
              }
            }
            if (this.activity && this.canPrepend && !this.historyOpen && !this.finding && !((this.approvals.length || this.questionCount) && this.activity === '等待你的确认')) {
              ListItem() {
                Row({ space: PageMetrics.pair }) {
                  if (this.activity === '思考中' && this.presented) {
                    ActivityPulse()
                  } else if (this.activity === '正在执行工具' && this.presented && !reducedMotion()) {
                    LoadingProgress().width(TypeScale.inlineIcon).height(TypeScale.inlineIcon)
                      .color($r('app.color.accent')).accessibilityLevel('no')
                  } else {
                    SymbolGlyph($r('sys.symbol.ellipsis_bubble')).fontSize(TypeScale.inlineIcon)
                      .fontColor([$r('app.color.accent')]).accessibilityLevel('no')
                  }
                  Text(this.activity).fontSize(TypeScale.body).fontWeight(TypeScale.bodyWeight)
                    .lineHeight(TypeScale.bodyLine).fontColor($r('app.color.accent')).layoutWeight(1)
                }.width('100%').padding({ top: PageMetrics.pair, bottom: PageMetrics.control })
                  .accessibilityGroup(true).accessibilityText(this.activity)
              }
            }
          }.width('100%').height('100%').cachedCount(3)
            .padding({ left: this.mainToolbar() ? this.gutter : 0, right: this.mainToolbar() ? this.gutter : 0 })
            .maintainVisibleContentPosition(true)
            .onAppear(() => this.listReady())
            .onTouch((event: TouchEvent) => {
              if (event.type === TouchType.Down) { this.listPressed = true; this.listTouch++; }
              else if (event.type === TouchType.Up || event.type === TouchType.Cancel) { this.listPressed = false; }
              if (event.type === TouchType.Down && (this.interrupted || this.motion.active() || this.motion.paragraphs.active())) {
                this.protectSelection();
              }
            })
            .onReachEnd(() => {
              this.awayFromEnd = false;
              if (this.scrolling && this.towardEnd) { this.reachedEnd = true; }
            })
            .onAreaChange((oldArea, area) => {
              this.metrics?.probe?.event(11, Number(oldArea.height), Number(area.height));
              this.listHeight = Number(area.height); this.measureFrames();
              if (this.returning && Number(oldArea.height) > 0 && oldArea.height !== area.height) {
                this.metrics?.mark('恢复布局位移');
              }
              if (Number(oldArea.height) > 0 && oldArea.height !== area.height && this.canKeepEnd()) { this.keepEnd(); }
            })
            .onScrollIndex((first: number) => {
              if (!this.loading && first >= 0) {
                this.first = first; this.atStart = first === 0; this.checkFontScale();
              }
            })
            .onWillScroll((offset: number, _state: ScrollState, source: ScrollSource) => {
              this.scrollStarted(offset, source);
            })
            .onScrollStop(() => this.scrollFinished())
          this.historyActions()
        }.width('100%').layoutWeight(1)
        if (this.pendingReview && !this.side && !this.interrupted && !this.readingOnly && !this.historyOpen &&
            !this.finding && this.canPrepend && this.composeReady && this.approvals.length) {
          Row({ space: PageMetrics.pair }) {
            Text(this.reviewTitle()).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine)
              .fontColor($r('app.color.ink')).layoutWeight(1)
            ActionButton({ label: '查看', secondary: true, quiet: true, available: !this.responding && !this.stopping,
              action: () => this.reviewReturned() })
          }.width('100%').padding({ left: PageMetrics.control, right: PageMetrics.pair })
            .backgroundColor($r('app.color.panel')).borderRadius(PageMetrics.corner)
        }
        if (!this.pendingReview && !this.readingOnly && this.reviewingQuestion()) {
          Scroll() {
            Column({ space: PageMetrics.small }) {
              if (this.composing) {
                Text('有待回答的问题，结束撰写后查看').fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.subtle')).width('100%')
              } else {
                ForEach(this.questionCards(), (card: Approval) => {
                  Button({ type: ButtonType.Normal }) {
                    Row({ space: PageMetrics.control }) {
                      Text(card.questions[0].title).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.ink'))
                        .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis }).layoutWeight(1)
                      Text('回答问题').fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontWeight(TypeScale.bodyWeight).fontColor($r('app.color.accent'))
                    }.width('100%')
                  }.width('100%').constraintSize({ minHeight: PageMetrics.touch }).borderRadius(PageMetrics.corner)
                    .padding(PageMetrics.control).backgroundColor($r('app.color.panel'))
                    .enabled(!this.responding && !this.stopping).onClick(() => this.showQuestion(card))
                }, (card: Approval) => card.version)
                if (this.questionCount > this.questionCards().length) {
                  Text('有待回答的问题，请在电脑端处理').fontSize(TypeScale.note).lineHeight(TypeScale.noteLine)
                    .fontColor($r('app.color.ink')).width('100%').padding({ top: PageMetrics.pair, bottom: PageMetrics.pair })
                }
              }
            }.width('100%')
          }.width('100%').constraintSize({ maxHeight: '20%' })
        }
        if (this.initialProof && this.online && this.canPrepend && !this.finding && !this.historyOpen &&
            (!this.questionCount || this.pendingReview) && !this.composing && (!this.approvals.length || this.pendingReview)) {
          TurnShelf({ revision: this.turnRevision, current: () => this.proof, online: this.online,
            inlineChange: item => this.summaryOwner(item) && this.source.hasChangeCard(item),
            presented: this.presented, open: () => { this.turnDiff = true; } }).enabled(!this.readingOnly && !this.interrupted)
        }
        if (!this.auxiliary && (this.initialPage || (this.initialProof && this.online))) {
          if (this.composeReady && !this.historyOpen && !this.finding) { Column() { this.webControls(this.turnRevision) }.enabled(!this.readingOnly && !this.interrupted) }
          ConversationInput({ side: this.side, shortViewport: this.readingHeight <= PageMetrics.shortReadingHeight, registerInstall: this.registerInstall, paused: this.readingOnly || this.interrupted || !!this.initialPage,
            previewOwner: this.initialPage?.previewOwner || '', previewNote: this.initialPage ? this.connectionNote :
              this.connectingEditor || this.historyOpen || this.interrupted || this.readingOnly ? '' : this.connectionIssue || this.desktopLink,
            resumeAction: this.initialPage ? this.connectionAction : this.recoveryLabel ? this.resumeAction || '重试' : '',
            resumeTap: () => this.retryReading(),
            pendingReview: this.pendingReview && this.side,
            reviewReturned: () => { this.reviewReturned(); }, acceptFrame: this.acceptFrame, acceptPng: use => { this.addPicture = use; }, reader: () => this.online, current: () => this.draftInput(),
            workspaceCurrent: () => !this.readingOnly && this.presented && !!this.draftInput() && this.canPrepend && !this.finding,
            registerProjectReference: use => { this.addProjectReference = use; },
            sideAction: action => this.showSideAction(action), returnMain: this.returnMain,
            sideQuestions: this.side && this.approvals.some(card => !!card.questions.length),
            sideApprovals: this.side && this.approvals.some(card => !card.questions.length),
            ready: this.composeReady || this.sideReady || !!this.draftInput()?.prepareDesktop, connecting: this.connectingEditor,
            connectAvailable: this.connectAvailable && !this.historyOpen, recover: () => { this.recoverInput(); },
            openComposer: this.openComposer, openSide: this.openSide, metrics: this.metrics, newChat: this.canCreate ? this.newChat : null,
            canManage: this.queueAvailable && !this.historyOpen, canStop: !!this.stopVersion && !this.historyOpen, reject: this.reject,
            stop: () => { this.confirmStop(); }, refresh: () => {
              this.hint(true, 'control');
            },
            registerOutbox: open => { this.localOutbox = open; },
            manage: (section: string = 'gateway') => {
              if (this.queueAvailable) { this.queueOwner = this.proof; this.queueSection = section; this.queueOpen = true; }
            },
            writing: (active: boolean) => {
              if (this.composing !== active) { this.composing = active; this.composerChanged(); }
            },
            register: (update, quote, back) => { this.updateInput = update; this.quoteInput = quote; this.inputBack = back; } })
            .padding({ left: this.mainToolbar() ? PageMetrics.control : 0, right: this.mainToolbar() ? PageMetrics.control : 0 })
            .visibility((!!this.initialPage || this.canPrepend) && !this.finding ? Visibility.Visible : Visibility.None)
            .enabled(!this.stopping && !this.responding && !this.checking && !this.paging)
        }
        if (this.draft && !this.snapshot) {
          Scroll() {
            Column() {
              DraftPanel({ model: this.draft, shortViewport: this.readingHeight <= PageMetrics.shortReadingHeight, register: (save, quote, flush) => { this.saveDraft = save; this.quoteDraft = quote; this.flushDraft = flush; } })
              if (this.copyStamp && this.draft.copyOnly()) {
                this.copyActions()
              }
            }.width('100%').alignItems(HorizontalAlign.Start).enabled(!this.checking)
          }.width('100%').constraintSize({ maxHeight: '42%' }).visibility(this.finding ? Visibility.None : Visibility.Visible)
        } else if (this.copyStamp && !this.snapshot && !this.finding && !this.loading && !this.failed && this.account.status !== 'valid') {
          this.copyActions()
        } else if (this.draftFailure) {
          Text('暂时无法打开草稿，请返回本机记录重新核对').fontColor($r('app.color.subtle')).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine)
        }
        if (!this.finding && (this.newer || (this.more && !this.canPrepend))) {
          Scroll() {
            Column() {
              if (this.newer) {
                ActionButton({ label: '载入较新的消息', secondary: true, available: !this.paging && !this.checking, action: () => { this.extend(false); } })
              }
              if (this.more && !this.canPrepend) {
                ActionButton({ label: this.route.mode === 'process' ? '下一组操作' : '下一段输出', secondary: true, available: !this.checking,
                  action: () => this.continueDetail(this.more) })
              }
            }.width('100%')
          }.width('100%').constraintSize({ maxHeight: '20%' })
        }
      }.width('100%').height('100%').constraintSize({ maxWidth: PageMetrics.column }).padding({
        left: this.mainToolbar() ? 0 : this.gutter, right: this.mainToolbar() ? 0 : this.gutter,
        top: this.side ? 0 : PageMetrics.pair, bottom: this.side ? 0 : PageMetrics.pair })
        .backgroundColor($r('app.color.paper'))
        .enabled(!this.turnDiff && !this.questionVersion && !this.imageName && !this.queueOpen && !this.previewBlock && !this.savedFilesOpen)
        .accessibilityLevel(this.turnDiff || this.questionVersion || this.imageName || this.queueOpen || this.previewBlock || this.savedFilesOpen ? 'no-hide-descendants' : 'auto')
      if (this.savedFilesOpen && this.copyStamp && !this.snapshot) {
        Stack({ alignContent: Alignment.Bottom }) {
          Column().width('100%').height('100%').backgroundColor('#36000000').onClick(() => this.savedFilesBack())
          OfflineAttachments({ archive: this.archive, account: this.account, session: this.route.session, stamp: this.copyStamp,
            transfers: this.transfers, online: this.online, reject: this.reject, close: () => { this.savedFilesOpen = false; },
            current: () => this.savedFilesOpen && this.localAllowed() && !this.snapshot && !!this.copyStamp,
            registerBack: (back: () => void) => { this.savedFilesBack = back; },
            updated: () => { if (this.localAllowed() && this.savedFilesOpen) { this.load(this.route); } } })
            .width('100%').height('74%')
        }.width('100%').height('100%')
      }
      if (this.turnDiff && this.online && this.presented) {
        TurnDiffPanel({ revision: this.turnRevision, current: () => this.proof, online: this.online,
          presented: this.presented, close: () => { this.turnDiff = false; this.syncQuestion(); } })
      }
      if (!this.readingOnly && this.questionVersion && this.presented && this.canPrepend && !this.finding && !this.historyOpen) {
        Stack({ alignContent: Alignment.Bottom }) {
          Column().width('100%').height('100%').backgroundColor($r('app.color.scrim'))
            .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
            .onClick(() => this.deferQuestion()).accessibilityLevel('no')
          ForEach(this.approvals.filter((entry: Approval) => entry.version === this.questionVersion), (card: Approval) => {
            Column({ space: PageMetrics.small }) {
              Row({ space: PageMetrics.pair }) {
                Text('回答问题').layoutWeight(1).fontSize(TypeScale.section).lineHeight(TypeScale.sectionLine).fontWeight(TypeScale.bodyWeight)
                  .fontColor($r('app.color.ink')).wordBreak(WordBreak.BREAK_ALL)
                ActionButton({ label: '稍后回答', quiet: true, available: !this.responding, action: () => this.deferQuestion() })
              }.width('100%')
              Scroll() {
                Column({ space: PageMetrics.pair }) {
                  ApprovalPanel({ card: card, loadBase: owner => this.sketchBase(owner), targetTitle: this.headerTitle, embeddedTitle: true, bodySize: this.bodySize, codeSize: this.codeSize,
                    leading: this.leading, locked: this.readingOnly || this.interrupted || !!this.responding || this.stopping,
                    submit: (item: Approval, reply: ArchiveObject) => { this.confirmReply(item, reply); } })
                  if (this.responseNotice) {
                    Text(this.responseNotice).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine).fontColor($r('app.color.subtle')).width('100%')
                  }
                }.width('100%')
              }.width('100%').flexShrink(1).align(Alignment.TopStart)
            }.width('100%').constraintSize({ maxWidth: 600, maxHeight: '84%' })
              .padding({ top: PageMetrics.control, bottom: PageMetrics.group, left: PageMetrics.group, right: PageMetrics.group })
              .borderRadius(PageMetrics.bubble).backgroundColor($r('app.color.paper')).margin({ bottom: PageMetrics.control })
          }, (card: Approval) => card.version + ':' + card.sketch + ':' + card.scope + ':' + card.expires)
        }.width('100%').height('100%')
          .onTouch((event: TouchEvent) => { if (event.type === TouchType.Down) { event.stopPropagation(); } })
      }
      if (this.previewBlock) {
        ReadingPreview({ block: this.previewBlock, bodySize: this.bodySize,
          current: () => this.presented && !!this.previewRow && this.source.contains(this.previewRow),
          close: () => { this.closeBlock(); this.syncQuestion(); } })
      }
      if (this.queueOpen && this.queueOwner && this.online) {
        QueuePanel({ initialSection: this.queueSection, openLocal: () => {
            if (!this.side && this.presented && this.ownsQueue() && this.localOutbox()) { this.closeQueue(); }
          }, presented: this.presented, connected: this.queueAvailable, registerBack: (back: () => void) => { this.queueBack = back; }, watchQueue: this.watchQueue, journal: this.journal, reader: this.online, proof: this.queueOwner, current: () => this.presented && this.ownsQueue(),
          close: () => this.closeQueue() })
      }
      if (this.imageName) {
        Column({ space: PageMetrics.pair }) {
          Row({ space: PageMetrics.pair }) {
            ActionButton({ label: '返回', quiet: true, action: () => { if (!this.documentBack()) { this.closePicture(); this.syncQuestion(); } } })
            Scroll() {
              Text(this.imageName).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine)
                .width('100%').fontColor($r('app.color.ink')).wordBreak(WordBreak.BREAK_WORD)
            }.layoutWeight(1).constraintSize({ maxHeight: '100%' }).align(Alignment.Start)
          }.width('100%').alignItems(VerticalAlign.Top)
            .constraintSize({ minHeight: PageMetrics.touch, maxHeight: '32%' })
            .padding({ left: PageMetrics.small, right: PageMetrics.group })
          if (this.filePath && !this.document) {
            Row({ space: PageMetrics.pair }) {
              Scroll() {
                Text(this.filePath).fontSize(TypeScale.caption).lineHeight(TypeScale.noteLine)
                  .fontColor($r('app.color.subtle')).wordBreak(WordBreak.BREAK_ALL).copyOption(CopyOptions.LocalDevice)
              }.layoutWeight(1).align(Alignment.Start).constraintSize({ maxHeight: 72 })
              ActionButton({ label: '复制路径', quiet: true, action: () => { this.copyPath(); } })
            }.width('100%').padding({ left: PageMetrics.group, right: PageMetrics.small })
            Divider().color($r('app.color.separator'))
          }
          if (this.document) {
            ReadingDocument({ content: this.document, codeSize: this.codeSize, bodySize: this.bodySize, leading: this.leading,
              saveAvailable: !!this.answerFile && !this.readingOnly && !this.interrupted, saving: this.savingAnswer,
              retryAvailable: this.fileRetry && !this.interrupted && !this.loading && !this.paging,
              retryAnswer: () => this.retryReference(),
              saveAnswer: () => { this.saveAnswer(); }, copyPath: () => { this.copyPath(); },
              more: () => this.documentActions(), path: this.filePath,
              reader: () => this.online?.projectReader() || null,
              access: () => this.imageRow && this.documentCurrent() ? this.referenceAccess(this.imageRow) : null,
              register: (back: () => boolean) => { this.documentBack = back; } }).width('100%').layoutWeight(1)
          } else if (this.fileNote) {
            Scroll() {
              Column({ space: PageMetrics.group }) {
                Image($r('app.media.rail_file')).width(TypeScale.sendIcon).height(TypeScale.sendIcon)
                  .fillColor($r('app.color.subtle')).accessibilityLevel('no')
                Text(this.fileNote).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine)
                  .fontColor($r('app.color.subtle')).textAlign(TextAlign.Center)
                if (this.fileRetry) {
                  ActionButton({ label: '重新读取', secondary: true, available: !this.savingAnswer && !this.interrupted && !this.loading && !this.paging,
                    action: () => this.retryReference() })
                }
                if (this.answerFile && !this.readingOnly && !this.auxiliary) {
                  ActionButton({ label: this.savingAnswer ? '正在另存' : '另存答复文件', quiet: true,
                    available: !this.savingAnswer && !this.interrupted, action: () => { this.saveAnswer(); } })
                }
              }.width('100%').padding(PageMetrics.group)
            }.width('100%').layoutWeight(1)
          } else if (this.picture) {
            ReadingPicture({ picture: this.picture, label: this.imageName, tools: true, saving: this.savingAnswer,
              canMark: !this.readingOnly && !!this.proof?.uploadVersion && (this.composeReady || this.sideReady),
              canSave: !!this.historyImage && !this.readingOnly && !this.auxiliary, interrupted: this.interrupted,
              markPhoto: () => { this.marking = true; }, savePhoto: () => { this.saveHistoryImage(); } })
              .width('100%').layoutWeight(1)
              .bindContentCover(this.marking, this.markPicture(), {
                enableSafeArea: true, backgroundColor: $r('app.color.paper'), transition: Motion.enter(Motion.cover, 0, 18),
                onWillDismiss: () => this.leaveSketch()
              })
          } else if (this.imageFailure) {
            Scroll() {
              Column({ space: PageMetrics.pair }) {
                Text(!this.snapshot && this.copyStamp ? '离线附件暂不可用' : '无法显示图片')
                  .fontSize(TypeScale.section).lineHeight(TypeScale.sectionLine).fontWeight(TypeScale.bodyWeight)
                  .fontColor($r('app.color.ink'))
                Text(this.snapshot ? '返回对话，确认图片是否仍然可用。' : '返回本机记录，检查附件是否已保存。')
                  .textAlign(TextAlign.Center).fontSize(TypeScale.body).lineHeight(TypeScale.bodyLine)
                  .fontColor($r('app.color.subtle'))
                if (!this.snapshot && this.copyStamp) {
                  ActionButton({ label: '离线附件', secondary: true, action: () => { this.closePicture(); this.showSavedFiles(); } })
                }
              }.padding(PageMetrics.group)
            }.width('100%').layoutWeight(1)
          } else {
            Row() {
              LoadingProgress().width(32).height(32).color($r('app.color.accent')).accessibilityText(this.filePath ? '正在载入文件' : '正在载入图片')
            }.layoutWeight(1)
          }
        }.width('100%').height('100%').padding({ top: PageMetrics.pair }).backgroundColor($r('app.color.paper'))
      }
      ReadingProcessDetail({
        register: (actions: ProcessInspection) => {
          this.inspection = actions;
          return () => { if (this.inspection === actions) { this.inspection = null; } };
        },
        session: this.route.session, online: this.snapshot, choices: this.disclosures, allowQuote: this.mayQuote(),
        inputOpen: this.inputOpen, outputOpen: this.outputOpen, codeWrap: this.codeWrap,
        codeSize: this.codeSize, bodySize: this.bodySize, leading: this.leading,
        protectSelection: () => this.protectSelection(), quoteGuard: () => this.quoteGuard(),
        quote: (row: ReadingRow, text: string) => this.quoteRow(row, text),
        owns: (owner: ReadingRow, segment: ReadingRow) => this.ownsCommand(owner, segment),
        identityGuard: () => this.commandIdentity(), detailGuard: () => this.commandGuard(), detailEpoch: this.turnRevision,
        detailAccess: this.presented && !this.interrupted && !this.finding && (!this.snapshot || !this.readingOnly),
        command: (owner, segment, row, cursor, register) => this.readCommand(owner, segment, row, cursor, register),
        select: (owner, segment, row) => this.selectCommand(owner, segment, row),
        show: (owner: ReadingRow) => this.open(owner)
      })
    }.width('100%').height('100%')
      .onTouch((event: TouchEvent) => {
        if (event.type === TouchType.Down && (this.turnDiff || this.questionVersion || this.imageName || this.queueOpen || this.previewBlock || this.finding || !this.canPrepend)) {
          event.stopPropagation();
        }
      })
      .onAreaChange((_old, area) => this.measureReading(Number(area.width), Number(area.height)))
  }
  @Builder
  private readerTitle() {
    Text(this.headerTitle || this.title).fontSize(this.side ? TypeScale.body : TypeScale.conversationTitle)
      .fontWeight(FontWeight.Bold).lineHeight(TypeScale.headerLine).fontColor($r('app.color.ink'))
      .wordBreak(WordBreak.BREAK_WORD).width('100%').maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
    // Both lines fit the existing touch target. A transient label never
    // inserts an extra toolbar above the reading viewport.
    Row({ space: 6 }) {
      if (this.mainToolbar()) {
        Circle().width(7).height(7)
          .fill(this.toolbarReady() ? $r('app.color.diff_add') : $r('app.color.subtle'))
          .accessibilityText(this.toolbarReady() ? '已连接' : '正在核对连接')
      }
      Text(this.subtitle() || ' ').fontSize(12).lineHeight(TypeScale.captionLine)
        .fontColor($r('app.color.subtle')).layoutWeight(1)
        .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
    }.width('100%').visibility(this.subtitle() ? Visibility.Visible : Visibility.Hidden)
  }
  private mainToolbar(): boolean {
    return !this.side && !this.auxiliary && (!!this.initialPage || (!!this.initialProof && this.canPrepend));
  }
  private toolbarReady(): boolean {
    return !this.initialPage && !this.readingOnly && !this.interrupted && !this.failed && !this.loading;
  }
  @Builder
  private searchAction() {
    ReadingAction({ label: '查找对话内容', icon: $r('sys.symbol.magnifyingglass'),
      available: this.toolbarReady() && !this.empty && !this.paging && !this.checking,
      action: () => this.beginFind() }).id('reading-search')
  }
  // Keep the local scroll affordance mounted while revalidating the same
  // visible page. It cannot navigate or request a page until ready.
  private showEndAction(): boolean {
    if (!this.awayFromEnd || this.notice || this.historyOpen || this.empty) { return false; }
    return this.toolbarReady() || (!this.initialPage && !this.failed && !this.loading && this.attached &&
      this.interrupted && !!this.proof?.verifiedSession && !this.proof?.denied && !this.initialProof?.denied &&
      this.proof?.verifiedSession === this.initialProof?.verifiedSession);
  }
  @Builder
  private historyActions() {
    if (this.mainToolbar() && !this.finding &&
        (this.showEndAction() || (this.toolbarReady() && (this.agentItems.length || this.paragraphPending)))) {
      Row({ space: PageMetrics.pair }) {
        if (this.showEndAction() || (this.toolbarReady() && this.paragraphPending)) {
          Row() { this.readingActions() }
            .backgroundColor($r('app.color.panel')).borderRadius(PageMetrics.touch / 2)
        }
        if (this.toolbarReady() && this.agentItems.length) {
          AgentCapsule({ events: this.agentItems, revision: this.agentRevision,
            dismiss: (revision: number) => {
              if (revision === this.agentRevision) { this.onAgentNotices([]); }
            }, open: (revision: number) => this.visitAgents(revision) }).flexShrink(1)
        }
      }.margin({ bottom: 5, right: 14, left: 8 }).constraintSize({ maxWidth: '95%' })
    }
  }
  @Builder
  private readingActions() {
    if (this.toolbarReady() && this.paragraphPending) {
      ReadingAction({ label: '直接看最新', icon: $r('sys.symbol.arrow_down'),
        action: () => { this.motion.paragraphs.skip(); this.followBottom(true); } })
    } else if (this.showEndAction()) {
      ReadingAction({ label: '回到底部', icon: $r('sys.symbol.arrow_down'),
        available: this.toolbarReady() && !this.paging && !this.checking,
        action: () => { if (this.toolbarReady()) { this.returnToEnd(); } } }).id('reading-bottom').transition(Motion.enter(Motion.selection, 0, 6))
    }
  }
  @Builder
  private markPicture() {
    SketchBoard({ picture: this.picture, back: cb => { this.leaveSketch = cb; }, close: () => { this.marking = false; },
      attach: async (png: ArrayBuffer): Promise<boolean> => {
        const source = this.picture;
        if (!this.marking || !source || !this.currentInput()?.uploadVersion || !this.presented) { return false; }
        if (!await this.addPicture(png) || !this.marking || this.picture !== source) { return false; }
        this.closePicture(); return true;
      } })
  }
  @Builder
  private webControls(revision: number) {
    if (revision >= 0 && this.proof?.webContinue) {
      ActionButton({ label: '继续执行', secondary: true, action: () => { this.changeQueue('continue'); } })
    }
    if (revision >= 0 && this.proof?.webQueue.length) {
      Scroll() {
        Column() {
          ForEach(this.proof?.webQueue || [], (row: ArchiveObject) => {
            if (this.webEdit === row['version']) {
              TextArea({ text: this.webText }).maxLength(100000).constraintSize({ maxHeight: 96 })
                .onChange((text: string) => { this.webText = text; })
              Row() {
                ActionButton({ label: '取消', secondary: true, quiet: true, action: () => { this.webEdit = ''; this.webText = ''; } })
                ActionButton({ label: '保存', secondary: true, action: () => { this.changeQueue('edit', row); } })
              }
            } else {
              Text((row['placement'] === 'queued' ? '排队中 · ' : '插话中 · ') + String(row['text'] || '附件'))
                .width('100%').maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
                .fontSize(TypeScale.note).fontColor($r('app.color.ink'))
              if (row['placement'] === 'queued' && this.proof?.webQueueActions) {
                Row() {
                  if (row['editable']) {
                    ActionButton({ label: '编辑', secondary: true, quiet: true, action: () => {
                      this.webText = String(row['text']); this.webEdit = String(row['version']);
                    } })
                  }
                  ActionButton({ label: '移除', secondary: true, quiet: true, action: () => { this.changeQueue('cancel', row); } })
                  ActionButton({ label: '立即发送', secondary: true, quiet: true, action: () => { this.changeQueue('steer', row); } })
                }
              }
            }
          }, (row: ArchiveObject) => String(row['version']))
        }.width('100%')
      }.width('100%').constraintSize({ maxHeight: '22%' }).enabled(!this.webBusy)
    }
  }
  @Builder
  private processSection(part: ReadingRow, owner: ReadingRow | null, current: () => ReadingRow | null) {
    if (!owner) {
      // The mounted text is independent of the current detail request. Local
      // selection and copy remain available. Resolve a quote again on tap.
      ReadingMessage({ item: part, previewOnly: true, bodySize: this.bodySize, codeSize: this.codeSize,
        codeWrap: this.codeWrap, leading: this.leading, protectSelection: () => this.protectSelection(),
        match: this.finding && this.activeResult === part.key ? this.phrase.trim() : '',
        allowQuote: this.mayQuote() && !!current(), quoteGuard: () => this.quoteGuard(),
        quote: (row: ReadingRow, text: string) => {
          const active = current();
          return !!active && this.source.contains(active) && row.key === active.key && row.version === active.version &&
            row.turn === active.turn && row.text === active.text && this.quoteRow(active, text);
        } })
    } else if (part.role === 'process') {
      if (part.inlineSteps.length || owner.pendingSections.length) {
        this.processPart(part, owner)
      } else {
        ActionButton({ label: part.alert === 'approval' ? '查看审批记录' : '查看其余执行记录', secondary: true, quiet: true,
          action: () => this.open(owner) })
      }
    } else if (owner.pendingSections.length) {
      Row() {
        ReadingMessage({ item: part, previewOnly: true, bodySize: this.bodySize, codeSize: this.codeSize,
          codeWrap: this.codeWrap, leading: this.leading, protectSelection: () => this.protectSelection() })
      }.width('100%').justifyContent(part.response ? FlexAlign.End : FlexAlign.Start)
        .padding({ top: part.response ? PageMetrics.pair : 0, bottom: part.response ? PageMetrics.group : 0 })
    } else if (part.response) {
      Row() { this.message(part) }.width('100%').justifyContent(FlexAlign.End)
        .padding({ top: PageMetrics.pair, bottom: PageMetrics.group })
    } else {
      this.message(part)
    }
  }
  @Builder
  private processPart(part: ReadingRow, owner: ReadingRow) {
    ReadingProcess({ item: part, section: part !== owner, sectionContent: this.processSection.bind(this),
      allowQuote: this.mayQuote() && !owner.pendingSections.length, quoteGuard: () => this.quoteGuard(),
      quote: (segment: ReadingRow, row: ReadingRow, text: string) => {
        const active = this.source.processOwner(owner);
        return !active.pendingSections.length && this.source.contains(active) &&
          (active === segment || active.sections.includes(segment)) && this.quoteRow(row, text);
      },
      onDisclosure: (open: boolean) => {
        this.metrics?.probe?.event(28, owner.renderId, Number(open), Number(part !== owner), Number(this.following()));
      },
      watch: listener => this.source.watchProcess(owner.renderId, listener), protectSelection: () => this.protectSelection(), turnOpen: owner.turnOpen, session: this.route.session, online: this.snapshot, choices: this.disclosures,
      processDefault: this.processDefault, inputOpen: this.inputOpen, outputOpen: this.outputOpen, codeWrap: this.codeWrap,
      limit: this.segmentHeight(), codeSize: this.codeSize, bodySize: this.bodySize, leading: this.leading,
      read: (row, register) => this.readSegment(row, register),
      owner: () => this.source.processOwner(owner), inspection: () => this.inspection,
      show: () => this.open(this.source.processOwner(owner)) })
  }
  @Builder
  private copyActions() {
    Flex({ wrap: FlexWrap.Wrap, alignItems: ItemAlign.Center }) {
      ActionButton({ label: '离线附件', compact: true, quiet: true, available: !this.paging && !this.checking,
        action: () => { this.showSavedFiles(); } })
      ActionButton({ label: '查找离线内容', compact: true, quiet: true, available: !this.paging && !this.checking && !this.empty,
        action: () => { this.beginFind(); } })
      ActionButton({ label: '删除本机副本', compact: true, danger: true, available: !this.paging && !this.checking,
        action: () => { this.removeCopy(); } })
    }.width('100%')
  }
  @Builder
  private message(item: ReadingRow, after: ReadingRow | null = null) {
    ReadingMessage({ ownsRow: () => this.ownsMessage(item, after), websites: true,
      actionsOnly: !!after, deferAnswer: !after && !!item.answer && !!this.answerBelowChange(item, this.turnRevision).length,
      motion: this.motion, finalStart: () => this.source.takeFinal(item),
      followState: () => !this.presented || this.interrupted || this.streamFocused || this.readingOnly ||
        !this.following() || !this.canKeepEnd() || this.questionVersion || !this.source.contains(item) ?
        0 : this.motion.active() || this.offBottom() ? 1 : 2,
      protectSelection: () => this.protectSelection(), match: this.finding && this.activeResult === item.key ? this.phrase.trim() : '',
      item: item, bodySize: this.bodySize, codeSize: this.codeSize, leading: this.leading,
      choices: this.disclosures, session: this.route.session, online: this.snapshot,
      inputOpen: this.inputOpen, outputOpen: this.outputOpen, codeWrap: this.codeWrap,
      showBlock: (row: ReadingRow, block: ReadingBlock) => this.showBlock(row, block),
      imagesActive: this.presented && !this.interrupted && !this.initialPage && !this.queueOpen,
      access: () => this.referenceAccess(item), reader: () => this.online?.projectReader() || null,
      reference: (row: ReadingRow, span: ReadingSpan) => { this.openReference(row, span); },
      answerPaths: (row: ReadingRow) => this.source.answerPaths(row),
      showPath: (path: AnswerReference, reopen: () => void) => { this.openReference(path.row, path.span, reopen); },
      canFork: this.mayFork(item), fork: (row: ReadingRow) => this.startFork(row),
      previewOnly: !!this.initialPage, allowQuote: this.mayQuote(), quoteGuard: () => this.quoteGuard(),
      quote: (row: ReadingRow, text: string) => {
        return this.source.contains(row) && this.quoteRow(row, text);
      }, open: (row: ReadingRow) => this.open(row),
      preview: (row: ReadingRow, index: number) => { this.preview(row, index); } })
  }
}
