'use strict';
const { test } = require('node:test');
const assert = require('node:assert/strict');
const { stripTypeScriptTypes } = require('node:module');
const fs = require('node:fs');
const vm = require('node:vm');
const read = file => fs.readFileSync('mobile/harmony/entry/src/main/ets/' + file + '.ets', 'utf8');
const draft = read('pages/DraftPanel');
const online = read('services/OnlineReader');
const logic = [
  read('services/ArchiveReader').replace(/^import .*;$/gm, ''),
  online.slice(online.indexOf('export function activityLabel'), online.indexOf('\n}', online.indexOf('export function activityLabel')) + 2),
  draft.slice(draft.indexOf('export struct DraftPanel'), draft.indexOf('  @Builder')).replace('struct ', 'class ').replaceAll('@State ', '').replaceAll('@Prop ', '') + '}',
].join('\n').replaceAll('export ', '');
const { ReadingRoute, ReadingPage, ReadingWindow, ReadingRow, ProcessChoices, activityLabel, readingClock, readingMatch, DraftPanel } =
  vm.runInNewContext(stripTypeScriptTypes(logic) +
    '\n({ReadingRoute,ReadingPage,ReadingWindow,ReadingRow,ProcessChoices,activityLabel,readingClock,readingMatch,DraftPanel})',
    { TextAreaController: class {} });

const question = { role: 'user', text: '问题' };
const preface = { role: 'assistant', text: '我先核对。', phase: 'commentary' };
const plan = { role: 'assistant', kind: 'plan', text: '计划' };
const picture = { role: 'activity', kind: 'imageGeneration', attachments: [{ name: 'figure.png' }] };
const answer = text => ({ role: 'assistant', phase: 'final_answer', text });
function fixture(session, entries, { gaps = false, newer = [], turnStatus = 'completed' } = {}) {
  const route = new ReadingRoute('recent', session);
  route.newer = newer;
  const rows = entries.map((entry, order) => ({ turnId: 't', turnStatus, key: session + '-' + order, order, ...entry }));
  const page = new ReadingPage(route, { id: session, rows, turns: [], gaps });
  return { page, rows: new ReadingWindow(page, route).rows() };
}

for (const session of ['main', 'side']) {
  test('A15 ' + session + ' shows one complete answer after commentary, plans or generated images', () => {
    for (const prefix of [[preface], [plan, preface], [picture], [answer('前一段'), picture, preface]]) {
      const final = ['说明', '~~~js\nconst a = 1;\n~~~', '结果'];
      const { rows } = fixture(session, [question, ...prefix, ...final.map(answer)]);
      assert.equal(rows.filter(row => row.answer).length, 1);
      assert.equal(rows.at(-1).answer, final.join('\n\n'));
    }
  });
  test('A15 ' + session + ' keeps partial, contradicted and unfinished turns action-free', () => {
    const last = answer('结果');
    for (const [entries, options] of [
      [[question, last], { gaps: true }], [[question, last], { newer: ['unseen'] }],
      [[question, last], { turnStatus: 'inProgress' }], [[last]],
      [[question, { ...preface, truncated: true }, last]],
      [[question, last, preface, last]], [[question, { ...last, turnError: true }]],
      [[question, { ...last, turnCompletionKnown: false }]], [[question, last, picture]],
      [[question, last, plan]], [[question, { ...last, truncated: true }]]
    ]) {
      assert.equal(fixture(session, entries, options).rows.some(row => row.answer), false, JSON.stringify(entries));
    }
  });
  test('A16 ' + session + ' projects live thinking before and after commentary and clears stale evidence', () => {
    for (const entries of [[question], [question, preface]]) {
      const { page } = fixture(session, entries, { turnStatus: 'inProgress' });
      const meta = { status: 'active', connected: true, turnStatus: 'inProgress', liveActivity: { phase: 'thinking', turnId: 't' } };
      assert.equal(activityLabel(meta, page), '思考中');
      for (const [phase, expected] of [['output', '正在输出'], ['tool', '正在执行工具'], ['running', '执行中'], ['other', '']]) {
        assert.equal(activityLabel({ ...meta, liveActivity: { phase, turnId: 't' } }, page), expected);
      }
      assert.equal(activityLabel({ ...meta, requests: [{}] }, page), '等待你的确认');
      for (const patch of [{ connected: false }, { readOnly: true }, { status: 'idle' }, { loadingHistory: true },
        { liveActivity: null }, { liveActivity: { phase: 'thinking', turnId: 'old' } },
        { turnStatus: 'failed' }, { turnStatus: 'completed' }, { turnStatus: 'interrupted' }]) {
        assert.equal(activityLabel({ ...meta, ...patch }, page), '');
      }
      page.rows[0].turnError = true;
      assert.equal(activityLabel(meta, page), '');
    }
  });
}

