'use strict';
const {test}=require('node:test');
const assert=require('node:assert/strict');
const {readFileSync}=require('node:fs');
const {stripTypeScriptTypes}=require('node:module');
const vm=require('node:vm');
const source=name=>readFileSync('mobile/harmony/entry/src/main/ets/pages/'+name+'.ets','utf8');
function mount(name){
 const code=source(name).split('export struct '+name)[1].split(/  @Builder|  build\(\) \{/)[0].replaceAll('@State ','').replaceAll('@Prop ','');
 const commands=readFileSync('mobile/harmony/entry/src/main/ets/services/ComposerCommands.ets','utf8').replaceAll('export ','');
 const View=vm.runInNewContext(stripTypeScriptTypes(commands+'\nclass '+name+code+'}\n'+name),{
  TextAreaController:class{},effortName:value=>value,clearTimeout,setTimeout});
 return new View();
}
function editor(){
 const panel=mount('DraftPanel'),calls=[];
 panel.active=true;
 panel.model={fields:{text:'草稿',start:1,end:2},readModels:async()=>{},skillsEnabled:()=>true,
  online:()=>true,canPlan:true,canAttach:true,canUpload:true,plan:false,files:[],skillIds:[],onlineModes:()=>['send'],canQueue:()=>true};
 panel.changed=()=>calls.push('change');panel.submit=()=>calls.push('submit');panel.upload=()=>calls.push('upload');
 panel.chooseProject=()=>calls.push('project');
 return {panel,calls};
}
test('A08 composer sheets preserve input and selection, back dismisses only the current sheet',async()=>{
 const {panel,calls}=editor();
 for(const tool of ['model','effort','mode','tools']){
  panel.openTool(tool);
  assert.equal([panel.modelOpen,panel.modeOpen,panel.toolsOpen,panel.skillsOpen].filter(Boolean).length,1);
  if(panel.modelOpen)assert.equal(panel.effortFirst,tool==='effort');
  assert.equal(await panel.leave(),false);
  assert.equal([panel.modelOpen,panel.modeOpen,panel.toolsOpen,panel.skillsOpen].some(Boolean),false);
 }
 assert.equal(await panel.leave(),true);
 assert.deepEqual(panel.model.fields,{text:'草稿',start:1,end:2});assert.deepEqual(calls,[]);
});
test('A08 mode selection is idempotent, attachments close tools before invoking their own picker',()=>{
 const {panel,calls}=editor();
 panel.openTool('mode');panel.setPlan(true);panel.setPlan(false);assert.equal(panel.plan,true);
 panel.openTool('mode');panel.setPlan(true);assert.equal(panel.modeOpen,false);
 for(const tool of ['upload','project']){panel.openTool('tools');panel.openTool(tool);assert.equal(panel.toolsOpen,false);}
 panel.sending=true;panel.openTool('upload');panel.openTool('mode');assert.equal(panel.modeOpen,false);
 assert.deepEqual(calls,['change','upload','project']);
});
test('A08 closing a busy skill sheet invalidates the result before a different picker opens',async()=>{
 const {panel,calls}=editor(),gate=Promise.withResolvers();
 panel.model.skills=()=>gate.promise;panel.openTool('tools');panel.showSkills();
 assert(panel.skillsOpen&&!panel.toolsOpen&&panel.skillLoading);
 panel.openTool('effort');gate.resolve({rows:[{id:'x',name:'late'}],selected:[]});await new Promise(setImmediate);
 assert(panel.modelOpen&&panel.effortFirst&&!panel.skillsOpen&&!panel.skillLoading);
 assert.equal(panel.result,null);assert.deepEqual(calls,[]);
});
test('A08 side editor does not save or submit when closing a picker, blocks model changes during upload review',async()=>{
 const side=mount('SideComposer'),calls=[];
 side.model={modes:['send'],canUpload:true,readModels:async()=>{},fields:{text:'侧聊',quotes:[],start:1,end:1},files:[],
  checking:()=>false,save:async()=>{calls.push('save');return true;}};
 side.visible=()=>true;side.registerInput=(_update,_quote,fn)=>side.back=fn;side.done=msg=>calls.push(msg);side.aboutToAppear();
 side.openTool('tools');side.back();assert(!side.toolsOpen);
 side.openTool('effort');assert(side.modelOpen&&side.effortFirst);side.back();assert(!side.modelOpen);
 side.checking=true;side.openTool('model');assert(!side.modelOpen);assert.deepEqual(calls,[]);
 assert.equal(side.back(),false);await new Promise(setImmediate);assert.deepEqual(calls,[]);side.aboutToDisappear();
});
test('A08 effort shortcut resolves the current model, missing model falls back to choosing one',async()=>{
 for(const known of [true,false]){
  const picker=mount('ModelPicker');picker.effortFirst=true;
  picker.readModels=async()=>({rows:[{id:'example',name:'示例',efforts:['high'],preferred:'high'}],
   model:known?'example':'missing',effort:'high',fresh:true});
  picker.aboutToAppear();await new Promise(setImmediate);
  assert.equal(picker.showEfforts,known);assert.equal(picker.option?.id,known?'example':undefined);
  picker.aboutToDisappear();
 }
});
test('A08 both editors put controls and text in the same native surface, outside the sheet content',()=>{
 for(const name of ['DraftPanel','SideComposer']){
  const code=source(name),body=code.slice(code.indexOf('  build() {'));
  assert.match(body,/TextArea\([\s\S]*?backgroundColor\(Color.Transparent\)[\s\S]*?ComposerChoice\([\s\S]*?app.color.composer[\s\S]*?\.bindSheet\(/);
  assert.doesNotMatch(body,/ModelPicker\(\{|this\.skillPicker\(\)/);
  assert.match(body,/EnterKeyType.NEW_LINE/);assert.match(body,/sys.symbol.plus/);
  assert.match(code,/mode === 'queue' \? '排队发送' : '补充当前任务'/);
 }
});

test('A08 online input never saves on typing, selection, blur or opening tools',async()=>{
 const {panel,calls}=editor();
 panel.inline=true;panel.sync=()=>{};panel.changed=Object.getPrototypeOf(panel).changed.bind(panel);
 panel.model.store=async()=>calls.push('write');panel.restoreSelection=false;
 panel.aboutToAppear();panel.focus();panel.changed();panel.changed();panel.inputBlur();
 panel.openTool('tools');panel.closeSheet();
 await new Promise(resolve=>setTimeout(resolve,210));
 assert.deepEqual(calls,[]);assert.equal(panel.text,'');assert.equal(panel.model.fields.text,'草稿');
 panel.aboutToDisappear();assert.deepEqual(calls,[]);
});

test('A08 the bottom input retains selection and text when the live editor gains a model or changes actions',()=>{
 const {panel,calls}=editor();
 panel.model.fields.quotes=[];panel.model.pending=()=>[];panel.model.extras=()=>'';panel.model.needsReview=()=>false;
 panel.inline=true;panel.registerFiles=fn=>panel.refresh=fn;panel.aboutToAppear();
 panel.model.currentModel='test';panel.model.currentEffort='low';panel.refresh(false);
 assert.equal(panel.modelLabel,'test');assert.equal(panel.effortLabel,'low');
 panel.openTool('model');assert(panel.modelOpen);
 panel.model.readModels=null;panel.model.onlineModes=()=>['queue','steer'];panel.refresh(false);
 assert(!panel.modelOpen);assert.equal(panel.modelLabel,'');assert.deepEqual(panel.modes,['queue','steer']);
 assert.equal(panel.text,'草稿');assert.equal(panel.model.fields.start,1);assert.equal(panel.model.fields.end,2);
 assert.deepEqual(calls,[]);panel.aboutToDisappear();
});

function modelSelection(effortFirst) {
 const picker=mount('ModelPicker'),applied=[],steps=[];
 const rows=[{id:'current',name:'current',preferred:'medium',efforts:['low','medium','high']},
  {id:'new',name:'其他模型',preferred:'high',efforts:['high','xhigh']},
  {id:'plain',name:'仅使用默认强度',preferred:'',efforts:[]}];
 const catalog={rows,model:'current',effort:'low',fresh:true,allows(id,value){
  const row=rows.find(item=>item.id===id);
  return this.fresh && row && (row.efforts.length?row.efforts.includes(value):value==='') &&
   (id!==this.model || value!==this.effort);
 }};
 picker.effortFirst=effortFirst;picker.readModels=async()=>catalog;
 picker.onStepChange=step=>steps.push(step);picker.applyModel=(source,id,value)=>applied.push([source,id,value]);
 picker.aboutToAppear();
 return {picker,applied,steps,catalog,rows};
}
test('A08 direct effort selection needs one choice and one explicit confirmation',async()=>{
 const {picker,applied,steps,catalog}=modelSelection(true);await new Promise(setImmediate);
 assert.deepEqual(steps,[true]);assert.equal(picker.option.id,'current');assert.equal(picker.strength,'low');
 picker.confirm();picker.chooseEffort('unknown');assert.equal(picker.strength,'low');
 picker.chooseEffort('high');assert.deepEqual(applied,[]);picker.confirm();
 assert.deepEqual(applied,[[catalog,'current','high']]);
 picker.aboutToDisappear();picker.confirm();assert.equal(applied.length,1);
});
test('A08 model list back and refresh keep an unconfirmed effort, stale options cannot apply',async()=>{
 const {picker,applied,steps,catalog,rows}=modelSelection(false);await new Promise(setImmediate);
 picker.chooseModel(rows[1]);assert.equal(picker.strength,'high');picker.chooseEffort('xhigh');
 picker.setStep(false);picker.chooseEffort('high');picker.chooseModel(rows[1]);
 assert.deepEqual(steps,[false,true,false,true]);assert.equal(picker.strength,'xhigh');
 catalog.fresh=false;await picker.findModels(true);picker.confirm();assert.deepEqual(applied,[]);
 assert.equal(picker.strength,'xhigh');catalog.fresh=true;
 rows.splice(1,1);await picker.findModels(true);assert(!picker.showEfforts);assert.equal(picker.option,null);
 picker.chooseModel({id:'new',name:'removed',efforts:['xhigh']});picker.confirm();assert.deepEqual(applied,[]);
 picker.chooseModel(rows[1]);assert.equal(picker.strength,'');picker.confirm();assert.deepEqual(applied,[[catalog,'plain','']]);
 picker.aboutToDisappear();
});
test('A08 model list opens on the selected page and filtering always starts at the first match',async()=>{
 const {picker,catalog,rows}=modelSelection(false);await new Promise(setImmediate);
 rows.unshift(...Array.from({length:17},(_,i)=>({id:'fixture-'+i,name:'fixture '+i,efforts:[],preferred:''})));
 await picker.findModels(true);assert.equal(picker.modelOffset,16);assert.equal(picker.option.id,catalog.model);
 picker.filterModels('FIXTURE');assert.equal(picker.modelOffset,0);assert.equal(picker.modelRows.length,17);
 picker.aboutToDisappear();
});
test('A08 model and effort share aligned single-choice rows and one wrapping footer',()=>{
 const code=source('ModelPicker');
 assert.equal(code.match(/ModelChoiceRow\(\{/g)?.length,2);
 assert.match(code,/\.accessibilitySelected\(this.selected\)/);assert.match(code,/返回模型列表/);
 assert.match(code,/label: '刷新'[\s\S]*label: this.applyLabel/);
 assert.doesNotMatch(code,/当前模型 ·|思考强度 ·|ActionButton\(\{ label: effortName|maxLines\(|textOverflow\(/);
});

test('A08 permission sheet dismiss invalidates delayed options and full access is never applied on cancel',async()=>{
 const {panel,calls}=editor(),gate=Promise.withResolvers();
 panel.model.permissionMode='ask';panel.model.readPermissions=()=>gate.promise;
 panel.applyPermission=(_catalog,preset,confirmed)=>calls.push([preset,confirmed]);
 const catalog={mode:'ask',allows:v=>v==='full-access'};
 panel.openTool('permissions');assert(panel.permissionOpen);
 assert.equal(await panel.leave(),false);
 gate.resolve(catalog);await new Promise(setImmediate);
 assert.equal(panel.permissionCatalog,null);assert.equal(panel.permissionOpen,false);
 panel.openTool('permissions');await new Promise(setImmediate);
 panel.selectedPermission='full-access';panel.confirm=async()=>false;
 await panel.confirmPermission();assert.deepEqual(calls,[]);assert(panel.permissionOpen);
 panel.confirm=async()=>true;await panel.confirmPermission();
 assert.deepEqual(calls,[['full-access',true]]);assert.equal(panel.permissionOpen,false);
});

test('slash actions keep prompt text, block unavailable commands and leave paths alone',()=>{
 const {panel,calls}=editor();
 panel.model.fields.select=()=>{};
 panel.syncOptions();
 panel.model.fields.text=panel.text='/plan 内容\n第二行';
 panel.sendOrChoose('send');
 assert.equal(panel.text,'内容\n第二行');
 assert.equal(panel.model.plan,true);
 panel.model.fields.text=panel.text='/goal 暂不支持';
 panel.sendOrChoose('send');
 assert.equal(panel.text,'/goal 暂不支持');
 assert.deepEqual(calls,['change']);
 for(const path of ['/Users/name/image.png','/goal/file','/custom prompt']){
   panel.model.fields.text=panel.text=path;panel.sendOrChoose('send');
 }
 assert.deepEqual(calls,['change','submit','submit','submit']);
});

test('goal opens an editor and exits plan, no send or automatic retry after an unknown result',async()=>{
 const {panel,calls}=editor();
 Object.assign(panel.model,{plan:true,canGoal:true,composerVersion:'c'.repeat(24),goalStatus:'',goalObjective:''});
 panel.model.fields.text=panel.text='/goal 目标正文';panel.syncOptions();
 panel.composerAction=async (v,action,value)=>{calls.push([v,action,value]);return 'unknown';};
 panel.sendOrChoose('send');
 assert.equal(panel.commandSheet,'goal');assert.equal(panel.plan,false);assert.equal(panel.objective,'目标正文');
 assert.deepEqual(calls,['change']);
 await panel.executeCommand('create');await panel.executeCommand('create');
 assert.deepEqual(calls,['change',['c'.repeat(24),'create','目标正文']]);
 assert.equal(panel.text,'/goal 目标正文');
});

test('Long model labels yield to the send button without changing model identity or command actions',()=>{
 const {panel}=editor();
 const full='channel/deepseek-'+'long-provider-name-'.repeat(8)+'pro';
 panel.model.currentModel=full;panel.model.fields.quotes=[];panel.model.pending=()=>[];
 panel.model.extras=()=>'';panel.model.needsReview=()=>false;
 panel.inline=true;panel.aboutToAppear();
 assert.equal(panel.modelLabel,full);assert.equal(panel.showSend(),true);
 panel.text='/goal';assert.equal(panel.showSend(),false);
 panel.text='写一段代码';panel.modes=['queue','steer'];assert.equal(panel.showSend(),false);
 panel.modes=['send'];panel.editing=true;assert.equal(panel.showSend(),false);
 panel.aboutToDisappear();
 const controls=source('ComposerControls');
 assert.match(controls,/maxLines\(this.compactModel \? 1 : undefined\)/);
 assert.match(controls,/accessibilityText\(this.label \+ '，' \+ this.text\)/);
 assert.match(source('DraftPanel'),/text: this.modelLabel, compactModel: true[\s\S]*?\}\.layoutWeight\(1\)\.enabled\(!this.paused\)\s+if \(this.paused\)[\s\S]*?else if \(this.showSend\(\)\) \{\s+ComposerSend\(/);
});
