'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const crypto = require('node:crypto');
const {readFileSync} = require('node:fs');
const {stripTypeScriptTypes} = require('node:module');
const {DatabaseSync} = require('node:sqlite');
const vm = require('node:vm');
const read = name => readFileSync('mobile/harmony/entry/src/main/ets/' + name + '.ets', 'utf8').replaceAll('\r\n', '\n');
const service = name => read('services/' + name).replace(/^import .*;$/gm, '').replaceAll('export ', '');
function section(text, start, end) {
  const i = text.indexOf(start), j = text.indexOf(end, i + 1);
  assert(i >= 0 && j > i, start + ' / ' + end);
  return text.slice(i, j);
}
const hash = value => crypto.createHash('sha256').update(value).digest('hex');
const session = n => JSON.stringify(['codex', 'local', '00000000-0000-0000-0000-' + String(n).padStart(12, '0')]);
const context = vm.createContext({Uint8Array, Promise, setTimeout, clearTimeout, GatewayHttp: class {}, util: {
  generateRandomUUID: crypto.randomUUID,
  TextEncoder: class { encodeInto(text) { return new TextEncoder().encode(text); } },
  Base64Helper: class { encodeToStringSync(data) { return Buffer.from(data).toString('base64'); } },
  TextDecoder: {create() {const decoder = new TextDecoder('utf-8', {fatal:true});
    return {decodeToString:(data,options) => decoder.decode(data,options)};}}
}, cryptoFramework: {createMd() {
  const md = crypto.createHash('sha256');
  return {update: async ({data}) => md.update(data), digest:async () => ({data:md.digest()})};
}}});
function load(source, names) {
  vm.runInContext(stripTypeScriptTypes('(function() {\n' + source +
    '\nObject.assign(globalThis, {' + names + '});\n}())'), context);
}
load(section(service('OnlineReader'), 'class SessionTarget', 'function listPath'), 'SessionTarget');
for (const name of ['OfflineArchive','Digest','HistoryTransfer','ReadingCode','ArchiveReader','NativeDraft',
  'OfflineStore','OfflineFiles','OfflineCapture','OfflineCleanup','OfflineAttachmentList']) {
  const source = service(name);
  const names = [...source.matchAll(/^(?:class|(?:async )?function) ([A-Za-z0-9_]+)/gm)].map(match => match[1]);
  load(source, names.join(','));
}
const shell = read('pages/Index');
load('class LocalShell {\n' + section(shell, '  private coverLocalReader()', '  private recordRevision:') + '\n' +
  section(shell, '  private closeRecords()', '  private async records(') + '\n}', 'LocalShell');
const reader = read('pages/ReadingPage');
load('class LocalPage {\n' + section(reader, '  private async checkOnline()', '  private async load(') +
  '\n}', 'LocalPage');

