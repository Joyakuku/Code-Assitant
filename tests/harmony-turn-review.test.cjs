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
const { ReadingRow, ReadingRoute, ReadingPage, TurnReview, TurnPatch, TurnDiffPanel, planSteps } = vm.runInNewContext(
  stripTypeScriptTypes(source) + '\n({ReadingRow,ReadingRoute,ReadingPage,TurnReview,TurnPatch,TurnDiffPanel,planSteps})',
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
