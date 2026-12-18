'use strict';
// Reopening three independent sets of the same 50 encoded images. The key
// includes the set so identical bytes never confer access to another scope.
const { DatabaseSync } = require('node:sqlite');
const { execFileSync } = require('node:child_process');
const { createHash } = require('node:crypto');
const assert = require('node:assert/strict');
const { load, auth, base } = require('./reader.cjs');
const sha = x => createHash('sha256').update(x).digest('hex');
const images = JSON.parse(execFileSync('python3', ['-B', __dirname+'/pictures.py'],
  {maxBuffer:80*1024**2})).map(({data,mime})=>{
  const bytes = Buffer.from(data,'base64');
  return {bytes, mime, tag:'"'+sha(bytes)+'"'};
});
const list = Array.from({length:150},(_,i)=>({...images[i%50],key:sha('set/'+i)}));
async function run(code, variant, round) {
  const db = new DatabaseSync(':memory:');
  const r = {variant,round,reads:0,returned:0,hit:0,missBytes:0,ms:0};
  const adapter = {
    async run(q,v=[]) { db.prepare(q).run(...v); },
    async rows(q,v=[]) {
      const out=db.prepare(q).all(...v).map(Object.values);
      r.reads++; r.returned+=out.length;
      return out;
    }
  };
  try {
    const archive = new code.OfflineArchive(adapter);
    await archive.init();
    const owner=await archive.bind(base,'fixture',auth.sessionSync.gatewayId,auth.sessionSync.identity);
    r.reads=r.returned=0;
    const start=performance.now();
    for(const {bytes,key,tag,mime} of list) {
      await archive.keepPreview(owner,base,key,tag,mime,bytes,()=>true);
    }
    r.writeMs=performance.now()-start;
    r.writeRows=r.returned;
    r.count=db.prepare('SELECT count(*) AS n FROM preview_cache').get().n;
    r.size=db.prepare('SELECT sum(size) AS n FROM preview_cache').get().n;
    assert(r.size<=code.OfflineArchive.previewBudget && r.count<=code.OfflineArchive.previewCount);
    const reopened=new code.OfflineArchive(adapter);
    await reopened.init();
    r.reads=r.returned=0;
    let pos=0;
    for(const {bytes,key,tag,mime} of list.toReversed()) {
      const t=performance.now();
      const x=await reopened.readPreview(owner,base,key);
      const elapsed=performance.now()-t;
      r.ms+=elapsed;
      if(++pos<=50){
        r.lastMs=(r.lastMs||0)+elapsed;
        if(x)r.lastHits=(r.lastHits||0)+1;
      }
      if(!x){ r.missBytes+=bytes.length; continue; }
      assert(x[0]===tag && x[1]===mime && bytes.equals(x[2]));
      r.hit++;
    }
    assert.equal(r.hit,r.count);
    assert.deepEqual(db.prepare('PRAGMA foreign_key_check').all(),[]);
    return r;
  } finally {db.close();}
}
(async()=>{
  const versions=process.argv.slice(2).map(dir=>load(dir));
  assert(versions.length);
  for(let i=0;i<10;i++){
    const order=Array.from(versions.keys());
    for(const j of (i%2?order.reverse():order)) console.log(JSON.stringify(await run(versions[j],j,i)));
  }
})().catch(e=>{console.error(e);process.exitCode=1;});
