'use strict';
const { test } = require('node:test');
const assert = require('node:assert/strict');
const { stripTypeScriptTypes } = require('node:module');
const fs = require('node:fs');
const vm = require('node:vm');
const source = file => fs.readFileSync('mobile/harmony/entry/src/main/ets/' + file + '.ets', 'utf8');
const message = source('pages/ReadingMessage').replaceAll('\r\n', '\n');
const reader = source('services/ArchiveReader').replace(/^import .*;$/gm, '').replaceAll('export ', '');
const component = message.slice(message.indexOf('export struct ReadingMessage'), message.indexOf('  @Builder')) +
  message.slice(message.indexOf('  item: ReadingRow'), message.indexOf('  @Builder\n  private executionText')) + '}';
const { ReadingMarkup, readingBlocks, ReadingRow, ReadingMessage } = vm.runInNewContext(
  stripTypeScriptTypes(source('services/ReadingCode').replaceAll('export ', '') + '\n' + reader + '\n' + component.replace('export struct', 'class').replace(/@(State|Prop) /g, '')) +
  '\n({ReadingMarkup,readingBlocks,ReadingRow,ReadingMessage})', {setTimeout,clearTimeout,reducedMotion:()=>false});

test('A07 A10 A15 native tables keep inline code, bold, escaped separators and Unicode selections', () => {
  const raw = ['## 接口 ##', '', '| **字段** | 例子 |', '| :--- | ---: |',
    '| `a_b` | 读 `x\\|y` 😀 |', '| plain | **中文** |'].join('\r\n');
  const sourceRow = new ReadingRow({ role: 'assistant', text: raw, turnStatus: 'completed' });
  const [heading, table] = sourceRow.presentation();
  assert.equal(table.kind, 'table');
  assert.equal(heading.visible, '接口');
  assert.deepEqual([...table.alignment], ['start', 'end']);
  assert.equal(table.cellBlocks[0][0].spans[0].kind, 'bold');
  const cell = table.cellBlocks[1][1];
  assert.equal(cell.visible, '读 x|y 😀');
  assert.equal(cell.spans[1].kind, 'code');
  const view = new ReadingMessage();
  view.allowQuote = true; view.item = sourceRow;
  view.selection(cell.visible, 2, 5); assert.equal(view.selected, 'x|y');
  view.selection(cell.visible, 6, 8); assert.equal(view.selected, '😀');
  assert.equal(sourceRow.text, raw);
  const stream = new ReadingMarkup();
  for (let i = 0; i <= raw.length; i++) {
    const part = raw.slice(0, i);
    assert.deepEqual(stream.update(part, false), readingBlocks(part), 'stream split ' + i);
  }
  assert.deepEqual(stream.update(raw, true), readingBlocks(raw));
});

test('A07 A10 Markdown preserves ambiguous tables, literal fences and heading punctuation', () => {
  for (const row of ['`a|b` | 2', '`incomplete | 2', '``nested`` | 2', 'a|b|c']) {
    const text = 'left | right\n--- | ---\n' + row;
    const [block] = readingBlocks(text);
    assert.equal(block.kind, 'text'); assert.equal(block.visible, text);
  }
  const code = '# title ###\n> > value\n| `item` | value |\n| --- | --- |';
  const blocks = readingBlocks('### C#\n> > 说明\n>> 同一层\n~~~md\n' + code + '\n~~~');
  assert.equal(blocks[0].visible, 'C#');
  assert.equal(blocks[1].indent, 1); assert.equal(blocks[1].visible, '说明\n同一层');
  assert.equal(blocks[2].kind, 'code'); assert.equal(blocks[2].text, code);
});

