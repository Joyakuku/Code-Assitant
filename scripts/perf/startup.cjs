'use strict';
// Count actual SQLite calls on a fresh handle to an existing synthetic archive.
const {readFileSync, mkdtempSync,rmSync}=require('node:fs');
const {join}=require('node:path');
const {stripTypeScriptTypes}=require('node:module');
const {createContext,runInContext}=require('node:vm');
const {DatabaseSync}=require('node:sqlite');
const assert=require('node:assert/strict');
const {performance}=require('node:perf_hooks');
const dir=mkdtempSync('.tmp/startup-');
const env=createContext({Uint8Array,Promise,util:{TextEncoder:class{encodeInto(text){return Buffer.from(text);}}},
  DeviceBinding:{cookies:()=>'fixture',load:async()=>({name:'fixture',token:'fixture'}),credential:()=>({token:'fixture'})}});
for(const name of ['OfflineArchive','ArchiveReader','OnlineReader','StartupReading']){
  const src=readFileSync(join(process.argv[2]||'.','mobile/harmony/entry/src/main/ets/services/'+name+'.ets'),'utf8')
    .replace(/^import .*;$/gm,'').replaceAll('export ','');
  runInContext(stripTypeScriptTypes(src),env);
}
const {OfflineArchive,LocalChat}=runInContext('({OfflineArchive,LocalChat})',env);
let sql,calls=0;
const db={async run(q,v=[]){calls++;sql.prepare(q).run(...v);},
  async rows(q,v=[]){calls++;return sql.prepare(q).all(...v).map(Object.values);}};
const address='fixture',id=JSON.stringify(['codex','local','00000000-0000-4000-8000-000000000001']);
(async()=>{
 const path=join(dir,'cache.db');
 sql=new DatabaseSync(path);
 const initial=new OfflineArchive(db);await initial.init();
 const account=await initial.bind(address,'fixture','a'.repeat(32),'b'.repeat(64));
 await initial.startupMode(account,address,'recent',true);
 const rows=Array.from({length:10},(_,i)=>({role:i%2?'assistant':'user',key:'k'+i,text:('样本📖 '+i).repeat(320),order:i}));
 sql.prepare('INSERT INTO launch_pages VALUES(?,?,?,?,?,?)').run(address,account.id,account.epoch,account.revision,Date.now(),JSON.stringify({id,rows,title:'fixture'}));
 sql.close();
 for(let n=0;n<40;n++){
   const start=performance.now();calls=0;
   sql=new DatabaseSync(path);
   const archive=new OfflineArchive(db);await archive.init();
   const ready=performance.now(),initCalls=calls;
   const view=await LocalChat.load(archive,Promise.resolve(true),address,()=>true);
   const finish=performance.now();
   assert(view?.matches(account));assert.equal(view.page.anchor,'k9');
   assert.deepEqual(Array.from(view.page.rows,item=>item.text),rows.map(item=>item.text));
   console.log(JSON.stringify({n,initCalls,loadCalls:calls-initCalls,initMs:ready-start,loadMs:finish-ready,totalMs:finish-start}));
   sql.close();
 }
})().finally(()=>{if(sql?.isOpen)sql.close();rmSync(dir,{recursive:true});});
