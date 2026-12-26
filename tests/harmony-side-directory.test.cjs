'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const { stripTypeScriptTypes } = require('node:module');
const test = require('node:test');
const vm = require('node:vm');

const source = fs.readFileSync('mobile/harmony/entry/src/main/ets/pages/SidePanel.ets', 'utf8');
const controller = source.split('  build() {')[0].replace(/^import .*;$/gm, '').replace('@Component', '')
  .replaceAll("@Watch('presentationChanged') ", '').replace('export struct SidePanel', 'class SidePanel').replace(/@(State|Prop) /g, '')
  .replaceAll("@Watch('publishAction') ", '') + '}';
const SidePanel = vm.runInNewContext(stripTypeScriptTypes(controller) + '\nSidePanel', {
  ProjectBookmark: class {}, SidePosition: class {},
  SessionSubscription: class {
    constructor(reader, root, active, hint, finish, observed, progress, directory) {
      Object.assign(this, {reader, active, hint, finish, directory});
    }
    start() { this.reader.subscribe(this); }
    cancel() { this.stopped = true; }
  }
});
const thread = (session, type = 'saved') => ({
  session, parent: 'parent', title: session, archived: type === 'archived',
  temporary: type === 'temporary', closeVersion: type === 'temporary' ? 'a'.repeat(24) : '',
  matches(other) {
    return other.session === this.session && other.parent === this.parent &&
      other.temporary === this.temporary && other.archived === this.archived;
  }
});

function directory(rows = []) {
  const panel = new SidePanel(), calls = [];
  panel.root = { verifiedSession: 'parent', sideVersion: 'b'.repeat(24) };
  panel.editableRoot = session => session === 'parent';
  panel.visible = () => true;
  panel.liveSideVersion = panel.root.sideVersion; panel.directoryVerified = true; panel.threads.replace(rows);
  panel.hasTemporary = !!panel.threads.temporary();
  panel.close = () => calls.push('hide');
  panel.manage = (action, selected) => calls.push([action, selected?.session]);
  return { panel, calls };
}

test('A11 side sections preserve gateway order within groups, skip redundant headings and never mutate the source', () => {
  const rows = [thread('saved-1'), thread('old', 'archived'), thread('temp', 'temporary'), thread('saved-2')];
  const { panel } = directory(rows);
  assert.deepEqual(rows.map(row => row.session), ['saved-1', 'old', 'temp', 'saved-2']);
  assert.deepEqual(rows.map((_, index) => panel.threads.getData(index).session), ['temp', 'saved-1', 'saved-2', 'old']);
  assert.deepEqual(rows.map((_, index) => panel.threads.heading(index)), ['临时侧聊', '已保存', '', '已归档']);
  panel.threads.replace([rows[0], rows[3]]);
  assert.equal(panel.threads.heading(0), ''); assert.equal(panel.threads.heading(3), '');
});

test('A11 new side choices are explicit and Back dismisses only the open choice before hiding the tool', () => {
  for (const temporary of [true, false]) {
    const { panel, calls } = directory();
    panel.chooseCreation(); assert.equal(panel.options, 'new'); assert.deepEqual(calls, []);
    panel.back(); assert.equal(panel.options, ''); panel.creationChoice(temporary); assert.deepEqual(calls, []);
    panel.chooseCreation(); panel.creationChoice(temporary); panel.creationChoice(temporary);
    assert.deepEqual(calls, [[temporary ? 'create-temporary' : 'create', undefined]]);
    panel.back(); assert.equal(calls[1], 'hide');
  }
  const { panel, calls } = directory([thread('temp', 'temporary')]);
  panel.chooseCreation(); assert.equal(panel.options, 'new'); assert.deepEqual(calls, []);
  panel.creationChoice(false); assert.deepEqual(calls, [['create', undefined]]);
  panel.multipleTemporary = true;
  panel.chooseCreation(); panel.creationChoice(true); panel.creationChoice(true);
  assert.deepEqual(calls, [['create', undefined], ['create-temporary', undefined]]);
});

