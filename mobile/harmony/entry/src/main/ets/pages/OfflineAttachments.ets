import { image } from '@kit.ImageKit';
import { common } from '@kit.AbilityKit';
import { OfflineArchive, ArchiveAccount } from '../services/OfflineArchive';
import { HistoryTransfer } from '../services/HistoryTransfer';
import { OfflineSelection } from '../services/OfflineCapture';
import { OfflineAttachmentList, SavedFile } from '../services/OfflineAttachmentList';
import { PicturePreview } from '../services/PicturePreview';
import { OnlineReader } from '../services/OnlineReader';
import { TypeScale, PageMetrics } from './TypeScale';
import { ReadingPicture } from './ReadingPicture';
import { OfflinePanel } from './OfflinePanel';
import { ActionButton } from './ActionButton';

@Component
export struct OfflineAttachments {
  archive: OfflineArchive | null = null;
  account: ArchiveAccount | null = null;
  session: string = '';
  stamp: number = 0;
  transfers: HistoryTransfer | null = null;
  online: OnlineReader | null = null;
  current: () => boolean = () => false;
  close: () => void = () => {};
  updated: () => void = () => {};
  reject: () => void = () => {};
  registerBack: (back: () => void) => void = () => {};
  @State private files: SavedFile[] = [];
  @State private more: boolean = false;
  @State private issue: string = '';
  @State private busy: boolean = false;
  @State private picture: image.PixelMap | null = null;
  @State private title: string = '';
  @State private preparing: boolean = false;
  private retryBack: () => void = () => {};
  private reader: OnlineReader | null = null;
  private selection: OfflineSelection | null = null;
  private listing: OfflineAttachmentList | null = null;
  private mounted: boolean = false;
  private valid(): boolean { return this.mounted && this.current(); }
  aboutToAppear(): void {
    this.mounted = true; this.registerBack(() => this.back());
    if (this.archive && this.account && this.transfers && this.stamp) {
      this.listing = new OfflineAttachmentList(this.archive, this.account, this.session, this.stamp, () => this.valid());
      this.nextFiles();
    }
  }
  aboutToDisappear(): void { this.mounted = false; this.reader?.cancel(); this.releaseImage(); }
  private releaseImage(): void { const image = this.picture; this.picture = null; image?.release().catch(() => {}); }
  private back(): void {
    if (this.picture) { this.releaseImage(); }
    else if (this.preparing) { this.retryBack(); }
    else { this.close(); }
  }
  private async nextFiles(): Promise<void> {
    if (!this.listing || this.busy) { return; }
    this.busy = true;
    try {
      const files = await this.listing.page();
      if (this.valid()) { this.files = this.files.concat(files); this.more = this.listing.more; }
    } catch { if (this.valid()) { this.issue = '附件记录已变化，请重新打开副本'; } }
    finally { if (this.mounted) { this.busy = false; } }
  }
  private async show(file: SavedFile, save: boolean): Promise<void> {
    if (!this.listing || !this.transfers || !this.account || this.busy || !this.valid()) { return; }
    if (!file.version) { this.issue = '本机只保存了附件名称，请重新保存完整副本。'; return; }
    const active = (): boolean => this.valid();
    this.busy = true; this.issue = '';
    try {
      const item = await this.listing.metadata(file), event = file.event(this.session);
      if (!active()) { return; }
      if (save) {
        const context = getContext(this) as common.UIAbilityContext;
        const status = await this.transfers.exportAttachment(context, this.account, event, active);
        if (!status['opened'] && active()) { this.issue = '附件校验失败或存储空间不足，未另存'; }
        return;
      }
      if (!['image/png', 'image/jpeg', 'image/webp'].includes(String(item['mediaType']))) {
        this.issue = '此格式可另存后查看'; return;
      }
      const bytes = await this.transfers.previewImage(this.account, event, active, file.version);
      if (!bytes) { throw new Error('附件校验失败'); }
      const picture = await PicturePreview.decode(bytes, active, String(item['mediaType']));
      if (!picture) { throw new Error('图片校验失败'); }
      let retained = false;
      try {
        await this.listing.metadata(file);
        if (active()) { this.title = file.name; this.picture = picture; retained = true; }
      } finally { if (!retained) { await picture.release(); } }
    } catch { if (active()) { this.issue = '附件未通过校验，请重新保存副本。'; } }
    finally { if (this.mounted) { this.busy = false; } }
  }
  private async prepare(): Promise<void> {
    if (!this.online || !this.listing || this.busy || !this.valid() || this.account?.status !== 'valid') { return; }
    this.busy = true;
    const reader = this.online.offlineReader(); this.reader = reader;
    const active = (): boolean => this.valid() && this.reader === reader;
    try {
      const proof = await reader.recent(this.session);
      if (!active()) { return; }
      if (proof?.identityRejected) { this.reject(); return; }
      if (!proof?.page || proof.denied || proof.verifiedSession !== this.session ||
          await reader.offlineOwner(proof) !== await this.listing.owner() || !active()) {
        throw new Error('来源变化');
      }
      this.selection = new OfflineSelection(proof, proof.page.rows, proof.page.next, active);
      this.preparing = true;
    } catch { if (active()) { this.issue = '请联网后核对原账号与会话，已保留本机副本'; } }
    finally { if (this.mounted) { this.busy = false; } }
  }
  build() {
    Column() {
      if (this.preparing) {
        OfflinePanel({ online: this.reader, transfers: this.transfers, selection: () => this.selection, reject: this.reject,
          current: () => this.valid() && this.preparing, onSuccess: this.updated,
          close: () => { this.preparing = false; this.reader?.cancel(); this.reader = null; this.selection = null; },
          registerBack: (back: () => void) => { this.retryBack = back; } })
      } else {
        Row({ space: PageMetrics.pair }) {
          Text(this.picture ? this.title : '离线附件').fontSize(TypeScale.section).fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.ink')).layoutWeight(1).maxLines(2)
          Button('×').type(ButtonType.Circle).width(34).height(34).backgroundColor($r('app.color.panel'))
            .fontColor($r('app.color.ink')).fontSize(20).accessibilityText('关闭').onClick(() => this.back())
        }.width('100%')
        if (this.picture) {
          ReadingPicture({ picture: this.picture, label: this.title }).width('100%').layoutWeight(1)
        } else {
          Text('本机副本 · 离线附件不打开链接').width('100%').fontSize(TypeScale.note).fontColor($r('app.color.subtle'))
          List() {
            if (this.issue) {
              ListItem() {
                Column() {
                  Text(this.issue).width('100%').fontSize(TypeScale.body).fontColor($r('app.color.ink'))
                  if (this.online && this.account?.status === 'valid' && !this.issue.includes('另存后查看')) {
                    ActionButton({ label: '重新准备附件', available: !this.busy, secondary: true,
                      action: () => { this.prepare(); } })
                  }
                }.width('100%').alignItems(HorizontalAlign.Start)
              }
            }
            ForEach(this.files, (file: SavedFile) => {
              ListItem() {
                Row() {
                  Column({ space: 4 }) {
                    Text(file.name).fontSize(TypeScale.body).fontColor($r('app.color.ink')).maxLines(2)
                    Text(file.version ? '原文件 · 已保存 ' + Math.ceil(file.bytes / 1024) + ' KB' : '附件仅含名称')
                      .fontSize(TypeScale.note).fontColor($r('app.color.subtle'))
                  }.layoutWeight(1).alignItems(HorizontalAlign.Start).onClick(() => { this.show(file, false); })
                  if (file.version) {
                    ActionButton({ label: '另存附件', compact: true, quiet: true, available: !this.busy,
                      action: () => { this.show(file, true); } })
                  }
                }.width('100%').padding({ top: 8, bottom: 8 })
              }
            }, (file: SavedFile) => file.id)
            if (!this.busy && !this.more && !this.files.length && !this.issue) {
              ListItem() { Text('没有保存的附件').fontSize(TypeScale.note).fontColor($r('app.color.subtle')) }
            }
            if (this.more) {
              ListItem() { ActionButton({ label: '加载更多', quiet: true, available: !this.busy, action: () => { this.nextFiles(); } }) }
            }
            if (this.busy) { ListItem() { LoadingProgress().width(24).height(24) } }
          }.layoutWeight(1).width('100%')
        }
      }
    }.height('100%').width('100%').padding(this.preparing ? 0 : PageMetrics.inset)
      .alignItems(HorizontalAlign.Start).backgroundColor($r('app.color.paper')).borderRadius({ topLeft: 24, topRight: 24 })
  }
}
