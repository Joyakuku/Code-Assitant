import test from 'node:test';
import assert from 'node:assert/strict';
import {mkdir,mkdtemp,readFile,rm,writeFile} from 'node:fs/promises';
import {setImmediate as tick} from 'node:timers/promises';
import {join} from 'node:path';
import {apply,webObserver} from '../bridge/clients/deepseek/host.mjs';

test('DSH follows one native cut, drops gaps and disposes both observations without activating',async()=>{
  let events,controls,opens=0;
  function stream(signal){
    let push;
    const pending=[];
    const input={
      put(item){if(push){const accept=push;push=null;accept(item);}else pending.push(item);},
      async *[Symbol.asyncIterator](){
        while(!signal.aborted){const item=pending.shift()||await new Promise(resolve=>{push=resolve;});if(item)yield item;}
      },signal};
    signal.addEventListener('abort',()=>input.put(null),{once:true});
    return input;
  }
  const observer=webObserver({
    follow(request,signal){opens++;assert.equal(request.assistantStream,true);return events=stream(signal);},
    control(signal){return controls=stream(signal);}
  });
  const first=observer.observe('session');
  events.put({type:'snapshot',header:{id:'session'},cursor:5,assistantStream:{revision:2,
    activeAttempt:{attemptId:'a',turn:3,nextIndex:1,stream:[{type:'text-chunks',texts:['开','始']}]}}});
  events.put({type:'assistant-stream',frame:{type:'chunk',revision:3,index:1,attemptId:'a',chunk:{type:'text-delta',text:'了'}}});
  await tick();
  assert.equal(first.attempt.text,'开始了');
  controls.put({type:'projection',sessionId:'session'});await tick();
  assert.equal(observer.observe('session'),first);assert.equal(opens,1);
  events.put({type:'event',event:{type:'assistant/message',seq:6}});await tick();
  assert.equal(first.attempt,null);
  events.put({type:'event',event:{type:'turn/end',seq:8}});await tick();
  assert.ok(events.signal.aborted&&controls.signal.aborted);
  assert.notEqual(observer.observe('session').key,first.key);
  observer.close();assert.ok(events.signal.aborted&&controls.signal.aborted);
});

