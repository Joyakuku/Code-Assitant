'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const {readFileSync} = require('node:fs');
const {stripTypeScriptTypes} = require('node:module');
const vm = require('node:vm');

const read = name => readFileSync('mobile/harmony/entry/src/main/ets/' + name + '.ets', 'utf8').replaceAll('\r\n', '\n');
const page = name => read('pages/' + name);
const service = name => read('services/' + name);
function slice(src, start, end) {
  const from = src.indexOf(start), to = src.indexOf(end, from + 1);
  assert(from >= 0 && to > from, start + ' to ' + end);
  return src.slice(from, to);
}
const conversation = page('ConversationInput');
const side = page('SideComposer');
const logic = [
  slice(service('NativeCommands'), 'function sameWriter(', '// Each ledger'),
  'class Project {' + slice(page('ProjectPanel'), '  private previewFile()', '  private async prepareDownload()') + '}',
  'class Workspace {' + slice(page('WorkspacePage'), '  private async attachFile(', '  private readerCommand:') + '}',
  'class Reader {' + slice(page('ReadingPage'), '  private async receiveReference(', '  private workspaceProof()') + '}',
  'class Transfer {' + slice(service('DraftTransfer'), '  async attachProject(', '  async uploadFile(') + '}',
  'class Input {' + slice(conversation, '  private showReceipt()', '  reviewReturned:') +
    slice(conversation, '  private showPending(', '  acceptFrame:') +
    slice(conversation, '  private async attachReference(', '  @State settingsReview:') + '}',
  'class Side {' + slice(side, '  private closeSheet(', '  @State busy:') + '}',
  '({ Project, Workspace, Reader, Transfer, Input, Side })'
].join('\n').replaceAll('@State ', '').replaceAll('@Prop ', '');
class NativeDraft {
  fields = {text: '', quotes: [], select(start,end){this.range = [start,end];}};
  files = []; skillIds = []; plan = false; canAttach = true;
  extras() { return ''; }
  needsReview() { return false; }
  pending() { return []; }
  async unchanged() { return true; }
  attach(file) { this.files.push(file); }
}
const {Project, Workspace, Reader, Transfer, Input, Side} = vm.runInNewContext(stripTypeScriptTypes(logic), {
  NativeDraft, $r: name => name, SessionTarget: class { constructor(key) { this.provider = key.split('-')[0]; } }
});