async function fixture(t) {
  const sql = new DatabaseSync(':memory:');
  t.after(() => sql.close());
  const db = {run:async (q,args=[]) => {sql.prepare(q).run(...args);},
    rows:async (q,args=[]) => sql.prepare(q).all(...args).map(Object.values)};
  const archive = new context.OfflineArchive(db); await archive.init();
  const base = 'https://fixture.example';
  const account = await archive.bind(base, 'Demo', 'a'.repeat(32), 'b'.repeat(64));
  const network = {available:true, unmetered:true, epoch:'test'};
  const transfer = new context.HistoryTransfer(archive, network, () => 1024 * 1024 * 1024);
  const f = {archive, account, base, db, sql, transfer, network, posts:0, reads:0,
    visible:true, rejected:false, owner:hash('writer'), permissions:true, id:session(1)};
  const current = () => f.visible && f.permissions;
  const access = {account, archive, owner:f.owner, current,
    request:async (path, source) => {
      f.reads++;
      if (source) {f.posts++; assert.equal(path, 'manifest');}
      return f.request(path, source);
    },
    fetch:async (client, part) => archive.serial(() => client.put(account, part, f.data, part.sha256))};
  f.access = access;
  f.current = current;
  f.cleanup = new context.OfflineCleanup(archive, account, current);
  f.rows = [row('q', 'question', {role:'user'}), row('a','answer')];
  f.snapshot = (id=f.id) => ({page:{session:id, title:'Saved', cursor:'', rows:f.rows, next:f.next || ''},
    binding:'root', verifiedSession:id, writerScope:f.owner, directory:'project', sourceVersion:'1'.repeat(24),
    draftGateway:'a'.repeat(64), draftAccount:'b'.repeat(64), attachEpoch:'one', listOffset:0, previous:''});
  f.online = {offlineReader(){return this;}, recent:async id => f.snapshot(id),
    offlineAccess:async () => access, read:async request => f.read(request), cancel(){}};
  f.capture = () => new context.OfflineCapture(f.online, transfer, current, () => {f.rejected = true;}, () => {});
  f.selection = () => new context.OfflineSelection(f.snapshot(), f.rows, f.next || '', current);
  f.save = (options={}, selection=f.selection()) => f.capture().save(f.id, selection, options);
  f.page = () => archive.page(account, f.id, {});
  f.count = table => sql.prepare('SELECT COUNT(*) AS n FROM ' + table + ' WHERE account=?').get(account.id).n;
  return f;
}
function row(key, text, other={}) {
  return new context.ReadingRow({key, text, role:'assistant', version:'v1', turnId:'turn',
    turnStatus:'completed', turnStartedAt:123, ...other});
}
function attachment(f) {
  const data = f.data = Buffer.from('saved image'), version = hash(data);
  const source = {cacheSessionId:f.id, sessionId:JSON.parse(f.id)[2], id:hash('source'), entry:'local',
    archived:false, client:'codex', host:'local'};
  const item = {kind:'attachment', chunkBytes:524288, turnId:'turn', questionTime:123, session:source, variant:'original',
    id:hash('item'), cacheSessionId:f.id, version, name:'image.png', uploadId:'image', attachmentKey:'image',
    recordKey:'q', recordVersion:'v1', bytes:data.length, mime:'image/png',
    chunks:[{index:0,offset:0,bytes:data.length,sha256:version}]};
  const job = {id:'c'.repeat(32), status:'preparing', estimate:false, sessionCount:1};
  f.rows[0] = row('q','question',{role:'user',attachments:[{name:'image.png', onlineLabel:true,
    session:f.id, uploadId:'image', path:'private', url:'https://invalid.example'}]});
  f.request = async (path, id) => {
    if (path === 'catalog?cursor=0') {return {sessions:[source], nextCursor:null};}
    if (id) {
      assert.equal(id, source.id);
      if (f.unknown) {throw new Error('lost');}
      return job;
    }
    assert.equal(path,'manifest?id=' + job.id + '&cursor=a0');
    return {...job, status:'ready', failedSessions:0, items:[{...item, variant:'preview'}, item], nextCursor:null};
  };
  return {item,source,version};
}

test('P2 offline capture keeps the original copy on interrupted commit, storage failure and batch skip', async t => {
  const f = await fixture(t);
  assert(await f.save());
  const page = await f.page();
  assert.equal(page.rows.at(-1).text, 'answer');
  assert.equal(await f.save({history:true}, null), false);
  const original = f.db.run;
  f.rows[1].text = 'new answer';
  f.db.run = async (...args) => {
    await original(...args);
    if (args[0].startsWith('DELETE FROM sessions')) {f.visible = false;}
  };
  await assert.rejects(f.save());
  assert.equal((await f.page()).syncedAt, page.syncedAt); assert.equal(f.archive.captures.size, 0);
  f.visible = true;
  f.db.run = async (...args) => {
    if (args[0].includes('INTO records')) {throw new Error('full');}
    return original(...args);
  };
  await assert.rejects(f.save(), /full/);
  assert.equal((await f.page()).rows.at(-1).text, 'answer');
  f.db.run = original;
  assert(await f.save()); assert.equal((await f.page()).rows.at(-1).text, 'new answer');
  assert.equal(f.posts,0);
});

test('P2 offline rejects cross session, identity, version, route and unknown completion before storing', async t => {
  const f = await fixture(t);
  for (const [field, value] of Object.entries({binding:'other', sourceVersion:'x', writerScope:'other',
    draftAccount:'other', attachEpoch:'other', sideParent:'parent', temporary:true, directory:'moved'})) {
    const selection = f.selection(); selection.proof[field] = value;
    await assert.rejects(f.save({}, selection));
  }
  f.online.recent = async () => f.snapshot(session(5));
  await assert.rejects(f.save());
  let read = 0;
  f.online.recent = async () => ({...f.snapshot(),sourceVersion:String(++read)});
  await assert.rejects(f.save({},null));
  f.online.recent = async () => ({identityRejected:true});
  await assert.rejects(f.save()); assert(f.rejected);
  assert.equal(f.count('sessions'),0);
});