test('A08 A11 temporary end requires its own selected row, rejects stale and hidden actions after a refresh', async () => {
  const first = thread('temp', 'temporary'), replacement = thread('temp', 'temporary');
  const { panel, calls } = directory([first]);
  const originalKey = panel.threads.key(first);
  panel.requestEnd(first); assert.deepEqual(calls, []);
  panel.temporaryOptions(first); panel.back(); panel.requestEnd(first); assert.deepEqual(calls, []);
  panel.temporaryOptions(first);
  panel.reader = { sideDirectory: async () => ({ items: [replacement], message: '' }) };
  await panel.list(); assert.equal(panel.options, ''); assert.notEqual(panel.threads.key(replacement), originalKey);
  panel.temporaryOptions(first); assert.equal(panel.options, '');
  panel.temporaryOptions(replacement); panel.requestEnd(first); assert.deepEqual(calls, []);
  panel.presented = false; panel.requestEnd(replacement); assert.deepEqual(calls, []);
  panel.presented = true; panel.requestEnd(replacement); panel.requestEnd(replacement);
  assert.deepEqual(calls, [['end-temporary', 'temp']]);
});

test('A08 A11 archived, expired, busy and read-only records cannot expose a destructive action', () => {
  for (const change of [{ archived: true }, { closeVersion: '' }, { temporary: false }]) {
    const item = Object.assign(thread('temp', 'temporary'), change), { panel, calls } = directory([item]);
    panel.temporaryOptions(item); assert.equal(panel.options, ''); panel.requestEnd(item); assert.deepEqual(calls, []);
  }
  for (const state of [{ directoryVerified: false }, { liveSideVersion: '' }, { presented: false }, { changing: 'create' }, { opening: 'other' }, { loading: true }]) {
    const item = thread('temp', 'temporary'), { panel, calls } = directory([item]); Object.assign(panel, state);
    panel.temporaryOptions(item); panel.chooseCreation(); assert.equal(panel.options, ''); assert.deepEqual(calls, []);
  }
  const { panel, calls } = directory([thread('temp', 'temporary')]);
  panel.expire(true); assert.equal(panel.canManage(), false); assert.equal(panel.hasTemporary, false);
  panel.chooseCreation(); assert.deepEqual(calls, []);
});

test('A11 visible directory follows desktop additions, coalesces changes and ignores late responses after hide', async () => {
  const {panel} = directory();
  const tick = () => new Promise(resolve => setImmediate(resolve));
  const subscriptions = [], pending = [];
  let rows = [], cancelled = 0;
  panel.bookmark.side = {};
  panel.reader = {
    allowsStream: () => true, cancel() {},
    async sideDirectory() { return {items: rows, message: '', multipleTemporary: true}; },
    projectReader: () => ({
      sideDirectory: () => new Promise(resolve => pending.push(resolve)),
      cancel() { cancelled++; }
    })
  };
  panel.reader.subscribe = stream => subscriptions.push(stream);
  panel.aboutToAppear(); await tick();
  assert.equal(subscriptions.length, 1);
  const stream = subscriptions[0];
  assert(stream.active() && stream.directory);
  panel.chooseCreation(); stream.hint(true); stream.hint(true); stream.hint(true);
  assert.equal(pending.length, 1);
  const saved = thread('from-desktop');
  pending.shift()({items:[saved],message:''}); await tick();
  assert.equal(panel.threads.getData(0), saved);
  assert.equal(panel.options, 'new'); assert.equal(pending.length, 1);
  panel.presented = false; panel.presentationChanged();
  assert.equal(cancelled, 1); assert(stream.stopped && !stream.active());
  pending.shift()({items:[],message:''}); await tick();
  assert.equal(panel.threads.getData(0), saved);
  rows = [thread('second')];
  panel.presented = true; panel.presentationChanged(); await tick();
  assert.equal(panel.threads.getData(0), rows[0]); assert.equal(subscriptions.length, 2);
  stream.hint(true); stream.finish(true,true); assert.equal(pending.length, 0);
  const next = subscriptions[1];
  panel.reader.sideReader = () => ({cancel(){}, recent:async()=>({page:{},sideParent:'parent',
    verifiedSession:'second',temporary:false})});
  await panel.open(rows[0]); assert(next.stopped); assert(panel.proof);
  panel.leave(''); await tick(); assert.equal(subscriptions.length,3);
  panel.aboutToDisappear(); assert(subscriptions[2].stopped);
});

