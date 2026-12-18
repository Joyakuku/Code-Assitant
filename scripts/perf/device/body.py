"""Inject only synthetic timeline fixtures into the disposable ArkUI debug project."""
from hashlib import sha256
import json
from pathlib import Path
import sys

here = Path(__file__).resolve().parent
repo = here.parents[2]
sys.path.insert(0, str(repo))
from bridge.features.sessions import sync
from bridge.features.sessions.timeline import Timeline


def fixture(size):
    unit = '汉字 e\u0301 👩‍💻 检验。' * 23 + '\n\n'
    head = 'LABHEAD\n\n# 标题\n\n**强调** 和 `值`\n\n~~~ts\nlet i = 0\n~~~\n\n|甲|乙|\n|---|---|\n|1|2|\n\n'
    tail = '\n\nLABTAIL🚩'
    source = head + (unit * (1 + size // len(unit)))[:size - len(head) - len(tail)] + tail
    assert len(source) == size
    timeline = Timeline()
    timeline.update({'sequence': 1, 'turns': [{'id': 'fixture', 'status': 'completed', 'messages': [
        {'id': 'q', 'role': 'user', 'kind': 'userMessage', 'text': 'Q'},
        {'id': 'a', 'role': 'assistant', 'kind': 'agentMessage', 'phase': 'final_answer', 'text': source}
    ]}]}, conversation=True)
    page = sync.read(timeline, 'recent')
    row = page['rows'][-1]
    assert row['truncated']
    frames = {}
    offset = 0
    while offset is not None:
        part = sync.read(timeline, 'body', key=row['key'], version=row['version'], offset=offset, wide=True)
        assert part['bodyLength'] == size and part['offset'] == offset
        frames[str(offset)] = part
        offset = part['next']
    assert ''.join(p['text'] for p in frames.values()) == source
    return {'page': {'id': 'fixture', 'rows': page['rows'], 'turns': []}, 'frames': frames,
            'digest': sha256(source.encode()).hexdigest(), 'size': size}


def inject(root):
    pages = root.resolve()/'entry/src/main/ets/pages'
    if pages.resolve() == (repo/'mobile/harmony/entry/src/main/ets/pages').resolve():
        raise ValueError('expected disposable project')
    def patch(name, old, new):
        path = pages/(name+'.ets')
        text = path.read_text()
        if text.count(old) != 1 or path.is_symlink():
            raise ValueError('unknown source layout')
        path.write_text(text.replace(old,new))
    samples = [json.dumps(fixture(n), ensure_ascii=False, separators=(',', ':')) for n in (6001,65537)]
    template = (here/'BodyLab.ets.in').read_text()
    with (pages/'BodyLab.ets').open('x') as out:
        out.write(template.replace('/*fixtures*/[]', json.dumps(samples,ensure_ascii=False)))
    patch('ReadingMessage','  private copy(text:', '''  captureCopy: ((text: string) => void) | null = null;
  private copy(text:''')
    patch('ReadingMessage','    const prompt = this.getUIContext().getPromptAction();', '''    if (this.captureCopy) { this.captureCopy(text); return; }
    const prompt = this.getUIContext().getPromptAction();''')
    patch('WorkspacePage','import { GatewayHttp }',"import { BodyLab } from './BodyLab';\nimport { GatewayHttp }")
    patch('WorkspacePage','          Text(this.content).fontColor', '''          if (this.section === '本次运行耗时') {
            BodyLab()
          } else {
          Text(this.content).fontColor''')
    patch('WorkspacePage',"""        }.width('100%').layoutWeight(1).align(Alignment.Top)
      } else {
        Row() {
          if (this.sideWidth || this.category < 0)""", """          }
        }.width('100%').layoutWeight(1).align(Alignment.Top)
      } else {
        Row() {
          if (this.sideWidth || this.category < 0)""")


if __name__ == '__main__':
    inject(Path(sys.argv[1]))
