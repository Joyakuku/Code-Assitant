'use strict';
const test=require('node:test'),assert=require('node:assert/strict'),fs=require('node:fs'),path=require('node:path'),vm=require('node:vm');
const {execFileSync}=require('node:child_process'),{stripTypeScriptTypes}=require('node:module');
test('Harmony removes old documents and packages only terminal, icons, licensed previews and notices',()=>{
 fs.mkdirSync('.tmp',{recursive:true});const temporary=fs.mkdtempSync('.tmp/harmony-resource-test-');
 try{
  fs.mkdirSync(path.join(temporary,'offline-shell'));
  fs.writeFileSync(path.join(temporary,'offline-shell','index.html'),'stale');
  fs.writeFileSync(path.join(temporary,'mobile-ui.js'),'stale');
  execFileSync('python3',['-B','scripts/prepare-harmony.py','--destination',temporary],{env:{...process.env,PYTHONDONTWRITEBYTECODE:'1'},stdio:'pipe'});
  for(const name of ['mobile-ui.js','mobile-clipboard.js','mobile-system-bars.js','mobile-offline.js','offline-shell'])
   assert.equal(fs.existsSync(path.join(temporary,name)),false);
  for(const name of ['mobile-session.js','channel-link.js'])assert.equal(fs.existsSync(path.join(temporary,name)),false);
  for(const [source,name] of [['LICENSE','LICENSE'],['NOTICE','NOTICE'],['mobile/NOTICE.md','Mobile-NOTICE.md'],['mobile/harmony/tsnet/LICENSE.tailscale','LICENSE.tailscale']])
   assert.deepEqual(fs.readFileSync(path.join(temporary,'licenses',name)),fs.readFileSync(source));
  for(const name of ['preview/vendor/katex/LICENSE','preview/vendor/mermaid/LICENSE','terminal/LICENSE-xterm','terminal/LICENSE-fit','client-icons/codex.png']) assert(fs.statSync(path.join(temporary,name)).size>0);
  const resources={resourceManager:{getRawFileContentSync:key=>new Uint8Array(fs.readFileSync(key.startsWith('generated/')?path.join(temporary,key.slice('generated/'.length)):path.join('mobile/harmony/entry/src/main/resources/rawfile',key)))}};
  const context=vm.createContext({Uint8Array,util:{TextDecoder:{create:()=>({decodeToString:bytes=>new TextDecoder().decode(bytes)})}},WebResourceResponse:class{
   setResponseCode(value){this.status=value;}setReasonMessage(){}setResponseEncoding(){}setResponseMimeType(value){this.mime=value;}
   setResponseHeader(value){this.headers=value;}setResponseData(value){this.bytes=value;}
  }});
  for(const name of ['ReadingShell']){
   const source=fs.readFileSync('mobile/harmony/entry/src/main/ets/services/'+name+'.ets','utf8').replace(/^import .*;\r?\n/gm,'').replaceAll('export class','class');
   vm.runInContext(stripTypeScriptTypes(source)+';globalThis.'+name+'='+name+';',context);
  }
  const origin='https://old-offline.invalid';
  const {ReadingShell}=context,math=new ReadingShell(resources,false),diagram=new ReadingShell(resources,true);
  for(const preview of [math,diagram]){
    assert(preview.navigation(ReadingShell.PAGE,true));assert(!preview.navigation(ReadingShell.FRAME,true));
    assert(!preview.navigation(ReadingShell.PAGE,false));
    for(const suffix of ['/app.js','/../preview.html','/preview.js?x','/preview.js#fragment','/offline-reader.html','/vendor/katex/fonts/KaTeX_Main-Regular.woff2?v='+'a'.repeat(64)])
      assert.equal(preview.response(ReadingShell.ORIGIN+suffix,'GET').status,403);
    assert.equal(preview.response(ReadingShell.PAGE,'POST').status,403);
    assert.equal(preview.response(origin+'/preview.html','GET').status,403);
    assert.equal(preview.response(ReadingShell.PAGE,'GET').status,200);
  }
  const fonts=JSON.parse(fs.readFileSync(path.join(temporary,'reading-fonts.json')));
  assert.equal(Object.keys(fonts).length,20);
  for(const key of Object.keys(fonts)){
    const url=ReadingShell.ORIGIN+'/'+key;
    assert.equal(math.response(url,'GET').mime,'font/woff2');
    assert.equal(math.response(url,'GET').status,200);assert.equal(diagram.response(url,'GET').status,403);
  }
  assert.equal(math.response(ReadingShell.FRAME,'GET').status,403);
  assert(diagram.navigation(ReadingShell.FRAME,false));
  const frame=diagram.response(ReadingShell.FRAME,'GET');
  assert.equal(frame.status,200);assert.deepEqual(Buffer.from(frame.bytes),fs.readFileSync('mobile/shared/mermaid-render-shell.html'));
  assert.match(frame.headers.find(row=>row.headerKey==='Content-Security-Policy').headerValue,/sandbox allow-scripts;/);
 }finally{fs.rmSync(temporary,{recursive:true,force:true});}
});