test('A11 old gateways still offer both choices and explicitly reuse their single temporary slot', () => {
  const item = thread('first','temporary'), {panel,calls} = directory([item]);
  panel.open = row => calls.push(row);
  panel.chooseCreation(); panel.creationChoice(true);
  assert.deepEqual(calls,[item]);
});

test('A11 only temporary actions rebind on identical snapshots, metadata and structure notify separately', () => {
  const saved = Array.from({length:100}, (_, i) => thread('saved-' + i));
  const {panel} = directory(saved), source = panel.threads, events = [];
  const keys = () => Array.from({length:source.totalCount()}, (_,i) => source.key(source.getData(i)));
  source.registerDataChangeListener({onDataChange: i=>events.push(i),onDataReloaded:()=>events.push('all')});
  const old = keys(), fresh = saved.map(row=>({...row}));
  source.replace(fresh);
  assert.deepEqual(keys(),old); assert.deepEqual(events,[]);
  assert.equal(source.current(saved[0]),fresh[0]);
  const updated = fresh.slice();
  updated[7] = {...fresh[7],title:'updated'}; updated[15] = {...fresh[15],directory:'/changed'};
  source.replace(updated); assert.deepEqual(events.splice(0),[7,15]);
  assert.deepEqual(keys().map((key,i)=>key===old[i] ? -1 : i).filter(i=>i>=0),[7,15]);
  const temp = thread('temporary','temporary');
  source.replace([...updated,temp]); assert.deepEqual(events.splice(0),['all']);
  const existing = keys(), next = {...temp,closeVersion:'b'.repeat(24)};
  source.replace([...updated,next]); assert.deepEqual(events.splice(0),[0]);
  assert.notEqual(keys()[0],existing[0]);assert.deepEqual(keys().slice(1),existing.slice(1));
  panel.temporaryOptions(temp); assert.equal(panel.options,'');
  source.replace([...updated].reverse());assert.deepEqual(events.splice(0),['all']);
  assert.equal(source.heading(0),'');
  source.replace([...updated].reverse().concat(thread('archived','archived')));
  assert.equal(source.heading(0),'已保存');assert.deepEqual(events,['all']);
});
test('a visible side directory cancels its subscription on transport loss and reads once after renewal',async()=>{
  const {panel}=directory(), streams=[];
  let reads=0;
  panel.bookmark.side={};
  panel.reader={
    allowsStream:()=>true, cancel(){},
    subscribe:stream=>streams.push(stream),
    async sideDirectory(){reads++;return {items:[thread('stored')],message:''};}
  };
  panel.aboutToAppear();await new Promise(setImmediate);
  assert.equal(streams.length,1);
  panel.readingOnly=true;panel.presentationChanged();
  assert.equal(streams[0].stopped,true);
  assert.equal(panel.threads.getData(0).session,'stored');
  panel.chooseCreation();assert.equal(panel.options,'');
  panel.readingOnly=false;panel.presentationChanged();await new Promise(setImmediate);
  assert.equal(reads,2);assert.equal(streams.length,2);
  assert.equal(streams[0].active(),false);assert.equal(streams[1].active(),true);
  panel.aboutToDisappear();
});

