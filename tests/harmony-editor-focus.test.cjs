'use strict';
const {test} = require('node:test');
const assert = require('node:assert/strict');
const {readFileSync} = require('node:fs');
const {stripTypeScriptTypes} = require('node:module');
const {runInNewContext} = require('node:vm');

const read = file => readFileSync('mobile/harmony/entry/src/main/ets/' + file + '.ets', 'utf8');
const service = file => read(file).replace(/^import .*;$/gm, '').replaceAll('export ', '');
const page = name => 'class ' + name + read('pages/' + name).split('export struct ' + name)[1]
  .split(/  @Builder|  build\(\) \{/)[0].replaceAll('@State ', '').replaceAll('@Prop ', '') + '}';
const code = stripTypeScriptTypes([
  service('services/NativeDraft').split('class NativeDraft')[0], service('services/SessionRuntime'),
  service('pages/EditorCursor'), page('DraftPanel'), page('SideComposer'),
  ';({SessionRuntime,DraftFields,DraftPanel,SideComposer})'
].join('\n'));

function fixture(side = false, keyboard = true, detached = false) {
  const frames = [], timers = new Map(), calls = [], ranges = [];
  let serial = 0;
  const world = runInNewContext(code, {
    setTimeout: fn => {timers.set(++serial, fn); return serial;},
    clearTimeout: id => timers.delete(id), MenuPolicy: {HIDE: 'hide'},
    TextAreaController: class {
      getSelection() { return {start: 0, end: 0}; }
      caretPosition(offset) { ranges.push([offset]); }
      setTextSelection(a, b, policy) { ranges.push([a,b,policy?.menuPolicy]); }
    }
  });
  const runtime = world.SessionRuntime.shared, ui = {scope: 'original', accepting: true};
  const ticket = runtime.attach(undefined, () => ui.scope, frame => frames.push(frame));
  const proof = {binding:{}, verifiedSession:'s', page:{session:'s'}, canCompose:!detached, prepareDesktop:detached,
    desktopComparison:detached?'c'.repeat(64):'', writerScope:'b'.repeat(64),
    directory:'project', draftAccount:'account', draftGateway:'gateway', sideParent:side?'parent':'', sideEditable:side,
    parentAccount:side?'owner':'', temporary:side};
  const account = {status:'valid', gateway:'gateway', identity:'device', id:1, epoch:2, revision:1};
  const fields = new world.DraftFields({text:'甲😀乙', selectionStart:3, selectionEnd:1});
  const bind = (revision = 1) => runtime.bindEditor(ticket, 'origin', account, proof, revision, fields, false);
  runtime.verified(ticket, runtime.begin()); bind(); runtime.windowFocus(true);
  const panel = side ? new world.SideComposer() : new world.DraftPanel();
  Object.assign(panel, {active:true, inline:true, model:{fields}, text:fields.text, restore:false,
    restoreSelection:false, getUIContext:() => ({getFocusController:() => ({requestFocus(id) {
      calls.push(id);
      if (ui.accepting) panel.editorFocused();
    }})})});
  const focus = () => {panel.editorFocused(); if (keyboard) runtime.keyboardHeight(430);};
  const blur = () => {if (side) {panel.cursor.blur();panel.focused=false;} else panel.inputBlur();};
  function hide(abilityFirst = false) {
    if (abilityFirst) runtime.visibility(false);
    runtime.windowFocus(false); blur(); runtime.keyboardHeight(0);
    runtime.visibility(false); ui.scope = '';
    assert.equal(panel.cursor.selection(0,0), false);
  }
  const show = () => {runtime.visibility(true); runtime.windowFocus(true);};
  const reveal = () => {ui.scope='original';runtime.restoreEditor(ticket);};
  const frame = () => {while (frames.length) frames.shift()();};
  const flush = () => {for(const [id,fn] of timers){timers.delete(id);fn();}};
  focus();
  return {runtime, ticket, fields, panel, proof, calls, ranges, frames, ui, account, bind, blur, hide, show, reveal, frame, flush};
}

test('same hot editor waits for both local authorization and active window, retaining directional UTF-16 selection', () => {
  for (const side of [false,true]) for (const abilityFirst of [false,true]) {
    const f = fixture(side);
    f.hide(abilityFirst);
    f.runtime.visibility(true);
    if (abilityFirst) f.reveal();
    assert.equal(f.frames.length,0);
    f.runtime.windowFocus(true);
    if (!abilityFirst) {assert.equal(f.frames.length,0);f.reveal();}
    f.reveal(); f.runtime.windowFocus(true);
    assert.equal(f.frames.length,1);
    f.frame();
    assert.deepEqual(f.calls,[side?'side-draft':'native-draft']);
    assert.equal(f.panel.cursor.selection(0,0),false);
    f.flush();
    assert.deepEqual(f.ranges,[[1,3,'hide']]);
    assert.equal(f.panel.cursor.selection(1,3),false);
    assert.deepEqual([f.fields.start,f.fields.end],[3,1]);
    assert.equal(f.runtime.blocked,true);
    f.reveal();f.frame();assert.equal(f.calls.length,1);
  }
});

test('a verified detached main editor keeps its local keyboard without granting activation', () => {
  for (const change of [{}, {prepareDesktop:false}, {denied:true}, {writerScope:'a'.repeat(64)},
                        {desktopComparison:'d'.repeat(64)}, {prepareDesktop:false,canCompose:true}]) {
    const f = fixture(false,true,true);
    f.hide(); f.show();
    Object.assign(f.proof,change);
    f.runtime.verified(f.ticket,f.runtime.begin());
    f.bind(); f.reveal(); f.frame(); f.flush();
    const retained = Object.keys(change).length === 0;
    assert.deepEqual(f.calls,retained?['native-draft']:[]);
    assert.deepEqual(f.ranges,retained?[[1,3,'hide']]:[]);
    assert.equal(f.proof.canCompose,!!change.canCompose);
  }
});

test('a focused launch preview joins an empty verified editor without a second tap', () => {
  for (const reason of ['same','different','blurry','saved','review','composing','conflict']) {
    const f = fixture();
    f.panel.cursor.close();
    f.fields.text = reason==='saved'?'other':'';
    f.fields.select(0,0);
    Object.assign(f.panel, {model:null, text:'', focused:reason!=='blurry', localEdit:reason==='conflict',
      localComposing:reason==='composing', review:reason==='review',
      sync() { this.text=this.model.fields.text; }});
    f.panel.attachPreview({fields:f.fields},()=>false,reason!=='different');
    assert.equal(f.calls.length,0);
    f.hide(); f.show(); f.reveal(); f.frame(); f.flush();
    assert.deepEqual(f.calls,reason==='same'?['native-draft']:[],reason);
  }
});

test('a collapsed cursor uses caretPosition and an already correct range stays untouched', () => {
  for (const index of [0,3]) {
    const f=fixture();f.fields.select(index,index);
    f.hide();f.show();f.reveal();f.frame();f.flush();
    assert.deepEqual(f.ranges,index?[[index]]:[]);
  }
});

test('manual keyboard dismissal, ordinary blur, unfocused or composing editors never force the keyboard', () => {
  for (const action of ['keyboard','unobserved','blur','stop','back','preview','shade','unbound','scope']) {
    const f=fixture(false,action!=='unobserved');
    if(action==='keyboard')f.runtime.keyboardHeight(0);
    if(action==='blur')f.blur();
    if(action==='stop')f.panel.cursor.stopEditing();
    if(action==='back')f.runtime.cancelPendingFocus(f.ticket,true);
    if(action==='scope')f.ui.scope='other';
    if(action==='preview')f.panel.cursor.edit(false,{value:'pin',offset:0});
    if(action==='shade'){f.runtime.windowFocus(false);f.runtime.windowFocus(true);}
    if(action==='unbound')f.runtime.clearEditors(f.ticket);
    f.hide();f.show();f.reveal();f.frame();f.flush();
    assert.deepEqual(f.calls,[],action);
    assert.deepEqual([f.fields.start,f.fields.end],[3,1]);
  }
});

test('a later gesture, grant, mounted editor or window wins over posted focus', () => {
  for (const action of ['back','new-session','revoke','local-mask','rebind','replace','window','blur','edit','panel','destroy']) {
    const f=fixture(); f.hide();f.show();f.reveal();
    assert.equal(f.frames.length,1);
    if(action==='back')f.runtime.cancelPendingFocus(f.ticket);
    if(action==='new-session')f.ui.scope='other';
    if(action==='revoke')f.runtime.invalidate();
    if(action==='local-mask')f.ui.scope='';
    if(action==='rebind'){f.runtime.verified(f.ticket,f.runtime.begin());f.account.epoch++;f.bind();}
    if(action==='replace')f.panel.model={fields:{...f.fields}};
    if(action==='window')f.runtime.attach();
    if(action==='blur')f.runtime.windowFocus(false);
    if(action==='edit')f.panel.cursor.edit(true);
    if(action==='panel')f.panel.modelOpen=true;
    if(action==='destroy')f.panel.aboutToDisappear();
    f.frame();f.flush();
    assert.deepEqual(f.calls,[],action);
  }
});

test('a text edit, touch, Back or revocation before the selection tick cancels just the old range', () => {
  for (const action of ['touch','edit','back','revoked','failed','lost','changed']) {
    const f=fixture(true);f.hide();f.show();f.reveal();
    if(action==='failed')f.ui.accepting=false;
    f.frame();
    if(action==='touch')f.panel.cursor.touch();
    if(action==='edit'){f.panel.cursor.edit(true);f.fields.text='新输入';}
    if(action==='back')f.runtime.cancelPendingFocus(f.ticket);
    if(action==='revoked')f.runtime.clearEditors(f.ticket);
    if(action==='lost')f.blur();
    if(action==='changed')f.ui.scope='other';
    f.flush();f.reveal();f.frame();
    assert.deepEqual(f.calls,['side-draft'],action);
    assert.deepEqual(f.ranges,[],action);
  }
});

test('an active autosave keeps its editor, a changed revision during return drops the stale range', () => {
  for (const side of [false,true]) for (const late of [false,true]) {
    const f = fixture(side);
    f.bind(2);
    f.hide(); f.show(); f.reveal();
    assert.equal(f.runtime.verified(f.ticket,f.runtime.begin()),true);
    f.bind(late ? 3 : 2);
    f.frame(); f.flush();
    assert.deepEqual(f.ranges, late ? [] : [[1,3,'hide']]);
  }
});

test('pending first-focus callbacks cannot move a hidden, touched, revoked or remounted editor', () => {
  for (const side of [false,true]) for (const event of ['hidden','touch','revoked','replaced','valid']) {
    const f = fixture(side);
    f.panel[side ? 'restore' : 'restoreSelection'] = true;
    f.panel.editorFocused();
    if (event==='hidden') f.runtime.visibility(false);
    if (event==='touch') f.runtime.cancelPendingFocus(f.ticket);
    if (event==='revoked') f.runtime.clearEditors(f.ticket);
    if (event==='replaced') f.runtime.attach();
    f.flush();
    assert.deepEqual(f.ranges, event === 'valid' ? [[1,3,undefined]] : [],event);
  }
});

test('Index requires the same verified cover, account, role and grant and refuses overlays', () => {
  const src = read('pages/Index');
  const body = src.slice(src.indexOf('  private editorVisibility('),src.indexOf('  aboutToAppear():'));
  const SessionWindow = {current:null}, NotificationRoute = {pending:false};
  const host = runInNewContext(stripTypeScriptTypes('new (class Host {'+body+'})()'),{SessionWindow, NotificationRoute});
  const targets = {selected:'session', root:'feed', side:'', rootView:()=>null};
  const accepted=[];
  Object.assign(host, {reading:{id:'account',status:'valid',epoch:1,revision:1}, connected:true, workspaceOpen:true,
    foreground:()=>true, activeOrigin:'origin', networkRoute:'up:a', guard:{generation:1}, identity:{owns:()=>true},
    runtime:{blocked:true,restoreEditor:id=>accepted.push(id)}, windowTicket:9, cover:true, targets:()=>targets});
  assert.equal(host.editorScope(false),'');
  host.editorVisibility();
  assert.deepEqual(accepted,[]);
  host.localResume=true; host.editorVisibility();
  assert.deepEqual(accepted,[9]);
  const original=host.editorScope(false);
  assert.ok(original);
  host.networkRoute='down'; assert.equal(host.editorScope(false),'');
  host.networkRoute='up:b'; assert.notEqual(host.editorScope(false),original);
  host.networkRoute='up:a'; assert.equal(host.editorScope(false),original);
  assert.equal(host.editorScope(true),'');
  host.cover=false;
  assert.equal(host.editorScope(false),'');
  host.runtime.blocked=false;
  assert.equal(host.editorScope(false),original);
  for(const [owner,key,value] of [
    [host,'choosingComputer',true],[host,'creationEntry','project'],[host,'recordsOpen',true],[host,'diagnostics',true],
    [host,'privateMessage','login'],[host,'licenseText','open'],[host,'renaming',true],[NotificationRoute,'pending',true],
    [SessionWindow,'current',{}],[host.reading,'status','unknownRejected'],[host.identity,'owns',()=>false],
    [targets,'side','other-feed'],[targets,'root',''],[targets,'rootView',()=>({denied:true})],
    [targets,'rootView',()=>({canCompose:false})],[host,'editorProof',{denied:true}]
  ]) {
    const saved=owner[key]; owner[key]=value;
    assert.equal(host.editorScope(false),'',key);
    owner[key]=saved;
  }
  targets.rootView=()=>({canCompose:false,prepareDesktop:true});
  assert.equal(host.editorScope(false),original);
  targets.rootView=()=>({canCompose:false,prepareDesktop:true,denied:true});
  assert.equal(host.editorScope(false),'');
  targets.rootView=()=>null;
  host.reading.epoch++;
  assert.notEqual(host.editorScope(false),original);
  targets.side='child-feed';
  assert.ok(host.editorScope(true));
  targets.sideView=()=>({sideEditable:false});
  assert.equal(host.editorScope(true),'');
});

test('an editor waits for the first rendered, uncovered frame before requesting focus', () => {
  const src=read('pages/Index');
  const frame=src.slice(src.indexOf('class EditorFrame'),src.indexOf('@Entry'));
  const EditorFrame=runInNewContext(stripTypeScriptTypes(frame+';EditorFrame'),{FrameCallback:class {}});
  let restored=0;
  const ready=new EditorFrame(()=>restored++);
  ready.onFrame(10); assert.equal(restored,0);
  ready.onIdle(5); assert.equal(restored,1);
});

test('a retired native window cannot report keyboard height or activity for its replacement', () => {
  const calls=[], SessionWindow={stage:null,current:null};
  const SessionRuntime={shared:{
    keyboardHeight:h=>calls.push(h),windowFocus:active=>calls.push(active),destroy:()=>calls.push('destroy')
  }};
  const source = service('entryability/EntryAbility').replace('default class','class');
  const ability = runInNewContext(stripTypeScriptTypes(source+';new EntryAbility()'),{
    SessionRuntime, SessionWindow, UIAbility: class {}, KeyboardAvoidMode:{RESIZE:1},
    window:{WindowEventType:{WINDOW_ACTIVE:1,WINDOW_INACTIVE:2,WINDOW_HIDDEN:3}}
  });
  function attach() {
    const listeners = new Map();
    const main = {isFocused:()=>true,
      on:(name,f)=>listeners.set(name,f),off:(name,f)=>{assert.equal(f,listeners.get(name));listeners.delete(name);},
      getUIContext:()=>({setKeyboardAvoidMode:()=>{}})};
    ability.onWindowStageCreate({getMainWindowSync:()=>main,loadContent:(_,done)=>done({code:0})});
    return {listeners,event:listeners.get('windowEvent'),keyboard:listeners.get('keyboardHeightChange')};
  }
  const first=attach(), second=attach();
  assert.equal(first.listeners.size,0);
  first.event(2); first.keyboard(500); first.event(1);
  second.keyboard(400); second.event(2); second.event(1);
  ability.onWindowStageDestroy();
  second.keyboard(123); second.event(3);
  assert.deepEqual(calls,[true,true,true,400,false,true,'destroy']);
  assert.equal(second.listeners.size,0);
});
