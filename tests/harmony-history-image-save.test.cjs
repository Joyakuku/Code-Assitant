'use strict';
const {test} = require('node:test');
const assert = require('node:assert/strict');
const {createHash} = require('node:crypto');
const {readFileSync} = require('node:fs');
const {stripTypeScriptTypes} = require('node:module');
const vm = require('node:vm');
const source = path => readFileSync('mobile/harmony/entry/src/main/ets/' + path + '.ets', 'utf8')
  .replaceAll('\r\n', '\n').replace(/^import .*;$/gm, '').replaceAll('export ', '');
const reader = source('services/OnlineReader');
const take = (start, end) => {
  const a = reader.indexOf(start), b = reader.indexOf(end, a);
  assert.ok(a >= 0 && b > a, start); return reader.slice(a,b);
};
const classes = ['AnswerFile','OriginalImage','HistoryImageGrant'].map(n => source('services/' + n));
const code = stripTypeScriptTypes([
  take('function value(', '\n}\n\n') + '\n}',
  take('class SessionTarget {', '\n}\n') + '\n}',
  take('class ReferenceContent {', '\n}\n') + '\n}',
  reader.match(/^const (cursorPattern|digestPattern) = .+$/gm).join('\n'),
  ...classes,
  'class OnlineReader {',
  take('  async previewReference(', '  private async imageBytes('),
  take('  async previewImage(', '  // Project previews'),
  '}',
].join('\n'));
const sha = bytes => createHash('sha256').update(bytes).digest('hex');
const userId = 'aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee', uploadId = 'eeeeeeee-dddd-cccc-bbbb-aaaaaaaaaaaa';
const limit = 512 * 1024, max = 20 * 1024 * 1024;
const image = Buffer.from([137,80,78,71,13,10,26,10,1]);
function response(data = image, variant = 'original') {
  return {status: 200, data: Uint8Array.from(data), headers: {
    'Content-Type': 'image/png', 'ETag': '"' + sha(data) + '"', 'Content-Length': String(data.length),
    'Content-Disposition': "attachment; filename*=UTF-8''" + encodeURIComponent('示例.png'),
    'Cache-Control': 'private, no-store', 'X-Preview-Variant': variant
  }};
}
function fixture(provider = 'codex') {
  const io = {paths: [], output: [], requests: [], stamp:'a'.repeat(24), cookies:'sample', bound:true};
  const classes = vm.runInNewContext(code + '\n({HistoryImageGrant,OriginalImage,AnswerFile,ReferenceContent,OnlineReader})', {
    Digest: {sha256: async bytes => sha(bytes)}, DeviceBinding: {cookies: () => io.cookies},
    ReaderSnapshot: class {}, PicturePreview: {openLimit:max, decode: async (data, valid, type, scale) => {
      assert.equal(scale, 1); assert.equal(type, 'image/png');
      return valid() && io.decode !== false ? {async release(){ io.released = true; }} : null;
    }},
    util: {TextDecoder: {create: (name, options) => ({decodeToString: bytes => new TextDecoder(name,options).decode(bytes)})}},
    picker: {DocumentSaveOptions: class {}, DocumentViewPicker: class {
      async save(options){ io.paths.push(options.newFileNames[0]); return io.choose?.() ?? ['new-file']; }
    }},
    fileIo: {OpenMode: {READ_WRITE:1}, openSync: name => { assert.equal(name,'new-file'); return {fd:9}; },
      statSync: () => ({size: io.size || 0}), writeSync: (_fd, bytes) => {
        assert(bytes.byteLength <= 256 * 1024);
        io.output.push(Buffer.from(bytes)); return bytes.byteLength;
      }, closeSync: () => { io.closed = true; }}
  });
  const session = JSON.stringify([provider,'local',userId]);
  const proof = {binding:{}, writerScope:'writer', draftAccount:'account', draftGateway:'gateway', directory:'directory',
    page:{session}, verifiedSession:session, sourceVersion:io.stamp, attachEpoch:1};
  const ref = {session, onlineLabel:true, uploadId, desktopId:''};
  if (provider === 'deepseek') {ref.uploadId='';ref.desktopId='c'.repeat(64);}
  const file = {version:proof.sourceVersion, reference:'file.md#L2', name:'file.md', id:'e'.repeat(64),
    session, sameTarget(other){return other === file;}};
  const row = {key:'1'.repeat(24) + '-0', turn:'turn', role:'user', version:'2'.repeat(24), attachments:['示例.png'],
    attachmentRefs:[ref], text:'[file](file.md#L2)', file:id=>id===file.reference?file:null};
  const reader = Object.assign(new classes.OnlineReader(), {base:'fixture',binding:proof.binding,generation:1,
    cancel(){this.generation++;}, selected(){return io.selected!==false;}, bound: async()=>io.bound,
    authenticate:async(_cookie,_get,check)=>{check.draftGateway='gateway';return [provider];},
    scope:async(_target,check)=>{check.directory='directory';return io.allowed!==false;},
    http:{json:async(_base,path)=>{assert.match(path,/mode=watch&waitMs=0/);return {version:io.stamp};},
      request:async(_base,path,cookie,limit,_consume,_body,fields)=>{
        io.requests.push({path,cookie,limit,fields});
        return io.reply?.(fields) ?? response();
      }},
    imageBytes:async()=>{io.cached=true;return {data:Uint8Array.of(0)};}
  });
  const save=async()=>{
    const grant=new classes.HistoryImageGrant(proof,row,0);
    return grant.save({},()=>reader.originalImage(proof,row,0),()=>grant.matches(proof,row));
  };
  return {...classes,io,proof,row,file,ref,reader,save};
}
test('P2 114 explicit selection gets the verified original twice without promoting or retaining thumbnails',async()=>{
  const {io,proof,row,reader,save}=fixture();
  assert.deepEqual([...(await reader.previewImage(proof,row,0))],[0]);
  assert.equal(io.cached,true); io.cached=false;
  assert.equal(await save(),'已另存原图');
  assert.deepEqual(io.paths,['示例.png']); assert(io.released); assert(io.closed);
  assert.equal(io.cached,false); assert.equal(io.requests.length,2);
  for (const item of io.requests) {
    assert.equal(item.path,'/api/sessions/'+userId+'/uploads/'+uploadId+'/preview?host=local&download=1');
    assert.equal(item.limit,max); assert.equal(item.cookie,'sample');
    assert.equal(Object.keys(item.fields).length,0);
  }
  assert.deepEqual(Buffer.concat(io.output),image);
});
test('P2 114 original variants depend on the authorized source. Tool image ID must be its SHA',async()=>{
  for (const variant of ['desktop','tool','native']) {
    const {io,ref,save}=fixture(variant==='native'?'deepseek':'codex');
    ref.uploadId='';ref.desktopId=variant==='tool'?sha(image):'d'.repeat(64);
    io.reply=()=>response(image,variant);
    assert.equal(await save(),'已另存原图',variant);
    assert.match(io.requests[0].path,/\/(?:desktop-images|images)\/[a-f0-9]{64}\?.+&download=1$/);
    if (variant==='tool') {ref.desktopId='c'.repeat(64);assert.match(await save(),/无法核对/);}
  }
});
test('P2 114 rejects ambiguous, cached, transformed, corrupted or unauthorized originals without opening the picker',async()=>{
  for (const patch of [
    {'X-Preview-Variant':'thumb'}, {'X-Preview-Variant':'fallback-original'}, {'X-Preview-Variant':'desktop'},
    {'Content-Type':'text/html'}, {'ETag':'"'+ '0'.repeat(64) +'"'}, {'Content-Disposition':'inline'},
    {'Content-Disposition':"attachment; filename*=UTF-8''..%2Fescape.png"}, {'Cache-Control':'private'},
    {'Content-Encoding':'gzip'}, {'Content-Length':'1'}, {'Content-Range':'bytes 0-9/20'}
  ]) {
    const {io,save}=fixture(); let bytes;
    io.reply=()=>{const r=response();bytes=r.data;Object.assign(r.headers,patch);return r;};
    assert.match(await save(),/无法核对/);assert.equal(io.paths.length,0);assert(bytes.every(v=>!v));
  }
  for (const flag of ['bound','allowed','decode','selected']) {
    const {io,save}=fixture();io[flag]=false;assert.match(await save(),/无法核对/);assert.equal(io.paths.length,0);
  }
});
test('P2 114 dismissal, owner changes and same-length changes after picker return never replay or write',async()=>{
  for (const field of ['owner','scope','version','attachment','row','cancel','content','denied','path','temporary','epoch','busy','stale']) {
    const {io,proof,row,ref,save}=fixture();
    io.choose=()=>{
      if(field==='owner')proof.draftAccount='different';
      if(field==='scope')proof.writerScope='other';
      if(field==='attachment')ref.uploadId=userId;
      if(field==='version')proof.sourceVersion='b'.repeat(24);
      if(field==='row')row.version='c'.repeat(24);
      if(field==='cancel')return [];
      if(field==='content')io.reply=()=>response(Buffer.alloc(image.length));
      if(field==='denied')proof.denied=true;
      if(field==='path')proof.directory='other';
      if(field==='temporary')proof.temporary=true;
      if(field==='epoch')proof.attachEpoch++;
      if(field==='busy')io.size=1;
      if(field==='stale')io.stamp='b'.repeat(24);
      return ['new-file'];
    };
    const result=await save();
    if (field==='cancel')assert.equal(result,'');else assert.match(result,/无法核对|已有内容/,field);
    assert.equal(io.output.length,0);assert.equal(io.paths.length,1);
    assert.equal(io.requests.length, ['busy','content'].includes(field)?2:1,field);
  }
});
function fileReply(bytes, range, total=bytes.length) {
  const sample=range?bytes.subarray(0,limit):bytes;
  const reply=response(sample);
  reply.status=range?(bytes.length?206:416):200;
  reply.headers['Content-Type']='application/octet-stream';
  reply.headers['Content-Disposition']="attachment; filename*=UTF-8''file.md";
  reply.headers.ETag='"sha256-'+sha(bytes)+'"';
  if(range) reply.headers['Content-Range']=bytes.length?'bytes 0-'+(sample.length-1)+'/'+total:'bytes */0';
  return reply;
}
test('P0 179–182 empty, non-text, missing lines and large ranges distinguish preview from raw export',async()=>{
  const rows=[
    [Buffer.alloc(0),'',''],[Buffer.from([0xff]),'','无法按文字'],[Buffer.from('binary\0payload'),'','无法按文字'],
    [Buffer.from('\ufeff内容'),'内容',''],[Buffer.alloc(limit+1,7),'','超过预览']
  ];
  for(const [bytes,text,note] of rows){
    const {io,reader,proof,row,file,AnswerFile}=fixture();
    io.reply=fields=>fileReply(bytes,!!fields?.Range);
    const read=download=>reader.previewReference(proof,row,file,false,false,download);
    const result=await read(false);
    assert(result);assert.equal(result.text,text);assert(result.previewNote.includes(note));
    assert.equal(io.requests[0].fields.Range,'bytes=0-524287');
    if(bytes.length>limit){assert.equal(result.artifactBytes,null);assert.equal(result.artifactSize,bytes.length);}
    const grant=await AnswerFile.capture(proof,row,file,result);
    assert(grant);assert.equal(await grant.save({},read,()=>grant.matches(proof,row)),'已另存答复文件');
    assert.equal(io.requests.at(-1).limit,max);assert.deepEqual(Buffer.concat(io.output),bytes);
  }
  assert.match(source('pages/ReadingDocument'),/this\.retryAvailable && !this\.status && !this\.history\.length/);
});
test('P0 180 never saves partial bytes, a different file, a changed authorization or oversized response',async()=>{
  const bytes=Buffer.alloc(limit+1,4);
  for(const change of ['partial','changed','status','missing','size','scope','too-large','bad-range']){
    const {io,reader,proof,row,file,AnswerFile}=fixture();
    io.reply=fields=>fileReply(bytes,!!fields?.Range,change==='too-large'?max+1:change==='bad-range'?3:bytes.length);
    const read=download=>reader.previewReference(proof,row,file,false,false,download);
    const result=await read(false);
    if(change==='bad-range'){assert.equal(result,null); continue;}
    const grant=await AnswerFile.capture(proof,row,file,result);
    if(change==='too-large'){assert.equal(grant,null); continue;}
    io.choose=()=>{
      if(change==='scope')proof.binding={};
      io.reply=()=>{
        const next=fileReply(change==='changed'?Buffer.alloc(bytes.length,9):bytes,change==='partial');
        if(change==='status')next.status=403;
        if(change==='missing')delete next.headers.ETag;
        if(change==='size')next.headers['Content-Length']='2';
        return next;
      };
      return ['new-file'];
    };
    assert.match(await grant.save({},read,()=>grant.matches(proof,row)),/变化/,change);
    assert.equal(io.output.length,0,change);
  }
});
test('P2 114 the attachment toolbar clamps zoom and keeps unavailable grants hidden',()=>{
  const view=source('pages/ReadingPicture');
  const methods=view.split('  build() {')[0].split('struct ReadingPicture {')[1].replaceAll('@Prop ','').replaceAll('@State ','');
  const Picture=vm.runInNewContext(stripTypeScriptTypes('class Picture {'+methods+'}\nPicture'),{Scroller:class {}});
  const picture=new Picture();
  picture.adjust(20);assert.equal(picture.zoom,5);picture.adjust(0);assert.equal(picture.zoom,1);
  picture.adjust(1.5);assert.equal(picture.zoom,1.5);assert.equal(picture.tools,false);
  assert.match(view,/if \(this.canSave\)[\s\S]*?另存图片/);
  assert.match(view,/if \(this.canMark\)[\s\S]*?标注/);
});
