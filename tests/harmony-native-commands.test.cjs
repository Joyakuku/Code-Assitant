'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { randomUUID } = require('node:crypto');
const { DatabaseSync } = require('node:sqlite');
const { stripTypeScriptTypes } = require('node:module');
const vm = require('node:vm');

const service = name => readFileSync('mobile/harmony/entry/src/main/ets/services/' + name + '.ets', 'utf8')
  .replace(/^import .*;\r?\n/gm, '').replaceAll('export ', '');
const online = service('OnlineReader');
const code = stripTypeScriptTypes([
  service('OfflineArchive'), online.slice(0, online.indexOf('function listPath(')),
  online.slice(online.indexOf('class ReaderSnapshot'), online.indexOf('function recentDelta')),
  service('ComposerCommands'), service('NativeDraft'), service('NativeCommands'), service('DraftTransfer'), service('SideTransfer'),
  'Object.assign(globalThis, { OfflineArchive, ReaderSnapshot, NativeCommands, DraftTransfer, SideTransfer, CommandLedger });'
].join('\n'));
const key = (id, host = 'local') => JSON.stringify(['codex', host, id]);
const digest = c => c.repeat(64);
async function fixture(t) {
  const sql = new DatabaseSync(':memory:');
  t.after(() => sql.close());
  const db = {
    async run(statement, values = []) { sql.prepare(statement).run(...values); },
    async rows(statement, values = []) { return sql.prepare(statement).all(...values).map(Object.values); }
  };
  const origin = 'https://fixture.example.ts.net';
  const data = { active: true, calls: [], cookie: 'test-cookie', sql, origin, access: true };
  class GatewayHttp {
    cancel() {}
    async json(base, path, cookie, body, headers, operation, checks) {
      if (data.inspectBatch) data.inspectBatch(body ? 'post' : 'delivery', checks);
      if (data.samples) data.samples.push(operation);
      assert.equal(base, origin);
      assert.equal(cookie, data.cookie);
      if (body) assert.deepEqual({...headers}, { 'X-CSRF-Token': 'fixture-csrf' });
      const call = { path, body: body ? JSON.parse(body) : null };
      data.calls.push(call);
      if (data.respond) return data.respond(call);
      if (!body) return { deliveryVersion: 1, account: data.proof.draftAccount, status: 'notFound', ready: true };
      return { id: call.body.id, status: 'accepted' };
    }
  }
  const context = vm.createContext({
    childId: /^[a-f\d]{8}(?:-[a-f\d]{4}){3}-[a-f\d]{12}$/, GatewayHttp,
    DeviceBinding: { cookies: () => data.cookie },
    util: { generateRandomUUID: randomUUID, TextEncoder: class { encodeInto(s) { return new TextEncoder().encode(s); } } }
  });
  vm.runInContext(code, context);
  const archive = new context.OfflineArchive(db);
  await archive.init();
  const account = await archive.bind(origin, 'Fixture', 'a'.repeat(32), digest('b'));
  const root = randomUUID(), child = randomUUID(), session = key(root);
  const proof = Object.assign(new context.ReaderSnapshot(), {
    verifiedSession: session, binding: {}, draftAccount: digest('c'), draftGateway: digest('d'),
    directory: '/work', page: {session, title:'会话'}, canCompose: true, modes: ['send'],
    sideChats: true, sideVersion: '5'.repeat(24)
  });
  const current = () => data.active;
  const reader = {
    cancel() {}, projectReader() { return this; },
    async recent(session, offset, preview, send, show, op, checks) {
      if (data.inspectBatch) data.inspectBatch('writer', checks);
      data.verifications=(data.verifications||0)+1; return {...data.live}; },
    async sideWriteProof() { return {...data.side}; },
    async sideDirectory() { return { items: data.items || [], multipleTemporary: data.multipleTemporary, denied: false, message: '' }; },
    async commandAccess(fresh, cookie, operation, checks) {
      if (data.inspectBatch) data.inspectBatch('auth', checks);
      if (!data.access || cookie !== data.cookie || fresh.denied) throw Error('no grant');
      return 'fixture-csrf';
    }
  };
  const read = () => archive.serial(() => archive.composer(account, 'composerRead', {sessionId:session}));
  const save = (value, revision) => archive.serial(() => archive.composer(account, 'composerWrite',
    {sessionId:session, value, revision}));
  const commands = () => new context.NativeCommands(origin, reader, current, archive, account);
  const open = async () => {
    const transfer = new context.DraftTransfer(origin, reader, current);
    const draft = await transfer.open(archive, account, proof);
    return {draft, transfer};
  };
  const side = Object.assign(new context.ReaderSnapshot(), {
    verifiedSession: key(child), binding: proof.binding, draftAccount: digest('e'), draftGateway: digest('d'),
    directory: '/work', page: {session:key(child),title:'侧聊'}, sideEditable: true, sideModes:['send'],
    sideParent: session, parentAccount: proof.draftAccount
  });
  const sideEditor = () => new context.SideTransfer(origin, randomUUID(), reader, data.side, current, archive, account);
  return Object.assign(data, { reader, context, archive, account, proof, root, child, session, side, live:{...proof},
    commands, open, sideEditor, read, save, posts: () => data.calls.filter(c => c.body) });
}

test('a verified delivery wait keeps the same editor and never retries without a new tap', async t => {
  const f = await fixture(t), { draft, transfer } = await f.open();
  draft.fields.text = 'next question';
  await draft.store();
  f.respond = async () => ({ deliveryVersion: 1, account: f.proof.draftAccount, status: 'notFound', ready: false });
  assert.equal(await transfer.submit('send'), 'waiting');
  assert.equal(f.posts().length, 0);
  assert.equal(draft.fields.text, 'next question');
  assert.equal(draft.pending().length, 0);
  assert.equal((await f.read()).value.draft.text, 'next question');
  f.respond = undefined;
  transfer.refresh(f.live);
  assert.equal(f.calls.length, 1);
  assert.equal(await transfer.submit('send'), 'submitted');
  assert.equal(f.posts().length, 1);
  assert.equal(f.posts()[0].body.text, 'next question');
});

