'use strict';
const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');
const { stripTypeScriptTypes } = require('node:module');
const read = file => fs.readFileSync('mobile/harmony/entry/src/main/ets/' + file + '.ets', 'utf8');
const src = read('services/ArchiveReader').replace(/^import .*;$/gm, '').replaceAll('export ', '');
const view = read('pages/ReadingProcess');
const segment = view.slice(view.indexOf('export struct ReadingProcess'), view.indexOf('  build() {'))
  .replace('export struct', 'class').replaceAll('@BuilderParam ', '').replace(/@Watch\('[a-zA-Z]+'\) /g, '').replace(/@(State|Prop) /g, '') + '}';
const api = vm.runInNewContext(stripTypeScriptTypes(src + '\n' + segment) +
  '\n({ReadingRow,ReadingWindow,ReadingPage,ReadingRoute,ProcessChoices,groupProcessSteps,foldReadingTurns,ReadingProcess})',
  { clearTimeout, setTimeout });
const { ReadingRow, ReadingWindow, ReadingPage, ReadingRoute, ProcessChoices, groupProcessSteps, foldReadingTurns } = api;
const q = { role: 'user', text: 'Question', turnStartedAt: 1700000000000 };
const task = { role: 'process', processCount: 9 };
const note = { role: 'assistant', phase: 'commentary', text: 'Processing' };
const final = text => ({ role: 'assistant', text, phase: 'final_answer', turnCompletedAt: 1700000061000 });
const changes = { role: 'fileChanges', kind: 'fileChanges', fileSummary: {
  count: 1, added: 8, removed: 3, files: [{ path: 'src/中文 name.ts', added: 8, removed: 3 }]
} };
function timeline(rows, gaps = false) {
  const route = new ReadingRoute('recent', 'session');
  const page = new ReadingPage(route, { id: 'session', turns: [], gaps, rows: rows.map((entry, i) =>
    ({ key: 'row-' + i, order: i, turnId: 't', turnStatus: 'completed', ...entry })) });
  return new ReadingWindow(page, route).rows();
}
test('one activity summary spans reasoning, file edits and commands until a context marker', () => {
  const step = (kind,key,extra={}) => new ReadingRow({key,role:'activity',kind,turnId:'t',text:key,status:'completed',...extra});
  const rows = [step('commandExecution','cmd1'),step('reasoning','thought'),
    step('fileChange','edit',{activityFiles:changes.fileSummary.files}),
    step('fileChange','edit2',{activityFiles:changes.fileSummary.files}),
    step('commandExecution','cmd2'),step('webSearch','lookup'),step('imageView','image'),
    step('contextCompaction','compact'),step('commandExecution','cmd3')];
  const owner = new ReadingRow({role:'process',key:'group',turnId:'t',processCount:rows.length});
  assert(owner.splitProcess(rows));
  assert.deepEqual(Array.from(owner.sections,part=>part.activityLabel || part.text),[
    '已编辑 1 个文件，已运行 2 条命令，已搜索网页 1 次，已查看 1 张图像','compact','已运行 1 条命令']);
  assert.deepEqual(Array.from(owner.sections[0].inlineSteps),rows.slice(0,7));
  const folded=foldReadingTurns(timeline([q,{role:'activity',kind:'contextCompaction'},final('结论')]),new ProcessChoices(),'main',true);
  assert.deepEqual(Array.from(folded,row=>row.role),['user','turnSummary','assistant']);
});

