'use strict';
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { spawnSync } = require('node:child_process');
const { stripTypeScriptTypes } = require('node:module');
const test = require('node:test');
const vm = require('node:vm');

const read = path => readFileSync('mobile/harmony/entry/src/main/ets/' + path + '.ets', 'utf8');
const page = read('pages/TurnShelf');
const controller = page.slice(page.indexOf('class PatchRows'), page.indexOf('  @Builder')) + '}';
const source = [read('services/ArchiveReader'), read('services/TurnReview'), controller].join('\n')
  .replace(/^import .*;$/gm, '').replaceAll('export ', '').replaceAll('@Component', '')
  .replace(/@(Prop|State) |@Watch\('[^']+'\) /g, '').replace('struct TurnDiffPanel', 'class TurnDiffPanel');
const { ReadingRow, ReadingRoute, ReadingPage, ReadingWindow, TurnReview, TurnPatch, TurnDiffPanel, planSteps } = vm.runInNewContext(
  stripTypeScriptTypes(source) + '\n({ReadingRow,ReadingRoute,ReadingPage,ReadingWindow,TurnReview,TurnPatch,TurnDiffPanel,planSteps})',
  { Scroller: class { scrollToIndex() {} }, ScrollAlign: { START: 0 } });

const project = spawnSync('python3', ['-B', '-c', String.raw`
import json
from bridge.features.sessions import sync
from bridge.features.sessions.model import normalize_item
from bridge.features.sessions.timeline import Timeline
from bridge.features.sessions.store import native_file_changes
files=native_file_changes([dict(type='fileChange',changes=[
  dict(path='files/第一.ets',diff='@@ -4,2 +8,2 @@\n 旧行\n-一\n+二\n'),
  dict(path='other.ets',diff='@@ -0,0 +1,2 @@\n+'+'🌍'*16002+'\n+done\n')])])
steps=[dict(step='读取目录', status='completed'),dict(step='核对写入',status='in_progress')]
tool=normalize_item(dict(type='dynamicToolCall',id='p',tool='update_plan',arguments=dict(plan=steps),
    result=dict(plan=[dict(step='工具输出不可信',status='completed')]),status='completed'))
turn=dict(id='turn',status='completed',fileChanges=files,fileChangesBasis='recorded',
    messages=[dict(id='u',kind='userMessage',role='user',text='test'),tool,
    dict(id='a',kind='agentMessage',role='assistant',phase='final_answer',text='done')])
t=Timeline()
t.update(dict(turns=[turn],sequence=1),conversation=True)
recent=sync.page(t,'recent',limit=40)
event=next(r for r in recent['rows'] if r['kind']=='fileChanges')
group=next(r for r in recent['rows'] if r['kind']=='processPage')
process=sync.process(t,key=group['key'])
activity=process['rows'][0]
def patch(index, offset=0):
 return sync.body(t,key=event['key'],version=event['version'],fileIndex=index,offset=offset)
print(json.dumps(dict(event=event,group=group,process=process,activity=activity,
 body=sync.body(t,key=activity['key'],version=activity['version']),first=patch(0),second=patch(1),end=patch(1,16000))))
`], { encoding: 'utf8' });
assert.equal(project.status, 0, project.stderr);
const data = JSON.parse(project.stdout);
const event = new ReadingRow(data.event);
const group = new ReadingRow(data.group, 'process');
const proof = (...rows) => ({ binding: {}, verifiedSession: 'session', page: { session: 'session', rows } });

test('P1 46 only verified records from the contiguous latest turn enter the passive review', () => {
  const row = record => new ReadingRow({turnId:'t', role:'user', ...record});
  const response=row({key:'reply',interaction:'response',text:'选项\n已确认'});
  const process=row({role:'process',key:'audit',processAlert:'approval',text:'权限请求'});
  const q=row({key:'q',text:'审批记录',originalQuestion:true});
  const previous=row({turnId:'other',key:'previous',interaction:'response',text:'上一轮'});
  const message=row({role:'assistant',key:'generic',text:'计划已执行'});
  const data=proof(previous,q,process,response,message);
  const approved={version:'a'.repeat(24),turn:'t',title:'已提交 · 仅本次允许',text:'命令'};
  data.confirmedReviews=[approved,approved,{...approved,turn:'prior',version:'b'.repeat(24)}];
  const records=new TurnReview(data).records;
  assert.equal(records.length,3);
  assert.match(records[0].title,/审批记录/);assert.match(records[1].title,/已提交回答/);
  assert.equal(records[2].text,'命令');
  for (const item of [{...data,activeTurn:'other'}, {...data,denied:true}, {...data,verifiedSession:'x'},
      {...data,page:{...data.page,cursor:'more'}}, {...data,page:{...data.page,gaps:true}},
      proof(q,message), proof(previous,q), proof(row({key:'incomplete',interaction:'response',text:'…',truncated:true}))]) {
    assert.equal(new TurnReview(item).records.length,0);
  }
});
test('A11 latest verified turn only, recorded and net counts remain distinct', () => {
  const summary = new TurnReview(proof(group, event));
  assert.equal(summary.basis(), '累计修改');
  assert.deepEqual([summary.added, summary.removed, summary.files.length], [3, 1, 2]);
  assert.equal(summary.files[0].path, 'files/第一.ets');
  assert.equal(new TurnReview(proof(new ReadingRow({ ...data.event, fileSummary: { ...data.event.fileSummary, basis: 'net' } }))).basis(), '净变更');
  const next = new ReadingRow({ role: 'user', turnId: 'next', text: 'new' });
  for (const value of [proof(event, next), proof(event, event), { ...proof(event), denied: true },
    { ...proof(event), activeTurn: 'other' }, { ...proof(event), verifiedSession: 'other' },
    proof(new ReadingRow({ ...data.event, fileSummary: { ...data.event.fileSummary, added: 99 } })),
    proof(new ReadingRow({ ...data.event, turnStatus: 'inProgress' }))]) {
    assert.equal(new TurnReview(value).change, null);
  }
});

test('A11 production process and body contain only explicitly identified plan inputs', async () => {
  const owner = proof(group, event), summary = new TurnReview(owner), calls = [];
  const reader = { read: async route => {
    calls.push(route.mode);
    if (route.mode === 'process') return { page: { session: 'session', rows: [new ReadingRow(data.activity)] } };
    return { page: new ReadingPage(route, data.body) };
  } };
  const tasks = await summary.tasks(owner, reader, () => true);
  assert.deepEqual(Array.from(tasks, item => [item.text, item.status]), [['读取目录', 'completed'], ['核对写入', 'in_progress']]);
  assert.deepEqual(calls, ['process', 'body']);
  const another = { read: async () => ({ page: { session: 'other', rows: [new ReadingRow(data.activity)] } }) };
  assert.equal((await summary.tasks(owner, another, () => true)).length, 0);
  assert.equal((await summary.tasks(owner, another, () => false)).length, 0);
});

test('A11 hidden Markdown examples, ordinary text, partial plans and unsupported statuses never become live tasks', () => {
  const value = { role: 'assistant', kind: 'plan', turnId: 't', text: '- [x] done\n~~~\n- [ ] example\n~~~\n- [ ] later' };
  assert.deepEqual(Array.from(planSteps(new ReadingRow(value)), task => task.text), ['done', 'later']);
  for (const overrides of [{ role: 'user' }, { kind: 'agentMessage' }, { truncated: true }, { turnId: 'history' }]) {
    assert.equal(planSteps(new ReadingRow({ ...value, ...overrides })).length, 0);
  }
  const todo = { role: 'activity', kind: 'todo/write', turnId: 't', text: JSON.stringify({ todos: [{ content: 'one', status: 'pending' }] }) };
  assert.equal(planSteps(new ReadingRow(todo))[0].label(), '待处理');
  assert.equal(planSteps(new ReadingRow({ ...todo, text: todo.text.replace('pending', 'unknown') })).length, 0);
});

test('A11 turn patches check the exact file, version, code point offset and hunk line numbers', () => {
  const patch = new TurnPatch();
  for (const changed of [{ key: 'other' }, { version: 'other' }, { fileIndex: 1 }, { offset: 8 }, { next: 1 }, { available: false }]) {
    assert(!patch.accept({ ...data.first, ...changed }, event, 0));
  }
  assert(patch.accept(data.first, event, 0)); assert.equal(patch.next, -1);
  assert.deepEqual(Array.from(patch.lines, line => [line.kind, line.before, line.after]),
    [['header', 0, 0], ['context', 4, 8], ['remove', 5, 0], ['add', 0, 9]]);
  assert(!patch.accept(data.first, event, 0));
  const long = new TurnPatch();
  assert(long.accept(data.second, event, 1)); assert.equal(long.next, 16000);
  assert.equal(long.lines.length, 1); assert(!long.accept(data.second, event, 1));
  assert(long.accept(data.end, event, 1)); assert.equal(long.lines.length, 3);
  assert.equal(long.lines[1].text, '+' + '🌍'.repeat(16002)); assert.equal(long.lines[2].after, 2);
});

test('A11 opening the panel is passive, switching files cancels only the obsolete request and invalidation clears the rows', async () => {
  let owner = proof(event), cancels = 0;
  const waits = [], panel = new TurnDiffPanel();
  panel.current = () => owner;
  panel.online = { projectReader: () => ({ cancel() { cancels++; }, turnPatch: (...args) => {
    const deferred = Promise.withResolvers(); waits.push({ args, ...deferred }); return deferred.promise;
  } }) };
  panel.aboutToAppear(); assert.equal(waits.length, 0);
  panel.toggle(0); panel.toggle(1); assert.equal(cancels, 1);
  assert.deepEqual(waits[1].args.slice(1), [event.key, event.version, 1, 0]);
  waits[0].resolve(data.first); await new Promise(setImmediate); assert.equal(panel.rows.totalCount(), 0);
  waits[1].resolve(data.second); await new Promise(setImmediate); assert.equal(panel.rows.totalCount(), 1);
  panel.load(); assert.equal(waits[2].args[4], 16000);
  owner = proof(event); panel.reconcile(); waits[2].resolve(data.end); await new Promise(setImmediate);
  assert.equal(panel.rows.totalCount(), 0); assert.equal(panel.selected, -1); assert.match(panel.error, /已更新/);
});

test('A11 finished process uses the last plan and never exposes a partial older version', async () => {
  const owner = proof(group), summary = new TurnReview(owner);
  const entry = (key, title) => new ReadingRow({ role: 'activity', kind: 'todo/write', turnId: 'turn',
    key, text: JSON.stringify({ todos: [{ content: title, status: 'pending' }] }) });
  const reader = { read: async route => ({ page: route.cursor ?
    { session: 'session', rows: [entry('last', 'current')] } :
    { session: 'session', next: '>first', rows: [entry('first', 'old')] } }) };
  assert.equal((await summary.tasks(owner, reader, () => true))[0].text, 'current');
  const truncated = { read: async () => ({ page: { session: 'session', next: '>one', rows: [entry('one', 'old')] } }) };
  assert.equal((await summary.tasks(owner, truncated, () => true)).length, 0);
});

test('A11 a negotiated pure command group never triggers a task scan or changes a previous plan key', async () => {
  const step = (key, version, planRevision) =>
    new ReadingRow({ ...data.group, key, version, stepsOnly: true, planRevision }, 'process');
  const empty = step('group', 'v1', '');
  const review = new TurnReview(proof(empty));
  assert.equal(review.sources.length, 0);
  let calls = 0;
  await review.tasks(proof(empty), {read: async () => { calls++; }}, () => true);
  assert.equal(calls, 0);
  const old = new TurnReview(proof(step('a','v1','a'.repeat(24)), empty));
  const newer = new TurnReview(proof(step('a','v2','a'.repeat(24)), step('b','v2','')));
  assert.equal(old.planKey, newer.planKey);
  assert.notEqual(old.planKey, new TurnReview(proof(step('a','v2','b'.repeat(24)))).planKey);
  assert.equal(new TurnReview(proof(group)).sources.length, 1);
});

test('P3 file change card aggregates only the file event, preserving the command row and source path', () => {
  const text = read('pages/ReadingProcess').split('export struct ReadingFileSummary {')[1].split('@Component')[0];
  const logic = text.split('  @Builder')[0].replace(/@(Prop|State) /g, '');
  const card = vm.runInNewContext(stripTypeScriptTypes('new (class Summary {' + logic + '})()'), {ReadingRow});
  card.item = event;
  assert.equal(card.total(true), 3);
  assert.equal(card.total(false), 1);
  for (const path of ['files/第一.ets', 'mixed/src\\第一.ets', '第一.ets']) {
    const split = card.split(path);
    assert.equal(path.slice(split), '第一.ets');
    assert.equal(path.slice(0, split) + path.slice(split), path);
  }
  assert.match(text, /role === 'event' && this\.item\.kind === 'fileChanges'.*changes\.length/);
  assert.match(text, /已编辑 [^\n]+ 个文件/);
  assert.match(text, /if \(this\.canOpen\)[\s\S]*?查看变更/);
  assert.match(text, /this\.item\.activityType === 'file-create'/);
  assert.doesNotMatch(text, /撤销|\.sessionAction\(/);
});

test('P3 file change card loses diff access on stale owner, stale event, history, auxiliary and interrupted pages', () => {
  const src = read('pages/ReadingPage');
  const methods = src.slice(src.indexOf('  private canOpenSummary('), src.indexOf('  private workspaceCommand('));
  const view = vm.runInNewContext(stripTypeScriptTypes('new (class SummaryHost {' + methods + '})()'), {TurnReview});
  const latest = proof(group, event);
  Object.assign(view, {turnRevision: 7, online: {}, attached: true, presented: true, canPrepend: true, initialProof: latest,
    proof: latest, route: {session: latest.verifiedSession}});
  assert(view.canOpenSummary(event, 7));
  assert(!view.canOpenSummary(event, 6));
  for (const key of ['readingOnly','interrupted','auxiliary','historyOpen','finding','turnDiff','queueOpen']) {
    view[key] = true; assert(!view.canOpenSummary(event, 7), key); view[key] = false;
  }
  for (const key of ['binding','draftGateway','draftAccount','directory','writerScope','sideParent','parentAccount']) {
    view.proof = {...latest, [key]:'another'};
    assert(!view.canOpenSummary(event, 7), key);
  }
  view.proof = latest;
  assert(!view.canOpenSummary({...event, version:'other'}, 7));
  assert(!view.canOpenSummary({...event, key:'other'}, 7));
  assert(!view.canOpenSummary({...event, turn:'other'}, 7));
  assert(!view.canOpenSummary({...event, kind:'commandExecution'}, 7));
  assert.match(src, /this\.canOpenSummary\(item, this\.turnRevision\) && this\.source\.contains\(item\)/);
});

test('P3 230 patch budget counts Unicode points only after verifying receipt and returns to the same summary', async () => {
  const last = {...data.first, offset:1999999, text:'🌍', available:true, next:null};
  const edge = new TurnPatch(); edge.next = 1999999;
  assert(edge.accept(last, event, 0)); assert(!edge.limited); assert.equal(edge.lines[0].text, '🌍');
  const invalid = new TurnPatch(); invalid.next = 1999999;
  assert(!invalid.accept({...last, version:'different', text:'ab'}, event, 0));
  assert(!invalid.limited); assert.equal(invalid.next, 1999999);
  const valid = new TurnPatch(); valid.next = 1999999;
  assert(valid.accept({...last, next:2000000},event,0));
  assert(valid.limited); assert.equal(valid.next,-1);
  const owner=proof(event), panel=new TurnDiffPanel();
  const requests=[];
  panel.current=()=>owner;
  panel.online={projectReader:()=>({cancel(){},turnPatch:async (...args)=>{
    requests.push(args);return {...last,text:'🌍🌍'};
  }})};
  panel.aboutToAppear();panel.selected=0;panel.patch.next=1999999;panel.more=true;
  await panel.load();assert.equal(panel.more,false);assert.match(panel.error,/补丁超过阅读上限/);
  await panel.load();assert.equal(requests.length,1);
  panel.showSummary(1);assert.equal(panel.selected,0);
  panel.showSummary(0);assert.equal(panel.selected,-1);assert.equal(panel.error,'');
  assert.equal(panel.review.change,event);assert.equal(requests.length,1);
  assert.match(page,/查看变更摘要/);
});

function summaryHost() {
  const src = read('pages/ReadingPage');
  const list = src.slice(src.indexOf('class ReadingSource '), src.indexOf('\n}', src.indexOf('class ReadingSource ')) + 2);
  const methods = src.slice(src.indexOf('  private canOpenSummary('), src.indexOf('  private workspaceCommand('));
  const shelf = page.slice(page.indexOf('export struct TurnShelf'), page.indexOf('  build()'))
    .replace('export struct TurnShelf', 'class TurnShelf').replace(/@(Prop|State) |@Watch\('[^']+'\) /g, '') + '}';
  const props = src.match(/TurnShelf\((\{ revision: this\.turnRevision,[\s\S]*?open: \(\) => \{ this\.turnDiff = true; \} \})\)/)[1];
  const card = src.match(/ReadingFileSummary\((\{ item: item, canOpen:[\s\S]*?this\.turnDiff = true; \} \} \})\)/)[1];
  const message = read('pages/ReadingMessage').replaceAll('\r\n', '\n');
  const logic = message.slice(message.indexOf('  item: ReadingRow'), message.indexOf('  @Builder\n  private executionText')) +
    message.slice(message.indexOf('  private copyAnswer()'), message.indexOf('  @Builder\n  private answerControls()'));
  const args = src.match(/ReadingMessage\((\{ ownsRow: \(\) => this\.ownsMessage\(item, after\)[\s\S]*?preview: [^\n]+\})\)/)[1];
  const quote = src.slice(src.indexOf('  private quoteRow('), src.indexOf('  private mayFork('));
  return vm.runInNewContext(stripTypeScriptTypes([list, shelf, 'class Message {',
    logic.replace(/@(Prop|State) /g, ''), '}', 'new (class SummaryHost {', quote,
    'message(item, after = null) { return Object.assign(new Message(), ' + args + '); }',
    methods, 'source = new ReadingSource();', 'create() { return Object.assign(new TurnShelf(), ' + props + '); }',
    'card(item) { return ' + card + '; }', '})()'].join('\n')), { TurnReview, ReadingRow, clearTimeout });
}

