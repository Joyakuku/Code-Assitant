'use strict';
// Feed real, deterministic encoded images through the production preview reader.
// The closed adapter counts representation bytes, excluding transport headers.
const {execFileSync}=require('node:child_process');
const {createHash}=require('node:crypto');
const {DatabaseSync}=require('node:sqlite');
const assert=require('node:assert/strict');
const {load,base,auth,session,page,catalog}=require('./reader.cjs');
const art=JSON.parse(execFileSync('python3',['-B',__dirname+'/pictures.py'],{maxBuffer:80*1024**2})).map(item=>{
  const bytes=Buffer.from(item.data,'base64');
  return {bytes,mime:item.mime,id:createHash('sha256').update(bytes).digest('hex')};
});
const files=new Map(art.map(item=>[item.id,item]));
assert.equal(files.size,50);

async function measure(code,variant,count,repeat){
  const sql=new DatabaseSync(':memory:');
  const result={variant,count,repeat,opens:0,full:0,validations:0,bytes:0,checks:0,peak:0,entries:0,misses:0};
  try{
    const archive=new code.OfflineArchive({async run(q,v=[]){sql.prepare(q).run(...v);},
      async rows(q,v=[]){return sql.prepare(q).all(...v).map(Object.values);}});
    await archive.init();
    const owner=await archive.bind(base,'fixture',auth.sessionSync.gatewayId,auth.sessionSync.identity);
    const items=Array.from({length:count},(_,i)=>art[repeat?0:i]);
    const rows=[{...page.rows[0]}];
    for(let j=0;j<count;j+=10){
      const attachments=items.slice(j,j+10).map(item=>({type:'toolImage',desktopId:item.id,name:'fixture.'+item.mime.slice(6)}));
      rows.push({...page.rows[1],key:'a'+j,attachments});
    }
    code.GatewayHttp.prototype.json=async(origin,path,cookie,raw)=>{
      assert(origin===base && cookie==='fixture' && !raw);
      if(path.includes('mode=watch')){result.checks++;return {version:page.sourceVersion};}
      return structuredClone(path==='/api/auth'?auth:path.includes('/sync?')?{...page,index:rows,rows}:catalog);
    };
    code.GatewayHttp.prototype.request=async(origin,path,cookie,limit,consume,body,headers)=>{
      assert(origin===base && cookie==='fixture' && !body);
      const item=files.get(path.match(/desktop-images\/([0-9a-f]{64})/)[1]);
      assert(item.bytes.length<=limit);
      const tag='"'+item.id+'"',hit=headers?.['If-None-Match']===tag;
      if(hit)result.validations++;else{result.full++;result.bytes+=item.bytes.length;}
      return {status:hit?304:200,headers:{'Content-Type':item.mime,ETag:tag,'Cache-Control':'private, immutable'},
        data:hit?new Uint8Array():new Uint8Array(item.bytes)};
    };
    const reader=new code.OnlineReader(archive,owner,base,()=>true);
    const proof=await reader.recent(session);
    const refs=proof.page.rows.flatMap(row=>row.attachmentRefs.map((_,i)=>[row,i]));
    assert.equal(refs.length,count);
    const order=count===1?Array(10).fill(0):[...items.keys(),...Array.from(items.keys()).reverse()];
    for(const i of order){
      const [row,index]=refs[i],item=items[i];
      const live=Array.from(reader.previews?.values()||[]).some(entry=>entry.tag==='"'+item.id+'"');
      const before=result.full;
      const data=await reader.projectReader().previewImage(proof,row,index);
      assert(data && item.bytes.equals(data),'incorrect bytes');
      result.opens++;
      if(live && result.full>before)result.misses++;
      const entries=Array.from(reader.previews?.values()||[]);
      result.peak=Math.max(result.peak,entries.reduce((n,e)=>n+e.data.length,0));
      result.entries=Math.max(result.entries,entries.length);
      assert(!reader.readingImages?.size);
    }
    assert(result.peak<=8388608 && result.entries<=12 && !result.misses);
    assert.equal(result.checks,result.opens);
    assert.equal(result.full+result.validations,result.opens);
    if(variant && (repeat||count===1))assert.equal(result.full,1);
    return result;
  }finally{sql.close();}
}
(async()=>{
  const versions=[load(process.argv[2]),load('.')];
  for(const count of [1,10,50])for(const repeat of (count===1?[true]:[true,false])){
    for(const variant of [0,1])console.log(JSON.stringify(await measure(versions[variant],variant,count,repeat)));
  }
})().catch(error=>{console.error(error.name,error.message,error.stack.split('\n').slice(1,3));process.exitCode=1;});
