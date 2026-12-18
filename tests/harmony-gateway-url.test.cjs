'use strict';
const test=require('node:test'),assert=require('node:assert/strict');
const {readFileSync}=require('node:fs'),{stripTypeScriptTypes}=require('node:module'),vm=require('node:vm'),path=require('node:path');
// Execute the production URL rules. This is not an ArkTS or device build.
const source=readFileSync(path.join(__dirname,'../mobile/harmony/entry/src/main/ets/services/GatewayUrl.ets'),'utf8');
const context=vm.createContext({url:{URL:{parseURL:value=>new URL(value)}}});
vm.runInContext(stripTypeScriptTypes(source.replace(/^import .*;\r?\n/,'').replace('export class','class'))+'\nglobalThis.GatewayUrl=GatewayUrl;',context);
const GatewayUrl=context.GatewayUrl;
test('Harmony accepts only a private HTTPS root without a pairing token',()=>{
 const base='https://gateway.example.ts.net';
 assert.equal(GatewayUrl.connection(' '+base+'/ '),base+'/');
 for(const value of [base+'/#pair='+'b'.repeat(43),base+'/d/'+'a'.repeat(32),base+':8787','https://gateway.example','http://192.168.1.2:8787','http://[::1]:8787'])assert.throws(()=>GatewayUrl.connection(value),value);
});
test('Harmony rejects public cleartext, userinfo, encoded and non-gateway paths',()=>{
  for(const value of ['http://example.com','http://192.0.2.1','https://name:secret@host','https://host/api/auth',
    'https://host/?key=secret','https://host/#pair=short','https://host/a/../','https://host/%2e/',
    'https://host/\\evil','https://ho\nst/','file:///data/private','https://host/d/'+'a'.repeat(31)]){
    assert.throws(()=>GatewayUrl.connection(value),value);
  }
});
test('Harmony navigation remains inside the selected origin and rejects path traversal',()=>{
  const base='https://gateway.example.ts.net';
  assert.equal(GatewayUrl.sameOrigin(base+'/api/auth?read=1',base),true);
  assert.equal(GatewayUrl.sameOrigin(base+'/#chat=fixture',base),true);
  for(const target of ['https://other.example.ts.net/', 'https://gateway.example.ts.net:4433/api/auth',base+'other/',
    base+'/../api/auth',base+'/%2e%2e/api/auth',base+'/%2fapi/auth','javascript:alert(1)']){
    assert.equal(GatewayUrl.sameOrigin(target,base),false,target);
  }
});