test('P3 one reachable latest change card replaces only the duplicate shelf action across scrolling and transient overlays', () => {
  const host = summaryHost();
  const latest = proof(event);
  Object.assign(host, { turnRevision: 7, online: {}, attached: true, presented: true, canPrepend: true, initialProof: latest,
    turnDiff: false, proof: latest, route: { session: latest.verifiedSession } });
  // LazyForEach can retain a display object when an equivalent proof arrives.
  const retained = new ReadingRow(data.event);
  host.source.items = [group, retained];
  const bar = host.create();
  bar.aboutToAppear();
  bar.tasks = [{ status: 'completed' }, { status: 'pending' }]; bar.expanded = true;
  const action = host.card(retained);
  assert(action.canOpen); assert(!bar.needsChangeButton());
  bar.showChanges(); assert(!host.turnDiff);
  host.first = 0; host.last = 0;
  assert(!bar.needsChangeButton(), 'scrolling the card out of view must not resize the reader');
  action.open(); assert(host.turnDiff); assert(!bar.needsChangeButton());
  host.turnDiff = false;
  for (const field of ['questionVersion', 'queueOpen', 'interrupted', 'previewBlock', 'imageName']) {
    host[field] = true; action.open(); assert(!host.turnDiff); assert(!bar.needsChangeButton()); host[field] = false;
  }
  host.proof = { ...latest, denied: true };
  action.open(); bar.showChanges(); assert(!host.turnDiff);
  host.proof = latest;
  for (const rows of [[], [{ ...retained, version: 'old' }], [{ ...retained, role: 'process' }],
      [{ ...retained, completed: false }], [{ ...retained, changes: [] }]]) {
    host.source.items = rows;
    action.open(); assert(!host.turnDiff, 'a detached card must not open the patch');
    assert(bar.needsChangeButton());
    bar.showChanges(); assert(host.turnDiff); host.turnDiff = false;
  }
  host.source.items = [retained]; host.auxiliary = true;
  assert(!host.card(retained).canOpen); assert(bar.needsChangeButton());
  bar.showChanges(); assert(host.turnDiff); host.turnDiff = false;
  assert.equal(bar.done(), 1); assert(bar.expanded);
  assert.match(page, /if \(this\.tasks\.length \|\| this\.needsChangeButton\(\)\)[\s\S]*?if \(this\.tasks\.length\)[\s\S]*?if \(this\.needsChangeButton\(\)\)/);
  bar.aboutToDisappear();
});