test('A08 A14 only one native editor holds the root, durable claim precedes dispatch, late acknowledgement preserves B', async t => {
  const f = await fixture(t), { draft, transfer } = await f.open();
  await assert.rejects(f.open(), /正在使用/);
  draft.fields.text = 'A'; draft.addQuote('正文', 'key'); await draft.store();
  f.respond = async ({path,body}) => {
    assert.match(path, new RegExp('/' + f.root + '/delivery\\?host=local&'));
    if (!body) return { deliveryVersion:1, account:f.proof.draftAccount, ready:true, status:'notFound' };
    const row = await f.read();
    assert.equal(row.value.outbox[0].id, body.id);
    assert.equal(row.value.outbox[0].state, 'checking');
    assert.equal(row.value.draft.text, '');
    row.value.draft.text = 'B';
    assert.equal((await f.save(row.value,row.revision)).applied, true);
    return {id:body.id, status:'accepted'};
  };
  const results = await Promise.all([transfer.submit('send'), transfer.submit('send')]);
  assert.deepEqual(results, ['submitted', 'blocked']);
  assert.equal(f.posts().length, 1); assert.equal(f.posts()[0].body.text, '> 正文\n\nA');
  const row = await f.read(); assert.equal(row.value.draft.text, 'B'); assert.equal(row.value.outbox.length, 0);
});

test('A09 A14 unknown receipts survive re-opening, check never posts and notFound never authorizes retry', async t => {
  const f = await fixture(t), {draft,transfer} = await f.open();
  draft.fields.text = 'pending'; await draft.store(true);
  const id = draft.pending()[0].id;
  draft.fields.text = 'later'; await draft.store();
  f.respond = async ({body,path}) => {
    assert(path.includes('id='+id));
    if (body) throw Error('lost');
    return {deliveryVersion:1,account:f.proof.draftAccount,status:'notFound',ready:true};
  };
  assert.equal(await transfer.submit('pending'), 'unknown');
  const second = await f.open();
  assert.equal(second.draft.fields.text, 'later'); assert.equal(second.draft.pending()[0].state, 'checking');
  assert.equal(await second.transfer.submit('pending'), 'blocked');
  assert.equal(await second.transfer.submit('send'), 'blocked');
  assert.equal(await second.transfer.submit('check'), 'unknown');
  const third = await f.open();
  f.respond = async () => ({deliveryVersion:1,account:f.proof.draftAccount,status:'accepted'});
  assert.equal(await third.transfer.submit('check'), 'submitted');
  assert.equal(f.posts().length, 1);
  assert.equal((await f.read()).value.draft.text, 'later');
  assert.equal((await f.read()).value.outbox.length, 0);
});

test('A13 changed account, binding, target, directory, draft version or CSRF grant blocks dispatch', async t => {
  for (const change of ['account','binding','target','directory','revision','csrf','turn']) {
    const f = await fixture(t), {draft,transfer} = await f.open();
    draft.fields.text = 'text'; await draft.store();
    if (change==='account') f.live.draftAccount = digest('e');
    if (change==='binding') f.live.binding = {};
    if (change==='target') f.live.verifiedSession = key(randomUUID());
    if (change==='directory') f.live.directory = '/other';
    if (change==='turn') f.live.activeTurn = 'changed';
    if (change==='revision') {
      const row = await f.read(); row.value.draft.text = 'other';
      await f.save(row.value,row.revision);
    }
    if (change==='csrf') f.access=false;
    assert.equal(await transfer.submit('send'),'blocked',change);
    assert.equal(f.posts().length,0,change); await transfer.release();
  }
});

test('A08 distinct queue and steer submissions require the original turn, use one ID and retain mode', async t => {
  for (const mode of ['queue','steer']) {
    const f = await fixture(t);
    Object.assign(f.live, {activeTurn:'turn-1',modes:[mode]});
    Object.assign(f.proof, f.live);
    const {draft,transfer} = await f.open();
    draft.fields.text = 'text'; await draft.store();
    assert.equal(await transfer.submit(mode),'submitted');
    const [post] = f.posts(); assert.match(post.path,/\/send\?host=local/);
    assert.equal(post.body.mode,mode); assert.equal(post.body.workMode,mode==='steer'?null:'default');
    assert.equal(f.posts().length,1);
  }
});

test('P1 197 mismatched approval receipt stays locked across new command controllers', async t => {
  const f=await fixture(t),card={id:'question',version:'2'.repeat(24)};
  f.proof.approvals=[card];f.live={...f.proof};
  f.respond=async()=>({status:'submitted',version:'3'.repeat(24)});
  const submit=()=>f.commands().control(f.proof,card,{decision:'decline'});
  assert.equal(await submit(),'mismatch');assert.equal(await submit(),'blocked');assert.equal(f.posts().length,1);
});

test('A08 control rechecks version, account and turn, never repeats a lost request', async t => {
  const f = await fixture(t);
  Object.assign(f.proof, {activeTurn:'t',stopVersion:'1'.repeat(24)});
  f.live = {...f.proof,activeTurn:'another'};
  assert.equal(await f.commands().control(f.proof,null,null),'blocked');
  f.live={...f.proof};
  f.respond = async () => { throw Error('lost'); };
  assert.equal(await f.commands().control(f.proof,null,null),'unknown');
  assert.equal(await f.commands().control(f.proof,null,null),'blocked');
  assert.equal(f.posts().length,1);
  assert.deepEqual(f.posts()[0].body,{account:f.proof.draftAccount,turnId:'t',version:f.proof.stopVersion});
  const card = {id:'r',version:'2'.repeat(24)};
  f.proof.approvals = [card]; f.live = {...f.proof};
  f.respond = async ({body}) => ({status:'submitted',version:body.version});
  assert.equal(await f.commands().control(f.proof,card,{decision:'decline'}),'requested');
  assert.deepEqual(f.posts()[1].body,{account:f.proof.draftAccount,requestId:'r',version:card.version,response:{decision:'decline'}});
});

