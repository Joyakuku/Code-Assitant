"""Instrument an extracted Harmony project. No changes to normal code or credentials."""
from pathlib import Path
import sys
here = Path(__file__).resolve().parent
root = Path(sys.argv[1]).resolve()
if root == (here.parents[2]/'mobile/harmony').resolve() or not (root/'tsnet/main.go').is_file():
    raise SystemExit('use a fresh disposable copy of mobile/harmony')
entry = root/'entry/src/main'
def patch(path, old, new):
    text = path.read_text()
    if text.count(old) != 1:
        raise ValueError('unrecognized project layout: '+path.name)
    path.write_text(text.replace(old,new))
for template, dest in [('lab.go.in',root/'tsnet/lab.go'),('NetworkLab.ets.in',entry/'ets/services/NetworkLab.ets')]:
    with dest.open('x') as out:
        out.write((here/template).read_text())
patch(root/'tsnet/main.go','ready func()) string {','ready func()) string {\n\tdefer bindLab(ctx,route)()')
patch(entry/'cpp/private_net.h','if (command == "stop") {','''if (command.rfind("lab-",0) == 0) {
                auto lab = reinterpret_cast<char *(*)(const char *)>(dlsym(library, "BridgeLab"));
                if (lab) {
                    char *value = lab(command.c_str());
                    if (value) { reply = value; free(value); }
                }
            } else if (command == "stop") {''')
reader=entry/'ets/services/OnlineReader.ets'
patch(reader,"import { SessionAction,", "import { NetworkLab } from './NetworkLab';\nimport { SessionAction,")
patch(reader,'  private readingImages:', '''  async measureLink(lab: NetworkLab, index: number, baseline: number): Promise<string> {
    const cookie = DeviceBinding.cookies(this.base), ticket = this.generation;
    const current = (): boolean => this.selected() && !this.side && this.account.status === 'valid' &&
      !!cookie && DeviceBinding.cookies(this.base) === cookie && this.generation === ticket;
    if (!current()) { throw new Error('closed'); }
    let csrf = '';
    const proof = new ReaderSnapshot();
    const enabled = await this.authenticate(cookie, async (path: string): Promise<ArchiveObject> => {
      if (!current() || path !== '/api/auth') { throw new Error('closed'); }
      const data = await this.http.json(this.base, path, cookie) as ArchiveObject;
      if (data['online'] !== false) { csrf = value(data, 'csrf'); }
      return data;
    }, proof);
    if (!enabled || !current() || !/^[a-zA-Z0-9_-]{32,128}$/.test(csrf) || !await this.bound() || !current()) {
      throw new Error('closed');
    }
    return lab.run(this.base, cookie, csrf, current, index, baseline);
  }
  private readingImages:''')
page=entry/'ets/pages/WorkspacePage.ets'
patch(page,'import { GatewayHttp }', "import { NetworkLab } from '../services/NetworkLab';\nimport { GatewayHttp }")
patch(page,'  private showInfo(license:', '''  private lab: NetworkLab | null = null;
  @State private measuring: boolean = false;
  private baseline: number = 0;
  private measured: boolean = false;
  private stopLab(): void {
    this.lab?.stop(); this.lab = null; this.measuring = false;
  }
  private async measureNetwork(index: number): Promise<void> {
    if (this.measuring || !this.online || !this.foreground || this.readingOnly || !this.settings ||
        this.section !== '本次运行耗时' || (index !== 0 && !this.measured)) { return; }
    this.measuring = true; this.content = '正在测量专用测试连接';
    const test = new NetworkLab();
    this.lab = test;
    try {
      const result = await this.online.projectReader().measureLink(test, index, this.baseline);
      if (this.lab !== test) { return; }
      this.content = result;
      if (!index) {
        const times: number[] = [];
        for (const line of result.split('\\n')) {
          const fields = line.split(',');
          if (fields[0] === 'warm' && fields[3] === '200') { times.push(Number(fields[2])); }
        }
        times.sort((a: number,b: number) => a - b);
        this.measured = times.length >= 10;
        if (this.measured) { this.baseline = Math.round((times[Math.floor((times.length - 1) / 2)] + times[Math.floor(times.length / 2)]) / 2); }
      }
    } catch { if (this.lab === test) { this.content = '测试连接不可用'; } }
    finally { if (this.lab === test) { this.stopLab(); } }
  }
  private showInfo(license:''')
patch(page,'this.foreground = active; this.syncRail();','if (!active) { this.stopLab(); } this.foreground = active; this.syncRail();')
patch(page,"if (this.section) { this.section = '';", "if (this.section) { this.stopLab(); this.section = '';")
patch(page,"          Text('本次保留最近", """          Flex({ wrap: FlexWrap.Wrap }) {
            ForEach(['W0','S1','S2','S3','S4','S5','S6','S7'], (name: string, index: number) => {
              ActionButton({ label: name, secondary: true, available: !this.measuring,
                action: () => { this.measureNetwork(index); } })
            })
          }.width('100%')
          Text('本次保留最近""")

# Optional matched comparisons on the real transport. Keep changes out of
# regular builds and never direct a real workspace request through a lab link.
if sys.argv[2:] == ['--pairs']:
    http = entry/'ets/services/GatewayHttp.ets'
    lab = entry/'ets/services/NetworkLab.ets'
    patch(http,'  private timeout: number;', '''  probeProxy: string = '';
  probeHandshakes: number = 0;
  probeBytes: number = 0;
  private timeout: number;''')
    patch(http,'    const proxy = PrivateNetwork.endpoint(base);',r'''    const normal = PrivateNetwork.endpoint(base);
    if (this.probeProxy && (path !== '/api/auth' || body !== undefined || consume ||
        !/^http:\/\/127\.0\.0\.1:[0-9]{4,5}$/.test(this.probeProxy))) { throw new Error('closed'); }
    const proxy = this.probeProxy || normal;''')
    patch(http,'collectTimeInfo: detail,','collectTimeInfo: true,')
    patch(http,'      status = response.statusCode;', '''      status = response.statusCode;
      if (path === '/api/auth') {
        this.probeBytes += bytes;
        if (!response.timeInfo) { this.probeHandshakes = -1; }
        else if (this.probeHandshakes >= 0 && response.timeInfo.tlsHandshakeTimeMs > 0) { this.probeHandshakes++; }
      }''')
    patch(lab,'import { rcp }', "import { GatewayHttp, GatewayReadBatch } from './GatewayHttp';\nimport { rcp }")
    patch(lab,'  private alive:',(here/'ReadPairs.ets.in').read_text()+'  private alive:')
    patch(lab,'this.alive = false; this.close();','this.alive = false; this.readClient?.cancel(); this.close();')
    code = lab.read_text()
    start = code.index("      const first = await this.sample('cold');")
    end = code.index("      if (this.port) { this.lines.push('dials,",start)
    patch(lab,code[start:end],'''      if (!index) {
        if (await this.sample('cold') < 0) { throw new Error('closed'); }
        for (let i = 0; i < 12; i++) {
          if (!this.alive || !current() || await this.sample('warm') < 0) { throw new Error('closed'); }
        }
        this.close();
      }
      await this.compare(index);
''')
