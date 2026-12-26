import { ReadingRow } from './ArchiveReader';
import { ReaderSnapshot } from './OnlineReader';
import { BranchPoint } from './SessionAction';

// A selection, never a write grant. Both the chooser and the submit path
// must obtain the gateway's current branch point for this exact turn.
export class AnswerBranch {
  readonly session: string;
  readonly key: string;
  readonly version: string;
  readonly turn: string;
  private readonly binding: Object | null;
  private readonly writer: string;
  private readonly account: string;
  private readonly gateway: string;
  private readonly directory: string;
  private readonly web: boolean;
  constructor(proof: ReaderSnapshot, row: ReadingRow) {
    const original = row.original || row;
    this.session = proof.verifiedSession; this.key = original.key;
    this.version = original.version; this.turn = original.turn;
    this.binding = proof.binding; this.writer = proof.writerScope;
    this.account = proof.draftAccount; this.gateway = proof.draftGateway;
    this.directory = proof.directory; this.web = !!proof.webVersion;
  }
  matchesOwner(proof: ReaderSnapshot | null): boolean {
    return !!proof && !proof.denied && !proof.sideParent && !proof.temporary &&
      !!this.session && this.session === proof.verifiedSession && this.session === proof.page?.session &&
      !!this.binding && this.binding === proof.binding && !!this.writer && this.writer === proof.writerScope &&
      !!this.account && this.account === proof.draftAccount && !!this.gateway && this.gateway === proof.draftGateway &&
      this.directory === proof.directory && this.web === !!proof.webVersion;
  }
  matches(point: BranchPoint): boolean {
    return !!this.key && !!this.version && !!this.turn && this.key === point.key &&
      this.version === point.version && this.turn === point.turn && this.web === !!point.nativeEnd;
  }
}