test('P2 Unicode process bodies and earlier rows follow only the original key, version and cursor', async t => {
  const f = await fixture(t), summary = new context.ReadingRow({key:'p', turnId:'turn', version:'v1', processCount:1}, 'process');
  f.next = 'older'; f.rows.splice(1,0,summary);
  const calls = [];
  f.read = async route => {
    calls.push([route.mode, route.cursor]);
    const result = f.snapshot(), page=result.page; page.cursor = route.cursor; page.next = '';
    if (route.mode === 'recent') {
      page.rows = [row('old','old',{turnId:'earlier',turnStartedAt:5})];
    } else if (route.mode === 'process') {
      page.rows = [row('command','echo',{role:'activity',kind:'commandExecution',truncated:true})];
    } else {
      const part = route.cursor ? 'output' : '😀echo\n\n';
      result.page = new context.ReadingPage(route, {key:'command', version:'v1', offset:Number(route.cursor),
        next:route.cursor ? null : 7, bodyLength:13, text:part, activityInputLength:5, activityOutputOffset:7});
    }
    return result;
  };
  await f.save({history:true, processes:true});
  assert.deepEqual(calls,[['recent','older'],['process',''],['body',''],['body','7']]);
  const rows = await f.db.rows('SELECT key,content FROM records ORDER BY asked,position');
  assert.deepEqual(rows.map(r=>r[0]), ['old','q','offline-process:turn:q','command','a']);
  assert.equal(JSON.parse(rows[3][1]).text, '😀echo\n\noutput');
  const before = (await f.page()).syncedAt, good = f.read;
  f.read = async route => {const result = await good(route); if (route.mode === 'body') {result.page.rows[0].version = 'bad';} return result;};
  await assert.rejects(f.save({history:true,processes:true}));
  assert.equal((await f.page()).syncedAt,before);
});

test('P2 signed original attachments publish only after complete SHA and message checks', async t => {
  const f=await fixture(t), {item,version}=attachment(f);
  item.recordVersion='changed';
  await assert.rejects(f.save({attachments:true})); assert.equal(f.count('attachment_keys'),0);
  item.recordVersion='v1';
  f.data = Buffer.from('wrong image');
  await assert.rejects(f.save({attachments:true})); assert.equal(f.count('attachment_keys'),0);
  f.data = Buffer.from('saved image');
  assert(await f.save({attachments:true}));
  assert.equal(f.posts,1); assert.equal(f.count('attachment_keys'),1); assert.equal(f.count('offline_files'),1);
  const page=await f.page(), saved=page.rows[0].attachments[0];
  assert.equal(saved.offlineVersion,version); assert.equal(saved.name,'image.png');
  for (const field of ['uploadId','desktopId','onlineLabel','path','url']) {assert(!(field in saved));}
  await assert.rejects(f.save({attachments:false}));
  assert.equal(f.count('attachment_keys'),1);
});

test('P2 interrupted manifest result is never auto-posted again, including after cleanup', async t => {
  const f=await fixture(t);attachment(f); f.unknown=true;
  await assert.rejects(f.save({attachments:true}), /未自动重试/);
  assert.equal(f.posts,1); assert.equal((await f.cleanup.prepare('unfinished')).count,0);
  await assert.rejects(f.save({attachments:true}), /待核对/);
  assert.equal(f.posts,1); assert.equal(f.count('offline_jobs'),1);
  f.unknown=false;
  await f.save({attachments:true, resetFiles:true});
  assert.equal(f.posts,2);
});