test('Web controls guard the native turn, queue contents, pending answers and job owner',async t=>{
  await mkdir('.tmp',{recursive:true});
  const dir=await mkdtemp('.tmp/dsh-web-'),configPath=join(dir,'config.json'),endpoint=join(dir,'endpoint.json');
  await writeFile(configPath,JSON.stringify({token:'fixture',endpoint}));
  const callbacks={},disposers=[],changes=[],values={modelSelection:{next:{provider:'vendor',model:'m'}}};
  const row={sessionId:'s',running:true,cwd:dir,projections:{values}};
  let cursor=5,turn=2;
  const queue=[{id:'q',placement:'queued',content:[{type:'text',text:'before'}]}];
  const agent={id:'s'},jobs={list:()=>[{id:'a',owner:'s',status:'running'},{id:'b',owner:'foreign'}],
    readAt(id,from,owner){assert.deepEqual([id,from,owner],['a',0,'s']);return {chunks:[{text:'ok'}],lossy:false};}};
  const controller={list:async()=>({items:[row]}),modelCatalog:async()=>({groups:[]}),
    page:async()=>({records:[],hasMore:false}),projections:async()=>({asOfSeq:cursor,values:{turnOutline:[{turn,seq:turn}]}}),
    state:async()=>({active:true,running:row.running,cursor,queue,pendingInput:[]}),
    async updateQueue(request){changes.push(request);return {accepted:true};},
    async cancel(){changes.push('stop');return {accepted:true};},
    async prompt(request){changes.push(request);return {accepted:true};}};
  const ctx={sessionController:controller,agents:new Map([['s',agent]]),workspaceRegistry:{},get:key=>key==='jobs'?jobs:null,
    permissionPresets:{catalog:()=>({options:[]})},on(key,cb){callbacks[key]=cb;},effect(setup){disposers.push(setup());}};
  t.after(async()=>{for(const dispose of disposers.reverse())await dispose();await rm(dir,{recursive:true,force:true});});
  await apply(ctx,{configPath,webProfile:true});
  const {port}=JSON.parse(await readFile(endpoint));
  async function call(action,body={}){
    const response=await fetch('http://127.0.0.1:'+port+'/mobile',{method:'POST',headers:{Authorization:'Bearer fixture'},
      body:JSON.stringify({action,sid:'s',body})});
    return {code:response.status,...await response.json()};
  }
  const state=async()=> (await call('detail')).session.web;
  const proof=web=>({webCwd:dir,webModel:'vendor/m',webVersion:web.version});
  assert.equal((await call('status')).webProtocol,1);
  const initial=await state();cursor++;
  assert.equal((await state()).turn,initial.turn);
  const edit={...proof(initial),queueId:'q',operation:'edit',itemVersion:initial.queue[0].version,text:'after'};
  assert.equal((await call('queue-action',edit)).status,'accepted');
  assert.deepEqual(changes[0].action,{kind:'edit',content:[{type:'text',text:'after'}]});
  queue[0].content[0].text='elsewhere';
  assert.equal((await call('queue-action',edit)).code,400);
  const active=await state();turn++;
  assert.equal((await call('stop',proof(active))).code,400);
  assert.equal((await call('stop',proof(await state()))).status,'accepted');
  assert.equal(queue.length,1);assert.equal(changes.length,2);
  assert.equal((await call('tasks',{taskId:'job:a'})).detail.text,'ok');
  assert.equal((await call('tasks',{taskId:'job:b'})).code,400);
  const answer=callbacks['approval/request']({agent,reason:'fixture',toolName:'tool'},async()=>'unavailable');
  const session=(await call('detail')).session;
  const reply={...proof(session.web),decision:'decline',requestId:session.requests[0].id};
  assert.equal((await call('respond',reply)).status,'accepted');assert.equal(await answer,'rejected');
  assert.equal((await call('respond',reply)).code,400);
  // Keep prompt acceptance pending while the desktop attempts to answer.
  const sketchRequest={agent,questions:[{id:'shape',question:'标一下位置？',allowCustom:true,
    options:['绘制回答（草图 v1）','文字说明','暂不提供'].map(label=>({label}))}]};
  let finishDesktop,finishPrompt;
  const pending=callbacks['user-questions/request'](sketchRequest,()=>new Promise(resolve=>{finishDesktop=resolve;}));
  const offered=(await call('detail')).session;
  assert.ok(offered.requests[0].sketchCreated);
  const image='iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=';
  const fields={...proof(offered.web),requestId:offered.requests[0].id,id:'submission',
    sketch:'fixture-ref',answers:{shape:{answers:['见图']}},resolvedImages:[{url:'data:image/png;base64,'+image}]};
  const originalPrompt=controller.prompt;
  let observed;
  const queued=new Promise(resolve=>{controller.prompt=async request=>{
    observed=request;resolve();return new Promise(done=>{finishPrompt=done;});
  };});
  const accepted=call('respond',fields);
  await Promise.race([queued,accepted.then(()=>{throw Error('prompt not reached');})]);
  finishDesktop({answers:[{id:'shape',selected:['暂不提供']}]});await tick();
  finishPrompt({accepted:true});
  assert.equal((await accepted).status,'accepted');
  assert.equal(observed.sessionId,'s');assert.equal(observed.mode,'queue');
  assert.equal(observed.content[1].data,image);assert.equal(observed.content[1].mediaType,'image/png');
  assert.match((await pending).answers[0].custom,/fixture-ref/);
  assert.equal((await call('respond',fields)).code,400);
  controller.prompt=originalPrompt;
  row.running=false;queue.splice(0);
  assert.equal((await call('continue',proof(await state()))).code,400);
  values.conversationContinuation=cursor;
  assert.equal((await call('continue',proof(await state()))).status,'accepted');
  assert.deepEqual(changes.at(-1).content,[]);
});
