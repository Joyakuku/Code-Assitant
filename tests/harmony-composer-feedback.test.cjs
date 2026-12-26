'use strict';
const {test} = require('node:test');
const assert = require('node:assert/strict');
const {readFileSync} = require('node:fs');
const {stripTypeScriptTypes} = require('node:module');
const vm = require('node:vm');
const file = path => readFileSync('mobile/harmony/entry/src/main/ets/' + path + '.ets', 'utf8')
  .replace(/^import .*;\r?\n/gm, '').replaceAll('export ', '').replaceAll('@State ', '');
function section(src, first, next) {
  const i = src.indexOf(first), j = src.indexOf(next, i + 1);
  assert(i >= 0 && j > i, first + ' to ' + next); return src.slice(i, j);
}
const source = file('pages/ConversationInput');
const settings = [
  section(file('services/NativeCommands'), 'function sameWriter(', '// Each ledger'),
  'class Input {', section(source, '  settingsReview:', '  private completed('), '}', 'Input'
].join('\n');
const Input = vm.runInNewContext(stripTypeScriptTypes(settings));

function mainEditor() {
  const state = {writes: 0, reads: 0, toasts: [], live: {
    binding: {}, verifiedSession:'main', page:{session:'main'}, draftGateway:'gateway', draftAccount:'account',
    directory:'original', writerScope:'writer', canCompose:true, model:'current', effort:'low', permissionMode:'ask'
  }};
  const input = Object.assign(new Input(), {
    active:true, current:()=>state.live, workspaceCurrent:()=>true, openingDraft:false,
    refresh:()=>{state.reads++;}, toast:message=>state.toasts.push(message),
    update:()=>input.inspectSettings(state.live), transferDraft: {
      applyPermission: async()=>{state.writes++;throw Error('lost');},
      applyModel: async()=>{state.writes++;return 'unknown';}
    }
  });
  return {state,input};
}

test('P1 199 lost changed-setting receipts only reread the original setting, with no delivery replay', async()=>{
  for (const permission of [true,false]) {
    const {input,state}=mainEditor();
    const submit=()=>permission ? input.changePermission({},'auto-review',true) : input.changeEditorModel({},'other','high');
    await submit();
    assert.equal(input.settingsReview,permission?'权限结果待核对':'模型结果待核对');
    assert.equal(state.writes,1); assert.equal(state.reads,1);
    input.paused=true;await submit();input.recheckSettings();assert.equal(state.reads,1);
    input.paused=false;await submit();
    assert.equal(state.writes,1);assert.equal(state.reads,2);
    input.inspectSettings(state.live); assert(input.settingsReview);
    const fresh={...state.live,...(permission?{permissionMode:'auto-review'}:{model:'other',effort:'high'})};
    input.inspectSettings(fresh);assert.equal(input.settingsReview,'');assert.match(state.toasts.at(-1),/已核对当前/);
  }
});
test('P1 199 an unresolved or cross-owner setting change cannot be reported as applied', async()=>{
  const {input,state}=mainEditor();
  await input.changeEditorModel({},'current','high');input.inspectSettings({...state.live});
  assert(input.settingsReview);
  input.recheckSettings();input.inspectSettings({...state.live,model:'',effort:''});assert(input.settingsReview);
  input.inspectSettings({...state.live});assert.equal(input.settingsReview,'');
  assert.match(state.toasts.at(-1),/不同/);
  await input.changePermission({},'auto-review',true);assert(input.settingsReview);
  state.live={...state.live,writerScope:'other',permissionMode:'auto-review'};
  const count=state.reads;
  input.recheckSettings();assert.equal(state.reads,count);
  input.inspectSettings(state.live);assert.equal(input.settingsReview,'');assert.equal(state.toasts.length,1);
  assert.equal(state.writes,2);
});
test('P1 132/191/192 only selected images require matching names and headers, invalid sizes never allocate',async()=>{
  const state={name:'a.png',bytes:new Uint8Array([137,80,78,71,13,10,26,10]),reads:0,closed:0};
  const fileIo = {
    OpenMode:{READ_ONLY:1},open:async()=>({fd:1}),close:async()=>{state.closed++;},
    stat:async()=>({isFile:()=>true,size:state.size??state.bytes.length}),
    read:async(fd,data)=>{state.reads++;new Uint8Array(data).set(state.bytes);return state.bytes.length;}
  };
  const picker={DocumentSelectOptions:class{},DocumentViewPicker:class{
    async select(){return ['fixture:///'+state.name];}
  }};
  const File=vm.runInNewContext(stripTypeScriptTypes(file('services/SelectedAttachment')+'\nSelectedAttachment'),{fileIo,picker});
  const pick=(only=true,limit=104857600)=>File.pick({},limit,()=>true,()=>{},only);
  assert.equal((await pick()).issue,'');
  state.name='a.jpg';assert.equal((await pick()).issue,'type');
  assert((await pick(false)).data);assert.equal((await pick(true,7)).issue,'size');
  state.size=20971521;assert.equal((await pick()).issue,'size');
  assert.equal(state.reads,3);assert.equal(state.closed,5);
  for(const [ext,header] of [['jpeg',[255,216,255]],['gif',[71,73,70,56,57,97]],
    ['webp',[82,73,70,70,0,0,0,0,87,69,66,80]]]){
    assert(File.supportedImage('photo.'+ext,new Uint8Array(header).buffer));
    assert(!File.supportedImage('photo.'+ext,new Uint8Array(header.slice(1)).buffer));
  }
});