test('P2 local draft remains isolated from live drafts and survives exact single-copy cleanup', async t => {
  const f=await fixture(t);await f.save();
  const make = () => new context.NativeDraft(f.archive,f.account,f.id,'local',false,f.owner);
  const local=make(), stale=make();await local.open();await stale.open();
  assert(local.quotable());assert(local.copyOnly());assert(!local.canQueue());assert(!local.online());
  local.fields.text='本机笔记';local.addQuote('原答复','a');await local.store();
  await assert.rejects(local.store(true));await assert.rejects(local.bindOnline('a'.repeat(64),'b'.repeat(64)));
  stale.fields.text='older';await assert.rejects(stale.store());
  const live='native-draft-v1:'+f.id;
  await f.db.run('INSERT INTO composer VALUES(?,?,?,?,?,?,?,?)',[f.account.id,live,2,'unchanged',1,1,'live',1]);
  const plan=await f.cleanup.prepare('one',0,Number.MAX_SAFE_INTEGER,f.id,(await f.page()).syncedAt);
  await f.cleanup.apply(plan);
  assert.equal(f.count('sessions'),0);
  assert.equal(f.count('composer'),2);
  assert.equal((await f.archive.list(f.account)).sessions[0].id,f.id);
  const restored=make();await restored.open();
  assert.equal(restored.fields.text,'本机笔记');assert.equal(restored.fields.quotes.length,1);
  assert.equal((await f.db.rows('SELECT content FROM composer WHERE session=?',[live]))[0][0],'unchanged');
  await assert.rejects(f.archive.clear(f.account,0,Number.MAX_SAFE_INTEGER,true,()=>true));
  assert.equal(f.count('composer'),2);
});

test('P2 attachment list contains only original local records, with stale references and labels unable to open bytes',async t=>{
  const f=await fixture(t); const {version}=attachment(f);
  f.rows[1] = row('a','answer',{attachments:[{name:'record.md',onlineLabel:true,session:session(9),uploadId:'other'}]});
  await f.save({attachments:true});
  const list=new context.OfflineAttachmentList(f.archive,f.account,f.id,(await f.page()).syncedAt,f.current);
  const files=await list.page();assert.equal(files.length,2);assert.equal(list.more,false);
  assert.equal(files[0].version,version);assert.equal((await list.metadata(files[0])).mediaType,'image/png');
  assert.equal(files[1].version,'');await assert.rejects(list.metadata(files[1]));
  assert.equal(f.posts,1);
  await f.save({attachments:true});
  await assert.rejects(list.metadata(files[0]),/已变化/);
});

test('P2 attachment names alone never create a transfer job or request another source',async t=>{
  const f=await fixture(t);
  f.rows[0]=row('q','question',{role:'user',attachments:[{name:'label.jpg',session:session(7),uploadId:'unknown',onlineLabel:true}]});
  const capture=f.capture();
  await capture.save(f.id,f.selection(),{attachments:true});
  assert.equal(f.reads,0);assert.equal(f.posts,0);assert.equal(capture.missingFiles,1);
  assert.equal(f.count('offline_jobs'),0);
  assert.equal((await f.page()).rows[0].attachments[0].name,'label.jpg');
});

test('P2 read-only saved copy controls never expose delivery and handle truncated text explicitly',()=>{
  const draft=read('pages/DraftPanel');
  const local=section(draft,'  private async saveLocalBody(', '  private async confirm(');
  assert.match(local,/copyOnly\(\)/);assert.match(local,/model\.fields\.select\(0, 0\)/);
  assert.doesNotMatch(local,/sendOrChoose|enqueue|\.quotes\s*=/);
  const panel=read('pages/OfflineAttachments');
  assert.match(panel,/await reader\.offlineOwner\(proof\) !== await this\.listing\.owner\(\)/);
  assert.match(panel,/await this\.transfers\.exportAttachment/);
  assert.doesNotMatch(panel,/openUrl|openLink|postMessage|activateSession/);
  assert.match(reader,/离线正文已截断/);assert.match(reader,/删除本机副本/);
});

