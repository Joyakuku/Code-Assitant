'use strict';
const { test } = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const vm = require('node:vm');
const { stripTypeScriptTypes } = require('node:module');
const source = file => readFileSync('mobile/harmony/entry/src/main/ets/' + file + '.ets', 'utf8').replaceAll('\r\n', '\n');
const page = name => source('pages/' + name);
const service = name => source('services/' + name).replace(/^import .*;$/gm, '').replaceAll('export ', '');
function between(text, left, right) {
  const from = text.indexOf(left), to = text.indexOf(right, from + 1);
  assert(from >= 0 && to > from, left + ' to ' + right);
  return text.slice(from, to);
}
function component(name) {
  return between(page(name), 'export struct ' + name, '  @Builder\n').replace('export struct', 'class') + '}';
}
const sourceMessage = page('ReadingMessage'), processPage = page('ReadingProcess');
const logic = [
  service('ReadingCode'), service('ArchiveReader'), service('ComposerCommands'),
  between(service('NativeDraft'), 'function draftArray', 'function effortName'),
  between(service('NativeDraft'), 'class DraftFields', 'class NativeDraft'),
  between(service('NativeCommands'), 'function sameWriter', '// Each ledger'),
  'class Message {' + between(sourceMessage, '  item: ReadingRow', '  @Builder\n  private executionText') + '}',
  'class Page {' + between(page('ReadingPage'), '  private mayQuote()', '  initialAttempt:') + '}',
  between(processPage,'export struct ReadingProcess {','  build() {').replace('export struct','class')
    .replace(/@Watch\('[a-zA-Z]+'\) /g,'').replaceAll('@BuilderParam ','')+'}',
  between(processPage,'export struct ReadingProcessDetail {','  build() {').replace('export struct','class')
    .replace(/@Watch\('[a-zA-Z]+'\) /g,'')+'}',
  component('DraftPanel'), component('SideComposer')
].join('\n').replace(/@(State|Prop) /g, '');
const itemId = id => ({id, equals: value => value.id === id});
const { Message, ReadingRow, DraftFields, Page, ReadingProcess, ReadingProcessDetail, DraftPanel, SideComposer, goalSummary } = vm.runInNewContext(
  stripTypeScriptTypes(logic) + '\n({ Message, ReadingRow, DraftFields, Page, ReadingProcess, ReadingProcessDetail, DraftPanel, SideComposer, goalSummary })', {
    clearTimeout, setTimeout, reducedMotion: () => false,
    TextMenuItemId: {of: itemId}, TextAreaController: class {}, SessionTarget: class {provider = 'codex';}
  });
