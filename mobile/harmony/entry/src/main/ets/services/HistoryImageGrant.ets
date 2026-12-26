import { common } from '@kit.AbilityKit';
import { ReadingRow } from './ArchiveReader';
import { AnswerFile } from './AnswerFile';
import { ReaderSnapshot } from './OnlineReader';
import { OriginalImage } from './OriginalImage';

// A preview grants no file access. Remember only its owner and the immutable
// attachment identity. Both reads below must independently verify the original.
export class HistoryImageGrant {
  readonly index: number;
  private readonly source: string;
  private readonly binding: Object | null;
  constructor(proof: ReaderSnapshot, row: ReadingRow, index: number) {
    this.index = index; this.binding = proof.binding;
    this.source = this.stamp(proof, row);
  }
  private stamp(proof: ReaderSnapshot, row: ReadingRow): string {
    const ref = row.attachmentRefs[this.index];
    if (proof.denied || proof.temporary || !proof.binding || !proof.writerScope || !proof.draftGateway || !proof.draftAccount ||
        !proof.verifiedSession || proof.page?.session !== proof.verifiedSession || !proof.sourceVersion ||
        row.response || !row.turn || !row.key || !row.version || !ref || ref['onlineLabel'] !== true ||
        ref['session'] !== proof.verifiedSession || !!ref['desktopId'] === !!ref['uploadId']) { return ''; }
    return JSON.stringify([proof.verifiedSession, proof.writerScope, proof.draftGateway, proof.draftAccount,
      proof.directory, proof.sideParent, proof.parentAccount, proof.attachEpoch, proof.sourceVersion,
      row.key, row.version, row.turn, row.role, row.attachments[this.index], ref['desktopId'], ref['uploadId']]);
  }
  matches(proof: ReaderSnapshot | null, row: ReadingRow): boolean {
    return !!this.source && !!proof && this.binding === proof.binding && this.source === this.stamp(proof, row);
  }
  async save(context: common.UIAbilityContext, read: () => Promise<OriginalImage | null>,
    current: () => boolean): Promise<string> {
    const expired = '无法核对原图或授权已变化，请返回原消息重新打开。';
    if (!current()) { return expired; }
    const first = await read();
    if (!first) { return expired; }
    const name = first.name, digest = first.digest;
    first.data.fill(0);
    return AnswerFile.write(context, name, async (): Promise<Uint8Array | null> => {
      const next = await read();
      if (!next) { return null; }
      if (next.name !== name || next.digest !== digest || !current()) { next.data.fill(0); return null; }
      return next.data;
    }, current, expired, '已另存原图');
  }
}