function answeredChange(host, text = '**已核对** [目录](docs/access.md)') {
  const q = new ReadingRow({ key: 'question', role: 'user', text: '测试', turnId: event.turn, turnStatus: 'completed' });
  const a = new ReadingRow({ key: 'final', version: 'reply-v', turnId: event.turn, role: 'assistant',
    kind: 'agentMessage', text, turnStatus: 'completed', phase: 'final_answer' });
  const card = new ReadingRow(data.event), latest = proof(q, a, card);
  const route = new ReadingRoute('recent', latest.verifiedSession);
  const window = new ReadingWindow(latest.page, route);
  const items = window.rows().flatMap(item => item.readingParts(false));
  const calls = [];
  Object.assign(host, { route, proof: latest, initialProof: latest, snapshot: true, online: {}, canPrepend: true,
    attached: true, presented: true, turnRevision: 3, mayQuote: () => true, mayFork: () => true, protectSelection() {},
    quoteGuard: () => () => true, quoteInput: (text, key) => { calls.push(['quote', key, text]); return true; },
    startFork: row => calls.push(['fork', row.key, row.version, row.turn]),
    motion: { paragraphs: { detach: () => assert.fail('footer detached the message animation') } } });
  host.source.update(items);
  host.source.answerPaths = () => [];
  const answer = host.source.getData(items.length - 2);
  assert.equal(answer.answer, text);
  return { calls, answer, card, latest, items, original: a };
}

