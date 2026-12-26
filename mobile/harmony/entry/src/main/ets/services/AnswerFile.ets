import { common } from '@kit.AbilityKit';
import { fileIo, picker } from '@kit.CoreFileKit';
import { Digest } from './Digest';
import { ReadingFile, ReadingRow } from './ArchiveReader';
import { ReaderSnapshot, ReferenceContent } from './OnlineReader';

// A preview keeps only the digest of the exact artifact. Recheck the grant
// before asking for a destination and again after the system picker returns.
export class AnswerFile {
  private readonly stamp: string;
  private readonly key: string;
  private readonly turn: string;
  private readonly version: string;
  private readonly owner: string;
  private readonly binding: Object | null;
  private readonly target: ReadingFile;
  private readonly digest: string;
  private readonly size: number;
  private static scope(proof: ReaderSnapshot): string {
    return JSON.stringify([proof.verifiedSession, proof.writerScope, proof.draftGateway,
      proof.draftAccount, proof.directory, proof.sideParent, proof.parentAccount, proof.temporary, proof.attachEpoch]);
  }
  private constructor(proof: ReaderSnapshot, row: ReadingRow, file: ReadingFile, digest: string, size: number) {
    this.key = row.key; this.turn = row.turn; this.version = row.version;
    this.stamp = file.version; this.owner = AnswerFile.scope(proof); this.binding = proof.binding;
    this.target = file; this.digest = digest; this.size = size;
  }
  static async capture(proof: ReaderSnapshot, row: ReadingRow, file: ReadingFile, result: ReferenceContent): Promise<AnswerFile | null> {
    const bytes = result.artifactBytes;
    const large = !bytes && Number.isSafeInteger(result.artifactSize) && result.artifactSize > 512 * 1024 &&
      result.artifactSize <= 20 * 1024 * 1024 && /^[a-f0-9]{64}$/.test(result.artifactDigest);
    if ((!bytes && !large) || (bytes && bytes.length > 512 * 1024) || result.project || result.bytes || file.image ||
        !/^[a-f0-9]{64}$/.test(file.id) || !file.name || file.name === '.' || file.name === '..' ||
        /[\\/\x00-\x1f\x7f\u202a-\u202e\u2066-\u2069]/.test(file.name)) { return null; }
    result.artifactBytes = null;
    try {
      const digest = bytes ? await Digest.sha256(bytes) : result.artifactDigest;
      const grant = new AnswerFile(proof, row, file, digest, bytes ? bytes.length : result.artifactSize);
      return grant.matches(proof, row) ? grant : null;
    } finally { bytes?.fill(0); }
  }
  matches(proof: ReaderSnapshot | null, row: ReadingRow): boolean {
    const file = row.file(this.target.reference);
    return !!proof && !proof.denied && !proof.temporary && !!this.binding && this.binding === proof.binding && !!proof.writerScope &&
      !!proof.draftAccount && !!proof.draftGateway && proof.verifiedSession === this.target.session &&
      proof.page?.session === proof.verifiedSession && this.owner === AnswerFile.scope(proof) &&
      this.key === row.key && this.turn === row.turn && this.version === row.version &&
      !!file && this.stamp === proof.sourceVersion && this.stamp === file.version && this.target.sameTarget(file);
  }
  private async checked(read: (download: boolean) => Promise<ReferenceContent | null>,
    current: () => boolean, download: boolean): Promise<Uint8Array | null> {
    if (!current()) { return null; }
    const result = await read(download);
    const data = result?.artifactBytes;
    if (!download && this.size > 512 * 1024 && current() && result && !data && !result.project && !result.bytes &&
        result.artifactSize === this.size && result.artifactDigest === this.digest) { return new Uint8Array(0); }
    if (!data || !result) { return null; }
    result.artifactBytes = null;
    let accepted = false;
    try {
      accepted = current() && !result.project && !result.bytes && data.length === this.size &&
        (!result.artifactDigest || result.artifactDigest === this.digest) &&
        await Digest.sha256(data) === this.digest && current();
      return accepted ? data : null;
    } finally { if (!accepted) { data.fill(0); } }
  }
  async save(context: common.UIAbilityContext, read: (download: boolean) => Promise<ReferenceContent | null>,
    current: () => boolean): Promise<string> {
    const expired = '答复或文件授权已变化，请返回原对话重新打开。';
    const before = await this.checked(read, current, false);
    if (!before) { return expired; }
    before.fill(0);
    return AnswerFile.write(context, this.target.name, () => this.checked(read, current, true), current, expired, '已另存答复文件');
  }
  // A picker can interrupt the UI or switch accounts. Never carry the
  // previously fetched bytes across it, even for an authenticated image.
  static async write(context: common.UIAbilityContext, name: string, read: () => Promise<Uint8Array | null>,
    current: () => boolean, expired: string, saved: string): Promise<string> {
    if (!current()) { return expired; }
    const options = new picker.DocumentSaveOptions();
    options.newFileNames = [name];
    const selected = await new picker.DocumentViewPicker(context).save(options);
    if (selected?.length !== 1) { return ''; }
    if (!current()) { return expired; }
    const bytes = await read();
    if (!bytes) { return expired; }
    try {
      if (!current()) { return expired; }
      // A picker can return an existing file. Do not overwrite its contents.
      const file = fileIo.openSync(selected[0], fileIo.OpenMode.READ_WRITE);
      try {
        if (fileIo.statSync(file.fd).size !== 0) { return '所选文件已有内容，请另选新文件。'; }
        let start = 0;
        while (start < bytes.length) {
          const stop = Math.min(bytes.length, start + 256 * 1024);
          const count = fileIo.writeSync(file.fd, bytes.buffer.slice(bytes.byteOffset + start, bytes.byteOffset + stop));
          if (!Number.isSafeInteger(count) || count <= 0 || count > stop - start) { return '另存未完成，请检查所选文件。'; }
          start += count;
        }
      } finally { fileIo.closeSync(file); }
      return saved;
    } finally { bytes.fill(0); }
  }
}
