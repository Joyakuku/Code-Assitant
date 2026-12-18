'use strict';
// Synthetic upstream and isolated ArkTS context for controller replay only.
const {readFileSync}=require('node:fs');
const {join}=require('node:path');
const {stripTypeScriptTypes}=require('node:module');
const {createContext,runInContext}=require('node:vm');
const {randomUUID,createHash}=require('node:crypto');
const root='mobile/harmony/entry/src/main/ets';
const base='fixture',id='00000000-0000-4000-8000-000000000001';
const account='c'.repeat(64),session=JSON.stringify(['codex','local',id]);
const auth={authenticated:true,enabledClients:['codex'],draftIdentity:'d'.repeat(64),csrf:'s'.repeat(43),
  sessionSync:{version:1,gatewayId:'a'.repeat(32),identity:'b'.repeat(64)}};
const meta={id,host:'local',title:'fixture',status:'idle',connected:true,draftAccountIdentity:account,access:{canSend:true},requests:[]};
const rows=[{key:'q',version:'v1',role:'user',turnId:'t',text:'Q'},{key:'a',version:'v1',role:'assistant',turnId:'t',text:'A'}];
const page={version:'page',sourceVersion:'f'.repeat(24),meta,index:rows,rows,hasMore:false};
const catalog={sessions:[meta],complete:true,remoteHosts:[],unavailableHosts:[]};
function load(dir,events=false){
  const read=path=>readFileSync(join(dir,root,path+'.ets'),'utf8').replace(/^import .*;$/gm,'').replaceAll('export ','');
  const env=createContext({Uint8Array,Promise,Digest:{sha256:async data=>createHash('sha256').update(data).digest('hex')},util:{generateRandomUUID:randomUUID,TextEncoder:class{
    encodeInto(text){return Buffer.from(text);}
  }},DeviceBinding:{cookies:()=>'fixture',load:async()=>({name:'fixture',token:'fixture'}),credential:()=>({token:'fixture'})},
    childId:/^[a-f\d]{8}(?:-[a-f\d]{4}){3}-[a-f\d]{12}$/,GatewayHttp:class{cancel(){} static begin(){return undefined;}}});
  for(const name of ['OfflineArchive','ArchiveReader','Approval','OnlineReader','ComposerCommands','NativeDraft','NativeCommands','DraftTransfer']){
    runInContext(stripTypeScriptTypes(read('services/'+name)),env);
  }
  if(events){
    Object.assign(env,{clearTimeout,setTimeout});
    for(const name of ['SessionFrames','SessionSubscription']){
      runInContext(stripTypeScriptTypes(read('services/'+name)),env);
    }
  }
  const ui=read('pages/ConversationInput');
  const summary=ui.includes('  private checkInput(')?ui.slice(ui.indexOf('  private checkInput('),ui.indexOf('  @State following:')):'';
  const method=summary+ui.slice(ui.indexOf('  private async submitEditor('),ui.indexOf('  @Builder',ui.indexOf('  private async submitEditor(')));
  return runInContext(stripTypeScriptTypes('class Host { '+method+' }\n({Host,OfflineArchive,OnlineReader,DraftTransfer,GatewayHttp,ReadingRoute,ReadingWindow,SessionSubscription:typeof SessionSubscription==="undefined"?null:SessionSubscription})'),env);
}
module.exports={load,base,id,auth,session,account,page,catalog};