function owner(side = false) {
  const verifiedSession = side ? 'codex-child' : 'codex-original';
  return {verifiedSession, page:{session:verifiedSession}, binding:'device', writerScope:'scope',
    draftAccount:'account', draftGateway:'gateway', directory:'project', canCompose:!side, attachEpoch:'entry',
    sideParent:side?'codex-parent':'', temporary:false, sideEditable:side, parentAccount:side?'parent':'',
    queueVersion:side?'queue-token':''};
}
function projectFlow(path='src/demo.ts', directory=false) {
  const proof = owner(), files = new NativeDraft(), events = [], live = {...proof};
  files.fields.text = '原来的输入'; files.fields.quotes = [{text:'原引用'}];
  const transfer = Object.assign(new Transfer(),{
    editor: files, active:()=>true, projectProof:()=>proof,
    reference:async(origin,name,folder)=>{assert.equal(origin,proof);events.push('reference');return {path:name,directory:folder};},
    reader:{actionEpoch:5,recent:async()=>{events.push('verify');return live;}}
  });
  const input = Object.assign(new Input(),{
    active:true, ready:true, transferDraft:transfer, editingDraft:files, current:()=>live,
    flushEditor:async()=>{events.push('flush');return true;}, filesChanged:()=>events.push('changed'),
    update(){}, toast:message=>events.push(message)
  });
  const reader = Object.assign(new Reader(),{
    canPrepend:true, composeReady:true, workspaceProof:()=>live,
    addProjectReference:(...args)=>input.attachReference(...args)
  });
  const work = Object.assign(new Workspace(),{
    projectReader:reader, selection:proof.verifiedSession, foreground:true, panelOpen:true, toolMounted:true,
    workspaceProof:()=>live, hideProject(){this.panelOpen=false;events.push('close');},
    addProjectReference:(...args)=>reader.receiveReference(...args)
  });
  const project = Object.assign(new Project(),{
    proof, route:{action:directory?'files':'preview',path}, pathInput:path, active:'files', presented:true,
    generation:2, visible:()=>work.panelOpen, getUIContext:()=>({getPromptAction:()=>({showToast(){}})}),
    attachReference:(...args)=>work.attachFile(proof.verifiedSession,...args)
  });
  return {project,work,reader,input,transfer,files,events,live};
}
test('P1 68–70/84 normal image, document and folder references return to the verified draft exactly once', async()=>{
  for(const [path,folder] of [['preview.png',false],['notes.md',false],['src',true]]){
    const {project,files,events,work}=projectFlow(path,folder);
    if(path.endsWith('md'))Object.assign(project,{document:{},documentRoot:()=>1});
    await Promise.all([project.useReference(folder),project.useReference(folder)]);
    assert.deepEqual(events,['flush','reference','verify','changed','flush','close']);
    assert.equal(work.panelOpen,false);
    assert.deepEqual(files.files,[{path,directory:folder}]);
    assert.equal(files.fields.text,'原来的输入');assert.deepEqual(files.fields.quotes,[{text:'原引用'}]);
  }
});
test('P1 68–70/84 identity, owner, document, app and draft checks survive a delayed project preflight', async()=>{
  const changes = {
    binding:f=>f.live.binding='other',temporary:f=>f.live.temporary=true,side:f=>f.live.sideParent='other',
    actor:f=>f.live.writerScope='other',gateway:f=>f.live.draftGateway='other',account:f=>f.live.draftAccount='other',
    disconnected:f=>f.work.awaitingConnection=true,background:f=>f.work.foreground=false,project:f=>f.live.directory='other',
    session:f=>f.work.selection='elsewhere',epoch:f=>f.transfer.reader.actionEpoch++,editor:f=>f.input.editingDraft=new NativeDraft(),
    message:f=>f.reader.historyOpen=true,denied:f=>f.live.denied=true,route:f=>f.project.route.path='other',
    nested:f=>f.project.documentRoot=()=>2,revoked:f=>f.live.canCompose=false,stalePage:f=>f.project.generation++,
    expiredLaunch:f=>f.live.attachEpoch='other',original:f=>f.live.page={session:'someone-else'}
  };
  for(const [name,change] of Object.entries(changes)){
    const f=projectFlow();Object.assign(f.project,{document:{},documentRoot:()=>1});
    f.files.unchanged=async()=>{change(f);return true;};
    await f.project.useReference(false);
    assert.equal(f.files.files.length,0,name);assert(!f.events.includes('changed'),name);
    assert(!f.events.includes('close'),name);assert.equal(f.transfer.submitting,false,name);
  }
});
test('P1 68–70/84 an unavailable, pending, hidden or conflicted editor never begins a project request',async()=>{
  for(const alter of [
    f=>f.project.choosing=true,f=>f.project.readingOnly=true,f=>f.input.pendingPreview='waiting',
    f=>f.input.checkingPreview='busy',f=>f.files.needsReview=()=>true,f=>f.files.pending=()=>[{}],
    f=>f.files.extras=()=>'legacy',f=>f.project.active='terminal',f=>f.project.error='read failed',
    f=>f.input.flushEditor=async()=>false,f=>f.input.side=true,f=>f.files.canAttach=false
  ]){
    const f=projectFlow();alter(f);await f.project.useReference(false);
    assert(!f.events.includes('reference'));assert.deepEqual(f.files.files,[]);
  }
});

