import { common } from '@kit.AbilityKit';
import { fileIo, picker } from '@kit.CoreFileKit';

export class SelectedAttachment {
  name: string = '';
  data: ArrayBuffer | null = null;
  static sketch(png: ArrayBuffer): SelectedAttachment {
    const file = new SelectedAttachment();
    file.name = '草图.png'; file.data = png;
    return file;
  }
  static async pick(context: common.UIAbilityContext, remaining: number, current: () => boolean,
    reading: () => void): Promise<SelectedAttachment | null> {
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
          stat.size > Math.min(20971520, remaining)) { return file; }
      const data = new ArrayBuffer(stat.size);
      if (await fileIo.read(source.fd, data) !== stat.size || (await fileIo.stat(source.fd)).size !== stat.size) {
        throw new Error('所选文件已变化');
      }
      file.data = data;
      return current() ? file : null;
    } finally { await fileIo.close(source); }
  }
}
