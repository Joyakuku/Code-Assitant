// The official installer and this bundle use the same host.mjs source.
import {mkdir,readFile,writeFile,rename,lstat,realpath} from 'node:fs/promises';
import {join,dirname} from 'node:path';
import {fileURLToPath} from 'node:url';
import {createConnection,createServer} from 'node:net';
import {createHash,randomBytes,randomUUID} from 'node:crypto';
import {apply as attach,inject as services} from './host.mjs';
import {createContractServer} from './contract/server.mjs';
import {needsLock} from './drivers/harness.mjs';

const packageDirectory=dirname(fileURLToPath(import.meta.url));
const manifest=JSON.parse(await readFile(join(packageDirectory,'package.json'),'utf8'));
const plugin={name:manifest.name,version:manifest.version,...manifest.dshBridge};

export const inject=[...services,'profileContext'];
async function privateFile(path){
  const info=await lstat(path);
  if(!info.isFile()||typeof process.getuid==='function'&&(info.uid!==process.getuid()||(info.mode&0o077)))throw Error('Bridge 接入文件权限不安全');
  return JSON.parse(await readFile(path,'utf8'));
}
async function save(path,value){
  const temp=path+'.'+randomUUID()+'.tmp';
  await writeFile(temp,JSON.stringify(value),{mode:0o600,flag:'wx'});
  await rename(temp,path);
}
export async function apply(ctx){
  const profile=ctx.profileContext;
  if(!profile?.name||!profile?.dir||!profile?.home)throw Error('此 Harness 核心缺少 profileContext，无法绑定');
  const profileDirectory=await realpath(profile.dir),home=await realpath(profile.home);
  const directory=join(profileDirectory,'codex-mobile-bridge');
  try{await mkdir(directory,{mode:0o700});}catch(error){if(error.code!=='EEXIST')throw error;}
  await start(ctx,{directory,profileDirectory,home,profile:profile.name});
}
async function start(ctx,identity){
  const {directory}=identity,info=await lstat(directory);
  if(!info.isDirectory()||typeof process.getuid==='function'&&(info.uid!==process.getuid()||(info.mode&0o077)))throw Error('Bridge 接入目录权限不安全');
  if(process.platform!=='linux')return publish(ctx,identity);
  // Linux releases this abstract socket even after a crash. Serialize the
  // entire read/check/publish sequence, including the first launch.
  const lock=createServer(socket=>socket.destroy());
  const path='\0dsh-bridge-'+createHash('sha256').update(directory).digest('hex');
  try{
    await new Promise((resolve,reject)=>{
      lock.once('error',reject);
      lock.listen({path,exclusive:true},resolve);
    });
  }catch(error){
    if(error.code==='EADDRINUSE')throw Error(duplicate);
    throw error;
  }
  try{await publish(ctx,identity);}
  finally{await new Promise(resolve=>lock.close(resolve));}
}
const duplicate='此档案已有 Bridge 接入，请先退出对应 Harness 实例';
async function checkPrevious({pid,port}){
  if(!Number.isSafeInteger(pid)||pid<=0||pid>0x7fffffff)throw Error('Bridge 接入进程标识无效');
  try{process.kill(pid,0);}catch(error){if(error.code==='ESRCH')return;throw error;}
  if(process.platform!=='linux'&&process.platform!=='win32')throw Error(duplicate);
  if(!Number.isInteger(port)||port<1||port>65535)throw Error('Bridge 接入端口无效');
  // A retained PID can now name an unrelated process or even a thread,
  // or the same Host process after HMR disposal. Never send the Bridge
  // credential. Only an explicit refusal permits reuse.
  await new Promise((resolve,reject)=>{
    const socket=createConnection({host:'127.0.0.1',port});
    function busy(){socket.destroy();reject(Error(duplicate));}
    socket.once('connect',busy);
    socket.setTimeout(1000,busy);
    socket.once('error',error=>{
      socket.destroy();
      if(error.code==='ECONNREFUSED')resolve();
      else reject(error);
    });
  });
}
async function publish(ctx,identity){
  const {directory}=identity;
  const endpoint=join(directory,'endpoint.json'),configPath=join(directory,'connection.json');
  let previous;
  try{previous=await privateFile(endpoint);}catch(error){if(error.code!=='ENOENT')throw error;}
  if(previous)await checkPrevious(previous);
  let connection;
  try{connection=await privateFile(configPath);}catch(error){if(error.code!=='ENOENT')throw error;}
  if(!connection){
    connection={token:randomBytes(32).toString('hex'),endpoint,instanceId:randomUUID()};
    await save(configPath,connection);
  }
  if(typeof connection.token!=='string'||connection.token.length!==64||connection.endpoint!==endpoint||typeof connection.instanceId!=='string')throw Error('Bridge 接入配置不匹配');
  const optimisticLock = needsLock(ctx.profileContext);
  const binding = {protocol: 1, ...identity, instanceId: connection.instanceId, packageDirectory, plugin, optimisticLock};
  await save(join(directory,'binding.json'),binding);
  await attach(ctx, {
    configPath, plugin, webProfile: optimisticLock,
    createServer: native => createContractServer(ctx, binding, native),
  });
}