test('A06 A12 native preview cancels on background, stale row or timeout and gives only one block to the local page',async()=>{
 const read=path=>fs.readFileSync('mobile/harmony/entry/src/main/ets/'+path+'.ets','utf8')
  .replace(/^import .*;\r?\n/gm,'').replaceAll('export class','class');
 const src=read('pages/ReadingPreview').split('  build()')[0].replace('@Component','').replace('export struct','class').replaceAll('@State ','')+'}';
 const timers=new Map(),listeners=new Set(),scripts=[];
 const context=vm.createContext({ConfigurationConstant:{ColorMode:{COLOR_MODE_DARK:0}},ReadingBlock:class{},webview:{WebviewController:class{}},
  setTimeout:(fn,ms)=>{timers.set(ms,fn);return ms;},clearTimeout:id=>timers.delete(id)});
 const Preview=vm.runInContext(stripTypeScriptTypes(read('services/ReadingShell')+src)+'\nReadingPreview',context);
 const ui={fp2px:value=>value*3,px2vp:value=>value/2,getHostContext:()=>({config:{colorMode:0},eventHub:{
  on:(name,fn)=>listeners.add(fn),off:(name,fn)=>listeners.delete(fn)}})};
 const url='https://reading-preview.invalid/preview.html';
 for(const mode of ['background','expired','timeout','other','ok','failed']){
  const preview=new Preview();let closed=0;
  preview.getUIContext=()=>ui;preview.current=()=>mode!=='expired';preview.close=()=>closed++;
  preview.block={preview:'mermaid',text:'A["阅读"] --> B\nC'};
  preview.controller={getUrl:()=>mode==='other'?'https://other.invalid/':url,runJavaScript:async code=>{
    scripts.push(code);return 'true';
  }};
  scripts.length=0;preview.aboutToAppear();assert.equal(timers.size,1);
  await preview.render();await preview.render();
  if(['other','expired'].includes(mode)){assert.equal(scripts.length,0);}
  else{
    assert.equal(scripts.length,1);
    const sent=vm.runInNewContext(scripts[0],{location:{href:url},window:{startPreview:(...args)=>args}});
    assert.deepEqual(Array.from(sent),['mermaid',preview.block.text,25.5,true]);
  }
  if(mode==='background')for(const callback of listeners)callback(false);
  if(mode==='timeout')timers.get(15000)();
  if(mode==='failed')preview.ready('preview-failed');
  preview.ready('preview-ready');
  if(['expired','background'].includes(mode))assert.equal(closed,1);
  else assert.equal(preview.state,mode==='ok'?'ready':'failed');
  preview.aboutToDisappear();assert.equal(listeners.size,0);assert.equal(timers.size,0);
 }
 const view=read('pages/ReadingPreview');
 assert.match(view,/incognitoMode: true/);assert.match(view,/blockNetwork\(true\)/);
 assert.doesNotMatch(view,/javaScriptProxy|runJavaScriptOnDocumentStart|\.onPrompt/);
 assert.doesNotMatch(read('pages/ReadingMessage'),/\bWeb\(/);
});

test('P0 switching source preserves the renderer, retry ignores late results and clipboard uses only the current source',async()=>{
 const read=path=>fs.readFileSync('mobile/harmony/entry/src/main/ets/'+path+'.ets','utf8')
  .replace(/^import .*;\r?\n/gm,'').replaceAll('export class','class');
 const src=read('pages/ReadingPreview').split('  build()')[0].replace('@Component','').replace('export struct','class').replaceAll('@State ','')+'}';
 const timers=new Map(),listeners=new Set(),scripts=[],copies=[],messages=[];
 const context=vm.createContext({
   ConfigurationConstant:{ColorMode:{COLOR_MODE_DARK:0}},ReadingBlock:class{},
   pasteboard:{MIMETYPE_TEXT_PLAIN:'plain',createData:(type,text)=>({type,text}),
     getSystemPasteboard:()=>({setData:async data=>copies.push(data)})},
   webview:{WebviewController:class {
     getUrl(){return 'https://reading-preview.invalid/preview.html';}
     async runJavaScript(script){scripts.push(script);return 'true';}
   }},
   setTimeout:(fn,ms)=>{timers.set(ms,fn);return ms;},clearTimeout:id=>timers.delete(id),
 });
 const Preview=vm.runInContext(stripTypeScriptTypes(read('services/ReadingShell')+src)+'\nReadingPreview',context);
 const ui={fp2px:value=>value,px2vp:value=>value,getPromptAction:()=>({showToast:({message})=>messages.push(message)}),
   getHostContext:()=>({config:{colorMode:0},eventHub:{on:(name,fn)=>listeners.add(fn),off:(name,fn)=>listeners.delete(fn)}})};
 for(const kind of ['mermaid','math']){
   let closed=0,current=true;
   const preview=new Preview(), text=kind==='math'?'  T_{read} + T_{sync}  ':'flowchart LR\n  A[草稿📱] --> B[核对]';
   preview.getUIContext=()=>ui;preview.current=()=>current;preview.close=()=>closed++;
   preview.block={preview:kind,text};preview.aboutToAppear();
   const initial=preview.attempt, timer=timers.get(kind==='math'?6000:15000);
   scripts.length=0;copies.length=0;
   await preview.render(initial);
   preview.select(true);assert.equal(preview.sourceVisible,true);
   await preview.copySource();assert.equal(copies.length,1);assert.equal(copies[0].text,text);
   assert.equal(messages.at(-1),'已复制源码');
   preview.select(false);await preview.render(initial);assert.equal(scripts.length,1);
   preview.ready('preview-failed',initial);assert.equal(preview.state,'failed');
   preview.select(true);preview.select(false);assert.equal(scripts.length,1);
   preview.retry();const retried=preview.attempt;assert.notEqual(initial,retried);
   await preview.render(retried);assert.equal(scripts.length,2);
   timer();preview.ready('preview-failed',initial);
   assert.equal(preview.state,'loading');
   preview.ready('preview-ready',retried);assert.equal(preview.state,'ready');
   current=false;await preview.copySource();assert.equal(copies.length,1);assert.equal(closed,1);
   preview.aboutToDisappear();assert.equal(timers.size,0);assert.equal(listeners.size,0);
 }
 for(const text of ['%%{init: {}}%%\nflowchart LR','---\nconfig\n---\nflowchart LR','x'.repeat(16385)]){
   const preview=new Preview();preview.block={preview:'mermaid',text};
   preview.getUIContext=()=>ui;preview.current=()=>true;
   scripts.length=0;preview.aboutToAppear();await preview.render();preview.retry();await preview.render();
   assert.equal(preview.state,'failed');assert.equal(scripts.length,0);preview.aboutToDisappear();
 }
});