for (const session of ['main', 'side']) {
  test('A07 A15 ' + session + ' folds only preceding work, preserves final code, file totals and manual state', () => {
    const make = () => timeline([q, task, note, final('说明'), final('~~~js\n1 + 2\n~~~'), final('结论'), changes]);
    const rows = make(), choices = new ProcessChoices();
    const render = (source, key = session, online = true) => foldReadingTurns(source, choices, key, online);
    const closed = render(rows);
    assert.deepEqual(Array.from(closed, row => row.role), ['user', 'turnSummary', 'assistant', 'assistant', 'assistant', 'assistant', 'event']);
    const summary = closed[1];
    assert.equal(summary.text, '用时 1 分 1 秒');
    assert.equal(closed[2], rows[2]); assert.equal(closed[3], rows[3]); assert.equal(closed.at(-2).answer, '说明\n\n~~~js\n1 + 2\n~~~\n\n结论');
    assert.equal(closed.filter(row => row.answer).length, 1);
    assert.equal(closed.at(-1).changes[0].path, 'src/中文 name.ts');
    choices.chooseTurn(session, true, summary, true);
    const open = render(make());
    assert.equal(open.length, rows.length + 1);
    assert(open[1].turnOpen && open[2].turnOpen && open[3].turnOpen);
    assert.equal(render(make(), 'another')[1].turnOpen, false);
    assert.equal(render(make(), session, false)[1].turnOpen, false);
    choices.chooseTurn(session, true, open[1], false);
    assert.equal(render(make()).length, closed.length);
  });
  test('A07 A15 ' + session + ' folds a completed retry but keeps the failed command and commentary on expansion', () => {
    const choices = new ProcessChoices();
    const make = () => {
      const rows = timeline([q, { ...task, processAlert: 'failed', processCount: 3 }, final('结论')]);
      const step = (key, status) => new ReadingRow({ key, role: 'activity', kind: 'commandExecution', turnId: 't', status });
      assert(rows[1].splitProcess([step('failed', 'failed'), new ReadingRow({ ...note, key:'progress', turnId:'t' }), step('retry', 'completed')]));
      return rows;
    };
    const render = () => foldReadingTurns(make(), choices, session, true);
    const closed = render();
    assert.deepEqual(Array.from(closed, row => row.role), ['user','turnSummary','assistant']);
    assert.equal(closed[2].answer, '结论');
    choices.chooseTurn(session, true, closed[1], true);
    const open = render();
    assert.equal(open[2].sections[0].inlineSteps[0].status, 'failed');
    const panel = Object.assign(new api.ReadingProcess(), {item:open[2].sections[0],session});
    panel.aboutToAppear();
    assert.equal(panel.summary(),'已运行 1 条命令');
    assert.equal(panel.status(panel.item.inlineSteps[0]), '执行失败');
    panel.aboutToDisappear();
    assert.equal(open[2].sections[1].text, 'Processing');
    assert.equal(open[2].sections[2].inlineSteps[0].key, 'retry');
    assert.equal(open.filter(row => row.answer).length, 1);
    choices.chooseTurn(session, true, open[1], false);
    assert.equal(render().length, 3);
  });
  test('A07 A15 ' + session + ' retains same-turn user text and collapses answered records with the process', () => {
    const choices = new ProcessChoices();
    const rows = timeline([q, task, { ...q, originalQuestion:false, text:'补充说明' },
      { ...q, interaction:'response', text:'选择题\n已选' }, note, { ...final('结果'), phase:null, forkable:true }]);
    const closed = foldReadingTurns(rows, choices, session, true);
    assert.deepEqual(Array.from(closed, row => row.text), ['Question','用时 1 分 1 秒','补充说明','Processing','结果']);
    assert.equal(closed.at(-1).answer,'结果');
    choices.chooseTurn(session, true, closed[1], true);
    const open = foldReadingTurns(rows, choices, session, true);
    assert.deepEqual(Array.from(open.slice(2), row => row.key), Array.from(rows.slice(1), row => row.key));
    assert.equal(open[4].responseAnswer,'已选');
  });
  test('A10 A15 ' + session + ' does not fold interrupted, pending, incomplete or ambiguous turns', () => {
    for (const [rows, pending] of [
      [timeline([q, task, final('a')]), true], [timeline([q, task])], [timeline([q, task, final('a')], true)],
      [timeline([q, { ...task, processAlert: 'failed', turnError: true }, final('a')])],
      [timeline([q, { ...task, processAlert: 'unknown' }, final('a')])],
      [timeline([q, { ...task, processAlert: 'failed' }, final('a')]), true],
      [timeline([q, task, {...q, originalQuestion: false, turnId: 'other'}, final('a')])],
      [timeline([q, task, {...q, interaction: 'response', turnId: 'other'}, final('a')])],
      [timeline([q, { ...task, processAlert: 'approval' }, final('a')])],
      [timeline([q, { ...task, turnStatus: 'failed' }, final('a')])],
      [timeline([q, task, { ...final('a'), truncated: true }])],
      [timeline([q, task, { ...final('a'), turnCompletionKnown: false }])],
      [timeline([q, task, final('a'), note, final('b')])],
      [timeline([q, final('a'), note, final('b')])],
      [timeline([q, final('a'), final('b'), changes]), true],
      [timeline([q, final('a'), final('b')], true)],
      [timeline([q, final('a'), {...changes, turnCompletionKnown: false}])],
      [timeline([q, final('a'), {...changes, status: 'interrupted'}])]
    ]) {
      assert.equal(foldReadingTurns(rows, new ProcessChoices(), session, true, pending)
        .some(row => row.role === 'turnSummary'), false);
    }
  });
  test('A07 A15 ' + session + ' always times a complete contiguous answer without adding an empty disclosure', () => {
    const choices = new ProcessChoices();
    choices.turnExpanded = () => assert.fail('a timer has no expansion state');
    for (const parts of [[final('A')], [final('A'), final('B')]]) {
      for (const tail of [[], [changes]]) {
        const rows = timeline([q, ...parts, ...tail]);
        const rendered = foldReadingTurns(rows, choices, session, true);
        assert.equal(rendered.length, rows.length + 1);
        assert.equal(rendered[0], rows[0]); assert.equal(rendered[1].role, 'turnSummary');
        assert.equal(rendered[1].text, '用时 1 分 1 秒');
        assert.equal(rendered[1].timingOnly, true); assert.equal(rendered[1].turnOpen, false);
        rows.slice(1).forEach((row,i) => assert.equal(rendered[i + 2], row));
        assert.equal(rendered.at(-1-tail.length).answer, parts.map(part => part.text).join('\n\n'));
        if (tail.length) { assert.equal(rendered.at(-1).changes[0].path, 'src/中文 name.ts'); }
      }
    }
    const page = read('pages/ReadingPage');
    assert.match(page, /if \(item\.timingOnly\)\s*\{\s*Text\(item\.text\)[^}]*\}/);
    assert.match(page, /!this\.timeline \|\| item\.timingOnly \|\|/);
  });
}