test('P2 cleanup isolates preview blocks and unfinished chunks from committed and legacy aliases',async t=>{
  const f=await fixture(t),{item,version}=attachment(f);
  await f.archive.keepPreview(f.account,f.base,'preview','etag','image/png',new Uint8Array([4,2]),f.current);
  await f.save({attachments:true});
  const images=await f.cleanup.prepare('previews');
  assert.equal(images.count,1); assert.equal(images.bytes,2);
  const other=await f.archive.bind('https://other.example','Second','c'.repeat(32),'d'.repeat(64));
  await f.archive.keepPreview(other,'https://other.example','another','etag','image/png',new Uint8Array([4,4,4]),f.current);
  await f.cleanup.apply(images);
  assert.equal(f.count('preview_cache'),0); assert.equal((await f.db.rows('SELECT key FROM preview_blocks'))[0][0],'another');
  assert.equal(f.count('attachment_keys'),1);
  const add=async (v,s,owned=true)=>{
    const parts=[f.account.id,v,s,'turn'];
    await f.db.run('INSERT INTO items VALUES(?,?,?,?,1,?)',[...parts,'{}']);
    if (owned) {await f.db.run('INSERT INTO offline_files VALUES(?,?,?,?,?)',[...parts,f.owner]);}
    await f.db.run('INSERT OR IGNORE INTO chunks VALUES(?,?,0,?)',[f.account.id,v,new Uint8Array([1,2,3,4])]);
  };
  await add(version,session(8)); await add(hash('partial'),session(8)); await add(hash('legacy'),session(9),false);
  await f.db.run('INSERT INTO offline_jobs VALUES(?,?,?,?,?)',[f.account.id,session(8),f.owner,item.session.id,'d'.repeat(32)]);
  await f.db.run('INSERT INTO offline_jobs VALUES(?,?,?,?,?)',[f.account.id,session(10),f.owner,item.session.id,'']);
  const pending=await f.cleanup.prepare('unfinished'); assert.equal(pending.bytes,4);
  await f.cleanup.apply(pending);
  assert.equal(f.count('chunks'),2);assert.equal(f.count('attachment_keys'),1);
  assert.equal(f.count('items'),2);assert.equal(f.count('offline_jobs'),1);
  assert.equal((await f.db.rows('SELECT session FROM offline_jobs'))[0][0],session(10));
  await f.cleanup.apply(await f.cleanup.prepare('copies'));
  assert.equal(f.count('chunks'),1); assert.equal(f.count('offline_files'),0); assert.equal(f.count('items'),1);
  assert.equal((await f.db.rows('SELECT version FROM chunks'))[0][0],hash('legacy'));
  assert.equal((await f.archive.current(f.account)).revision, f.account.revision);
});

test('P2 time range uses save time, re-verifies scope on confirmation and never touches older imports',async t=>{
  const f=await fixture(t);
  await f.save(); const first=(await f.page()).syncedAt;
  const stale=await f.cleanup.prepare('copies');
  f.id=session(2);await f.save();
  await assert.rejects(f.cleanup.apply(stale),/范围已变化/);
  await f.db.run('UPDATE sessions SET synced=? WHERE id=?',[first+2,f.id]);
  await f.db.run('UPDATE offline_scopes SET stamp=? WHERE session=?',[first+2,f.id]);
  await f.archive.merge(f.account,{source:'manual',sessionId:session(3),title:'Legacy',clearRevision:'0',
    syncedAt:100,complete:true,turns:[{id:'old',questionTime:1,messages:[{key:'legacy',version:'1',role:'assistant',text:'kept'}]}]});
  const range=await f.cleanup.prepare('range',0,first+1);
  assert.equal(range.count,1);
  f.visible=false;await assert.rejects(f.cleanup.apply(range));f.visible=true;
  f.archive.captures.add(f.account.id);await assert.rejects(f.cleanup.apply(range));f.archive.captures.clear();
  await f.cleanup.apply(range);assert.equal(f.count('sessions'),2);
  assert.equal(await f.archive.page(f.account,session(1),{}),null);
  assert.equal((await f.page()).title,'Saved');
  assert.equal((await f.archive.page(f.account,session(3),{})).title,'Legacy');
  const current=await f.cleanup.prepare('copies');
  await f.archive.status(f.account,'revoked');
  await assert.rejects(f.cleanup.apply(current));
  assert.equal(f.count('sessions'),2);
});

test('P2 failed selective cleanup rolls back and stale captures cannot repopulate deleted copies',async t=>{
  const f=await fixture(t);await f.save();
  const writer=new context.OfflineStore(f.access,f.id); await writer.begin(false);
  const original=f.db.run, plan=await f.cleanup.prepare('copies');
  f.db.run=async (...args)=>{await original(...args);if(args[0].startsWith('DELETE FROM sessions')){f.visible=false;}};
  await assert.rejects(f.cleanup.apply(plan));f.visible=true; f.db.run=original;
  assert.equal(f.count('sessions'),1);assert.equal(f.count('records'),2);
  await f.cleanup.apply(plan);
  await assert.rejects(writer.commit('stale',[{id:'t',questionTime:1,messages:[]}],true,[],f.transfer));
  assert.equal(f.count('sessions'),0);assert.equal(f.count('records'),0);
});

