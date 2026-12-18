"""Exercise LocalChat and NativeReadingPage in an unsigned disposable project."""
from pathlib import Path
import runpy

here = Path(__file__).resolve().parent
isolated = runpy.run_path(str(here / 'send.py'))
replace, page, service = (isolated[key] for key in ('replace', 'page', 'service'))
db = service / 'ArchiveDatabase.ets'
replace(db, "name: 'lab-volatile.db', securityLevel: relationalStore.SecurityLevel.S3, persist: false",
        "name: 'synthetic-startup-v1.db', securityLevel: relationalStore.SecurityLevel.S3, encrypt: true")
replace(db, '  async init(context:', """  async labClose(): Promise<void> {
    await this.store?.close();
    this.store = undefined;
  }
  async labDelete(context: common.Context): Promise<void> {
    await relationalStore.deleteRdbStore(context, 'synthetic-startup-v1.db');
  }
  async init(context:""")
index = page / 'Index.ets'
replace(index, index.read_text(), (here / 'StartupPage.ets.in').read_text())
with (service / 'StartupProbe.ets').open('x') as out:
    out.write((here / 'StartupProbe.ets.in').read_text())
message = page / 'ReadingMessage.ets'
replace(message, "import { reducedMotion }", "import { StartupProbe } from '../services/StartupProbe';\nimport { reducedMotion }")
replace(message, '.fontSize(this.headingSize(block)).lineHeight(this.proseLine(block))',
        """.fontSize(this.headingSize(block)).lineHeight(this.proseLine(block))
      .onVisibleAreaChange([0.0], (visible: boolean, ratio: number) => {
        if (visible && ratio > 0 && block.text === '末段🧭') { StartupProbe.seen(this.getUIContext()); }
      })""")
assert 'offline-archive.db' not in db.read_text()
assert 'WorkspacePage' not in index.read_text()