test('A08 root and child submit independently, child loss blocks reuse and remains available for receipt review', async t => {
  const f = await fixture(t), {draft,transfer} = await f.open(), side = f.sideEditor();
  draft.fields.text = 'root'; await draft.store();
  await side.open('', ''); side.fields.text='child'; await side.save();
  f.respond = async ({path,body}) => {
    if (!body) return {deliveryVersion:1, account:f.proof.draftAccount,status:'notFound',ready:true};
    if (path.includes(f.child)) throw Error('lost');
    return {id:body.id,status:'accepted'};
  };
  assert.deepEqual(await Promise.all([transfer.submit('send'),side.submit('send')]),['submitted','unknown']);
  assert.equal(f.posts().length,2);
  assert.equal(f.posts().find(row=>row.path.includes(f.child)).body.text,'child');
  await side.release(); await assert.rejects(f.sideEditor().open('',''),/核对上次/);
  const id=randomUUID(), query=proof=>f.commands().queueRecord(proof,'read',id,null,null);
  assert.equal(JSON.parse(await query(f.proof)).pending.length,0);
  const [item]=JSON.parse(await query(f.side)).pending;
  assert.equal(item.text,'child'); assert.equal(item.id,f.posts().find(row=>row.path.includes(f.child)).body.id);
  assert.equal(await f.commands().queueRecord(f.side,'ignore-local',randomUUID(),{...item,token:randomUUID()},null),'');
  assert.equal(await f.commands().queueRecord(f.side,'ignore-local',randomUUID(),item,null),'saved');
});

test('A11 temporary side text stays in memory, hide retains draft, confirmed end clears only its own draft', async t => {
  const f = await fixture(t);
  Object.assign(f.side, {temporary:true,draftAccount:'temporary:'+f.child});
  const editor=f.sideEditor(); await editor.open('临时引用','q');
  editor.fields.text='只在内存'; assert(await editor.save()); await editor.release();
  assert(!JSON.stringify(f.sql.prepare('SELECT content FROM composer').all()).includes('只在内存'));
  const again=f.sideEditor(); await again.open('',''); assert.equal(again.fields.text,'只在内存'); await again.release();
  const version='7'.repeat(24);
  f.items=[{temporary:true,session:key(randomUUID()),closeVersion:'2'.repeat(24)},
    {temporary:true,session:f.side.verifiedSession,closeVersion:version}];
  f.multipleTemporary=true;
  f.respond=async()=>({closed:true,host:'local',parentId:f.root,id:f.child});
  assert.equal(await f.commands().sideLifecycle(f.proof,'end-temporary',f.child,version),'closed');
  const after=f.sideEditor(); await after.open('',''); assert.equal(after.fields.text,''); await after.release();
  assert.equal(f.posts().length,1);
});

test('A11 lost side creation is journaled, changing parent or double tap does not post twice',async t=>{
  const f=await fixture(t); f.respond=async()=>{throw Error('lost');};
  const create=()=>f.commands().sideLifecycle(f.proof,'create','','');
  assert.deepEqual(await Promise.all([create(),create()]),['unknown','blocked']);
  assert.equal(await create(),'blocked'); assert.equal(f.posts().length,1);
  assert.match(f.posts()[0].body.creationId,/^[a-f0-9-]{36}$/);
});

test('A09 native queue editing compares complete previous version, keeps main and side journals separate',async t=>{
  const f=await fixture(t), id=randomUUID();
  const record={id,sourceId:id,status:'editing',operation:'edit',body:{text:'A'}};
  const save=(before,after)=>f.commands().queueRecord(f.proof,'save',randomUUID(),before,after);
  assert.equal(await save(null,record),'saved'); assert.equal(await save(null,record),'');
  const b={...record,body:{text:'B'}};
  assert.equal(await save(record,b),'saved'); assert.equal(await save(record,null),'');
  const read=async proof=>JSON.parse(await f.commands().queueRecord(proof,'read',randomUUID(),null,null));
  assert.deepEqual((await read(f.proof)).editor,b); assert.equal((await read(f.side)).editor,null);
  assert.equal(f.posts().length,0);
});

test('A09 a previously attempted pending ID becomes check-only even if a later receipt disappears',async t=>{
  const f=await fixture(t),{draft,transfer}=await f.open();
  draft.fields.text='A';await draft.store(true);
  const id=draft.pending()[0].id;
  f.respond=async()=>({deliveryVersion:1,account:f.proof.draftAccount,status:'unknown'});
  assert.equal(await transfer.submit('pending'),'unknown');
  const next=await f.open();assert.equal(next.draft.pending()[0].id,id);
  assert.equal(next.draft.pending()[0].state,'checking');
  f.respond=async()=>({deliveryVersion:1,account:f.proof.draftAccount,status:'notFound',ready:true});
  assert.equal(await next.transfer.submit('pending'),'blocked');
  assert.equal(await next.transfer.submit('check'),'unknown');assert.equal(f.posts().length,0);
});

test('A08 pending delivery rejects unsupported or ambiguous fields before dispatch and preserves each original body',async t=>{
  for(const patch of [{mode:'steer'},{sessionId:'elsewhere'},{attachments:['malformed']},{skills:['bad']},
    {plugins:['unknown']},{references:[{path:'../private',absolutePath:'/private'}]},{workMode:'plan'},{text:'  '}]){
    const f=await fixture(t),{draft,transfer}=await f.open();
    draft.fields.text='A';await draft.store(true);await transfer.release();
    const row=await f.read();Object.assign(row.value.outbox[0].body,patch);
    await f.save(row.value,row.revision);
    const next=await f.open();assert.equal(await next.transfer.submit('pending'),'blocked');
    assert.equal(f.calls.length,0);assert.equal(JSON.stringify((await f.read()).value.outbox),JSON.stringify(row.value.outbox));
    await next.transfer.release();
  }
});