test('P3 answer operations follow the verified file card without moving rows, replaying markup or changing their source', () => {
  const host = summaryHost(), { calls, answer, card, latest, items } = answeredChange(host);
  const body = host.message(answer), footer = host.message(answer, card);
  assert(body.deferAnswer && !body.actionsOnly);
  assert(footer.actionsOnly && !footer.deferAnswer);
  const order = items.map(row => [row.key, row.version, row.renderId]);
  assert.equal(host.answerBelowChange(card, 3)[0], answer);
  assert.equal(host.answerBelowChange(answer, 3)[0], answer);
  assert.equal(card.answer, '');
  footer.paint = () => assert.fail('an action-only mount must not parse or paint the reply again');
  footer.copy = text => calls.push(['copy', text]);
  footer.aboutToAppear();
  footer.copyAnswer(); footer.openAnswer(); footer.answerAction('quote');
  footer.openAnswer(); footer.answerAction('fork');
  assert.deepEqual(calls, [['copy', answer.answer], ['quote', answer.key, answer.answer],
    ['fork', answer.key, answer.version, answer.turn]]);
  footer.openAnswer();
  host.proof = { ...latest, binding: {} };
  footer.answerAction('quote'); footer.copyAnswer();
  assert.equal(calls.length, 3); assert(!footer.answerOpen);
  assert.deepEqual(items.map(row => [row.key, row.version, row.renderId]), order);
  for (const [i, item] of items.entries()) assert.equal(host.source.getData(i), item);
  footer.aboutToDisappear();
});