const storeSource=readFileSync(path.join(__dirname,'../mobile/harmony/entry/src/main/ets/services/ComputerStore.ets'),'utf8');
function computerStore(initial='[]'){
 const values=new Map([['origins',initial]]);let flushes=0,writes=0;
 const prefs={getSync:(key,d)=>values.get(key)??d,deleteSync:key=>values.delete(key),putSync:(key,next)=>{values.set(key,next);writes++;},flush:async()=>{flushes++;}};
 context.preferences={getPreferences:async()=>prefs};
 const isolated=vm.createContext({GatewayUrl,preferences:context.preferences});
 vm.runInContext(stripTypeScriptTypes(storeSource.replace(/^import .*;\r?\n/gm,'').replace('export class','class'))+'\nglobalThis.ComputerStore=ComputerStore;',isolated);
 return {store:new isolated.ComputerStore(),state:()=>({value:values.get('origins'),writes,flushes})};
}
test('Harmony address storage filters malformed entries and canonicalizes saved addresses',async()=>{
 const f=computerStore(JSON.stringify(['https://gateway.example.ts.net/','https://gateway.example.ts.net',42,'http://public.example','https://gateway.example.ts.net/#pair=secret']));
 assert.deepEqual(Array.from(f.store.list()),[]);
 await f.store.init({});assert.deepEqual(Array.from(f.store.list()),['https://gateway.example.ts.net']);
 await f.store.save(['https://second.example.ts.net/']);assert.deepEqual(JSON.parse(f.state().value),['https://second.example.ts.net']);assert.equal(f.state().flushes,1);
 await f.store.verified('https://unknown.example.ts.net');assert.equal(f.store.last(),'');
 await f.store.verified('https://second.example.ts.net');assert.equal(f.store.last(),'https://second.example.ts.net');
 await f.store.save([]);assert.equal(f.store.last(),'');
});
test('Harmony pairing tokens and invalid addresses never overwrite saved addresses',async()=>{
 const f=computerStore('["https://saved.example.ts.net"]');await assert.rejects(f.store.save(['https://gateway.example.ts.net']));
 await f.store.init({});
 for(const entry of ['https://gateway.example.ts.net/#pair='+'a'.repeat(43),'http://public.example','https://gateway.example.ts.net/api/auth'])await assert.rejects(f.store.save([entry]));
 assert.equal(f.state().writes,0);assert.deepEqual(Array.from(f.store.list()),['https://saved.example.ts.net']);
});
test('Harmony project entry points and referenced resources exist without private signing material',()=>{
 const root=path.join(__dirname,'../mobile/harmony'),{existsSync,readdirSync}=require('node:fs');
 const app=JSON.parse(readFileSync(path.join(root,'AppScope/app.json5'),'utf8'));
 const module=JSON.parse(readFileSync(path.join(root,'entry/src/main/module.json5'),'utf8')).module;
 const profile=JSON.parse(readFileSync(path.join(root,'build-profile.json5'),'utf8'));
 assert.equal(app.app.bundleName,'io.github.try2love.codexbridge.harmony.experimental');assert.equal(profile.app.signingConfigs.length,0);
 const base=path.join(root,'entry/src/main');
 for(const ability of module.abilities)assert(existsSync(path.join(base,ability.srcEntry)));
 const pages=JSON.parse(readFileSync(path.join(base,'resources/base/profile/main_pages.json'),'utf8'));
 for(const entry of pages.src)assert(existsSync(path.join(base,'ets',entry+'.ets')));
 const resourceRoots=[path.join(base,'resources/base'),path.join(root,'AppScope/resources/base')];
 for(const ref of JSON.stringify({app,module}).matchAll(/\$(media|string|color|profile):([A-Za-z0-9_]+)/g)){
  const [_,kind,name]=ref;
  assert(resourceRoots.some(resource=>{
   if(kind==='media'||kind==='profile')return existsSync(path.join(resource,kind))&&readdirSync(path.join(resource,kind)).some(file=>file.slice(0,file.lastIndexOf('.'))===name);
   const file=path.join(resource,'element',kind+'.json');return existsSync(file)&&JSON.parse(readFileSync(file,'utf8'))[kind].some(row=>row.name===name);
  }),ref[0]);
 }
});
test('Private notification links encode desktop identifiers and reject malformed Codex routes',()=>{
 const base='https://desk.example.ts.net',id='a~b /中文?&=';
 assert.equal(GatewayUrl.chat(base,id,'desktop:claude'),base+'/#'+encodeURIComponent(id).replace(/~/g,'%7E')+'~desktop%3Aclaude');
 for(const host of ['local','desktop:ignored'])assert.throws(()=>GatewayUrl.chat(base,'bad',host));
 assert.throws(()=>GatewayUrl.chat('http://127.0.0.1:32123',id,'desktop:claude'));
});
test('Malformed records cannot relabel another saved private host',async()=>{
 const f=computerStore('["https://desk.example.ts.net","https://second.example.ts.net"]');await f.store.init({});
 const [a,b]=f.store.list();await f.store.rename(a,'Desk');assert.equal(f.store.label(b),'second');
 await assert.rejects(f.store.rename('https://unknown.example.ts.net','Desk'));
 assert.equal(f.store.label(a),'Desk');assert.equal(f.store.label(b),'second');
});