test('A08 interleaved approvals keep each attempted version locked across controller instances',async t=>{
  const f=await fixture(t);
  const cards=[{id:'one',version:'1'.repeat(24)},{id:'two',version:'2'.repeat(24)}];
  f.proof.approvals=cards;f.live={...f.proof};
  f.respond=async()=>{throw Error('lost');};
  const submit=card=>f.commands().control(f.proof,card,{decision:'decline'});
  assert.equal(await submit(cards[0]),'unknown');assert.equal(await submit(cards[1]),'unknown');
  assert.equal(await submit(cards[0]),'blocked');assert.equal(f.posts().length,2);
});

test('A11 temporary queue edits stay in memory across controllers and never appear in encrypted rows',async t=>{
  const f=await fixture(t),id=randomUUID();
  Object.assign(f.side,{temporary:true,draftAccount:'temporary:'+f.child});
  const editor={id,sourceId:id,originalText:'临时消息甲',status:'editing',operation:'edit',body:{text:'临时消息乙'}};
  const journal=(op,before,after)=>f.commands().queueRecord(f.side,op,randomUUID(),before,after);
  assert.equal(await journal('save',null,editor),'saved');
  assert.deepEqual(JSON.parse(await journal('read',null,null)).editor,editor);
  assert(!JSON.stringify(f.sql.prepare('SELECT content FROM composer').all()).includes('临时消息'));
  assert.equal(await journal('save',editor,null),'saved');
  assert.equal(JSON.parse(await journal('read',null,null)).editor,null);
});

test('A08 input changing while a side draft is being saved cancels stale submission and preserves the new text',async t=>{
  const f=await fixture(t),side=f.sideEditor();await side.open('','');
  const gate=Promise.withResolvers(),wait=f.archive.serial(()=>gate.promise);
  side.fields.text='first';const submit=side.submit('send');
  side.fields.text='newer';gate.resolve();await wait;
  assert.equal(await submit,'blocked');assert.equal(f.posts().length,0);await side.release();
  const next=f.sideEditor();await next.open('','');assert.equal(next.fields.text,'newer');await next.release();
});

test('A08 inline viewing is passive and refresh changes the available action without touching the input', async t => {
  const f = await fixture(t);
  const transfer = new f.context.DraftTransfer(f.origin, {
    projectReader() { return this; }, cancel() {}, async recent() { return f.live; },
    async commandAccess() { return 'fixture-csrf'; }
  }, () => f.active);
  const before = await f.read();
  const draft = await transfer.open(f.archive, f.account, f.proof, true);
  assert.equal(transfer.input(), draft);
  draft.fields.text = '尚在输入'; draft.fields.select(1, 3);
  draft.addQuote('参考内容', 'source');
  const input = JSON.stringify(draft.fields.value());
  f.live = { ...f.live, activeTurn:'turn-1', modes:['queue','steer'], modelVersion:'' };
  assert.equal(transfer.refresh(f.live), true);
  assert.deepEqual([...draft.onlineModes()], ['queue','steer']);
  assert.equal(await transfer.submit('send'), 'blocked');
  assert.equal(transfer.refresh({...f.live, draftAccount:digest('f')}), false);
  assert.equal(transfer.refresh({...f.live, directory:'/different'}), false);
  assert.equal(transfer.refresh({...f.live, canCompose:false}), false);
  assert.equal(transfer.refresh({...f.live, modes:[]}), true);
  assert.deepEqual([...draft.onlineModes()], []);
  f.live = {...f.proof};
  assert.equal(transfer.refresh(f.live), true);
  assert.deepEqual([...draft.onlineModes()], ['send']);
  assert.equal(JSON.stringify(draft.fields.value()), input);
  assert.deepEqual(await f.read(), before);
  assert.equal(f.calls.length, 0);
  await draft.store();
  assert.equal(await transfer.submit('send'), 'submitted');
  assert.deepEqual(f.posts().map(item=>item.body.text), ['> 参考内容\n\n尚在输入']);
  assert.equal((await f.read()).value.outbox.length, 0);
});

test('A08 live side input survives mode changes without switching owner or posting a stale gesture', async t => {
  const f = await fixture(t), side = f.sideEditor();
  await side.open('', '', true);
  side.fields.text = '仅在当前输入框';
  const live = {...f.side, sideTurn:'turn-1', sideModes:['queue','steer']};
  assert.equal(side.refresh(live), true);
  assert.deepEqual([...side.modes], ['queue','steer']);
  assert.equal(side.refresh({...live, parentAccount:digest('9')}), false);
  assert.equal(side.refresh({...live, sideParent:key(randomUUID())}), false);
  assert.equal(side.refresh({...live, temporary:true}), false);
  assert.equal(await side.submit('send'), 'blocked');
  assert.equal(side.refresh(f.side), true);
  assert.deepEqual([...side.modes], ['send']);
  assert.equal(side.fields.text, '仅在当前输入框');
  await side.release();
  assert.equal(f.calls.length, 0);
  const reopened = f.sideEditor();
  await reopened.open('', '', true);
  assert.equal(reopened.fields.text, '');
  await reopened.release();
});

async function permissionFixture(t) {
  const f = await fixture(t);
  Object.assign(f.proof, {permissionRuntime:'desktop', permissionMode:'ask', modelVersion:'c'.repeat(24), canPlan:true, workMode:'plan'});
  Object.assign(f.live, f.proof);
  f.options = [{preset:'ask',available:true},{preset:'auto-review',available:true},{preset:'full-access',available:true}];
  f.respond = ({body}) => body ? {applied:true,confirmed:true,permissionMode:body.preset} : {current:'ask',options:f.options};
  return f;
}

