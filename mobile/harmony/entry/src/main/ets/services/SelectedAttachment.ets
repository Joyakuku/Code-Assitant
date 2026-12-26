import { common } from '@kit.AbilityKit';
import { fileIo, picker } from '@kit.CoreFileKit';

export class SelectedAttachment {
  name: string = '';
  data: ArrayBuffer | null = null;
  issue: string = '';
  // The image picker reports unsupported content before upload. The server
  // still verifies all input and the receipt remains bound to the original id.
  static supportedImage(name: string, data: ArrayBuffer): boolean {
    const bytes = new Uint8Array(data);
    if (/\.png$/i.test(name)) {
      return bytes.length >= 8 && [137, 80, 78, 71, 13, 10, 26, 10].every((n: number, i: number) => bytes[i] === n);
    }
    if (/\.jpe?g$/i.test(name)) {
      return bytes.length >= 3 && bytes[0] === 255 && bytes[1] === 216 && bytes[2] === 255;
    }
    if (/\.gif$/i.test(name)) {
      return bytes.length >= 6 && bytes[0] === 71 && bytes[1] === 73 && bytes[2] === 70 &&
        bytes[3] === 56 && (bytes[4] === 55 || bytes[4] === 57) && bytes[5] === 97;
    }
    return /\.webp$/i.test(name) && bytes.length >= 12 &&
      bytes[0] === 82 && bytes[1] === 73 && bytes[2] === 70 && bytes[3] === 70 &&
      bytes[8] === 87 && bytes[9] === 69 && bytes[10] === 66 && bytes[11] === 80;
  }
  static sketch(png: ArrayBuffer): SelectedAttachment {
    const file = new SelectedAttachment();
    file.name = '草图.png'; file.data = png;
    return file;
  }
  static async pick(context: common.UIAbilityContext, remaining: number, current: () => boolean,
    reading: () => void, imageOnly: boolean = false): Promise<SelectedAttachment | null> {
    const options = new picker.DocumentSelectOptions();
    options.maxSelectNumber = 1;
    const files = await new picker.DocumentViewPicker(context).select(options);
    if (!current() || files?.length !== 1) { return null; }
    const uri = files[0], file = new SelectedAttachment();
    file.name = decodeURIComponent(uri.slice(uri.lastIndexOf('/') + 1));
    reading();
    const source = await fileIo.open(uri, fileIo.OpenMode.READ_ONLY);
    try {
      const stat = await fileIo.stat(source.fd);
      if (!current()) { return null; }
      if (!stat.isFile() || !Number.isSafeInteger(stat.size) || stat.size < 1 ||
          stat.size > Math.min(20971520, remaining)) { file.issue = 'size'; return file; }
      const data = new ArrayBuffer(stat.size);
      if (await fileIo.read(source.fd, data) !== stat.size || (await fileIo.stat(source.fd)).size !== stat.size) {
        throw new Error('所选文件已变化');
      }
      if (imageOnly && !SelectedAttachment.supportedImage(file.name, data)) { file.issue = 'type'; }
      else { file.data = data; }
      return current() ? file : null;
    } finally { await fileIo.close(source); }
  }
}
