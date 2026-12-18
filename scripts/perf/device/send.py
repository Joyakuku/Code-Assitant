"""Build a closed ArkUI composer test in a disposable project. No gateway or user archive."""
from pathlib import Path
import sys

here = Path(__file__).resolve().parent
root = Path(sys.argv[1]).resolve()
main = root / 'entry/src/main'
ets = main/'ets'
service = ets/'services'
page = ets/'pages'
if (root == (here.parents[2]/'mobile/harmony').resolve() or not (root/'tsnet/main.go').is_file()
        or (root/'build-profile.json5').exists() and 'signingConfigs' in (root/'build-profile.json5').read_text()
        and 'storePassword' in (root/'build-profile.json5').read_text()):
    raise SystemExit('use an unsigned disposable archive')


def replace(path, old, new):
    source = path.read_text()
    if source.count(old) != 1 or path.resolve() != path:
        raise ValueError('unrecognized fixture layout '+path.name)
    path.write_text(source.replace(old, new))


def splice(path, start, end, content):
    source = path.read_text()
    a = source.index(start)
    b = source.index(end, a)
    replace(path, source[a:b], content)


def probe(path):
    text = path.read_text()
    replace(path, text, "import { SendProbe } from '../services/SendProbe';\n" + text)


with (service/'SendProbe.ets').open('x') as out:
    out.write((here/'SendProbe.ets.in').read_text())
replace(page/'Index.ets', (page/'Index.ets').read_text(), (here/'SendPage.ets.in').read_text())
profile = main/'resources/base/profile/main_pages.json'
replace(profile,profile.read_text(),'{"src":["pages/Index"]}\n')
db = service/'ArchiveDatabase.ets'
replace(db, "name: 'offline-archive.db', securityLevel: relationalStore.SecurityLevel.S3, encrypt: true",
        "name: 'lab-volatile.db', securityLevel: relationalStore.SecurityLevel.S3, persist: false")
binding = service/'DeviceBinding.ets'
probe(binding)
splice(binding,'  static cookies(', '  static credential(', """  static cookies(base: string): string {
    if (base !== SendProbe.base) { throw new Error('closed'); }
    return SendProbe.cookie;
  }
""")
splice(binding,'  static async load(', '  static async install(', """  static async load(base: string): Promise<BindingValue | null> {
    return DeviceBinding.credential(DeviceBinding.cookies(base), 'codex_mobile_session');
  }
""")
http = service/'GatewayHttp.ets'
probe(http)
src = http.read_text()
first = src.index(' {\n',src.index('Promise<GatewayResponse>'))+3
replace(http,src[first:],"""    throw new Error('offline fixture');
  }
  async json(base: string, path: string, cookie: string, body?: string, extra: Record<string,string> = {}"""+
    (", operation?: GatewayOperation, reads?: GatewayReadBatch" if 'GatewayReadBatch' in src else "")+"""): Promise<Object> {
    return SendProbe.reply(base, path, cookie, body, extra);
  }
}
""")
controls = page/'ComposerControls.ets'
probe(controls)
replace(controls, ".accessibilityText('发送').onClick(() => { if (this.available) { this.action(); } })",
        ".id('lab-dispatch').accessibilityText('发送').onClick(() => { if (this.available) { SendProbe.click(); this.action(); } })")
editor = page/'ConversationInput.ets'
probe(editor)
replace(editor,'      if (status === \'blocked\' || status === \'waiting\') {',
        "      SendProbe.finish(status);\n      if (status === 'blocked' || status === 'waiting') {")
if '@State submitStatus:' in editor.read_text():
    for marker, slot in [('.accessibilityText(this.submitStatus)', 1),
                         ('.backgroundColor($r(\'app.color.composer\')).borderRadius(PageMetrics.inset)\n      }\n      if (this.pendingPreview || (this.following',2)]:
        first,*rest = marker.split('\n',1)
        replace(editor, marker, first+"""
          .onVisibleAreaChange([0.9], (visible: boolean, ratio: number) => {
            SendProbe.visible(this.getUIContext(), %d, visible, ratio);
          })""" % slot + ('\n'+rest[0] if rest else ''))
for bad in ['.fetch(', 'rcp.createSession(', 'PrivateNetwork.endpoint(']:
    assert bad not in http.read_text()
assert 'offline-archive.db' not in db.read_text()
assert 'WorkspacePage' not in (page/'Index.ets').read_text()