test('A08 current desktop plan initializes only a blank editor, preserving subsequent selections and text',async t=>{
  const f = await permissionFixture(t), {draft, transfer} = await f.open();
  assert.equal(draft.plan,true);
  draft.plan=false; transfer.refresh(f.live); assert.equal(draft.plan,false);
  draft.fields.text='pending'; draft.plan=true;
  transfer.refresh({...f.live,workMode:'default'}); assert.equal(draft.plan,true);
  assert.equal(draft.fields.text,'pending'); assert.equal(f.calls.length,0);
});

test('ordinary DSH sends text with a fresh delivery receipt and never inherits locked actions',async t=>{
  const f=await fixture(t), session=JSON.stringify(['deepseek','local','session-42']);
  Object.assign(f.proof,{verifiedSession:session,page:{session,title:'DSH'},sideChats:false});
  f.live={...f.proof};
  const {draft,transfer}=await f.open();
  draft.fields.text='plain message';
  await draft.store();
  assert.equal(draft.canAttach,false);
  assert.equal(draft.skillsEnabled(),false);
  assert.equal(draft.quotable(),true);
  for(const change of [{canCompose:false},{directory:'/changed'},{draftAccount:digest('0')},
    {webVersion:'7'.repeat(24)},{modes:[]}]){
    f.live={...f.proof,...change};
    assert.equal(await transfer.submit('send'),'blocked');
  }
  assert.equal(f.calls.length,0);
  f.live={...f.proof};
  assert.equal(await transfer.submit('send'),'submitted');
  assert.equal(f.calls.length,2);
  const [get,post]=f.calls;
  assert.equal(get.path,post.path);
  assert.equal(get.body,null);
  assert.match(post.path,/^\/api\/desktop-sessions\/deepseek\/delivery\?sessionId=session-42&/);
  assert(post.path.includes('&account='+f.proof.draftAccount+'&gatewayId='+f.account.gateway));
  assert.deepEqual(post.body,{id:post.body.id,sessionId:'session-42',mode:'send',text:'plain message'});
});

test('DSH rejects locked extras on an ordinary proof and a changed version before dispatch',async t=>{
  const f=await fixture(t), session=JSON.stringify(['deepseek','local',f.root]);
  Object.assign(f.proof,{verifiedSession:session,page:{session}});
  const text={id:randomUUID(),mode:'send',text:'plain'};
  const submit=body=>f.commands().send(f.proof,body,async()=>true,async()=>true);
  f.live={...f.proof};
  for(const change of [{attachments:[randomUUID()]},{references:[{}]},{workMode:'default'},{webVersion:'a'.repeat(24)}]){
    assert.equal(await submit({...text,...change}),'blocked');
  }
  f.proof.webVersion='b'.repeat(24);
  f.live.webVersion='c'.repeat(24);
  assert.equal(await submit(text),'blocked');
  assert.equal(f.calls.length,0);
  f.live.webVersion=f.proof.webVersion;
  assert.equal(await submit(text),'submitted');
  assert.match(f.posts()[0].path,/deepseek\/delivery/);
});

test('DSH permissions bind confirmation to the same enabled label and scope', async t=>{
  const f=await fixture(t), session=JSON.stringify(['deepseek','local',f.root]);
  Object.assign(f.proof,{verifiedSession:session,page:{session},webVersion:'7'.repeat(24),
    permissionRuntime:'dsh',permissionMode:'ask'});
  f.live={...f.proof};
  const option={value:'audit',label:'仅审阅',description:'只读'};
  let current=option;
  f.respond=({body})=>body ? {status:'accepted',id:body.id,mode:body.mode} :
    {mode:'ask',modes:['ask','audit'],options:[current]};
  const commands=f.commands(), catalog=await commands.permissions(f.proof);
  for(const override of [{disabled:true},{available:false},{label:'已改变'},{description:'新范围'}]){
    current={...option,...override};
    assert.equal(await commands.permission(f.proof,'audit',true,catalog),'blocked');
  }
  current=option;
  assert.equal(await commands.permission(f.proof,'audit',false,catalog),'blocked');
  assert.equal(f.posts().length,0);
  assert.equal(await commands.permission(f.proof,'audit',true,catalog),'applied');
  assert.equal(f.posts().length,1);
});

test('A08 conversation permissions read the actual options and require a second full-access confirmation',async t=>{
  const f = await permissionFixture(t), {draft,transfer} = await f.open();
  const catalog = await draft.readPermissions();
  assert.equal(f.calls[0].path,'/api/sessions/'+f.root+'/permissions?host=local');
  assert.equal(catalog.allows('ask'),false);assert.equal(catalog.allows('full-access'),true);
  assert.equal(await transfer.applyPermission(catalog,'full-access',false),'blocked');
  assert.equal(f.posts().length,0);
  const shown = await draft.readPermissions();
  assert.equal(await transfer.applyPermission(shown,'full-access',true),'applied');
  assert.deepEqual(f.posts()[0].body,{preset:'full-access',confirmed:true,expectedRuntime:'desktop'});
  assert.equal(await transfer.applyPermission(shown,'full-access',true),'blocked');
  assert.equal(f.posts().length,1);
});

test('A08 stale ownership, access, disabled presets and children cannot mutate the root permissions',async t=>{
  const f = await permissionFixture(t), {draft,transfer} = await f.open();
  const shown = await draft.readPermissions();
  f.options[1].available=false; f.options[1].reason='受策略限制';
  assert.equal(await transfer.applyPermission(shown,'auto-review',false),'blocked');
  assert.equal((await draft.readPermissions()).allows('auto-review'),false);
  for(const change of [{permissionMode:'custom'},{permissionRuntime:'cli'},{modelVersion:'d'.repeat(24)},
    {draftAccount:digest('e')},{activeTurn:'busy'},{modes:[]},{sideParent:f.side.verifiedSession},{canCompose:false}]){
    f.live={...f.proof,...change};
    assert.equal(await f.commands().permission(f.proof,'full-access',true),'blocked');
  }
  f.live={...f.proof};f.access=false;
  assert.equal(await f.commands().permission(f.proof,'full-access',true),'blocked');
  assert.equal(await f.commands().permission(f.side,'ask',false),'blocked');
  assert.equal(f.posts().length,0);
});

