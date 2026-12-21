'use strict';
const test=require('node:test');
const assert=require('node:assert/strict');
const vm=require('node:vm');
const {randomUUID}=require('node:crypto');
const {stripTypeScriptTypes}=require('node:module');
const {readFileSync}=require('node:fs');
const host='https://desk.example.ts.net',other='https://second.example.ts.net';
function fixture(){
  const values=new Map();
  const env=vm.createContext({
    util:{generateRandomUUID:randomUUID},url:{URL:{parseURL:v=>new URL(v)}},
    preferences:{getPreferences:async()=>({
      getSync:(key,fallback)=>values.get(key)??fallback,putSync:(key,v)=>values.set(key,v),
      deleteSync:key=>values.delete(key),async flush(){}
    })}
  });
  for(const name of ['GatewayUrl','DocumentGuard','AssistantNavigation','ComputerStore']){
    const src=readFileSync(__dirname+'/../'+'mobile/harmony/entry/src/main/ets/services/'+name+'.ets','utf8');
    vm.runInContext(stripTypeScriptTypes(src.replace(/^import .*;$/gm,'').replace('export class','class'))+
      '\nglobalThis.'+name+'='+name,env);
  }
  return env;
}
test('only verified saved computers become the next cold start target',async()=>{
  const {ComputerStore,AssistantNavigation}=fixture(),store=new ComputerStore();
  await store.init({});
  const startup=()=>new AssistantNavigation().startup(store.list(),store.last());
  assert.equal(startup(),'');
  await store.save([host,other]);assert.equal(startup(),host);
  await store.verified('https://unknown.example.ts.net');assert.equal(store.last(),'');
  await store.verified(other);assert.equal(startup(),other);
  assert.equal(store.label(host),'desk');
  await store.rename(host,'Studio');assert.equal(store.label(host),'Studio');
  const nav=new AssistantNavigation();
  assert.equal(nav.startup(store.list(),store.last()),other);
  assert.equal(nav.startup(store.list(),store.last()),'');
  await store.save([host]);assert.equal(startup(),host);assert.equal(store.last(),'');
  await store.save([]);assert.equal(startup(),'');
});
test('computer keys expire on navigation and removal and do not disclose URLs',()=>{
  const {AssistantNavigation}=fixture(),nav=new AssistantNavigation();
  const list=[host,other],rows=nav.computers(list,host,()=> 'Studio',1);
  assert(!JSON.stringify(rows).includes('ts.net'));
  assert.equal(nav.resolve(rows[1].id,list,1),other);
  assert.equal(nav.resolve(rows[1].id,[host],1),'');
  nav.computers(list,host,()=> 'Studio',2);
  assert.equal(nav.resolve(rows[1].id,list,2),'');
});