const copy = { content: '复制', id: itemId('copy') };
function surface(values = {}) {
  const row = new ReadingRow({ role: 'assistant', text: '甲甲😀甲甲', turnId: 'turn', key: 'row', version: 'one', ...values });
  const calls = [];
  const view = Object.assign(new Message(), {
    item: row, mounted: true, allowQuote: true, inputOpen: true, outputOpen: true, quoteGuard: () => () => true,
    quote: (item, text) => { calls.push([item.key, text]); return true; }
  });
  return { view, row, calls };
}
function select(view, text, part = '', icons = undefined) {
  const menu = view.selectionMenu(text, part, icons), items = menu.onCreateMenu([copy]);
  assert.equal(items[0], copy);
  assert.equal(menu.onMenuItemClick(copy, {start: 0, end: 1}), false);
  return {menu, items};
}
test('P0 28/52 native ranges preserve visible UTF-16 offsets, direction and exact whitespace without adding a footer', () => {
  const {view, row, calls} = surface();
  const {menu, items} = select(view, row.text);
  assert.equal(items.length, 2);
  for (const range of [{}, {start: -1, end: 1}, {start: 0, end: 7}, {start: 1, end: 1},
    {start: 3, end: 4}, {start: 0, end: 3}, {start: 0, end: 1.5}]) {
    assert.equal(menu.onMenuItemClick(items[1], range), true);
  }
  assert.deepEqual(calls, []);
  assert.equal(menu.onMenuItemClick(items[1], {start: 5, end: 2}), false); // Allow native dismissal.
  assert.equal(menu.onMenuItemClick(items[1], {start: 0, end: 2}), true); // Already consumed.
  assert.deepEqual(calls, [['row', '😀甲']]);
  const code = '  a😀\r\n  b  ';
  const other = select(view, code);
  other.menu.onMenuItemClick(other.items[1], {start: 0, end: code.length});
  assert.deepEqual(calls.at(-1), ['row', code]);
  assert.doesNotMatch(sourceMessage, /ReadingAction\(\{ label: '引用所选文字'/);
  for (const expr of ["this.selectionText(block), '', this.selectionIcons(block)", 'block.text',
    "this.selectionText(cell), '', this.selectionIcons(cell)"]) {
    assert(sourceMessage.includes('.editMenuOptions(this.selectionMenu(' + expr + '))'));
  }
  for (const role of ['user', 'event', 'reasoning']) {
    const other = surface({role});
    assert.equal(select(other.view, other.row.text).items.length, 1);
  }
});
test('P3 52/108 only synthetic file icons disappear from native ranges; original object characters and offsets survive', () => {
  const raw='😀\uFFFC**[甲](doc/a:4)**文\uFFFC[乙](doc/b#L5)尾';
  const {view,row,calls}=surface({text:raw});
  const block=row.presentation()[0], decorated=view.selectionText(block), icons=view.selectionIcons(block);
  assert.equal(decorated,'😀\uFFFC\uFFFC甲 (line 4)文\uFFFC\uFFFC乙 (line 5)尾');
  assert.deepEqual([...icons],[3,16]);
  const expected=(from,to)=>decorated.split('').filter((_,i)=>i>=from&&i<to&&!icons.includes(i)).join('');
  for(let a=0;a<=decorated.length;a++)for(let b=a;b<=decorated.length;b++){
    const text=a===1||b===1?'':expected(a,b);
    assert.equal(view.selectedPart(decorated,a,b,icons),text);
    assert.equal(view.selectedPart(decorated,b,a,icons),text);
  }
  let protections=0, extractions=0;
  view.protectSelection=()=>protections++;
  const selectedPart=view.selectedPart.bind(view);
  view.selectedPart=(...args)=>{extractions++;return selectedPart(...args);};
  for(let i=decorated.length;i>1;i--)view.selection(decorated,i,0);
  assert.equal(protections,decorated.length-1);assert.equal(extractions,0);
  const {menu,items}=select(view,decorated,'',icons);
  assert.equal(menu.onMenuItemClick(items[1],{start:3,end:4}),true);
  assert.equal(calls.length,0);
  assert.equal(menu.onMenuItemClick(items[1],{start:decorated.length,end:0}),false);
  assert.equal(extractions,2);
  assert.deepEqual(calls,[['row',block.visible]]);assert.equal(row.text,raw);
  assert.equal(view.selectedPart(raw,0,raw.length),raw);
  for(const flag of ['inlineStep','previewOnly']){
    view[flag]=true;assert.equal(view.selectionText(block),block.visible);
    assert.equal(view.selectionIcons(block),undefined);view[flag]=false;
  }
  const code='command \uFFFC\n\n\uFFFCoutput';
  assert.equal(view.selectedPart(code,0,code.length),code);
  const literal=surface();assert.equal(literal.view.selectedPart(code,0,code.length),code);
});
test('P0 24/25 command input and output are disjoint in both wrapped and horizontal views', () => {
  const {view, row, calls} = surface({role: 'activity', kind: 'commandExecution', text: '😀ls\n\n输出\n结尾',
    activityInputLength: 3, activityOutputOffset: 5});
  assert.equal(row.input, '😀ls');
  assert.equal(row.output, '输出\n结尾');
  assert.equal((sourceMessage.match(/\.editMenuOptions\(this\.selectionMenu\(text, part\)\)/g) || []).length, 2);
  const input = select(view, row.input, 'input'), output = select(view, row.output, 'output');
  assert.equal(input.items[2].content, '引用命令');
  assert.equal(output.items[1].content, '引用所选输出');
  assert.equal(output.items.length, 2);
  assert.equal(calls.length, 0);
  input.menu.onMenuItemClick(input.items[2], {start: 1, end: 1});
  output.menu.onMenuItemClick(output.items[1], {start: 3, end: 5});
  assert.deepEqual(calls, [['row', '😀ls'], ['row', '结尾']]);
  const current = select(view, row.input, 'input');
  // The old tool-part preferences cannot hide command details.
  view.inputChoice = false; view.outputChoice = false;
  current.menu.onMenuItemClick(current.items[2], {});
  assert.equal(calls.length, 3);
  assert.equal(select(view, row.output, 'output').items.length, 2);
  const block = between(sourceMessage, 'else if (this.item.command && !this.previewOnly)', 'else if (this.item.split && !this.previewOnly)');
  assert.match(block, /this\.commandText\(this\.item\.input, 'input'\)/);
  assert.match(block, /运行结果[\s\S]*this\.commandText\(this\.item\.output, 'output'\)/);
  assert.doesNotMatch(block, /togglePart|commandPart|partOpen/);
  row.truncated = true; view.inputChoice = true;
  assert.equal(select(view, row.input, 'input').items.length, 2);
});
test('P0 24/25 an obsolete row, collapsed segment, failed insertion or new detail cannot close the wrong sheet', () => {
  const {row} = surface(), group = {rows: [row]}, accepted = [];
  const item = {turn: row.turn, key: 'owner'};
  let panel;
  const cell = Object.assign(new ReadingProcess(), {item, groups: [group], revealed: true, inspection: () => panel});
  const detail = Object.assign(new ReadingProcessDetail(), {detailGuard: () => () => true,
    register: actions => { panel = actions; return () => {panel = null;}; },
    owns: (owner, segment) => owner === item && segment === item && cell.revealed && !cell.waiting && cell.groups.includes(group),
    allowQuote: true, quote: (step, text) => { accepted.push([detail.part.key, step.key, text]); return true; }});
  detail.aboutToAppear(); cell.showDetail(group,row);
  for (const change of [{revealed: false}, {waiting: true}, {groups: []}, {allowQuote: false}]) {
    const target = 'allowQuote' in change ? detail : cell;
    const before = {...target}; Object.assign(target, change);
    assert.equal(detail.quoteDetail(row, '保留'), false); assert.equal(detail.selected, row);
    Object.assign(target, before);
  }
  assert.equal(detail.quoteDetail({...row}, '旧行'), false);
  assert.equal(detail.quoteDetail(row, '原文'), true);
  assert.equal(detail.selected, null); assert.deepEqual(accepted, [['owner', 'row', '原文']]);
});
test('P0 52 same-length edits, version changes, revocation, detach and source replacement invalidate an open menu', () => {
  for (const revoke of [
    ({row}) => {row.text = '甲甲😀乙乙';}, ({row}) => {row.version = 'two';},
    ({view}) => {view.allowQuote = false;}, ({view}) => {view.mounted = false;},
    ({view}) => {view.ownsRow = () => false;}, ({view}) => {view.item = {...view.item};}
  ]) {
    const state = surface(), {menu, items} = select(state.view, state.row.text);
    revoke(state);
    menu.onMenuItemClick(items[1], {start: 4, end: 6});
    assert.equal(state.calls.length, 0);
  }
});
test('P0 52 more offers complete answer, copy and explicit selection, with no partial whole answer or stale owner', () => {
  const {row, view, calls} = surface();
  row.answer = '第一段\n\n😀 第二段';
  view.openAnswer(); assert.equal(calls.length, 0);
  view.answerAction('select'); view.answerPart = view.selectedPart(row.answer, 7, 5);
  view.answerAction('quote'); assert.deepEqual(calls.pop(), ['row', '😀']);
  view.openAnswer(); view.answerAction('quote'); assert.deepEqual(calls.pop(), ['row', row.answer]);
  let copied = ''; view.copy = text => {copied = text;};
  view.openAnswer(); view.answerAction('copy'); assert.equal(copied, row.answer);
  view.openAnswer(); row.answer = '另一段\n\n😀 第二段'; view.answerAction('quote');
  for (const field of ['truncated', 'chunkFailure']) {
    row[field] = true; view.openAnswer(); assert.equal(view.answerOpen, false); row[field] = false;
  }
  assert.equal(calls.length, 0);
});
test('P0 61/66/75/79/275 menu guards bind the main editor, side ancestry, offline owner and return epoch', () => {
  const main = {verifiedSession: 'abc', page: {session: 'abc'}, binding: 'bound', draftAccount: 'account',
    draftGateway: 'gateway', directory: 'scope', writerScope: 'writer', canCompose: true, attachEpoch: 2};
  for (const side of [false, true]) {
    const proof = side ? {...main, sideParent: 'parent', parentAccount: 'master', sideEditable: true} : {...main};
    const owner = Object.assign(new Page(), {proof, route: {session: 'abc'}, side, canPrepend: true, attached: true,
      snapshot: true, presented: true, composeReady: !side, sideReady: side, currentInput() {return this.proof;}});
    const current = owner.quoteGuard();
    assert.equal(current(), true);
    for (const key of ['writerScope', 'draftAccount', 'draftGateway', 'directory', 'binding', 'attachEpoch',
      ...(side ? ['parentAccount', 'sideParent'] : [])]) {
      owner.proof = {...proof, [key]: 'changed'}; assert.equal(current(), false, key);
    }
    for (const patch of [{denied: true}, side ? {sideEditable: false} : {canCompose: false}]) {
      owner.proof = {...proof, ...patch}; assert.equal(current(), false);
    }
    owner.proof = {...proof}; assert.equal(current(), true);
    owner.initialPage = {}; assert.equal(current(), false);
  }
  const local = Object.assign(new Page(), {draft: {quotable: () => true}, currentInput: () => null,
    snapshot: false, side: false, route: {session: 'local'}, presented: true, attached: true});
  const current = local.quoteGuard(); assert.equal(current(), true);
  local.draft = {quotable: () => true}; assert.equal(current(), false);
});
test('P0 52/75 persisted drafts retain Unicode and selection, reject duplicate, empty and oversized quotes, accept eight', () => {
  const fields = new DraftFields();
  fields.text = '> 手写\n原稿'; fields.select(1, 2);
  assert.equal(fields.quotes.length, 0);
  fields.addQuote('  😀\n b', 'source', 'codex');
  assert.equal(fields.serialized(), '>   😀\n>  b\n\n> 手写\n原稿');
  assert.throws(() => fields.addQuote('  😀\n b', 'other', 'codex'), /草稿中/);
  for (const [text, key] of [['   ', 's'], ['a'.repeat(100001), 's'], ['字', '']]) {
    assert.throws(() => fields.addQuote(text, key, 'codex'));
  }
  for (let i = 1; i < 8; i++) { fields.addQuote(String(i), 'source', 'codex'); }
  assert.throws(() => fields.addQuote('extra', 'source', 'codex'), /8/);
  const second = new DraftFields(fields.value());
  assert.equal(second.start, 1); assert.equal(second.end, 2); assert.equal(second.quotes.length, 8);
  second.quotes.splice(0); assert.equal(fields.quotes.length, 8); assert.equal(second.serialized(), fields.text);
});
function editor(status = 'active') {
  const fields = new DraftFields();
  fields.text = '进行中的草稿'; fields.select(2, 4);
  const model = {fields, plan: true, canGoal: true, composerVersion: 'version', goalStatus: status,
    goalObjective: '本次目标', files: [], skillIds: [], canQueue: () => true, onlineModes: () => ['send'],
    online: () => true, skillsEnabled: () => false};
  const panel = Object.assign(new DraftPanel(), {model, text: fields.text, active: true, changed: () => {}});
  panel.syncOptions();
  return {fields, model, panel};
}
test('P0 53–60 one unbroken status line hides completed and unavailable goals, and never consumes plan or draft on open', () => {
  for (const [state, label] of Object.entries({active: '进行中', paused: '已暂停', blocked: '受阻',
    usageLimited: '用量受限', budgetLimited: '预算受限', complete: '', missing: ''})) {
    const {panel, fields, model} = editor(state);
    assert.equal(panel.goalLine(), label);
    assert.equal(goalSummary(state, ' ', true, false), '');
    assert.equal(goalSummary(state, 'text', false, false), '');
    assert.equal(goalSummary(state, 'text', false, true), label);
    const before = fields.value();
    panel.chooseCommand('goal', panel.text, false);
    assert.equal(panel.commandSheet, 'goal');
    assert.equal(model.plan, true); assert.equal(panel.plan, true);
    assert.deepEqual(fields.value(), before);
    panel.closeSheet(); assert.equal(panel.goalLine(), label);
    panel.text = '/'; assert.equal(panel.goalLine(), '');
  }
});
test('P0 188 goal text conflicts disable editing before input, preserving the paused goal and compatible actions', () => {
  for (const field of ['files', 'skills', 'quotes']) {
    const {panel} = editor('paused');
    panel[field] = ['present']; panel.chooseCommand('goal', panel.text, false);
    assert.equal(panel.goalEditorReady(), false); assert.equal(panel.canAct('resume'), true);
    panel.objective = '改后的目标'; assert.equal(panel.canAct('edit'), false);
    panel[field] = []; assert.equal(panel.canAct('edit'), true);
    panel.objective = 'a'.repeat(4001); assert.equal(panel.canAct('edit'), false);
    panel.model.composerVersion = 'changed'; assert.equal(panel.goalEditorReady(), false);
  }
});
test('P0 198 goal uncertainty persists on dismissal without granting another write or using a message receipt', async () => {
  for (const failure of ['unknown', 'throw']) {
    const {panel, model, fields} = editor();
    const before = fields.value();
    let writes = 0;
    panel.composerAction = async () => {writes++; if (failure === 'throw') throw Error(); return failure;};
    panel.chooseCommand('goal', panel.text, false);
    await panel.executeCommand('pause'); panel.closeSheet();
    assert.equal(panel.goalLine(), '进行中'); assert.equal(panel.goalPending, true);
    panel.chooseCommand('goal', panel.text, false); await panel.executeCommand('pause');
    assert.equal(writes, 1); assert.equal(panel.commandSheet, '');
    assert.deepEqual(fields.value(), before); assert.equal(model.plan, true);
    model.composerVersion = 'new'; panel.syncOptions();
    assert.equal(panel.goalPending, false);
  }
});
test('P1 28/52 quoted chips follow the goal and preserve exact multi-quote drafts and matching identities', () => {
  const source = page('DraftPanel');
  assert(source.indexOf('ComposerGoal({') < source.indexOf('ComposerQuote({'));
  assert(source.indexOf('ComposerQuote({') < source.indexOf('TextArea({ text: this.text'));
  assert.match(source, /scrollable\(ScrollDirection.Horizontal\)/);
  assert.match(source, /Text\(this\.quotes\[this\.openQuote\]\['text'\] as string\)/);
  const controls = page('ComposerControls');
  const code = between(controls, 'export struct ComposerQuote', '  build() {').replace('export struct','class').replaceAll('@Prop ', '');
  const Chip = vm.runInNewContext(stripTypeScriptTypes(code + '}\nComposerQuote'));
  const chip = Object.assign(new Chip(), {numberLabel: 2, text: ' 原文   多行\r\n甲'});
  assert.equal(chip.summary(), '2 · 原文 多行 甲');
  chip.text = 'a'.repeat(59) + '😀';
  assert.equal(chip.summary(), '2 · ' + 'a'.repeat(59) + '…');
  assert.match(controls,/sys\.symbol\.xmark/);
  const {fields, model, panel} = editor();
  panel.writing = () => {};
  model.addQuote = (text,key) => fields.addQuote(text, key, 'codex');
  const texts = ['命令片段', '第二段\r\n原文  ', '第三段😀'];
  for (const [i,text] of texts.entries()) assert(panel.quote(text, 'id' + i));
  const [one, two, three] = panel.quotes;
  panel.displayQuote(1, two);
  assert.equal(panel.openQuote, 1); assert.equal(panel.quotes[1].text, texts[1]);
  panel.closeSheet(); assert.equal(panel.openQuote, -1);
  panel.remove(0, one); panel.remove(1, two); // an old callback cannot remove the new second quote
  assert.deepEqual(Array.from(fields.quotes, q => q.text), texts.slice(1));
  for (const invalid of [{...two, source: 'other'}, {...two, provider: 'dsh'}, {...two, text:'过期'}]) {
    panel.displayQuote(0, invalid); panel.remove(0, invalid);
    assert.equal(panel.openQuote, -1); assert.equal(fields.quotes.length, 2);
  }
  for (const blocked of ['paused','review','editing','sending']) {
    panel[blocked] = true; panel.remove(0, two);
    assert.equal(fields.quotes.length, 2); panel[blocked] = false;
  }
  panel.remove(1, three); panel.remove(0, two);
  assert.equal(fields.quotes.length, 0);
  assert.equal(fields.text, '进行中的草稿'); assert.equal(fields.start, 2); assert.equal(fields.end, 4);
});
test('P0 75 shared quote rows never remain after the last main or side removal', () => {
  for (const name of ['DraftPanel', 'SideComposer']) {
    const src = page(name);
    assert.match(src, /if \(this\.quotes\.length\) \{\s+Scroll\(\)/);
    assert(src.indexOf('ComposerQuote({') < src.indexOf('TextArea({ text: this.text'));
  }
  const {fields, model, panel} = editor(), sideFields = new DraftFields();
  model.addQuote = (text, key) => fields.addQuote(text, key, 'codex');
  const side = Object.assign(new SideComposer(), {active: true, visible: () => true, model: {fields: sideFields}});
  assert.equal(panel.quote('正文', 'one'), true);
  assert.equal(side.quote('侧聊', 'two'), true);
  assert.equal(fields.quotes[0].text, '正文'); assert.equal(sideFields.quotes[0].text, '侧聊');
  side.paused = true; assert.equal(side.quote('撤权', 'three'), false); side.remove(0);
  assert.equal(sideFields.quotes.length, 1);
  side.paused = false; side.remove(0); panel.remove(0);
  assert.equal(side.quotes.length, 0); assert.equal(panel.quotes.length, 0);
});