test('A08 invalid catalogs fail closed, missing confirmation never reports success or replays a write',async t=>{
  const f=await permissionFixture(t), {draft,transfer}=await f.open();
  const options=f.options;
  for(const bad of [[],[options[1],options[1]],[{preset:'arbitrary',available:true}],[{preset:'ask',available:1}]]){
    f.options=bad;await assert.rejects(draft.readPermissions());
  }
  f.options=options;
  const shown=await draft.readPermissions();
  f.respond=({body})=>body?{applied:true,confirmed:false,permissionMode:body.preset}:{current:'ask',options};
  assert.equal(await transfer.applyPermission(shown,'auto-review',false),'unknown');
  transfer.refresh(f.live);
  assert.equal(await transfer.applyPermission(shown,'auto-review',false),'blocked');
  assert.equal(f.posts().length,1);
});

test('goal and compact only use the pinned root and never the delivery endpoint',async t=>{
  const f=await fixture(t);
  Object.assign(f.proof,{canGoal:true,canCompact:true,composerVersion:'b'.repeat(24),modes:['send']});
  f.live={...f.proof};
  f.respond=({body})=>({id:body.id,sessionId:f.root,confirmed:true,status:body.action==='compact'?'accepted':'active'});
  assert.equal(await f.commands().composerAction(f.proof,'create','完成目标'),'submitted');
  assert.equal(await f.commands().composerAction(f.proof,'create','完成目标'),'blocked');
  assert.equal(await f.commands().composerAction(f.side,'create','其他目标'),'blocked');
  f.live.composerVersion='c'.repeat(24);
  assert.equal(await f.commands().composerAction(f.proof,'compact',''),'blocked');
  assert.equal(f.posts().length,1);
  assert.match(f.posts()[0].path,/\/composer-action\?host=local$/);
  assert.equal(f.posts()[0].body.objective,'完成目标');
});

for(const temporary of [true,false])test('A11 accepted side send clears only the submitted draft, temporary='+temporary,async t=>{
  const f=await fixture(t);
  if(temporary)Object.assign(f.side,{temporary:true,draftAccount:'temporary:'+f.child});
  const editor=f.sideEditor();await editor.open('','');editor.fields.text='side draft';
  f.respond=({body})=>({id:body.id,status:'accepted'});
  assert.equal(await editor.submit('send'),'confirmed');
  assert.equal(await editor.submit('send'),'blocked');
  await editor.release();
  const next=f.sideEditor();await next.open('','');assert.equal(next.fields.text,'');await next.release();
  assert.equal(f.posts().length,1);
});

test('P0 ordinary submit verifies one current writer before receipt, CSRF and one CAS claim', async t => {
  const f = await fixture(t), {draft,transfer} = await f.open();
  draft.fields.text = 'test';
  await draft.store();
  f.verifications = 0;
  assert.equal(await transfer.submit('send'),'submitted');
  assert.equal(f.verifications,1);
  assert.equal(f.calls.length,2);
  assert.equal(f.posts().length,1);
});

test('A08 A09 typed follow-up is scoped to a claimed send and survives accepted or lost replies', async t=>{
 const source=readFileSync('mobile/harmony/entry/src/main/ets/pages/ConversationInput.ets','utf8');
 const methods=source.slice(source.indexOf('  private showPending('),source.indexOf("  @State error:"));
 for(const child of [false,true])for(const lost of [false,true]){
  const f=await fixture(t), proof=child?f.side:f.proof;
  vm.runInContext(stripTypeScriptTypes('class Follow {'+methods+'} globalThis.Follow=Follow;'),f.context);
  const panel=Object.assign(new f.context.Follow(),{current:()=>proof,active:true,workspaceCurrent:()=>true,following:''});
  const transfer=child?f.sideEditor():(await f.open()).transfer;
  if(child)await transfer.open('','');
  const editor=child?transfer:transfer.input();
  editor.fields.text='first';
  if(child)await transfer.save();else await editor.store();
  let claimed=0;
  f.respond=async({body})=>{
   if(!body)return {deliveryVersion:1,account:proof.draftAccount,status:'notFound',ready:true};
   assert.equal(claimed,1);assert.equal(panel.pendingPreview,'first');
   panel.following='第二条📚';
   assert.equal(body.text,'first');
   if(lost)throw Error('lost receipt');
   return {id:body.id,status:'accepted'};
  };
  const status=await transfer.submit('send',(preview,count)=>{claimed++;panel.showPending(proof,preview,count);});
  assert.equal(status,lost?'unknown':child?'confirmed':'submitted');
  assert.equal(f.posts().length,1);
  const next={fields:{text:'older',quotes:[],select(a,b){assert.equal(a,b);}},files:[]};
  assert.equal(panel.takeFollowing(proof,next),false);assert.equal(next.fields.text,'older');
  next.fields.text='';
  assert(panel.takeFollowing(proof,next));assert.equal(next.fields.text,'第二条📚');
  panel.following='private';panel.followingOwner=proof;
  next.fields.text='';assert(!panel.takeFollowing({...proof,draftAccount:digest('f')},next));assert.equal(next.fields.text,'');
  await transfer.release();
 }
});

