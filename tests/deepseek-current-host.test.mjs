import assert from 'node:assert/strict';
import test from 'node:test';
import {mkdir,mkdtemp,readFile,realpath,rm,stat,writeFile} from 'node:fs/promises';
import {join} from 'node:path';
import {apply} from '../bridge/clients/deepseek/host.mjs';

test('current DSH host APIs drive history, models, projects and child tasks',async()=>{
  await mkdir('.tmp',{recursive:true});
  const folder=await mkdtemp(join('.tmp','dsh-current-host-'));
  const firstDirectory=join(folder,'first'),secondDirectory=join(folder,'second');
  await mkdir(firstDirectory);await mkdir(secondDirectory);
  const first=await realpath(firstDirectory),second=await realpath(secondDirectory);
  const endpoint=join(folder,'endpoint.json'),configPath=join(folder,'config.json');
  await writeFile(configPath,JSON.stringify({token:'current-fixture',endpoint}));
  const calls=[],disposers=[],workspaces=[],environmentPaths=new Map();
  let catalogReads=0;
  const environments={mainDirectory(id){
    if(!environmentPaths.has(id))throw Error('missing environment: '+id);
    return environmentPaths.get(id);
  }};
  const addWorkspace=(id,environmentId,path,title)=>{
    environmentPaths.set(environmentId,path);
    const workspace={id,title,defaultEnvironmentId:environmentId,sessionIds:[],createdAt:new Date(0).toISOString(),updatedAt:new Date(0).toISOString(),
      async attachSession(sessionId){calls.push(['attach',id,sessionId]);if(!this.sessionIds.includes(sessionId))this.sessionIds.push(sessionId);},
      async detachSession(sessionId){calls.push(['detach',id,sessionId]);this.sessionIds=this.sessionIds.filter(value=>value!==sessionId);}};
    workspaces.push(workspace);return workspace;
  };
  addWorkspace('existing','environment-existing',first,'Native project');
  const row={sessionId:'session-one',cwd:first,running:false,updatedAt:1,projections:{asOfSeq:40,values:{title:'Current',modelSelection:{next:{provider:'deepseek',model:'chat',reasoningEffort:'high'}},subagentCatalog:[{id:'child-one',label:'Native child'}]}}};
  const controller={
    list:async()=>({items:[row]}),
    projections:async()=>({asOfSeq:row.projections.asOfSeq}),
    events:async request=>{
      calls.push({api:'events',request});
      if(request.address.sessionId==='child-one')return {records:[{event:{seq:1,type:'assistant/message',data:{message:{content:[{type:'text',text:'Child output'}]}}}}],hasMore:false};
      if(request.throughSeq===3)return {records:[{event:{seq:3,type:'turn/end',data:{reason:{kind:'completed'}}}}],hasMore:false};
      return {records:[{event:{seq:39,type:'user/message',data:{content:[{type:'text',text:'hello'}]}}}],hasMore:false};
    },
    fork:async value=>{calls.push({api:'fork',value});return {sessionId:'branch-child'};},
    create:async value=>{
      calls.push({api:'createSession',value});
      const workspace=workspaces.find(candidate=>candidate.id===value.workspaceId);
      if(!workspace)throw Error('missing native workspace '+value.workspaceId);
      workspace.sessionIds.push(value.sessionId);return {sessionId:value.sessionId};
    },
  };
  const services={
    modelController:{catalog:async()=>{
      catalogReads++;
      return {default:{provider:'deepseek',model:'chat',reasoningEffort:'high'},groups:[
        {id:'deepseek',name:'DeepSeek API',models:[{id:'chat',name:'Chat',reasoning:{efforts:[{id:'high'}],defaultEffort:'high'}}]},
        {id:'deepseek-account',name:'DeepSeek Account',models:[{id:'chat',name:'Chat'}]},
      ]};
    }},
    deepseekAccount:{getState:async()=>({status:'credential-stored'})},
    pluginManager:{listPlugins:async()=>[
      {moduleName:'dsh-codex-mobile-bridge',enabled:true,fiberPhase:'active',meta:{title:{zh:'Code Assitant 接入',en:'Code Assitant Bridge'}}},
      {moduleName:'@deepseek-ai/dsh-tool-web',enabled:false,fiberPhase:null},
    ]},
  };
  const ctx={sessionController:controller,
    sessionSkillCatalog:{list:async()=>({skills:[{name:'review',description:'Review'}]})},
    agents:Object.assign(new Map([['child-one',{id:'child-one',status:'running'}]]),{list:()=>[{id:'child-one',status:'running'}]}),
    workspaceRegistry:{list:()=>workspaces,get:id=>workspaces.find(workspace=>workspace.id===id),environments,
      resolveByPath:async path=>workspaces.find(workspace=>environmentPaths.get(workspace.defaultEnvironmentId)===path),
      create:async path=>addWorkspace('created-workspace','environment-created',path,'Created project')},
    permissionPresets:{catalog:()=>({options:[],defaultPreset:'default'})},
    get:name=>services[name],on(){},effect:setup=>{const dispose=setup();disposers.push(dispose);return dispose;}};
  await apply(ctx,{configPath});
  const {port}=JSON.parse(await readFile(endpoint,'utf8'));
  const request=async(action,body={},sid=row.sessionId)=>{
    const response=await fetch(`http://127.0.0.1:${port}/mobile`,{method:'POST',headers:{Authorization:'Bearer current-fixture','Content-Type':'application/json'},body:JSON.stringify({action,sid,body})});
    return {httpStatus:response.status,...await response.json()};
  };
  try{
    const status=await request('status');
    assert.equal(status.httpStatus,200);assert.equal(status.configured,true);assert.equal(catalogReads,1);
    const runtime=await request('lifecycle');
    assert.equal(runtime.httpStatus,200);assert.equal(runtime.bridgeRevision,11);assert.equal(runtime.complete,true);
    const plugins=await request('catalog',{section:'plugins'});
    assert.equal(plugins.httpStatus,200);assert.equal(plugins.pluginError,undefined);
    assert.ok(plugins.skills.some(item=>item.id==='installed:dsh-codex-mobile-bridge'&&item.name==='Code Assitant 接入'&&item.status==='运行中'));
    const account=await request('account');
    assert.equal(account.httpStatus,200);assert.deepEqual(account.sources.map(source=>source.id),['deepseek-account']);
    assert.deepEqual(account.models.map(model=>model.id),['deepseek-account/chat']);assert.equal(catalogReads,2);
    const catalog=await request('catalog',{section:'models'});
    assert.equal(catalog.httpStatus,200);assert.equal(catalog.models.find(model=>model.id==='deepseek/chat').efforts[0],'high');
    assert.equal(catalogReads,3);assert.equal(Object.hasOwn(controller,'modelCatalog'),false);
    const projects=await request('projects');
    assert.deepEqual(projects.projects,[{key:first,cwd:first,name:'Native project',workspaceId:'existing'}]);
    assert.equal(Object.hasOwn(workspaces[0],'path'),false);

    const detail=await request('detail');
    assert.equal(detail.httpStatus,200);assert.equal(detail.session.title,'Current');assert.equal(detail.records.length,1);
    assert.deepEqual(calls.find(call=>call.api==='events').request,{address:{kind:'session',sessionId:row.sessionId},throughSeq:40,maxMessages:40});
    const fork=await request('fork',{messageId:'3'});
    assert.equal(fork.httpStatus,200);assert.equal(fork.status,'ready');assert.deepEqual(fork.result,{id:'branch-child'});
    assert.deepEqual(calls.find(call=>call.api==='fork').value,{sessionId:row.sessionId,atSeq:3,allowMigration:false});
    assert.ok(calls.some(call=>call.api==='events'&&call.request.address.sessionId===row.sessionId&&call.request.throughSeq===3));
    const task=await request('tasks',{taskId:'child:child-one'});
    assert.equal(task.httpStatus,200);assert.equal(task.detail.text,'Child output');
    assert.ok(calls.some(call=>call.api==='events'&&call.request.address.sessionId==='child-one'&&call.request.maxMessages===20));
    assert.equal(Object.hasOwn(controller,'page'),false);

    const organization=await request('organization');
    assert.equal(organization.httpStatus,200);assert.equal(organization.projectId,null);
    assert.deepEqual(organization.projects,[{id:'existing',title:'Native project'}]);
    const attached=await request('organization',{operation:'set-project',projectId:'existing'});
    assert.equal(attached.status,'confirmed');assert.equal(attached.projectId,'existing');
    assert.ok(calls.some(call=>Array.isArray(call)&&call[0]==='attach'&&call[1]==='existing'&&call[2]===row.sessionId));
    assert.deepEqual(workspaces[0].sessionIds,[row.sessionId]);

    const identity=await stat(second);
    const created=await request('create',{id:'second-session',projectDirectory:{cwd:second,device:identity.dev,inode:identity.ino}});
    assert.equal(created.httpStatus,200);assert.equal(created.result.id,'session-second-session');
    assert.deepEqual(calls.find(call=>call.api==='createSession').value,{sessionId:'session-second-session',workspaceId:'created-workspace'});
    assert.deepEqual(workspaces.find(workspace=>workspace.id==='created-workspace').sessionIds,['session-second-session']);
    const after=await request('projects');
    assert.deepEqual(after.projects.find(project=>project.workspaceId==='created-workspace'),{key:second,cwd:second,name:'Created project',workspaceId:'created-workspace'});
  }finally{
    for(const dispose of disposers.reverse())await dispose();
    await rm(folder,{recursive:true,force:true});
  }
});
