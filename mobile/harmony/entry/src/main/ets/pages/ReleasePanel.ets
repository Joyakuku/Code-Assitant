import { ReleaseView } from '../services/ReleaseFlow';
import { WorkspacePreferences } from '../services/WorkspacePreferences';
import { MobileIdentity } from '../services/MobileIdentity';
import { ActionButton } from './ActionButton';
import { PageMetrics, TypeScale } from './TypeScale';

@Component
export struct ReleasePanel {
  @Prop view: ReleaseView;
  perform: (action: string) => void = () => {};
  private installed: number = MobileIdentity.buildNumber();

  @Builder
  private note(words: string) {
    Text(words).fontColor($r('app.color.subtle')).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine)
      .wordBreak(WordBreak.BREAK_ALL).width('100%')
  }
  @Builder
  private option(label: string, key: string, enabled: boolean) {
    Row({ space: PageMetrics.control }) {
      Text(label).fontColor($r('app.color.ink')).fontSize(TypeScale.body).lineHeight(TypeScale.bodyLine)
        .layoutWeight(1).wordBreak(WordBreak.BREAK_ALL)
      Toggle({ type: ToggleType.Switch, isOn: enabled })
        .constraintSize({ minWidth: PageMetrics.touch, minHeight: PageMetrics.touch })
        .enabled(!this.view.busy && !this.view.pending).accessibilityText(label)
        .onChange((on: boolean) => { if (on !== enabled) { this.perform(key); } })
    }.width('100%').constraintSize({ minHeight: PageMetrics.touch })
  }

  private checkStatus(): boolean {
    return this.view.pending || this.view.state === 'unknown' || this.view.state === 'installing' ||
      (this.view.build > this.installed && this.view.compatible && this.view.state === 'ready' && !this.view.authorized);
  }
  private checkLabel(): string {
    if (this.view.transfer === 'gateway-download') { return '核对网关下载'; }
    if (this.view.transfer) { return this.view.transfer === 'cancel' ? '核对取消结果' : '核对下载结果'; }
    if (this.view.pending || this.view.state === 'unknown') { return '核对安装结果'; }
    if (this.view.state === 'installing') { return '核对签名和安装'; }
    if (this.view.build > this.installed && this.view.compatible && this.view.state === 'ready' && !this.view.authorized) {
      return '核对授权结果';
    }
    return '检查更新';
  }
  private status(): string {
    if (this.view.message) { return this.view.message; }
    if (this.view.transfer) { return this.view.transfer === 'cancel' ? '正在核对取消下载结果' : '正在核对电脑下载结果'; }
    if (this.view.state === 'installing') { return '电脑正在使用原密钥签名并通过 HDC 安装。重新打开应用后可核对版本。'; }
    if (this.view.pending || this.view.state === 'unknown') { return '安装结果待核对，请检查本机版本。'; }
    if (this.view.busy && !this.view.state) { return '正在检查更新…'; }
    if (this.view.state === 'installed') { return '电脑已确认安装，请重新打开应用核对。'; }
    if (this.view.build && this.view.build <= this.installed) { return '已是最新版本'; }
    if (!this.view.seq) { return '通过当前电脑检查更新。'; }
    if (!this.view.compatible) { return '当前协议不兼容，请先在电脑上核对网关版本。'; }
    if (this.view.state === 'failed') { return '准备失败，请在电脑上核对下载、原签名和 HDC 连接。'; }
    if (this.view.state === 'ready') {
      return this.view.authorized ? '安装包已在电脑上校验完成。' : '需要电脑授权。请使用原密钥为此设备授权签名。';
    }
    if (this.view.state === 'downloading') { return '电脑正在下载 ' +
      WorkspacePreferences.bytes(this.view.received) + ' / ' + WorkspacePreferences.bytes(this.view.size); }
    return this.view.skipped ? '已跳过此版本' : '有新版本可用';
  }

  @Builder
  private gatewayOptions() {
    Text('电脑网关').fontColor($r('app.color.ink')).fontSize(TypeScale.body).fontWeight(TypeScale.bodyWeight)
    if (this.view.computer.current) { this.note('当前版本 ' + this.view.computer.current) }
    if (this.view.computer.issue) {
      this.note(this.view.computer.issue)
    } else if (this.view.computer.seq) {
      if (this.view.computer.build <= this.view.computer.installed) {
        this.note('网关已是最新版本')
      } else if (!this.view.computer.compatible) {
        this.note('请在电脑上检查网关兼容性。')
      } else if (this.view.computer.state === 'downloading') {
        this.note('电脑正在下载 ' + WorkspacePreferences.bytes(this.view.computer.received) +
          ' / ' + WorkspacePreferences.bytes(this.view.computer.size))
      } else if (this.view.computer.state === 'ready') {
        this.note('网关 ' + this.view.computer.version + ' 已下载。请在电脑命令行确认升级。')
      } else {
        if (this.view.computer.state === 'failed') { this.note('上次网关下载失败，可重新下载。') }
        ActionButton({ label: '下载网关 ' + this.view.computer.version + ' 到电脑', secondary: true,
          available: !this.view.busy && !this.view.pending, action: () => this.perform('gateway-download') })
      }
    }
    ActionButton({ label: '检查网关更新', secondary: true, available: !this.view.busy && !this.view.pending,
      action: () => this.perform('gateway-check') })
    this.note('只能在电脑命令行确认网关升级，不会从平板重启网关。')
  }

  build() {
    Scroll() {
      Column({ space: PageMetrics.control }) {
        Text('当前版本 ' + MobileIdentity.version() + '（' + this.installed + '）')
          .fontColor($r('app.color.ink')).fontSize(TypeScale.section).lineHeight(TypeScale.sectionLine)
        this.note(this.status())
        ActionButton({ label: this.checkLabel(), secondary: true, available: !this.view.busy,
          action: () => this.perform(this.checkStatus() ? 'status' : 'check') })
        if (this.view.build > this.installed) {
          Divider().color($r('app.color.separator'))
          Text('新版本 ' + this.view.version + '（' + this.view.build + '）')
            .fontColor($r('app.color.ink')).fontSize(TypeScale.section).lineHeight(TypeScale.sectionLine)
          this.note(WorkspacePreferences.bytes(this.view.size))
          if (this.view.state === 'downloading') {
            Progress({ value: this.view.received, total: this.view.size, type: ProgressType.Linear }).width('100%')
            if (!this.view.pending && this.view.compatible) {
              ActionButton({ label: '取消下载', secondary: true, available: !this.view.busy && !this.view.message,
                action: () => this.perform('cancel') })
            }
          } else if (this.view.compatible && !this.view.pending && ['idle', 'failed'].includes(this.view.state)) {
            ActionButton({ label: this.view.state === 'failed' ? '重新下载' : '下载到电脑', prominent: true,
              available: !this.view.busy && !this.view.message,
              action: () => this.perform('download') })
          } else if (this.view.compatible && !this.view.pending && this.view.state === 'ready') {
            ActionButton({ label: '安装更新', prominent: true, available: !this.view.busy && this.view.authorized && !this.view.message,
              action: () => this.perform('install') })
          }
          if (!this.view.pending) {
            ActionButton({ label: this.view.skipped ? '恢复此版本提醒' : '跳过当前版本', secondary: true, quiet: true,
              available: !this.view.busy, action: () => this.perform('skip') })
          }
        }
        if (this.view.device) {
          this.note(this.view.authorized ? '电脑已授权本机签名。安装时还需保持 HDC 调试连接。' :
            '首次安装前，请在电脑命令行授权本机签名。')
          Text('设备编号 ' + this.view.device).fontSize(TypeScale.note).lineHeight(TypeScale.noteLine)
            .fontColor($r('app.color.ink')).copyOption(CopyOptions.LocalDevice).wordBreak(WordBreak.BREAK_ALL)
        }
        if (this.view.notes) {
          Text('更新日志').fontColor($r('app.color.ink')).fontSize(TypeScale.body).fontWeight(TypeScale.bodyWeight)
          Text(this.view.notes).fontColor($r('app.color.ink')).fontSize(TypeScale.body).lineHeight(TypeScale.bodyLine)
            .wordBreak(WordBreak.BREAK_ALL).copyOption(CopyOptions.LocalDevice)
        }
        Divider().color($r('app.color.separator'))
        this.option('自动检查', 'auto', this.view.check)
        this.option('自动下载', 'downloadOption', this.view.download)
        this.note('只对当前电脑生效。自动下载会将新版应用保存到电脑，安装前仍需你确认。')
        Divider().color($r('app.color.separator'))
        this.gatewayOptions()
      }.alignItems(HorizontalAlign.Start).width('100%').constraintSize({ maxWidth: PageMetrics.roster }).padding(PageMetrics.inset)
    }.width('100%').layoutWeight(1).align(Alignment.Top)
  }
}