function activeSide(temporary=false) {
  const rows=[thread('saved'),thread('temp','temporary')];
  const {panel,calls}=directory(rows);
  panel.attached=true;panel.bookmark.side={session:temporary?'temp':'saved'};
  panel.proof={verifiedSession:panel.bookmark.side.session,temporary,sideParent:'parent'};
  panel.child={cancel(){calls.push('cancel');}};
  panel.reader={allowsStream:()=>false,sideDirectory:async()=>({items:rows,message:''})};
  panel.flushChild=async()=>{calls.push('save');return true;};
  panel.open=async item=>{calls.push('open:'+item.session);};
  panel.getUIContext=()=>({getPromptAction:()=>({showToast(){}})});
  return {panel,calls,rows};
}
test('P1 75/86/87 switches a verified side only after saving its draft and never creates one on a tab click',async()=>{
  for(const temp of [false,true]){
    const {panel,calls}=activeSide(temp);
    await panel.navigate(temp?'saved':'temporary');
    assert.deepEqual(calls,['save','cancel',temp?'open:saved':'open:temp']);
  }
  const {panel,calls}=activeSide();
  await panel.navigate('new');assert.equal(panel.options,'new');panel.back();
  assert.deepEqual(calls,[]);assert.equal(panel.proof.verifiedSession,'saved');
  panel.flushChild=async()=>false;
  for(const key of ['list','temporary','create'])await panel.navigate(key);
  assert.deepEqual(calls,[]);assert.equal(panel.proof.verifiedSession,'saved');
});
test('P1 75/135 a stale switch does not close the new side or accept a changed temporary grant',async()=>{
  for(const mode of ['replaced','hidden','new-version','same-version']){
    const {panel,calls,rows}=activeSide(true);let release;
    panel.flushChild=()=>new Promise(resolve=>release=resolve);
    const waiting=panel.navigate('end');
    if(mode==='replaced')panel.proof={...panel.proof,verifiedSession:'new'};
    if(mode==='hidden')panel.presented=false;
    if(mode==='new-version')rows[1]={...rows[1],closeVersion:'b'.repeat(24)};
    release(true);await waiting;
    if(mode==='same-version'){
      assert.equal(calls[0],'cancel');assert.equal(calls[1][0],'end-temporary');assert.equal(calls[1][1],'temp');
    }else if(mode==='new-version'){
      assert.deepEqual(calls,['cancel']);assert.match(panel.error,/已变化/);
    }else{assert.deepEqual(calls,[]);}
  }
});
test('P1 211/273 an expired temporary chat is not replaced; failed reads preserve the list but revoke actions until refresh',async()=>{
  const {panel,calls,rows}=activeSide();
  rows.pop();await panel.navigate('temporary');
  assert.equal(panel.issue,'expired');assert.equal(panel.options,'');assert.deepEqual(calls,['save','cancel']);
  panel.reader.sideDirectory=async()=>({items:[],message:'offline'});
  await panel.list();
  assert.equal(panel.threads.getData(0).session,'saved');assert.equal(panel.canManage(),false);
  assert.equal(panel.issue,'interrupted');panel.chooseCreation();assert.equal(panel.options,'');
  panel.reader.sideDirectory=async()=>({items:rows,message:''});await panel.list();
  assert.equal(panel.issue,'');assert(panel.canManage());assert.equal(panel.error,'');
  panel.reader.sideDirectory=async()=>({denied:true});await panel.list();
  assert.equal(panel.threads.totalCount(),0);assert(!panel.canManage());
});
test('P1 212 a read-only side opens explicitly for reading and restoration does not show another sheet',async()=>{
  for(const resume of [false,true]){
    const item=thread('saved'),{panel,calls}=directory([item]);
    panel.bookmark.side={session:'saved'};
    panel.reader={sideReader:()=>({recent:async()=>({sideParent:'parent',temporary:false,page:{},verifiedSession:'saved',sideEditable:false})})};
    await panel.open(item,resume);
    assert.equal(panel.proof.verifiedSession,'saved');
    assert.equal(panel.issue,resume?'':'readonly');assert.deepEqual(calls,[]);
  }
});