test('A07 A15 valid clocks normalize equivalent endpoints, preserve offsets and time sub-second answers', () => {
  const check = (start, end, expected, extra = []) => {
    const rows = timeline([{...q, turnStartedAt:start}, {...final('A'), turnCompletedAt:end}, ...extra]);
    const shown = foldReadingTurns(rows, new ProcessChoices(), 'main', true);
    assert.equal(shown[1].timingOnly, true); assert.equal(shown[1].text, expected);
    assert.equal(shown[2], rows[1]);
  };
  check(1700000000000, 1700000000500, '用时不到 1 秒');
  check(1234, 1234, '用时不到 1 秒');
  check(1, 3661001.9, '用时 1 小时 1 分 1 秒');
  check(1700000000.25, 1700000060250, '用时 1 分', [
    {...changes,turnStartedAt:1700000000250,turnCompletedAt:'2023-11-14T22:14:20.250Z'}]);
  check('2024-02-29T23:59:59.250+08:00', '2024-02-29T16:00Z', '用时不到 1 秒');
  check('1970-01-01T00:00:01Z','1970-01-01T00:00:02Z', '用时 1 秒');
  check(null, undefined, '用时 1 分 1 秒', [{...changes,turnStartedAt:q.turnStartedAt,turnCompletedAt:1700000061}]);
});

test('A07 A15 ambiguous, mixed or invalid clocks never fabricate a duration or hide the answer', () => {
  const samples = [
    [1,1700000000000], [1700000000,123], [1,'1970-01-01T00:00:02Z'],
    ['2026-02-31T00:00:00Z','2026-03-05T00:00:00Z'],
    ['2025-02-29T00:00:00Z','2025-03-02T00:00:00Z'],
    ['2025-04-31T00:00:00Z','2025-05-02T00:00:00Z'],
    [1700000000000,'2026-01-01T00:00:00'], [1700000000000,'2026-01-01T24:00Z'],
    [1700000000000,'2026-01-01T00:00:00Z\n'], [1700000000000,'2026-01-01T00:00:00+24:00'],
    [1700000000000,1700000001000,{turnStartedAt:1700000000001}],
    [1700000000000,1700000001000,{turnCompletedAt:1700000001001}],
    [1,1001,{turnStartedAt:1,turnCompletedAt:'1970-01-01T00:00:01.001Z'}],
    [undefined,1], [1,null], [2000,1000], [1,253402300800000],
    ...[0,-1,0.5,NaN,Infinity,'1',true,{},'broken'].map(value=>[1,1001,{turnStartedAt:value}])
  ];
  for (const [start,end,extra] of samples) {
    const rows = timeline([{...q, turnStartedAt:start}, {...final('A'), turnCompletedAt:end}, {...changes, ...extra}]);
    const visible = foldReadingTurns(rows, new ProcessChoices(), 'main', true);
    assert.equal(visible.length, rows.length, String([start,end])); visible.forEach((row,i)=>assert.equal(row, rows[i]));
  }
  const rows = timeline([{...q, turnStartedAt:1}, task, final('A')]);
  const folded = foldReadingTurns(rows, new ProcessChoices(), 'main', true);
  assert.equal(folded[1].text, '思考与执行'); assert.equal(folded[1].timingOnly, false);
  assert.equal(folded.at(-1), rows.at(-1));
});

test('A07 A10 adjacent lookups, commands, file edits and failures retain their original step identities', () => {
  const command = (id, type, extra = {}) => new ReadingRow({ key: id, role: 'activity', turnId: 't', kind: 'commandExecution',
    text: 'in\n\nout', activityInputLength: 2, activityOutputOffset: 4, commandActions: [{ type }], ...extra });
  const step = command('1', 'read'), another = command('2', 'search');
  const edit = command('5', 'unknown', { activityFiles: [{ path: 'app.ets', added: 1, removed: 0 }] });
  const groups = groupProcessSteps([step, another, command('3', 'unknown'), command('4', 'other'),
    edit, command('6', 'read', { status: 'failed' }), command('7', 'read')]);
  assert.deepEqual(Array.from(groups, group => group.category), ['lookup', 'command', '', '', 'lookup']);
  assert.equal(groups[0].rows[1], another); assert.equal(groups[0].rows[0].input, 'in');
  assert.equal(groups[0].rows[0].output, 'out'); assert.equal(edit.changes[0].added, 1);
  assert.equal(command('8', 'read', { activityFiles: [{ path: 'x', added: -1, removed: 0 }] }).changes.length, 0);
  const choices = new ProcessChoices();
  choices.choosePart('main', true, step, 'input', true);
  choices.choosePart('main', true, step, 'output', false);
  assert.equal(choices.part('main', true, groups[0].rows[0], 'input'), true);
  assert.equal(choices.part('main', true, groups[0].rows[0], 'output'), false);
  assert.equal(choices.part('side', true, groups[0].rows[0], 'input'), undefined);
});

test('A07 A10 recent steps keep older alerts and split explicit user responses away from commands', async () => {
  const item = new ReadingRow({ role: 'process', key: 'g', turnId: 't', processCount: 9 });
  const steps = Array.from({ length: 9 }, (_, i) => new ReadingRow({ key: String(i), role: 'activity',
    turnId: 't', text: String(i), status: i ? 'completed' : 'failed' }));
  const segment = Object.assign(new api.ReadingProcess(), { item, session: 'main', online: true, visible: true, read: async () => steps });
  segment.aboutToAppear(); await segment.load();
  assert.deepEqual(Array.from(segment.groups, group => group.key), ['0', '3', '4', '5', '6', '7', '8']);
  const response = new ReadingRow({ key: 'response', role: 'user', interaction: 'response', turnId: 't', text: '选项 A' });
  const mixed = new ReadingRow({ role: 'process', key: 'g2', turnId: 't', processCount: 3 });
  assert(mixed.splitProcess([steps[1], response, steps[2]]));
  assert.equal(mixed.sections[1], response); assert.equal(response.originalQuestion, false); assert.equal(response.turn, '');
  assert.deepEqual(Array.from(mixed.sections, row => row.role), ['process', 'user', 'process']);
  assert.match(view, /app\.color\.diff_add/); assert.match(view, /app\.color\.danger/);
});