test('P2 native copy restores the same draft after suspension while connected, resumes the live route only on exit',async t=>{
  const f=await fixture(t);await f.save();
  const editor=new context.NativeDraft(f.archive,f.account,f.id,'local',false,f.owner);
  await editor.open();editor.fields.text='保持原稿';
  const events=[];
  const page=Object.assign(new context.LocalShell(),{reading:f.account,archive:f.archive,recordRevision:2,
    recordsOpen:true,connected:true,workspaceOpen:false,visible:false,foreground(){return this.visible;},readingCopy:()=>true,
    onlineReader:{cancel:()=>events.push('cancel')},flushReading:async()=>{events.push('flush');await editor.store();return true;},
    checkReading:()=>editor.unchanged(), closeReader(){events.push('close');this.reading=null;},toast(){},
    updateForeground(){},resumePrivate:()=>events.push('resume'),runtime:{blocked:true},notificationTap(){},
    resumeWorkspace(){assert.fail('must reverify before workspace re-entry');}});
  page.coverLocalReader();assert(page.readerCovered);assert.deepEqual(events,['cancel','flush']);
  page.visible=true;await page.resumeLocalReader();
  assert(!page.readerCovered);assert.equal(page.reading,f.account);assert(page.runtime.blocked);
  const reopened=new context.NativeDraft(f.archive,f.account,f.id,'local',false,f.owner);await reopened.open();
  assert.equal(reopened.fields.text,'保持原稿');
  page.closeReader();page.closeRecords();
  assert.deepEqual(events,['cancel','flush','close','resume']);
  assert.match(section(shell,'  onBackPress()', '  private closeRecords()'),/if \(this\.cover && this\.connected && !this\.recordsOpen\)/);
  assert.match(shell,/if \(this\.cover && this\.connected && !this\.recordsOpen && !this\.privateMessage/);
});

test('P2 cached reader never uncovers a revoked account or a changed local draft',async t=>{
  for(const event of ['revoked','expired','changed','snapshot']){
    const f=await fixture(t);await f.save();
    const page=Object.assign(new context.LocalShell(),{reading:f.account,archive:f.archive,recordRevision:2,
      recordsOpen:true,connected:true,visible:false,foreground(){return this.visible;},readingCopy:()=>event!=='snapshot',
      onlineReader:{cancel(){}},flushReading:async()=>true,checkReading:async()=>event!=='changed',
      closeReader(){this.closed=true;this.reading=null;},toast(){}});
    page.coverLocalReader();if(event==='revoked'||event==='expired'){await f.archive.status(f.account,event);}
    page.visible=true;await page.resumeLocalReader();assert(page.closed,event);assert.equal(page.reading,null);
  }
});

test('P2 checking online preserves local scope and rejects mismatched origin before replacing the page',async t=>{
  const f=await fixture(t);await f.save();
  const route = new context.ReadingRoute('recent',f.id);route.anchorKey='a';
  const events=[];
  const page=Object.assign(new context.LocalPage(),{online:{recent:async()=>f.snapshot(),offlineOwner:async()=>hash('other')},
    archive:f.archive,account:f.account,timeline:{},route,checking:false,paging:false,snapshot:false,
    revision:1,movement:1,draft:{},flushDraft:async()=>{events.push('flush');return true;},localAllowed:()=>true,
    getUIContext:()=>({getPromptAction:()=>({showToast:()=>events.push('retained')})}),
    remember:()=>events.push('remember'),projectRows:()=>f.rows,setReadingTitle(){},source:{load:()=>events.push('load')},
    restore:()=>events.push('restore')});
  await page.checkOnline();assert.deepEqual(events,['flush','retained']);assert(!page.snapshot);assert.equal(page.route,route);
  page.online.offlineOwner=async()=>f.owner;
  await page.checkOnline();assert(page.snapshot);assert.equal(page.localReturn,route);assert.equal(page.draft,null);
  assert.deepEqual(events.slice(-3),['remember','load','restore']);
  assert.equal(f.posts,0);
});