function nextDraft(child=false){
  const proof=owner(child), live={...proof}, editor=new NativeDraft(), calls=[];
  editor.refresh=()=>true;
  const input=Object.assign(new Input(),{
    active:true,ready:true,side:child,current:()=>live,workspaceCurrent:()=>true,
    followingOwner:proof,following:'下一条😀',followingOpen:true,followingRoom:true,followingStart:3,followingEnd:1,
    transferDraft:child?null:editor,editingDraft:child?null:editor,sideEditor:child?editor:null,
    adoptFollowing:take=>{calls.push('adopt');return take();},toast(){},generation:1
  });
  return {proof,live,input,editor,calls};
}
test('P1 122 merging a following draft is local, one-shot, and carries the original reversed selection',()=>{
  for(const child of [false,true]){
    const {input,editor,calls}=nextDraft(child);
    input.mergeFollowing();input.mergeFollowing();
    assert.equal(input.following,'');assert(!input.followingOpen);
    assert.equal(editor.fields.text,'下一条😀');assert.deepEqual(editor.fields.range,[3,1]);
    assert.deepEqual(calls,['adopt']);
  }
});
test('P1 122 attach, review, queue, preserved text, account and side changes block manual merge without erasing input',()=>{
  for(const alter of [
    f=>f.editor.files.push({}),f=>f.editor.skillIds.push('skill'),f=>f.editor.plan=true,
    f=>f.editor.fields.text='原稿',f=>f.editor.fields.quotes.push({text:'q'}),
    f=>f.editor.needsReview=()=>true,f=>f.editor.pending=()=>[{state:'checking'}],f=>f.editor.extras=()=>'legacy',
    f=>f.input.paused=true,f=>f.input.pendingPreview='claimed',f=>f.input.openingDraft=true,
    f=>f.live.writerScope='other',f=>f.live.sideParent='other',f=>f.live.draftAccount='other'
  ]){
    const f=nextDraft();alter(f);f.input.mergeFollowing();
    assert.equal(f.input.following,'下一条😀');assert.deepEqual(f.calls,[]);
  }
});
test('P1 122 a delayed discard cannot delete later edits, a different owner or an earlier message',async()=>{
  for(const mode of ['cancel','edit','generation','owner','discard']){
    const {input,live,editor}=nextDraft();
    editor.fields.text='原稿';
    let finish;
    input.getUIContext=()=>({getPromptAction:()=>({showDialog:()=>new Promise(resolve=>finish=resolve)})});
    const waiting=input.discardFollowing();
    if(mode==='edit')input.following+='x';
    if(mode==='generation')input.generation++;
    if(mode==='owner')live.binding='other';
    finish({index:mode==='cancel'?0:1});await waiting;
    assert.equal(editor.fields.text,'原稿');assert.equal(input.following,mode==='discard'?'':mode==='edit'?'下一条😀x':'下一条😀');
  }
});
test('P1 126/127/130 side actions use active side capabilities and route receipt inspection without sending',async()=>{
  const calls=[],side=Object.assign(new Side(),{
    active:true,visible:()=>true,model:{},canManage:true,questions:true,approvals:true,canStop:true,activity(){},
    manage:key=>calls.push(key),queryReceipt:()=>calls.push('receipt'),stop:()=>calls.push('stop'),sideAction:key=>calls.push(key)
  });
  for(const key of ['search','manage','questions','approvals','receipt','stop']){
    side.openTool('tools');side.chooseAction(key);side.chooseAction(key);assert(!side.toolsOpen);
  }
  assert.deepEqual(calls,['search','gateway','questions','approvals','receipt','stop']);
  side.canManage=false;side.canStop=false;side.questions=false;side.approvals=false;
  for(const key of ['manage','questions','approvals','receipt','stop']){side.openTool('tools');side.chooseAction(key);}
  assert.equal(calls.length,6);
  for(const mode of ['review','return','expired','account','parent','temporary','ended']){
    const f=nextDraft(true);const routes=[];
    Object.assign(f.input,{canManage:true,current:()=>({...f.live}),manage:key=>routes.push(key),returnMain:()=>routes.push('main')});
    f.input.showReceipt();assert(f.input.receiptSheet);
    if(mode==='expired')f.live.queueVersion='changed';
    if(mode==='account')f.live.draftAccount='other';
    if(mode==='parent')f.live.parentAccount='other';
    if(mode==='temporary')f.live.temporary=true;
    if(mode==='ended')f.live.sideEditable=false;
    f.input.resolveReceipt(mode!=='return');f.input.resolveReceipt(true);
    assert.deepEqual(routes,mode==='review'?['review']:mode==='return'?['main']:[]);
  }
});