test('A07 local clock uses recorded timestamps only and keeps the date outside today', () => {
  const local = new Date(2026, 11, 14, 7, 3);
  assert.equal(readingClock(+local, local), '07:03');
  assert.equal(readingClock(local.toISOString(), local), '07:03');
  assert.equal(readingClock(+new Date(2025, 11, 14, 9, 1), local), '2025年12月14日 09:01');
  for (const value of [NaN, Infinity, null, undefined, '', '2026-12-14T02:03:04', 'invalid', 0, -1]) {
    assert.equal(readingClock(value, local), '');
  }
  assert.equal(new ReadingRow({ ...question, syncedAt: +local }).messageTime, '');
});

test('A09 native outbox only submits an explicit, unchanged first item with current authority', () => {
  const panel = new DraftPanel();
  const first = { id: 'a', state: 'pending', body: { text: 'one' } };
  let head = first;
  const dispatched = [];
  panel.active = true; panel.outbox = [first, { ...first, id: 'b' }];
  panel.submit = mode => dispatched.push(mode);
  panel.model = { online: () => true, modes: ['send'], pending: () => [head] };
  assert.equal(panel.pendingAction(), '');
  panel.expanded = true;
  assert.equal(panel.pendingAction(), 'pending');
  for (const changes of [{ outboxIndex: 1 }, { editing: 'a' }, { review: true }, { busy: true }, { sending: true }]) {
    const key = Object.keys(changes)[0], old = panel[key];
    Object.assign(panel, changes); panel.dispatchPending('pending'); panel[key] = old;
  }
  panel.model.online = () => false; panel.dispatchPending('pending');
  panel.model.online = () => true; panel.model.modes = []; panel.dispatchPending('pending');
  panel.model.modes = ['send'];
  for (const altered of [{ id: 'new' }, { state: 'checking' }, { body: { text: 'changed' } }]) {
    head = { ...first, ...altered }; panel.dispatchPending('pending');
  }
  assert.deepEqual(dispatched, []);
  head = first; panel.dispatchPending('pending');
  head = { ...first, state: 'checking' }; panel.outbox = [head]; panel.model.modes = [];
  assert.equal(panel.expanded,false);panel.dispatchPending('check');assert.deepEqual(dispatched,['pending']);
  panel.expanded = true;
  panel.dispatchPending('pending'); panel.dispatchPending('check');
  assert.deepEqual(dispatched, ['pending', 'check']);
});

