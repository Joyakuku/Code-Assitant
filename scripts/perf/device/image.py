"""Measure the shipped PNG over the selected Serve connection in an extracted build."""
from hashlib import sha256
from pathlib import Path
import sys

here = Path(__file__).resolve().parent
repo = here.parents[2]
project = Path(sys.argv[1]).resolve()
if project == repo / 'mobile/harmony' or not (project / 'tsnet/main.go').is_file():
    raise SystemExit('use a disposable copy of mobile/harmony')
asset = '/client-icons/zcode.png' if sys.argv[2:] == ['--second'] else '/icon.png'
digest = sha256((repo / 'web' / asset[1:]).read_bytes()).hexdigest()
ets = project / 'entry/src/main/ets'
page = ets / 'pages/WorkspacePage.ets'
reader = ets / 'services/OnlineReader.ets'
http = ets / 'services/GatewayHttp.ets'


def replace(file, old, new):
    data = file.read_text()
    if data.count(old) != 1:
        raise ValueError('unexpected layout of ' + file.name)
    file.write_text(data.replace(old, new.replace('__DIGEST__', digest).replace('/icon.png', asset)))


def insert(file, before, template):
    source = (here / template).read_text()
    if template == 'ImageReader.ets.in' and 'matches: () => Promise<boolean>, reads:' not in file.read_text():
        source = source.replace('cookie, undefined, {}, undefined, reads)', 'cookie)').replace('current, verify, {});', 'current, verify);')
    replace(file, before, source + before)


replace(http, '  private timeout: number;', '''  testImage: number[] | null = null;
  private timeout: number;''')
replace(http, '    if (GatewayUrl.origin(base)', '''    const sample = this.testImage && path === '/icon.png' && !consume && body === undefined &&
      extra['X-Bridge-Preview'] === 'revalidate' && (!extra['If-None-Match'] ||
        extra['If-None-Match'] === '"sha256-__DIGEST__"');
    if (GatewayUrl.origin(base)''')
replace(http, "!path.startsWith('/api/')", "(!sample && !path.startsWith('/api/'))")
replace(http, "      headers['Cookie'] = cookie;", "      if (!sample) { headers['Cookie'] = cookie; }")
replace(http, "        const artifact = body", """        if (sample && key === 'X-Bridge-Preview') { continue; }
        if (sample && key === 'If-None-Match') { headers[key] = extra[key]; continue; }
        const artifact = body""")
replace(http, '      status = response.statusCode;', '''      status = response.statusCode;
      if (sample && this.testImage) {
        this.testImage[1] = status; this.testImage[2] = bytes; this.testImage[3] = GatewayHttp.now();
      }''')
replace(reader, 'import { SessionAction,', """import { systemDateTime } from '@kit.BasicServicesKit';
import { SessionAction,""")
insert(reader, '  private readingImages:', 'ImageReader.ets.in')
# The static icon carries no-cache, unlike private chat images. Only accept that
# policy for this exact fixed asset and tag, with a digest check after each read.
replace(reader, '    const allowed = !proof.temporary && (artifact ?', '''    const allowed = path === '/icon.png' ?
      !!this.http.testImage && policy === 'no-cache' && tag === '"sha256-__DIGEST__"' :
      !proof.temporary && (artifact ?''')
replace(page, 'import { GatewayHttp }', """import { image } from '@kit.ImageKit';
import { systemDateTime } from '@kit.BasicServicesKit';
import { PicturePreview } from '../services/PicturePreview';
import { GatewayHttp }""")
insert(page, '  private showInfo(license:', 'ImagePage.ets.in')
replace(page, 'this.foreground = active; this.syncRail();',
        'if (!active) { this.discardProbe(); } this.foreground = active; this.syncRail();')
replace(page, "if (this.section) { this.section = '';", "if (this.section) { this.discardProbe(); this.section = '';")
replace(page, "          Text('本次保留最近", "          this.probeControls()\n          Text('本次保留最近")