test('A07 A13 narrow text uses a line box large enough for inline code and reserves space for code copy while its language wraps', () => {
  const view = new ReadingMessage();
  view.bodySize = 10; view.codeSize = 28; view.leading = 1.45;
  const [heading, text, list, quote] = readingBlocks('# 标题 `id`\n无代码\n1. `code`\n> `quoted`');
  for (const block of [heading, list, quote]) assert.equal(view.proseLine(block), '40.6fp');
  assert.equal(view.proseLine(text), '14.5fp');
  view.bodySize = 32; view.codeSize = 8;
  assert.equal(view.proseLine(heading), '53.7fp');
  assert.match(message, /\.lineHeight\(this\.proseLine\(block\)\)/);
  assert.match(message, /\.lineHeight\(this\.proseLine\(cell\)\)/);
  assert.match(message, /this\.selection\(cell\.visible, start, end\)/);
  const header = message.slice(message.indexOf("Text(languageName(block.label))"), message.indexOf('ForEach(block.tokens()'));
  assert.match(header, /\.layoutWeight\(1\)[\s\S]*\.wordBreak\(WordBreak.BREAK_ALL\)/);
  assert.match(header, /ReadingAction\(\{ label: '复制代码', icon:[\s\S]*this\.copy\(block\.text\)/);
  assert.doesNotMatch(header, /\.flexGrow\(/);
});

test('A07 A10 large tables with many inline runs stay literal and oversized messages keep their original text', () => {
  const cell = Array.from({ length: 9 }, () => '`v`').join(' ');
  const source = ['a | b', '--- | ---', ...Array(6).fill(cell + ' | ' + cell)].join('\n');
  const [block] = readingBlocks(source);
  assert.equal(block.kind, 'text');
  assert.equal(block.visible, source);
  const larger = source.repeat(130);
  const [literal] = readingBlocks(larger);
  assert.equal(literal.kind, 'literal'); assert.equal(literal.visible, larger);
});

test('A07 A10 continuous Markdown keeps task states, typography and rules stable through streaming', () => {
  const text = ['发布记录', '======', '', '- [x] **更新** *界面*', '- [ ] ~~旧版~~', '', '* * *', '',
    '| 说明 | 样例 |', '| --- | --- |', '| *行内* | ~~~字面~~~ |'].join('\r\n');
  const blocks = readingBlocks(text);
  assert.deepEqual(Array.from(blocks, b => b.kind), ['heading', 'list', 'list', 'rule', 'table']);
  assert.equal(blocks[0].label, '#');
  assert.equal(blocks[1].label, '☑');
  assert.equal(blocks[1].visible, '更新 界面');
  assert.equal(blocks[1].spans.at(-1).kind, 'italic');
  assert.equal(blocks[2].label, '☐');
  assert.equal(blocks[2].spans[0].kind, 'strike');
  assert.equal(blocks[4].cellBlocks[1][0].visible, '行内');
  const stream = new ReadingMarkup();
  for (let i = 0; i <= text.length; i++) {
    const prefix = text.slice(0, i);
    assert.deepEqual(stream.update(prefix, false), readingBlocks(prefix), 'offset ' + i);
  }
  assert.deepEqual(stream.update(text, true), blocks);
  for (const raw of ['3 * 2 * 4', 'a*b*c', '**未结束', '*状态**', '~~未结束', '*嵌套 **强调** *', '[原文](https://example.invalid)']) {
    assert.equal(readingBlocks(raw)[0].visible, raw);
  }
});

test('A07 A12 file captions preserve visible selections, mixed emphasis, code and original copy through streaming', () => {
  const raw = '参见 **样例** [说明](<docs/说明 1.md#L12>) 与 `x`。\n\n![图示](visual/a.png)\n\n' +
    ':codex-file-citation{path="notes/test.md" purpose="复核"}';
  const row = new ReadingRow({ role: 'assistant', text: raw, turnStatus: 'completed' });
  const [line, image, citation] = row.presentation();
  assert.equal(line.visible, '参见 样例 说明 与 x。');
  assert.equal(line.spans.find(s => s.kind === 'link').reference, 'docs/说明 1.md#L12');
  assert.equal(image.spans[0].kind, 'image');
  assert.equal(image.spans[0].reference, 'visual/a.png');
  assert.equal(citation.visible, 'test.md');
  const view = new ReadingMessage();
  view.allowQuote = true; view.item = row;
  view.selection(line.visible, 6, 8); assert.equal(view.selected, '说明');
  assert.equal(row.text, raw);
  const stream = new ReadingMarkup();
  for (let i = 0; i <= raw.length; i++) {
    const prefix = raw.slice(0, i);
    assert.deepEqual(stream.update(prefix, false), readingBlocks(prefix));
  }
  for (const text of ['[网页](https://example.invalid/a.png)', '![图片](//example.invalid/a.png)',
    '[内容](data:image/png;base64,abc)', '![图片](file://server/a)', '[未完成](a.png', '\\[示例](doc.md)']) {
    assert.equal(readingBlocks(text)[0].visible, text);
  }
  const [inline, fenced] = readingBlocks('`![代码](a.png)` 和 [目录](docs)\n\n~~~md\n![示例](b.png)\n~~~');
  assert.equal(inline.spans.filter(s => s.reference).length, 1);
  assert.equal(inline.spans[0].kind, 'code'); assert.equal(fenced.spans.length, 0);
  const user = new ReadingRow({role: 'user', text: '**原文** [引用](note.md:17)'});
  assert.equal(user.presentation()[0].visible, '**原文** 引用');
});

test('A12 text preview preserves Unicode and highlights only the requested source line',()=>{
 const code=source('pages/ReadingDocument').split('@Component')[0].replace(/^import .*;$/gm,'').replaceAll('export ','');
 const DocumentLines=vm.runInNewContext(stripTypeScriptTypes(code)+'\nDocumentLines');
 const selected='x'.repeat(2047)+'😀'+'行'.repeat(2070);
 const view=new DocumentLines('top\r\n\n'+selected+'\nend',3);
 assert.equal(view.start,1);assert.equal(view.note,'第 3 行');
 assert.equal(view.parts.filter(p=>p.highlight).map(p=>p.text).join(''),selected);
 assert(view.parts.every(p=>p.text.length<=2048&&!/[\ud800-\udbff]$/.test(p.text)));
 assert.equal(view.parts.at(-1).text,'end');
 assert.match(new DocumentLines('one',2).note,/已没有/);assert.equal(new DocumentLines('',0).note,'空文件');
});

test('A07 A12 only visible, authorized image slots decode and late maps are released after dismissal', async () => {
  const code = source('pages/ReadingThumbnail').split('  build() {')[0].split('@Component')[1]
    .replace('export struct', 'class').replace(/@Prop @Watch\('changed'\) |@State /g, '') + '}';
  const decoded = Promise.withResolvers(), started = Promise.withResolvers();
  let releases = 0, cancelled = 0, reads = 0, decodes = 0, expiry;
  let identity = {};
  const map = { release: async () => { releases++; } };
  const PicturePreview = { decode(bytes, current, mime, longest) {
    assert(current()); assert.equal(mime, 'image/png'); assert.equal(longest, 800);
    decodes++; started.resolve(); return decoded.promise;
  }};
  const Thumbnail = vm.runInNewContext(stripTypeScriptTypes(reader + '\n' + code) + '\nReadingThumbnail', { PicturePreview, clearTimeout() {}, setTimeout(fn,ms) { assert.equal(ms,320);expiry=fn;return 1; } });
  const target = { image: true, project: '' };
  const slot = Object.assign(new Thumbnail(), {
    item: { file: () => target }, span: { kind: 'image', reference: 'a.png' },
    reader: () => ({ cancel: () => { cancelled++; }, currentReference: async () => {
      reads++; return { bytes: new Uint8Array(1), mime: 'image/png', imageIdentity:identity };
    } }), access: () => ({}), active: true
  });
  slot.changed(); assert.equal(reads, 0);
  slot.visible = true; target.project = 'a.png'; await slot.load(); assert.equal(reads, 0);
  slot.discard(); target.project = '';
  const pending = slot.load(); await started.promise;
  slot.aboutToDisappear(); decoded.resolve(map); await pending;
  assert.equal(cancelled, 1); assert.equal(releases, 1); assert.equal(slot.picture, null);
  slot.visible = true; await slot.load(); assert.equal(slot.picture, map);
  slot.visible=false;slot.changed();assert.equal(slot.picture,null);assert.equal(releases,1);
  slot.visible=true;await slot.load();assert.equal(reads,3);assert.equal(decodes,2);assert.equal(slot.picture,map);
  slot.visible=false;slot.changed();identity={};slot.visible=true;await slot.load();
  assert.equal(decodes,3);assert.equal(releases,2);
  slot.visible=false;slot.changed();expiry();assert.equal(releases,3);
  slot.visible=true;await slot.load();slot.visible=false;slot.changed();
  slot.active = false; slot.changed(); assert.equal(releases, 4); assert.equal(slot.picture, null);
  slot.aboutToDisappear(); expiry();assert.equal(releases, 4);
});

test('A12 padded comparison links and images trim Markdown padding without rewriting paths or raw copy',()=>{
  const raw='[真机对照]( /demo/evidence/live/index.html) · [记录](\t<docs/说明 1.md> )\n\n![前后]( /demo/before after.png )';
  const row=new ReadingRow({role:'assistant',text:raw});
  const [links,image]=row.presentation();
  assert.equal(links.visible,'真机对照 · 记录');
  assert.deepEqual(Array.from(links.spans.filter(s=>s.reference),s=>s.reference),['/demo/evidence/live/index.html','docs/说明 1.md']);
  assert.equal(image.spans[0].kind,'image');assert.equal(image.spans[0].reference,'/demo/before after.png');
  assert.equal(row.text,raw);
  for(const value of ['[网页]( https://example.invalid )','![外链]( //example.invalid/a.png )','[空](   )','[残缺]( /demo/a','[路径]( a\tb )']){
    assert.equal(readingBlocks(value)[0].visible,value);
  }
});

test('Native code colors preserve the source, copy offsets and a bounded fallback', () => {
  const content = require('node:fs').readFileSync('mobile/harmony/entry/src/main/ets/services/ReadingCode.ets', 'utf8');
  const { codeParts, languageName } = require('node:vm').runInNewContext(
    require('node:module').stripTypeScriptTypes(content.replaceAll('export ', '')) + '\n({ codeParts, languageName })');
  assert.equal(languageName('ts'), 'TypeScript');
  assert.equal(languageName('constructor'), 'constructor');
  const input = 'const 项目 = "代码";\nconst edition = "限量 🚀"; // "comment"\n';
  const parts = codeParts(input, 'TypeScript');
  assert.equal(parts.map(p => p.text).join(''), input);
  assert.equal(parts.find(p => p.text === 'const').kind, 'keyword');
  assert.equal(parts.find(p => p.text === 'edition').kind, 'value');
  assert.equal(parts.find(p => p.text === '"限量 🚀"').kind, 'string');
  assert.equal(parts.at(-2).kind, 'comment');
  for (const [src, language] of [[input, 'unknown'], [input.repeat(900), 'ts'], ['let a = 1;'.repeat(100), 'js']]) {
    const parts = codeParts(src, language);
    assert.equal(parts.length, 1);
    assert.equal(parts[0].text, src);
  }
});

test('A07 live block keys retain code tokens, invalidate equal-length edits and detach a replaced listener safely',async()=>{
  const make=text=>new ReadingRow({key:'r',role:'assistant',turnId:'t',turnStatus:'inProgress',text});
  const initial='~~~ts\nconst n=1;\n~~~\n\nabc', live=make(initial).displayTail();
  const mount=()=>{const v=new ReadingMessage();v.item=live;v.aboutToAppear();return v;};
  const first=mount(), tokens=first.blocks[0].tokens(), keys=first.blockKeys.slice();
  assert.equal(tokens.map(p=>p.text).join(''),'const n=1;');
  const second=mount();first.aboutToDisappear();
  assert(live.appendTail(make(initial+' more text')));
  await new Promise(resolve=>setTimeout(resolve,95));
  assert.equal(second.blocks[0].tokens(),tokens);assert.equal(second.blockKeys[0],keys[0]);
  assert.notEqual(second.blockKeys[1],keys[1]);assert.equal(second.blocks[1].text,'abc more text');
  const before=second.blockKeys[1];
  second.publish(readingBlocks(initial+' MORE TEXT'));assert.notEqual(second.blockKeys[1],before);
  second.aboutToDisappear();assert.equal(live.onAppend,null);
});