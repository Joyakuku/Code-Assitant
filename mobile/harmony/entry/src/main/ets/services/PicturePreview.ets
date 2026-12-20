import { image } from '@kit.ImageKit';
import { util } from '@kit.ArkTS';

// Decode only validated gateway or archive bytes. Never give a filename, URL or data URI
// to ImageKit. The caller owns the returned map until dismissal.
export class PicturePreview {
  static readonly thumbnailLimit: number = 5 * 1024 * 1024;
  static readonly openLimit: number = 20 * 1024 * 1024;
  static async decode(data: Uint8Array, current: () => boolean, mime: string = '', longest: number = 1920): Promise<image.PixelMap | null> {
    if (!current() || !data.byteLength || data.byteLength > PicturePreview.openLimit) { return null; }
    const buffer = data.byteOffset === 0 && data.byteLength === data.buffer.byteLength ? data.buffer :
      data.buffer.slice(data.byteOffset, data.byteOffset + data.byteLength);
    const source = image.createImageSource(buffer);
    try {
      const info = await source.getImageInfo();
      const width = info.size.width, height = info.size.height;
      if (!current() || !['image/png', 'image/jpeg', 'image/webp'].includes(info.mimeType) ||
          (mime && info.mimeType !== mime) || !Number.isSafeInteger(width) || !Number.isSafeInteger(height) ||
          width < 1 || height < 1 || width * height > 24000000 || Math.max(width, height) > 16384) { return null; }
      const scale = Math.min(1, Math.min(1920, Math.max(1, longest)) / Math.max(width, height));
      const picture = await source.createPixelMap({ desiredSize: {
        width: Math.max(1, Math.round(width * scale)), height: Math.max(1, Math.round(height * scale)) } });
      if (current()) { return picture; }
      await picture.release(); return null;
    } finally { source.release().catch(() => {}); }
  }

  static async project(encoded: string, size: number, mime: string, current: () => boolean): Promise<image.PixelMap | null> {
    if (!current() || !['image/png', 'image/jpeg', 'image/webp'].includes(mime) || !Number.isSafeInteger(size) ||
        size < 1 || size > 1536 * 1024 || encoded.length !== Math.ceil(size / 3) * 4 ||
        /[^A-Za-z0-9+/]/.test(encoded.slice(0, -2)) || !/^(?:[A-Za-z0-9+/]{2}|[A-Za-z0-9+/]=|==)$/.test(encoded.slice(-2))) {
      return null;
    }
    const data = await new util.Base64Helper().decode(encoded);
    if (data.byteLength !== size) { return null; }
    return PicturePreview.decode(data, current, mime);
  }
}