test('A08 A09 a send sample covers the preflight and unique write, receipt loss cannot produce a settlement',async t=>{
 for(const side of [false,true])for(const lost of [false,true]){
  const f=await fixture(t),events=[];
  const transfer=side?f.sideEditor():(await f.open()).transfer;
  if(side)await transfer.open('','');
  const editor=side?transfer:transfer.input();
  editor.fields.text='sample';
  if(side)await transfer.save();else await editor.store();
  const op={mark:event=>events.push(event)};
  f.samples=[];
  f.respond=async({body})=>{
   if(!body)return {deliveryVersion:1,account:f.proof.draftAccount,status:'notFound',ready:true};
   if(lost)throw Error('lost receipt');
   return {id:body.id,status:'accepted'};
  };
  const result=await transfer.submit('send',()=>op.mark('claimed'),op);
  assert.equal(result,lost?'unknown':side?'confirmed':'submitted');
  assert.deepEqual(events,['verify','verified','claimed','dispatch',...(lost?[]:['receipt','settled'])]);
  assert.equal(f.samples.length,side?1:2);
  assert(f.samples.every(sample=>sample===op));
  assert.equal(f.posts().length,1);await transfer.release();
 }
});

test('A08 local summary precedes the first await and a failed save restores the same draft without a claim',async t=>{
 const f=await fixture(t);
 const ui=readFileSync('mobile/harmony/entry/src/main/ets/pages/ConversationInput.ets','utf8');
 const methods=ui.slice(ui.indexOf('  private checkInput('),ui.indexOf('  @State following:'))+
  ui.slice(ui.indexOf('  private async submitEditor('),ui.indexOf('  @Builder',ui.indexOf('  private async submitEditor(')));
 f.context.GatewayHttp.begin=()=>undefined;
 vm.runInContext(stripTypeScriptTypes('class Local {'+methods+'} globalThis.Local=Local;'),f.context);
 const wait=Promise.withResolvers(),text='a'.repeat(159)+'📖';
 const model={fields:{text,quotes:[{}]},files:[{}]};
 let saves=0,sends=0;
 const host=Object.assign(new f.context.Local(),{active:true,current:()=>f.proof,workspaceCurrent:()=>true,editingDraft:model,
  transferDraft:{submit(){sends++;}},flushEditor(){saves++;return wait.promise;},update(){}});
 const submitted=host.submitEditor('send');
 await host.submitEditor('send');
 assert.equal(saves,1);assert.equal(sends,0);
 assert.equal(host.checkingPreview,'引用 1 · 附件 1 · '+'a'.repeat(159));
 assert.match(host.submitStatus,/核对/);assert(!host.pendingPreview);
 wait.resolve(false);await submitted;
 assert.equal(host.checkingPreview,'');assert.equal(host.submitStatus,'');assert.equal(sends,0);
 assert.equal(host.editingDraft.fields.text,text);assert.equal(host.editingDraft.files.length,1);
 for(const mode of ['check','pending','']){host.checkInput(model,mode);assert.equal(host.checkingPreview,'');}
 host.sideEditor=model;host.editingDraft=null;host.checkInput(model,'queue');assert(host.checkingPreview);
 host.checkInput(model,'');assert.equal(host.checkingPreview,'');
 host.active=false;host.checkInput(model,'send');assert.equal(host.checkingPreview,'');
});

test('A08 preflight scope ends before claim and on every early exit, never reaching POST', async t => {
  const f = await fixture(t);
  const seen = new Set();
  for (const outcome of ['submitted','waiting','denied','lost','stale','failed']) {
    let batch, closed = false;
    const steps = [];
    f.live = {...f.proof, directory:outcome==='stale' ? '/other' : '/work'};
    f.access = outcome !== 'denied';
    f.inspectBatch = (step, value) => {
      steps.push(step);
      if (step === 'writer') {
        assert(value && !seen.has(value));
        batch = value; seen.add(value);
        batch.finish = () => { closed = true; };
      } else if (step === 'post') {
        assert(closed); assert.equal(value, undefined);
      } else { assert.equal(value, batch); assert(!closed); }
    };
    f.respond = ({body}) => {
      if (!body && outcome === 'failed') throw Error('preflight interrupted');
      if (!body) return {deliveryVersion:1,account:f.proof.draftAccount,status:'notFound',ready:outcome!=='waiting'};
      if (outcome === 'lost') throw Error('reply lost');
      return {id:body.id,status:'accepted'};
    };
    const result = await f.commands().send(f.proof, {id:randomUUID(),mode:'send',text:'fixture'},
      async () => { steps.push('claim'); return closed; }, async () => true);
    assert.equal(result, ({submitted:'submitted',waiting:'waiting',lost:'unknown'})[outcome] || 'blocked');
    assert(closed);
    assert.deepEqual(steps,['writer','delivery','auth','claim','post'].slice(0,
      ({stale:1,waiting:2,failed:2,denied:3})[outcome] || 5));
  }
  assert.equal(f.posts().length,2);
});

test('A08 recent delivery preflight is single-use and never replaces final authorization or unknown checks',async t=>{
  for(const problem of ['ok','denied','wrong-id','missing','changed','waiting','known','check']){
    const f=await fixture(t),id=randomUUID(),steps=[];
    f.access=problem!=='denied';
    f.reader.recent=async(session,offset,preview,send,show,op,checks,prior,lookup)=>{
      steps.push('recent');
      if(problem==='check'){assert.equal(lookup,undefined);return f.live;}
      assert.equal(lookup.id,id);assert.equal(lookup.account,f.proof.draftAccount);
      assert.equal(lookup.cookie,f.cookie);assert.equal(lookup.receipt,undefined);
      lookup.requested=true;
      if(problem!=='missing')lookup.receipt={deliveryVersion:1,id:problem==='wrong-id'?randomUUID():id,
        account:lookup.account,ready:problem!=='waiting',status:problem==='known'?'accepted':'notFound'};
      if(problem==='changed')f.cookie='other';
      return f.live;
    };
    f.inspectBatch=step=>steps.push(step);
    f.respond=({body})=>body?{id,status:'accepted'}:
      {deliveryVersion:1,account:f.proof.draftAccount,status:'accepted',ready:false};
    const result=await f.commands().send(f.proof,{id,mode:'send',text:'fixture'},
      async()=>{steps.push('claim');return true;},async()=>true,false,problem==='check');
    assert.equal(result,({ok:'submitted',waiting:'waiting',check:'submitted'})[problem]||'blocked');
    assert.equal(f.posts().length,problem==='ok'?1:0);
    if(problem==='ok')assert.deepEqual(steps,['recent','auth','claim','post']);
    if(problem==='check')assert.deepEqual(steps,['recent','delivery']);
  }
});

