'use strict';
const test=require('node:test'),assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm');
const {stripTypeScriptTypes}=require('node:module'),{execFileSync}=require('node:child_process'),path=require('node:path');
const root='mobile/harmony/entry/src/main/ets/',session=JSON.stringify(['codex','codex:'+'b'.repeat(32),'12345678-1234-4234-9234-123456789012']);
function fixture(){
 const c=vm.createContext({Scroller:class{scrollEdge(){}},Edge:{Top:1},GatewayHttp:class{cancel(){}},util:{TextEncoder:class{encodeInto(s){return Buffer.from(s);}},
  TextDecoder:{create:()=>({decodeToString:b=>b.toString()})}}});
 for(const file of ['ProjectTools','OnlineReader','ProjectGit']){
  const code=fs.readFileSync(root+'services/'+file+'.ets','utf8').replace(/^import .*;\r?\n/gm,'').replaceAll('export ','');
  vm.runInContext(stripTypeScriptTypes(code),c);
 }
 const source=fs.readFileSync(root+'pages/GitReview.ets','utf8').split('  build()')[0]
  .replace(/^import .*;\r?\n/gm,'').replace('@Component','').replace('export struct GitReview','class GitReview').replaceAll('@State ','');
 vm.runInContext(stripTypeScriptTypes(source+'}'),c);
 const {ProjectGit,ProjectRequest,GitReview}=vm.runInContext('({ProjectGit,ProjectRequest,GitReview})',c);
 const proof={verifiedSession:session,page:{session},directory:'/project',draftGateway:'c'.repeat(64)};
 let visible=true,allowed=true,post=()=>{},read=null;
 const posts=[],gets=[],grant={cookie:'fixture',base:'https://gateway.example.ts.net',csrf:'x'.repeat(40),current:()=>allowed,valid:async()=>allowed};
 const state={available:true,scope:'.',branch:'main',operation:null,version:'a'.repeat(64),commit:'1'.repeat(40),section:'all',
  total:0,entries:[],nextOffset:null,offset:0,counts:{total:0,staged:0,unstaged:0,untracked:0,conflict:0}};
 const branch={id:'2'.repeat(40),name:'topic',current:false};
 const reader={cancel(){},async projectAccess(p,transfer){assert.equal(p,proof);assert.equal(transfer,false);return grant;},
  async project(p,r){assert.equal(p,proof);gets.push(r.parameters());return {data:read?read(r):r.action==='git-branches'?{branches:[branch]}:structuredClone(state)};}};
 function intent(action,route=new ProjectRequest('git-status'),version=state.version,name='',oid=''){
  const task=new ProjectGit(reader,proof,()=>visible,action,route,version,name,oid);
  task.http.request=async(base,url,cookie,limit,consume,body,headers)=>{
   assert.equal(base,grant.base);assert.equal(cookie,'fixture');assert.equal(headers['X-CSRF-Token'],grant.csrf);
   assert.equal(url,'/api/sessions/12345678-1234-4234-9234-123456789012/workspace/git-action?host=codex%3A'+'b'.repeat(32));
   const request=JSON.parse(body);posts.push(request);
   return {status:200,data:Buffer.from(JSON.stringify(await post(request)))};
  };
  return task;
 }
 return {state,proof,branch,intent,posts,gets,ProjectRequest,GitReview,visible:v=>visible=v,allow:v=>allowed=v,post:f=>post=f,read:f=>read=f};
}
function staged(n){
 return Array.from({length:n},(_,i)=>({path:'目录/a & '+i,index:'A',worktree:'.',submodule:false,conflict:false,untracked:false}));
}
test('A11 A14 commit reads every staged page at the exact version and consumes a confirmation once',async()=>{
 const f=fixture(),rows=staged(201);
 Object.assign(f.state,{total:201,entries:rows.slice(0,200),nextOffset:200});Object.assign(f.state.counts,{total:201,staged:201});
 f.read(r=>({...f.state,section:r.section||'all',offset:r.offset,nextOffset:r.offset?null:200,entries:rows.slice(r.offset,r.offset+200)}));
 const task=f.intent('commit'),form=new f.GitReview();form.task=task;form.action='commit';let result='';
 form.dismiss=m=>result=m;await form.read(true);
 assert.equal(form.ready,false);assert.equal(form.files.length,200);await assert.rejects(task.execute('premature'));
 await form.read(false);assert.equal(form.files.length,1);assert.equal(form.ready,true);
 assert(f.gets[2].includes('&offset=200&version='+f.state.version+'&section=staged'));
 form.input='字'.repeat(5334);await form.execute();assert(form.error);assert.equal(f.posts.length,0);
 f.post(body=>({outcome:'success',state:{...f.state,commit:'2'.repeat(40),version:'b'.repeat(64)}}));
 form.input='提交说明\n正文';await Promise.all([form.execute(),form.execute()]);assert.match(result,/完成/);
 assert.deepEqual(f.posts,[{action:'commit',version:f.state.version,limit:200,message:form.input}]);
 await assert.rejects(task.execute('again'));assert.equal(f.posts.length,1);
});
test('A04 A11 Git operations reject changed paths, scopes, target revisions, invalid inputs and withdrawn access',async()=>{
 for(const change of ['version','path','submodule','hidden','cancel','denied','access','scope']){
  const f=fixture(),entry=staged(1)[0];Object.assign(f.state,{total:1,entries:[entry]});Object.assign(f.state.counts,{total:1,staged:1});
  const route=new f.ProjectRequest('git-diff',entry.path);route.section='staged';route.version=f.state.version;
  const task=f.intent('unstage',route);await task.prepare();
  if(change==='version')f.state.version='e'.repeat(64);
  if(change==='path')entry.path='another';
  if(change==='submodule')entry.submodule=true;
  if(change==='hidden')f.visible(false);
  if(change==='cancel')task.cancel();
  if(change==='denied')f.proof.denied=true;
  if(change==='access')f.allow(false);
  if(change==='scope')f.state.scope='another';
  await assert.rejects(task.execute(''));assert.equal(f.posts.length,0,change);
 }
 const f=fixture(),route=new f.ProjectRequest('git-branches');
 const create=f.intent('create-branch',route,'');
 for(const name of ['','..','main.lock','-x','A..B','a b','foo//bar','@{1}','name/','a:ref','a\\b','\n'])assert(create.inputError(name),name);
 assert.equal(create.inputError('feature/中文'),'');
 for(const action of ['merge','switch-branch']){
  const task=f.intent(action,route,'',f.branch.name,f.branch.id);await task.prepare();
  f.branch.id='4'.repeat(40);await assert.rejects(task.execute(''));f.branch.id='2'.repeat(40);assert.equal(f.posts.length,0);
 }
 assert.throws(()=>f.intent('push'));assert.throws(()=>f.intent('stage',new f.ProjectRequest('files','p')));
});
test('A06 A11 lost, ambiguous and stale Git receipts cannot result in a replay',async()=>{
 for(const problem of ['lost','branch','account','hidden','invalid']){
  const f=fixture(),route=new f.ProjectRequest('git-branches'),task=f.intent('switch-branch',route,'',f.branch.name,f.branch.id);
  await task.prepare();
  f.post(()=>{
   if(problem==='lost')throw Error('timeout');
   if(problem==='account')f.allow(false);
   if(problem==='hidden')f.visible(false);
   return {outcome:problem==='invalid'?'pending':'success',state:{...f.state,branch:problem==='branch'?'wrong':'topic',commit:f.branch.id}};
  });
  await assert.rejects(task.execute(''));assert(task.posted);await assert.rejects(task.execute(''));
  assert.deepEqual(f.posts,[{action:'switch-branch',version:f.state.version,branch:'topic',branchRevision:f.branch.id,limit:200}]);
 }
});
test('A11 native Git requests operate on a temporary Python workspace with a real index and local branches',async t=>{
 fs.mkdirSync('.tmp',{recursive:true});const dir=path.resolve(fs.mkdtempSync('.tmp/harmony-native-git-'));
 t.after(()=>fs.rmSync(dir,{recursive:true,force:true}));
 const env={...Object.fromEntries(Object.entries(process.env).filter(([k])=>!k.startsWith('GIT_'))),GIT_CONFIG_NOSYSTEM:'1',GIT_CONFIG_GLOBAL:process.platform==='win32'?'NUL':'/dev/null'};
 const git=(...args)=>execFileSync('git',args,{cwd:dir,env,encoding:'utf8'}).trim();
 git('init','-q','-b','main');git('config','user.name','Fixture');git('config','user.email','test@example.invalid');
 git('config','core.hooksPath','.git/hooks');git('config','commit.gpgsign','false');
 const file='a & b.txt';fs.writeFileSync(path.join(dir,file),'before\n');git('add','--',file);git('commit','-qm','initial');
 fs.writeFileSync(path.join(dir,file),'after\n');
 const runner=String.raw`
import sys,json
from bridge.features.workspace.workspace import Workspace,GitWorkspace
repo=GitWorkspace(Workspace(sys.argv[1]))
args=json.load(sys.stdin)
if 'branchRevision' in args: args['branch_revision']=args.pop('branchRevision')
print(json.dumps(getattr(repo,sys.argv[2])(**args)))
`;
 const run=(method,args={})=>JSON.parse(execFileSync(process.platform==='win32'?'python':'python3',['-B','-c',runner,dir,method],{env,encoding:'utf8',input:JSON.stringify(args)}));
 const f=fixture(),status=()=>run('status',{limit:200});
 f.read(r=>r.action==='git-branches'?run('branches'):run('status',{offset:r.offset,limit:200,version:r.version||null,section:r.section||'all'}));
 f.post(body=>run('mutate',body));
 for(const action of ['stage','unstage','stage-all','unstage-all','stage-all','commit','create-branch','switch-branch','merge']){
  const state=status(),branches=action.includes('branch')||action==='merge',single=['stage','unstage'].includes(action);
  const route=new f.ProjectRequest(branches?'git-branches':single?'git-diff':'git-status',single?file:'');
  if(single){route.version=state.version;route.section=action==='stage'?'unstaged':'staged';}
  const name=action==='switch-branch'?'main':action==='merge'?'topic':'';
  const task=f.intent(action,route,branches?'':state.version,name,name?git('rev-parse',name):'');
  const paths=await task.prepare();if(action==='commit')assert.deepEqual(Array.from(paths),[file]);
  await task.execute(action==='commit'?'fixture commit':action==='create-branch'?'topic':'');
  if(action==='create-branch'){fs.writeFileSync(path.join(dir,'extra.txt'),'topic');git('add','extra.txt');git('commit','-qm','topic change');}
 }
 assert.equal(git('branch','--show-current'),'main');assert.equal(git('rev-parse','HEAD'),git('rev-parse','topic'));
 assert.equal(git('status','--porcelain'),'');assert.equal(f.posts.length,9);
});

test('A11 merge conflicts and explicit abort use separate confirmations and a new version',async()=>{
 const f=fixture(),route=new f.ProjectRequest('git-branches'),merge=f.intent('merge',route,'',f.branch.name,f.branch.id);
 await merge.prepare();
 f.post(()=>({outcome:'conflict',state:{...f.state,operation:'merge',version:'f'.repeat(64)}}));
 assert.match(await merge.execute(''),/尚未完成/);assert.equal(f.posts.length,1);
 await assert.rejects(f.intent('abort-merge').prepare());
 f.state.operation='merge';f.state.version='f'.repeat(64);
 const abort=f.intent('abort-merge');await abort.prepare();assert.match(abort.detail,/丢失/);
 f.post(()=>({outcome:'success',state:{...f.state,operation:null,version:'c'.repeat(64)}}));
 await abort.execute('');assert.deepEqual(f.posts[1],{action:'abort-merge',version:'f'.repeat(64),limit:200});
});