test('A07 A15 a delegated opening folds an answered process and preserves the exact final text and duration', () => {
  const open = { ...q, kind: 'functionCallOutput', originalQuestion: true, turnStartedAt: 1700000000 };
  const rows = timeline([open, task, { ...final('项目文档'), turnCompletedAt: 1700000351 }]);
  const receipt = new ReadingRow({role:'user', key:'responded', interaction:'response', text:'问\n答', turnId:'t'});
  assert(rows[1].splitProcess([new ReadingRow({...note, key:'comment', turnId:'t'}), receipt]));
  const choices = new ProcessChoices();
  const closed = foldReadingTurns(rows, choices, 'main', true);
  assert.deepEqual(Array.from(closed, x => x.text),['Question','用时 5 分 51 秒','项目文档']);
  assert.equal(closed.at(-1).answer,'项目文档');
  choices.chooseTurn('main', true, closed[1], true);
  const expanded = foldReadingTurns(rows, choices, 'main', true);
  assert.equal(expanded[2].sections[1], receipt);
  assert.equal(expanded[2].sections[1].originalQuestion, false);
  assert.equal(expanded.at(-1).answer, '项目文档');
  const endpoints = timeline([q, {...final('结论'),turnCompletedAt:1700000014000}]);
  assert.equal(foldReadingTurns(endpoints, choices, 'side', true)[1].timingOnly, true);
  assert.equal(foldReadingTurns(endpoints, choices, 'side', true)[1].text, '用时 14 秒');
  assert.equal(foldReadingTurns(endpoints, choices, 'side', true, true).length, 2);
  assert.equal(foldReadingTurns(timeline([q,{...final('结论'),turnCompletedAt:0}]),choices,'main',true).length,2);
});

test('A07 LazyForEach rebinds only a changed same-object answer or disclosure without replaying arrival',()=>{
  const page=read('pages/ReadingPage');
  const source=vm.runInNewContext(stripTypeScriptTypes(page.slice(page.indexOf('class ReadingSource'),page.indexOf('@Component')))+'\nnew ReadingSource()');
  const rows=timeline([q,task,final('结论')]);
  const changes=[];
  source.registerDataChangeListener({onDataChange:i=>changes.push(i),onDataReloaded(){}});
  source.load(rows);
  const first=rows[1].renderId;
  rows[1].turnOpen=true;
  source.update(rows,true,true);
  assert.deepEqual(changes,[1]);
  assert.notEqual(rows[1].renderId,first);
  assert(!source.takeArrival(rows[1]));
  rows[2].answer='';
  source.update(rows,true,true);
  source.update(rows,true,true);
  assert.deepEqual(changes,[1,2]);
});

test('A08 exact async question identities suppress only a mirror, also when only requests or the session change',async()=>{
  const online=read('services/OnlineReader');
  const source=online.slice(online.indexOf('function value('),online.indexOf('export class SessionTarget'))+
    online.slice(online.indexOf('async function markQuestionMirrors'),online.indexOf('export function activityLabel'));
  const hash=data=>require('node:crypto').createHash('sha256').update(data).digest('hex');
  const { markQuestionMirrors, pendingQuestions }=vm.runInNewContext(stripTypeScriptTypes(source.replaceAll('export ',''))+
    '\n({markQuestionMirrors,pendingQuestions})',{util:{TextEncoder:class{encodeInto(text){return Buffer.from(text)}}},Digest:{sha256:async data=>hash(data)}});
  const key=id=>hash(JSON.stringify(['turn',id,'agentMessage'])).slice(0,24)+'-0';
  const entry={key:key('ask'),role:'assistant',kind:'agentMessage',phase:'final_answer',turnId:'turn',version:'v1',text:'请选择\n- A\n- B'};
  const request={id:'async:turn:ask',method:'bridge/requestUserInputAsync',supported:true,
    params:{questions:[{question:'请选择',id:JSON.stringify(['request_user_input_async','ask',0])}]}};
  const meta={requests:[request]};
  for(const session of ['main','side']){
    const make=(text=entry.text)=>({session,rows:[new ReadingRow({...entry,text}),new ReadingRow({...entry,key:key('real')})]});
    const page=make();
    await markQuestionMirrors(page,{},null);
    assert(!page.rows[0].questionMirror);
    await markQuestionMirrors(page,meta,null);
    assert(page.rows[0].questionMirror&&!page.rows[1].questionMirror);
    assert.equal(pendingQuestions(meta),1);
    const after=make();
    await markQuestionMirrors(after,{requests:[]},{page});
    assert(after.rows[0].questionMirror);
    for(const other of [make('修正后的正文'),{...make(),session:session+'2'}]){
      await markQuestionMirrors(other,{requests:[]},{page});
      assert(!other.rows[0].questionMirror);
    }
    const empty=make('');
    assert.equal(pendingQuestions(meta),1);
    assert(!empty.rows[0].text.trim());
    const invalid=make();
    await markQuestionMirrors(invalid,{requests:[{...request,params:{questions:[{question:'请选择',id:'other'}]}}]},null);
    assert(!invalid.rows[0].questionMirror);
  }
});