test('A11 new temporary sibling requires explicit support and a fresh creation receipt', async t => {
  const f=await fixture(t), next=randomUUID();
  f.items=[{temporary:true,session:f.side.verifiedSession}];
  f.respond=async()=>({temporary:true,host:'local',parentId:f.root,id:next});
  const create=()=>f.commands().sideLifecycle(f.proof,'create-temporary','','');
  assert.equal(await create(),'blocked'); assert.equal(f.posts().length,0);
  f.multipleTemporary=true;
  assert.equal(await create(),key(next));
  assert.equal(f.posts().length,1); assert.equal(f.posts()[0].body.newTemporary,true);
});

test('A11 receiving an old child for a new temporary intent is uncertain and cannot be replayed',async t=>{
  const f=await fixture(t);
  f.items=[{temporary:true,session:f.side.verifiedSession}]; f.multipleTemporary=true;
  f.respond=async()=>({temporary:true,host:'local',parentId:f.root,id:f.child});
  const create=()=>f.commands().sideLifecycle(f.proof,'create-temporary','','');
  assert.equal(await create(),'unknown'); assert.equal(await create(),'blocked');
  assert.equal(f.posts().length,1);
});

test('a new writer with the same account and session cannot adopt a prior send', async t => {
  const f = await fixture(t);
  f.proof.writerScope = f.live.writerScope = 'owner-1';
  const {draft,transfer} = await f.open();
  draft.fields.text = '原账号文字';
  await draft.store();
  f.live.writerScope = 'owner-2';
  assert.equal(transfer.refresh(f.live),false);
  assert.equal(await transfer.submit('send'),'blocked');
  assert.equal(f.posts().length,0);
  await transfer.release();
});

test('temporary text is scoped to a writer and a revoked writer cannot refill memory', async t => {
  const f = await fixture(t);
  Object.assign(f.side,{temporary:true,draftAccount:'temporary:'+f.child,writerScope:'first'});
  const editor=f.sideEditor(); await editor.open('','');
  editor.fields.text='仅限原窗口'; assert(await editor.save()); await editor.release();
  f.side.writerScope='second';
  const next=f.sideEditor(); await next.open('','');
  assert.equal(next.fields.text,'');
  next.fields.text='新窗口';
  const gate=Promise.withResolvers(),wait=f.archive.serial(()=>gate.promise);
  const saving=next.save();
  f.context.CommandLedger.clearTemporary();
  gate.resolve();await wait;assert.equal(await saving,false);await next.release();
  const final=f.sideEditor();await final.open('','');assert.equal(final.fields.text,''); await final.release();
  assert.equal(f.posts().length,0);
});

test('a changed writer cannot reopen or overwrite a saved root or ordinary child draft', async t => {
  const f=await fixture(t);
  f.proof.writerScope=f.live.writerScope=f.side.writerScope=digest('a');
  const {draft,transfer}=await f.open();
  draft.fields.text='主聊保留'; await draft.store(); await transfer.release();
  const side=f.sideEditor(); await side.open('','');
  side.fields.text='侧聊保留'; assert(await side.save()); await side.release();
  f.proof.writerScope=f.live.writerScope=f.side.writerScope=digest('b');
  await assert.rejects(f.open(),/归属/);
  await assert.rejects(f.sideEditor().open('',''),/归属/);
  f.proof.writerScope=f.live.writerScope=f.side.writerScope=digest('a');
  const again=await f.open(); assert.equal(again.draft.fields.text,'主聊保留'); await again.transfer.release();
  const original=f.sideEditor(); await original.open('','');
  assert.equal(original.fields.text,'侧聊保留'); await original.release();
  assert.equal(f.posts().length,0);
});

test('temporary draft capacity refuses a new save without evicting existing unsent edits', async t => {
  const f=await fixture(t);
  const children=Array.from({length:13},()=>randomUUID());
  const open=async id=>{
    Object.assign(f.side,{temporary:true,verifiedSession:key(id),page:{session:key(id)},draftAccount:'temporary:'+id});
    const editor=f.sideEditor(); await editor.open('',''); return editor;
  };
  for(const [index,id] of children.entries()){
    const editor=await open(id); editor.fields.text='保留'+index;
    assert.equal(await editor.save(),index<12);
    assert.equal(editor.fields.text,'保留'+index);
    await editor.release();
  }
  const first=await open(children[0]); assert.equal(first.fields.text,'保留0');
  first.fields.text='继续写'; assert(await first.save()); await first.release();
  assert.equal(f.posts().length,0);
});


test('A06 recovery cannot release an old command between proof, editor check and dispatch',async t=>{
 for(const at of ['auth','editor','claim']){
  const f=await fixture(t),{draft,transfer}=await f.open();
  f.reader.actionEpoch=3;
  draft.fields.text='保留文字';await draft.store();
  const target=at==='auth'?f.reader:draft,method=at==='auth'?'commandAccess':at==='editor'?'unchanged':'claim';
  const original=target[method].bind(target);
  target[method]=async(...args)=>{const result=await original(...args);f.reader.actionEpoch++;return result;};
  assert.equal(await transfer.submit('send'),at==='claim'?'unknown':'blocked',at);
  assert.equal(f.posts().length,0,at);
  assert.equal(draft.pending().length,at==='claim'?1:0,at);
 }
});