test('P3 preview, history, missing provenance, incomplete or separated events retain the original footer location', () => {
  const host = summaryHost(), { answer, latest, card } = answeredChange(host);
  const fallback = () => {
    assert.equal(host.answerBelowChange(card, 3).length, 0);
    assert.equal(host.message(answer).deferAnswer, false);
  };
  for (const [target, changes] of [
    [host, { initialPage: {}, auxiliary: true, historyOpen: true, finding: true, snapshot: false, canPrepend: false }],
    [latest.page, { gaps: true, cursor: 'past' }],
    [latest, { denied: true, activeTurn: 'other' }],
    [answer, { turn: 'earlier', truncated: true, chunkFailure: 1, completed: false, completionKnown: false,
      turnError: true, phase: 'commentary', answer: '', version: '' }],
    [card, { truncated: true, chunkFailure: 1, turnError: true, completed: false, changes: [], completionKnown: false }]
  ]) {
    for (const [name, value] of Object.entries(changes)) {
      const was = target[name]; target[name] = value; fallback(); target[name] = was;
    }
  }
  assert(!host.answerBelowChange(card, 2).length);
  latest.page.rows.splice(2, 0, group); fallback(); latest.page.rows.splice(2, 1);
  host.source.items.splice(2, 0, group); fallback(); host.source.items.splice(2, 1);
  assert.equal(host.answerBelowChange(card, 3)[0], answer);
  const message = read('pages/ReadingMessage');
  const sheet = message.slice(message.indexOf('  private answerSheet()'), message.indexOf('  private commandText('));
  assert.equal((sheet.match(/Text\(this\.answerText\)/g) || []).length, 1);
  assert.match(sheet, /else if \(this\.answerPicking\) \{\s*Text\(this\.answerText\)[\s\S]*?\.selection\(0, this\.answerText\.length\)/);
  assert.match(read('pages/ReadingPage'), /ReadingFileSummary\([\s\S]*?ForEach\(this\.answerBelowChange\(item, this\.turnRevision\)[\s\S]*?this\.message\(answer, item\)/);
});

test('P3 a split final answer grants one post-card toolbar and retains its original protocol key across warm refresh', () => {
  const host = summaryHost();
  const text = Array.from({ length: 42 }, (_, i) => '**段落** ' + i + ' 保留整个原文，包括格式和换行。').join('\n\n');
  const { calls, original, items, answer, card } = answeredChange(host, text);
  assert(items.length > 3 && answer.original === original);
  assert.equal(items.filter(row => row.answer).length, 1);
  assert.equal(host.answerBelowChange(card, 3)[0], answer);
  const toolbar = host.message(answer, card);
  toolbar.aboutToAppear();
  toolbar.openAnswer(); toolbar.answerAction('quote');
  assert.deepEqual(calls, [['quote', original.key, text]]);
  const firstRender = answer.renderId;
  host.turnRevision++;
  host.source.update(items);
  assert.equal(answer.renderId, firstRender);
  assert.equal(host.answerBelowChange(card, 4)[0], answer);
  toolbar.openAnswer();
  host.proof.page.rows[1] = { ...original, version: 'changed' };
  toolbar.answerAction('quote');
  assert.equal(calls.length, 1);
  assert.equal(host.answerBelowChange(card, 4).length, 0);
  toolbar.aboutToDisappear();
});