test('A07 A08 desktop responses use a single question and answer bubble only for an unambiguous receipt',()=>{
  const raw={turnId:'t',role:'user',kind:'userMessage',text:'周末是否继续？\n下周再说',interaction:'response'};
  const receipt=new ReadingRow(raw);
  assert.equal(receipt.responseQuestion,'周末是否继续？');
  assert.equal(receipt.responseAnswer,'下周再说');
  assert.equal(receipt.text,raw.text);
  assert(!receipt.originalQuestion);
  for(const patch of [{interaction:undefined},{truncated:true},{offset:20},{next:'more'},
    {text:'旧记录'},{text:'一\n二\n\n三\n四'},{text:'多行\n问题\n答复'},{text:'空答\n'}]){
    const row=new ReadingRow({...raw,...patch});
    assert.equal(row.responseQuestion,'');
    assert.equal(row.responseAnswer,'');
    assert.equal(row.text,patch.text??raw.text);
  }
  const message=read('pages/ReadingMessage');
  assert.doesNotMatch(message,/Text\('已回答'\)/);
  assert.match(message,/this\.item\.responseAnswer \|\| this\.item\.text/);
});

test('A07 command summaries omit scripts after completion, retain live previews and keep every pause step',()=>{
 const step=(kind,key,status='completed')=>new ReadingRow({role:'activity',turnId:'t',kind,key,status,text:'head -n 2 README.md\noutput'});
 const run=step('commandExecution','cmd','inProgress');
 assert.equal(groupProcessSteps([run])[0].title(true),'正在运行 head -n 2 README.md');
 const done=step('commandExecution','done');
 assert.equal(groupProcessSteps([done])[0].title(true),'运行了命令');
 const rows=[done,step('commandExecution','cmd2'),step('sleep','s1'),step('reasoning','r'),step('sleep','s2'),step('commandExecution','failure','failed')];
 const groups=groupProcessSteps(rows);
 assert.deepEqual(Array.from(groups,g=>g.category),['command','pause','']);
 assert.equal(groups[0].title(),'运行了 2 条命令');
 assert.deepEqual(Array.from(groups).flatMap(g=>Array.from(g.rows,r=>r.key)),rows.map(r=>r.key));
 assert.match(view,/activity_command/);
});