test('A07 A15 A16 share native reading surfaces and keep live activity outside folded processes', () => {
  const page = read('pages/ReadingPage');
  assert.equal((page.match(/\bText\(this\.activity\)/g) || []).length, 1);
  assert.ok(page.indexOf('Text(this.activity)') > page.indexOf('LazyForEach('));
  assert.match(page,/reading-title[\s\S]*?会话详情与工作区[\s\S]*?this\.openProject\(\)/);
  assert.doesNotMatch(page,/reading-project|label: '项目文件'/);
  assert.doesNotMatch(page,/this\.workbench\(|label: '(打开侧栏|会话栏|打开工作区)'/);
  assert.match(read('pages/SidePanel'), /NativeReadingPage\(\{/);
  assert.match(read('pages/WorkspacePage'), /NativeReadingPage\(\{/);
  assert.match(read('entryability/EntryAbility'), /setKeyboardAvoidMode\(KeyboardAvoidMode\.RESIZE\)/);
  assert.match(read('pages/SideComposer'), /constraintSize\(\{ maxHeight: '48%' \}\)\.align\(Alignment.Bottom\)/);
  for (const view of [draft, read('pages/SideComposer')]) {
    assert.match(view, /lineHeight\(TypeScale.compactLine\)/);
    if (view === draft) {
      assert.match(view,/this\.modes\.includes\('steer'\)[\s\S]*?this\.deliver\('steer'\)/);
      assert.match(view,/this\.modes\.includes\('queue'\)[\s\S]*?this\.deliver\('queue'\)/);
      assert.match(view,/ComposerSend\(\{ label: '发送或排队'/);
    } else {
      assert.match(view, /this\.modes\.filter\(mode => mode === 'queue' \|\| mode === 'steer'\)/);
      assert.match(view, /'排队发送' : '补充当前任务'[\s\S]*?this\.finish\(mode\)/);
      assert.match(view, /this\.modes\.includes\('send'\)[\s\S]*?this\.finish\('send'\)/);
    }
    assert.match(view, /enterKeyType\(EnterKeyType\.NEW_LINE\)/);
  }
});

test('A07 picture gestures stay local and horizontal cancellations leave reading position intact', () => {
  const image = read('pages/ReadingPicture');
  const page = read('pages/ReadingPage');
  assert.match(image, /Image\(this\.picture\)/);
  assert.match(image, /scrollable\(ScrollDirection\.FREE\)\.minZoomScale\(1\)\.maxZoomScale\(5\)/);
  assert.match(image, /TapGesture\(\{ count: 2 \}\)/);
  assert.match(image, /event\.stopPropagation\(\)/);
  assert.match(page, /ReadingPicture\(\{ picture: this\.picture/);
  assert.match(page, /previous\?\.release\(\)/);
  assert.match(page, /this\.scrollStarted\(offset, source\)/);
  assert.doesNotMatch(page, /TouchType\.Move\) \{ this\.movement\+\+/);
});

test('A07 A12 double tap positions once, pinch stays native, reset and invalid contacts do not move the image', () => {
  const source = read('pages/ReadingPicture').split('  build() {')[0].split('export struct ReadingPicture {')[1]
    .replaceAll('@Prop ', '').replaceAll('@State ', '').replaceAll('@Prop ', '');
  const moves = [];
  const Preview = vm.runInNewContext(stripTypeScriptTypes('class Preview {' + source + '}') + '\nPreview', {
    Scroller: class { scrollTo(options) { moves.push({ ...options }); } }
  });
  const view = new Preview();
  const contact = { fingerList: [{ localX: 280, localY: 460 }] };
  view.doubleTap({ fingerList: [] });
  view.doubleTap({ fingerList: [{ localX: NaN, localY: 100 }] });
  assert.equal(view.zoom, 1);
  view.doubleTap(contact);
  assert.equal(view.zoom, 2);
  view.zoomed(2);
  view.zoomed(2);
  view.zoomed(3.5);
  assert.deepEqual(moves, [{ xOffset: 280, yOffset: 460, animation: false }]);
  view.doubleTap(contact);
  assert.equal(view.zoom, 1);
  view.zoomed(1);
  view.zoomed(2);
  assert.equal(moves.length, 1);
  assert.match(read('pages/ProjectPanel'), /ReadingPicture\(\{ picture: this\.picture/);
});

test('A07 A15 confirmed completed groups and cut visible replies fold without granting copy', () => {
  const Choices = vm.runInNewContext(stripTypeScriptTypes(logic) + '\nProcessChoices', { TextAreaController: class {} });
  const choices = new Choices();
  for (const scope of ['main', 'side']) {
    const group = { role: 'process', processCount: 1 };
    const completed = fixture(scope, [question, group]).rows[1];
    assert.equal(completed.ended, true);
    assert.equal(choices.expanded(scope, true, completed), false);
    assert.equal(choices.expanded(scope, true, completed, 'open'), true);
    const cut = fixture(scope, [question, { ...group, turnStatus: 'inProgress' },
      { ...answer('一段不完整的正文'), truncated: true }]).rows;
    assert.equal(cut[1].ended, true);
    assert.equal(cut[2].answer, '');
    assert.equal(choices.expanded(scope, true, cut[1]), false);
    choices.choose(scope, true, cut[1], true);
    assert.equal(choices.expanded(scope, true, completed), true);
    const failed = fixture(scope, [question, { ...group, processAlert: 'failed', turnStatus: 'failed' }]).rows[1];
    assert.equal(choices.expanded(scope + '-new', true, failed), true);
  }
});

test('A07 user movement coalesces a pending refresh and ignores programmatic positioning', () => {
  const page = read('pages/ReadingPage');
  const methods = page.slice(page.indexOf('  private movement:'), page.indexOf('  private stack:')).replaceAll('@State ', '');
  const ScrollSource = { SCROLLER: 1, SCROLLER_ANIMATION: 2, EDGE_EFFECT: 3, DRAG: 4, FLING: 5 };
  const Page = vm.runInNewContext(stripTypeScriptTypes('class Page {\n' + methods + '}') + '\nPage', { ScrollSource, clearTimeout, setTimeout });
  const instance = new Page();
  let requests = 0, holds = 0, playing = true;
  const motion = { stop() {}, paragraphs: { skip() { playing = false; } } };
  Object.assign(instance, { motion, holdPosition: () => { holds++; }, attached: true, dirty: true, trackEnd: () => {}, following: () => false, hint: () => { requests++; } });
  for (const source of [1, 2, 3]) instance.scrollStarted(100, source);
  assert.equal(instance.movement, 0);
  assert.equal(playing, true);
  instance.scrollStarted(10, ScrollSource.DRAG);
  assert.equal(playing, false);
  instance.scrollStarted(15, ScrollSource.FLING);
  assert.equal(instance.movement, 2);
  assert.equal(instance.scrolling, true);
  assert.equal(requests, 0);
  instance.scrollFinished();
  assert.equal(instance.scrolling, false);
  assert.equal(holds, 1);
  assert.equal(requests, 1);
});

test('A07 navigation uses the verified directory name and is independent of the current history window', () => {
  const initial = '编辑器排版复核';
  const body = initial + '\n\n' + '请对照输入框和键盘。'.repeat(100);
  const make = (title, row) => new ReadingPage(new ReadingRoute('recent', 'demo'),
    { id: 'demo', title, turns: [], rows: row ? [row] : [] });
  const question = { role: 'user', text: body + '\n' };
  const current = make(body, question);
  assert.equal(current.navigationTitle(), initial);
  assert.equal(current.title, body);
  assert.equal(current.rows[0].text, question.text);
  assert.equal(make(initial, { role: 'user', text: initial }).navigationTitle(), initial);
  for (const patch of [{ truncated: true }, { role: 'assistant' }, { interaction: 'response' }, { text: body + '另一个问题' }]) {
    const page = make(body, { ...question, ...patch });
    assert.equal(page.navigationTitle(), initial);
    assert.equal(page.title, body);
  }
  assert.equal(make(body).navigationTitle(), initial);
  const wrapped = '/goal\\\n\\\n## ' + initial + '\\\n' + '正文\\\n'.repeat(120);
  assert.equal(make(wrapped).navigationTitle(), initial);
  assert.equal(make(wrapped).navigationTitle('侧聊', '目录中的会话名'), '目录中的会话名');
  const directory = '这是会话目录中的长标题，'.repeat(5) + '… (2)';
  assert.equal(make(wrapped).navigationTitle('对话详情', directory), directory);
  assert.equal(make(body).navigationTitle('对话详情', '/goal ' + initial + '。' + body), initial);
  assert.equal(make(wrapped).navigationTitle('侧聊', '未命名对话'), initial);
  assert.equal(make('标题\n第二行').navigationTitle(), '标题');
  assert.equal(make('无断句'.repeat(80)).navigationTitle('侧聊'), '侧聊');
  const longWord = 'q'.repeat(2050);
  assert.equal(make(longWord, { role: 'user', text: longWord }).navigationTitle(), '对话详情');
  for (const intro of ['/goal\n', '/goal\r\n\r\n', '/goal ', '/goal\n## ']) {
    const prompt = intro + initial + '。' + body;
    const page = make(prompt, {role: 'user', text: prompt});
    assert.equal(page.navigationTitle(),initial);
    assert.equal(page.title,prompt);
    assert.equal(page.rows[0].text,prompt);
  }
  const command = '/goal\n' + longWord;
  assert.equal(make(command, {role: 'user', text: command}).navigationTitle('撰写消息'),'撰写消息');
  const other = '/goalkeeper notes\n' + body;
  assert.equal(make(other, {role: 'user', text: other}).navigationTitle(),'/goalkeeper notes');
  assert.equal(make(initial + '。' + body, { role: 'user', text: initial + '。' + body }).navigationTitle(), initial);
});


test('A07 search marks visible text without changing the selected characters', () => {
  for (const [text, term, hit] of [
    ['正文 ArkUI 预览', 'arkui', 'ArkUI'], ['前缀 📖 结尾', '📖', '📖'],
    ['中文中文', '中文', '中文'], ['a+b', 'a+b', 'a+b'],
    ['İx', 'x', undefined], ['标题', '说明', undefined], ['未搜索', '', undefined]
  ]) {
    const spans = readingMatch(text, term);
    assert.equal(spans[1], hit);
    assert.equal(spans.join(''), text);
  }
});

test('A08 editor losing focus does not report a rejected quote or omit the draft change', () => {
  const panel = new DraftPanel();
  const notices = [], fields = { quotes: [] };
  let edits = 0;
  Object.assign(panel, {
    active: true, editing: '', sending: false, review: false, changed: () => { edits++; },
    model: { fields, addQuote: (text, key) => fields.quotes.push({ text, key }) },
    getUIContext: () => ({
      getFocusController: () => ({ requestFocus() { throw Error('detached'); } }),
      getPromptAction: () => ({ showToast: notice => notices.push(notice) })
    })
  });
  panel.quote('原文', 'm1');
  assert.equal(edits, 1);
  assert.equal(panel.quotes[0].key, 'm1');
  assert.equal(notices.length, 0);
  panel.model.addQuote = () => { throw Error('limit'); };
  panel.quote('重复', 'm2');
  assert.equal(notices.length, 1);
  assert.equal(edits, 1);
});

test('A07 A10 a later question folds an old alert without marking it completed or overriding manual choices', () => {
  const controls = new ProcessChoices();
  for (const session of ['main', 'side']) {
    const make = next => fixture(session, [
      {role:'process', turnId:'before', processAlert:'failed', processCount:55, turnStatus:'failed'}, next
    ]).rows[0];
    for (const entry of [preface, {...question, interaction:'response'}, {...question, turnId:'before'}]) {
      assert.equal(controls.expanded(session, true, make(entry)), true);
    }
    const row = make(question);
    assert.equal(controls.expanded(session, true, row), false);
    assert.equal(row.completed, false);
    assert.equal(row.alert, 'failed');
    assert.equal(row.answer, '');
    controls.choose(session, true, row, true);
    assert.equal(controls.expanded(session, true, make(question)), true);
    assert.equal(controls.expanded(session, false, make(question)), false);
  }
});

test('A08 one inline editor stays in the reader, including across focus, side chat and tool changes',()=>{
  const page=read('pages/ReadingPage'), host=read('pages/Index'), side=read('pages/SidePanel');
  const input=read('pages/ConversationInput'), child=read('pages/SideComposer');
  assert.doesNotMatch(host+side,/DraftPanel\(\{|SideComposer\(\{|editingDraft|finishEditor|正在核对草稿/);
  assert.doesNotMatch(page,/launchComposer|撰写消息|回复侧聊/);
  assert.doesNotMatch(page,/inputMounted/);
  assert.match(page,/\.visibility\(\(!!this\.initialPage \|\| this\.canPrepend\) && !this\.finding \? Visibility\.Visible : Visibility\.None\)/);
  assert.match(input,/if \(!this\.editingDraft && !this\.sideEditor &&/);
  assert.doesNotMatch(input,/暂时无法发送/);
  assert.match(page,/paused: this\.readingOnly \|\| this\.interrupted/);
  for (const editor of [draft, child]) {
    assert.doesNotMatch(editor,/placeholder: this\.paused \?|正在恢复连接/);
    assert.match(editor,/if \(this\.paused\) \{\s+if \(this\.resumeAction\) \{\s+Button\(this\.resumeAction\)/);
    assert.match(editor,/\.onClick\(this\.resumeTap\)\s+\} else \{\s+ComposerSend\(\{ available: false, recovering: true \}\)/);
  }
  assert.match(page,/ConversationInput\(\{ side: this.side/);
  assert.match(page,/this\.composing \|\| !this\.presented/);
  assert.match(input,/DraftPanel\(\{ paused: this\.paused \|\| !this.ready \|\| !this.editingDraft,[\s\S]*?model: this.editingDraft, inline: true/);
  assert.match(input,/SideComposer\(\{ paused: this\.paused \|\| !this.ready,[\s\S]*?model: this.sideEditor/);
  for(const view of [draft,child]){
    assert.doesNotMatch(view,/保存并返回|sys.symbol.checkmark'|focusOnOpen/);
    assert.match(view,/this\.canManage/);assert.match(view,/this\.canStop/);
  }
});

for(const scope of ['main','side']){
  test('A07 A15 '+scope+' exposes every public assistant message between bounded process previews',()=>{
    const make=(role,key,extra={})=>new ReadingRow({key,role,turnId:'t',version:'v',text:key,...extra});
    const group=make('process','g',{processCount:13,processAlert:'failed'});
    const steps=Array.from({length:9},(_,i)=>make('activity','cmd'+i,{status:i===1?'failed':'completed'}));
    const note=make('assistant','progress',{phase:'commentary',text:'**已检查** [对照]( index.html)'}),
     plan=make('assistant','plan',{kind:'plan',phase:'commentary'}),
     thought=make('reasoning','reason',{kind:'reasoning'}),tool=make('activity','tail');
    assert(group.splitProcess([...steps,note,thought,plan,tool]));
    assert.deepEqual(Array.from(group.sections,x=>x.role),['process','assistant','process','assistant','process']);
    const [first,body,second,mid,last]=group.sections;
    assert.equal(first.inlineSteps.length,9);assert.equal(first.alert,'failed');assert(first.ended);
    assert.equal(body,note);assert.equal(body.presentation()[0].visible,'已检查 对照');
    assert.equal(second.inlineSteps[0],thought);assert(second.ended);assert.equal(mid,plan);assert(!last.ended);
    const choices=new ProcessChoices();choices.choose(scope,true,first,false);
    assert(!choices.expanded(scope,true,first));assert(choices.expanded(scope,true,last));
    assert.equal(body.answer,'');assert.equal(mid.answer,'');assert.equal(group.sections[1],note);
    assert(!group.splitProcess([note]));
    const plain=make('process','p');assert(plain.splitProcess([note]));
    assert.deepEqual(Array.from(plain.sections,x=>x.key),['progress']);
    for(const extra of [{text:'  '},{kind:'reasoning'},{kind:'placeholder'},{kind:'loading'},{interaction:'response'},{turnId:'other'}]){
      assert(!make('process','p').splitProcess([make('assistant','excluded',extra)]));
    }
  });
}
