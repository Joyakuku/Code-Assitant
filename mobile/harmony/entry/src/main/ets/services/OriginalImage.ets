import { Digest } from './Digest';
import { GatewayResponse } from './GatewayHttp';
import { ArchiveObject } from './OfflineArchive';
import { PicturePreview } from './PicturePreview';

// This proof is issued only for the explicit download route. A thumbnail,
// previously displayed pixel map or cached conditional response cannot pass.
export class OriginalImage {
  readonly name: string;
  readonly digest: string;
  readonly data: Uint8Array;
  private constructor(name: string, digest: string, data: Uint8Array) {
    this.name = name; this.digest = digest; this.data = data;
  }
  static async verify(reply: GatewayResponse, ref: ArchiveObject, nativeImage: boolean,
    current: () => boolean): Promise<OriginalImage | null> {
    const header = (name: string): string => {
      const keys = Object.keys(reply.headers).filter((key: string) => key.toLowerCase() === name);
      return keys.length === 1 ? String(reply.headers[keys[0]]) : '';
    };
    const data = reply.data, type = header('content-type').toLowerCase();
    const variant = header('x-preview-variant'), upload = ref['uploadId'], desktop = ref['desktopId'];
    const policy = header('cache-control').toLowerCase().split(',').map((part: string) => part.trim());
    const disposition = /^attachment;\s*filename\*=UTF-8''([^;]+)$/i.exec(header('content-disposition'));
    const expected = nativeImage ? variant === 'native' && !!desktop :
      upload ? variant === 'original' : variant === 'desktop' || variant === 'tool';
    if (!current() || reply.status !== 200 || !expected || !!upload === !!desktop || !disposition ||
        !data.length || data.length > PicturePreview.openLimit || !policy.includes('private') || !policy.includes('no-store') ||
        header('content-length') !== String(data.length) || header('content-range') ||
        !['', 'identity'].includes(header('content-encoding').toLowerCase()) ||
        !['image/jpeg', 'image/png', 'image/webp'].includes(type)) { return null; }
    let name = '';
    try { name = decodeURIComponent(disposition[1]).trim(); } catch { return null; }
    if (!name || name === '.' || name === '..' || /[\\/:*?"<>|\x00-\x1f\x7f\u202a-\u202e\u2066-\u2069]/.test(name)) { return null; }
    const suffix = type === 'image/png' ? '.png' : type === 'image/webp' ? '.webp' : '.jpg';
    if (name.length > 160) { name = '图片'; }
    if (!name.toLowerCase().endsWith(suffix) && !(type === 'image/jpeg' && /\.jpeg$/i.test(name))) {
      name = name.replace(/\.[^\.]+$/, '') + suffix;
    }
    const digest = await Digest.sha256(data);
    if (!current() || header('etag') !== '"' + digest + '"' || (variant === 'tool' && digest !== desktop)) { return null; }
    // Corrupt data or a MIME mismatch must not become a system document.
    const sample = await PicturePreview.decode(data, current, type, 1);
    if (!sample) { return null; }
    await sample.release();
    return current() ? new OriginalImage(name, digest, data) : null;
  }
}