for (const session of ['main', 'side']) {
  test('A07 ' + session + ' keeps public prose while replacing a process, without reusing a file or action', () => {
    const make = (version, count = 3, turnId = 't') => new ReadingRow({ role:'process', key:'g', turnId, version,
      turnStatus:'inProgress', processCount:count, reasoningCount:1 });
    const first = make('v1');
    const progress = new ReadingRow({...note, key:'p', turnId:'t', version:'first', attachments:[{name:'private'}]});
    progress.answer='must not copy'; progress.files=[{version:'old'}];
    const command = new ReadingRow({role:'activity',turnId:'t',key:'cmd',kind:'commandExecution',text:'secret output'});
    assert(first.splitProcess([command, progress, new ReadingRow({...note,key:'p2',turnId:'t',text:'第二段'})]));
    const same = make('v1'); same.retainProcess(first); assert.equal(same.sections, first.sections);
    const next = make('v2',4); next.retainProcess(first);
    assert.deepEqual(Array.from(next.pendingSections,r=>r.activityLabel || r.text), ['已运行 1 条命令','Processing','第二段']);
    assert(!JSON.stringify(next.pendingSections).includes('secret output'));
    assert(next.pendingSections.every(r=>!r.files.length && !r.attachments.length && !r.answer && !r.completed));
    const newer = make('v3',5); newer.retainProcess(next);
    assert.deepEqual(Array.from(newer.pendingSections,r=>r.activityLabel || r.text), ['已运行 1 条命令','Processing','第二段']);
    for (const other of [make('v3',2),make('v3',5,'other'),Object.assign(make('v3',5),{key:'other'})]) {
      other.retainProcess(first);assert(!other.pendingSections.length);
    }
    assert(newer.splitProcess([new ReadingRow({...note,key:'p',turnId:'t',text:'修订后'})]));
    assert(!newer.pendingSections.length);assert.deepEqual(Array.from(newer.sections.filter(r=>r.role==='assistant'),r=>r.text),['修订后']);
  });
  test('A07 ' + session + ' shows one closed activity line until tapped, including inside a reopened turn',async()=>{
    const choices = new ProcessChoices();
    const item=new ReadingRow({key:'g',turnId:'t',role:'process',processCount:4,reasoningCount:2});
    item.inlineSteps=['commandExecution','reasoning','commandExecution','reasoning'].map((kind,i)=>
      new ReadingRow({kind,role:'activity',key:String(i),text:'private body '+i,turnId:'t',status:'completed'}));
    const bind=async scope=>{
      const segment=Object.assign(new api.ReadingProcess(),{item,online:true,visible:true,turnOpen:true,session:scope,choices});
      segment.aboutToAppear();await segment.load();return segment;
    };
    const seg=await bind(session);
    assert.equal(seg.summary(),'已运行 2 条命令');
    assert(!seg.revealed);seg.reveal();assert(seg.revealed);
    assert((await bind(session)).revealed);assert(!(await bind(session+'-other')).revealed);
    seg.reveal();assert(!(await bind(session)).revealed);
    const pure=new ReadingRow({key:'pure',turnId:'t',role:'process',processCount:1,reasoningCount:1});
    let reads=0;
    const panel=Object.assign(new api.ReadingProcess(),{item:pure,session,online:true,visible:true,read:async()=>{reads++;return [item.inlineSteps[1]];}});
    panel.aboutToAppear();await panel.load();assert.equal(reads,0);assert.equal(panel.summary(),'思考摘要');
    panel.reveal();await new Promise(setImmediate);assert.equal(reads,1);assert(panel.revealed);
    panel.reveal();assert(!panel.revealed);panel.aboutToDisappear();
    assert.doesNotMatch(view,/正在读取执行记录|暂时无法预览执行步骤|this\.group\.preview\(/);
  });
}

for (const session of ['main','side']) {
  test('A07 ' + session + ' keeps interleaved activity, commentary and receipts in place through repeated invalidations', async () => {
    const make=(n)=>new ReadingRow({role:'process',key:'g',turnId:'t',version:'v'+n,processCount:n,turnStatus:'inProgress'});
    const command=(key)=>new ReadingRow({role:'activity',key,turnId:'t',kind:'commandExecution',text:'private raw output',status:'completed'});
    const comment=(key)=>new ReadingRow({...note,turnId:'t',key,text:key});
    const thought=new ReadingRow({role:'reasoning',kind:'reasoning',key:'thinking',text:'private reasoning',turnId:'t'});
    const receipt=new ReadingRow({role:'user',turnId:'t',key:'reply',interaction:'response',text:'Pick one\nSecond'});
    const first=make(7),original=[command('a'),comment('one'),thought,receipt,command('b'),comment('two'),command('c')];
    assert(first.splitProcess(original));
    const expected=['已运行 1 条命令','one','思考摘要','Pick one\nSecond','已运行 1 条命令','two','已运行 1 条命令'];
    let old=first;
    for(let n=8;n<=11;n++){
      const item=make(n);item.retainProcess(old);
      assert.deepEqual(Array.from(item.pendingSections,p=>p.activityLabel||p.text),expected);
      assert.equal(item.pendingSections[3].response,true);
      assert.equal(item.pendingSections[3].originalQuestion,false);
      assert(!JSON.stringify(item.pendingSections).includes('private'));
      assert(item.pendingSections.every(p=>!p.inlineSteps.length&&!p.files.length&&!p.answer));
      const segment=Object.assign(new api.ReadingProcess(),{item,session,online:true,visible:true,read:async()=>[]});
      segment.aboutToAppear();await segment.load();assert(segment.unavailable);segment.aboutToDisappear();
      assert.equal(item.pendingSections.length,7);old=item;
    }
    assert(old.splitProcess([...original,...['d','e','f','h'].map(command)]));assert(!old.pendingSections.length);
    assert.equal(old.sections.length,7);assert.equal(old.sections.at(-1).inlineSteps.length,5);
    assert.match(view,/ForEach\(this\.sectionKeys/);
  });
  test('A07 ' + session + ' a command-only activity keeps its count until a fresh summary arrives',async()=>{
    const first=new ReadingRow({role:'process',key:'g',turnId:'t',version:'1',processCount:2});
    const rows=['a','b'].map(key=>new ReadingRow({turnId:'t',key,role:'activity',kind:'commandExecution',text:'private output'}));
    const segment=Object.assign(new api.ReadingProcess(),{item:first,session,visible:true,online:true,read:async()=>rows});
    segment.aboutToAppear();await segment.load();assert.equal(segment.summary(),'已运行 2 条命令');segment.aboutToDisappear();
    const next=new ReadingRow({role:'process',key:'g',turnId:'t',version:'2',processCount:3});next.retainProcess(first);
    const panel=Object.assign(new api.ReadingProcess(),{item:next,session,visible:true,online:true,read:async()=>[...rows,rows[0]]});
    panel.aboutToAppear();assert.equal(panel.summary(),'已运行 2 条命令');assert(!JSON.stringify(next).includes('private output'));
    await panel.load();assert.equal(panel.summary(),'已运行 3 条命令');panel.aboutToDisappear();
  });
}

for (const session of ['main','side']) {
  test('A07 '+session+' appending a tool step leaves mounted historical disclosure keys and labels intact', async()=>{
    const source=read('pages/ReadingPage');
    const Source=vm.runInNewContext(stripTypeScriptTypes(source.slice(source.indexOf('class ReadingSource'),source.indexOf('@Component')))+'\nReadingSource');
    const list=new Source(), events=[];
    const make=n=>new ReadingRow({role:'process',key:'g',turnId:'t',version:'v'+n,processCount:n,turnStatus:'inProgress'});
    const step=k=>new ReadingRow({role:'activity',key:k,turnId:'t',kind:'tool',text:'private '+k,status:'completed'});
    const msg=k=>new ReadingRow({...note,key:k,turnId:'t'});
    const first=make(6),rows=[step('1'),step('2'),msg('a'),step('3'),msg('b'),step('4')];
    list.load([first]);assert(list.partition(first,rows));
    const id=first.renderId;
    assert.equal(first.sections[0].activityLabel,'执行了 2 项操作');
    list.registerDataChangeListener({onDataChange:i=>events.push(i),onDataReloaded:()=>events.push('reload')});
    const bind=f=>list.watchProcess(id,f);
    const mounted=Object.assign(new api.ReadingProcess(),{session,item:first,watch:bind});
    mounted.aboutToAppear();
    const keys=mounted.sectionKeys.slice();
    const child=Object.assign(new api.ReadingProcess(),{session,item:first.sections[0],watch:bind,section:true});
    child.aboutToAppear();
    let previous=first;
    for(let n=7;n<11;n++){
      const fresh=make(n);list.retainProcesses([fresh]);list.update([fresh],true,true);
      assert.equal(fresh.renderId,id);assert.equal(mounted.item,fresh);
      assert(!list.contains(previous.sections[0]));assert(!child.item.inlineSteps.length);
      assert.equal(child.summary(),'执行了 2 项操作');assert.equal(mounted.sectionKeys[0],keys[0]);
      assert.equal(mounted.sectionKeys[1],keys[1],'pending public prose keeps its mounted cell');
      assert.equal(mounted.sectionKeys[3],keys[3]);
      rows.push(step(String(n)));assert(list.partition(fresh,rows));
      assert.equal(mounted.sectionKeys[0],keys[0]);assert.equal(mounted.sectionKeys[2],keys[2]);
      assert.equal(mounted.sectionKeys[1],keys[1],'revalidated public prose keeps its mounted cell');
      assert.equal(mounted.sectionKeys[3],keys[3]);
      assert.equal(child.item,fresh.sections[0]);assert.equal(child.summary(),'执行了 2 项操作');
      assert.equal(child.item.version,fresh.version);assert(!list.takeArrival(fresh));previous=fresh;
    }
    assert.deepEqual(events,[]);child.aboutToDisappear();mounted.aboutToDisappear();
    const other=make(12);other.turn='other';list.retainProcesses([other]);list.update([other]);
    assert.notEqual(other.renderId,id);assert.deepEqual(events,[0]);
  });
}

test('A07 a truncated public paragraph cannot vanish while tools advance or detail is delayed',()=>{
  const make=n=>new ReadingRow({key:'g',role:'process',turnId:'t',turnStatus:'inProgress',version:'v'+n,processCount:n});
  const text='可见说明'.repeat(100),first=make(2);
  const part=new ReadingRow({...note,text,key:'visible',turnId:'t',version:'stable',truncated:true,
    attachments:[{name:'secret'}]});
  part.answer='forbidden';part.bodyNext='stale';part.files=[{version:'old'}];
  const command=new ReadingRow({role:'activity',key:'tool',turnId:'t',kind:'commandExecution',text:'private'});
  assert(first.splitProcess([part,command]));
  const component=new api.ReadingProcess();
  let last=first, key='';
  for(let n=3;n<=15;n++){
    const phase=make(n);phase.retainProcess(last);
    const [shown]=phase.pendingSections;
    assert.equal(shown.text,text);
    assert(shown.truncated&&!shown.answer&&!shown.files.length&&!shown.attachments.length&&!shown.bodyNext);
    component.item=phase;component.project();
    if(key)assert.equal(component.sectionKeys[0],key);
    key=component.sectionKeys[0];last=phase;
  }
  assert(last.splitProcess([new ReadingRow({...note,text:'修订',key:'visible',turnId:'t',version:'revised'}),command]));
  assert.equal(last.sections.find(r=>r.key==='visible').text,'修订');assert.equal(last.pendingSections.length,0);
});

test('A07 an option prompt remains readable when a completed turn folds its work',()=>{
  const rows=timeline([q,task,{role:'assistant',interaction:'question',phase:null,text:'选择题'},final('结束')]);
  const closed=foldReadingTurns(rows,new ProcessChoices(),'session',true);
  assert.deepEqual(Array.from(closed,r=>r.text),['Question','用时 1 分 1 秒','选择题','结束']);
  assert.equal(closed.at(-1).answer,'结束');
});

test('A07 a public cell holds no active owner and rechecks its current quote target on each use',()=>{
  const make=(version,text='正文',extra={})=>new ReadingRow({...note,key:'p',turnId:'t',version,text,...extra});
  const group=(n,part)=>{const owner=new ReadingRow({role:'process',key:'g',turnId:'t',version:'v'+n,processCount:n});
    if(part)owner.sections=[part];return owner;};
  const first=make('s'), original=group(1,first);
  const panel=Object.assign(new api.ReadingProcess(),{item:original,session:'main',online:true});
  panel.aboutToAppear();
  const key=panel.sectionKeys[0],cell=panel.parts.get(key),current=()=>panel.currentText(key);
  assert.notEqual(cell,first);assert.equal(cell.text,first.text);assert.equal(current(),first);
  assert(!cell.files.length&&!cell.attachments.length&&!cell.bodyNext&&!cell.original);
  let owner=original;
  for(let i=2;i<=10;i++){
    const next=group(i);next.retainProcess(owner);panel.rebind(next);
    assert.equal(panel.sectionKeys[0],key);assert.equal(panel.parts.get(key),cell);
    assert.equal(current(),null,'nothing in the pending projection can act on the previous row');
    const latest=make('s');next.pendingSections=[];next.sections=[latest];panel.rebind(next);
    assert.equal(current(),latest);assert.equal(panel.parts.get(key),cell);
    owner=next;
  }
  panel.rebind(group(11,make('s','修订')));assert.equal(current(),null);
  const changed=panel.sectionKeys[0];assert.notEqual(changed,key);
  panel.rebind(group(12,make('new','修订')));assert.notEqual(panel.sectionKeys[0],changed);
  const last=panel.sectionKeys[0];panel.aboutToDisappear();assert.equal(panel.currentText(last),null);
});

test('A07 active references, attachments, truncated details and file grants always get fresh cells',()=>{
  for(const patch of [{text:'[文件](./a.md)'},{text:'![图](./img.png)'},{text:'~~~math\nx+1\n~~~'},
      {text:'$$x$$'},{truncated:true},{files:[{version:'grant'}]},{attachmentRefs:[{version:'v'}]},
      {attachments:['image']},{answer:'完整结果'}]){
    const make=n=>{
      const owner=new ReadingRow({role:'process',key:'g',turnId:'t',version:'v'+n,processCount:n});
      const row=Object.assign(new ReadingRow({...note,key:'p',turnId:'t',version:'same'}),patch);
      owner.sections=[row];return owner;
    };
    const original=make(1),panel=Object.assign(new api.ReadingProcess(),{item:original,session:'main',online:true});
    panel.aboutToAppear();
    const key=panel.sectionKeys[0];assert(!key.startsWith('prose:'));assert.equal(panel.parts.get(key),original.sections[0]);
    const pending=make(2);pending.sections=[];pending.retainProcess(original);panel.rebind(pending);
    assert.notEqual(panel.sectionKeys[0],key);assert(!panel.parts.has(key));assert.equal(panel.currentText(key),null);
    const fresh=make(2);panel.rebind(fresh);
    assert.notEqual(panel.sectionKeys[0],key);assert.equal(panel.parts.get(panel.sectionKeys[0]),fresh.sections[0]);
    panel.aboutToDisappear();
  }
});

test('A07 rebinding pure operations or thinking cancels old reads, keeps disclosure and updates an empty label',async()=>{
  const group=(version,reasoning=0,patch={})=>new ReadingRow({role:'process',key:'g',turnId:'t',
    version,processCount:1,reasoningCount:reasoning,turnStatus:'inProgress',...patch});
  const step=(key,kind='commandExecution')=>new ReadingRow({role:kind==='reasoning'?'reasoning':'activity',
    kind,turnId:'t',key,version:key,text:'text '+key,status:'completed'});
  const jobs=[],cancelled=[];
  const read=(row,register)=>new Promise(resolve=>{
    register(()=>cancelled.push(row.version));jobs.push({version:row.version,resolve});
  });
  const panel=Object.assign(new api.ReadingProcess(),{item:group('a'),session:'main',visible:true,read});
  const gestures=[];panel.onDisclosure=open=>gestures.push(open);
  panel.aboutToAppear();panel.reveal();assert(panel.revealed&&panel.waiting);
  panel.rebind(group('b',1));assert.equal(panel.header,'thinking');assert.equal(panel.summary(),'思考摘要');
  assert.deepEqual(cancelled,['a']);assert.equal(jobs[1].version,'b');assert(panel.revealed);
  jobs[1].resolve([step('new','reasoning')]);await new Promise(setImmediate);
  assert.equal(panel.steps[0].key,'new');
  jobs[0].resolve([step('stale')]);await new Promise(setImmediate);
  assert.equal(panel.steps[0].key,'new');assert.equal(panel.summary(),'思考摘要');
  panel.rebind(group('c'));assert.equal(panel.summary(),'执行过程');assert.equal(panel.header,'running');
  assert.equal(panel.steps.length,0);assert.equal(panel.groups.length,0);assert(panel.waiting);
  panel.rebind(group('d',0,{processAlert:'failed'}));assert.equal(panel.summary(),'执行记录');
  jobs[2].resolve([step('stale2')]);jobs[3].resolve([step('active')]);await new Promise(setImmediate);
  assert.equal(panel.steps[0].key,'active');
  panel.reveal();assert(!panel.revealed);
  panel.rebind(group('e',1));assert.equal(panel.summary(),'思考摘要');assert(!panel.revealed);
  assert.equal(panel.steps.length,0);assert.equal(jobs.length,4);
  assert.deepEqual(gestures,[true,false]);
  panel.rebind(group('f',0,{stepsOnly:true}));
  panel.reveal();assert(panel.waiting);panel.reveal();
  assert(!panel.waiting);assert.equal(cancelled.at(-1),'f');
  jobs[4].resolve([step('closed')]);await new Promise(setImmediate);
  assert.equal(panel.steps.length,0);assert.equal(panel.pending,-1);
  assert.deepEqual(gestures,[true,false,true,false]);
  panel.aboutToDisappear();
});

test('A07 the mounted root switches between command, thinking and an empty summary without remounting',()=>{
  const page=read('pages/ReadingPage');
  const Source=vm.runInNewContext(stripTypeScriptTypes(page.slice(page.indexOf('class ReadingSource'),page.indexOf('@Component')))+'\nReadingSource');
  const source=new Source(),changes=[];
  const group=(n,patch={})=>new ReadingRow({role:'process',turnId:'t',key:'g',version:'v'+n,
    turnStatus:'inProgress',processCount:n,reasoningCount:0,...patch});
  const first=group(1);first.activityLabel='执行了 1 项操作';source.load([first]);
  const id=first.renderId;
  const panel=Object.assign(new api.ReadingProcess(),{item:first,session:'main',online:true,
    watch:listener=>source.watchProcess(id,listener)});
  source.registerDataChangeListener({onDataChange:i=>changes.push(i),onDataReloaded:()=>changes.push('all')});
  panel.aboutToAppear();assert.equal(panel.summary(),'执行了 1 项操作');
  for(const [item,label] of [[group(2,{reasoningCount:2}),'思考摘要'],[group(3),'执行过程'],
    [group(4,{processAlert:'approval'}),'审批记录'],[group(5,{processAlert:'failed'}),'执行记录']]){
    source.retainProcesses([item]);source.update([item],true,true);
    assert.equal(item.renderId,id);assert.equal(panel.item,item);assert.equal(panel.summary(),label);
    assert.equal(panel.steps.length,0);assert.equal(panel.groups.length,0);
  }
  assert.deepEqual(changes,[]);
  const other=group(6,{turnId:'other'});source.update([other],true,true);
  assert.notEqual(other.renderId,id);assert.deepEqual(changes,[0]);panel.aboutToDisappear();
});
