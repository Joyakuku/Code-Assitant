'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const {stripTypeScriptTypes} = require('node:module');
const {readFileSync} = require('node:fs');
const {runInNewContext} = require('node:vm');
const read = file => readFileSync('mobile/harmony/entry/src/main/ets/'+file+'.ets','utf8');
const archive = read('services/ArchiveReader').replace(/^import .*$/gm,'').replaceAll('export ','');
const src = read('pages/ReadingPage');
function part(start,end) {
  const i = src.indexOf(start), j = src.indexOf(end,i+start.length);
  assert(i>=0 && j>i,start);
  return src.slice(i,j);
}
const host = archive + '\n' + part('class SearchMark', 'interface ReadingParent') + '\nclass Host {\n' +
  part('  @State finding:', '  private attached:').replaceAll('@State ','') +
  part('  private projectRows(', '  private protectSelection()') +
  part('  private accepted(', '  private async detailPage(') +
  part('  private async extend(', '  private async checkOnline()') +
  '\n}\n;({Host,ReadingRoute,ReadingPage,ReadingWindow,ProcessChoices})';
const compiled = stripTypeScriptTypes(host);
function fixture() {
  const {Host,ReadingRoute,ReadingPage,ReadingWindow,ProcessChoices} =
    runInNewContext(compiled,{ScrollAlign:{START:1},setTimeout,clearTimeout});
  const page = new Host(), calls=[], visits=[];
  const row = (key,text,version='v') => ({key,version,role:'user',turnId:'t',text});
  const route = new ReadingRoute('recent','root');
  const make = (cursor,rows,before='')=>new ReadingPage(new ReadingRoute('recent','root','','',cursor),
    {id:'root',syncedAt:77,rows,turns:[],before});
  const root = make('',[row('one','first'),row('two','second 📖')],'1');
  Object.assign(page,{
    route,onAgentNotices(){},proof:{page:root,approvals:[],binding:{},verifiedSession:'root',writerScope:'owner'},
    setComposer(value){assert.equal(value,null)},reviewScope(proof){return proof.writerScope},timeline:new ReadingWindow(root,route),
    source:{items:root.rows.slice(), getData(index){return this.items[index]}, totalCount(){return this.items.length},
      load(items){this.items=items},update(items){this.items=items},remember(route,i,offset){route.remember(this.items,i,offset)},
      completedParts:()=>new Map(),singleTail:()=>false},
    online:{read:async request=>{calls.push(request.cursor);return page.respond(request.cursor)}},
    first:1,revision:12,movement:0,snapshot:true,canPrepend:true,presented:true,more:'1',
    motion:{stop(){},paragraphs:{skip(){}}},historyRecovery:{reset(){},schedule:()=>false},
    remember(){this.route.remember(this.source.items,this.first,13);this.timeline.bookmark(this.route)},
    restore(){visits.push([this.first,this.route.offset])},
    scroll:{scrollToIndex: index=>visits.push([index,0])},
    disclosures:new ProcessChoices(), liveGeneration:8,endRecovery(){},reject(){this.rejects=true},unavailable(){this.denied=true},
    respond(cursor){const i=Number(cursor);return {page:make(cursor,[row('row'+i,i===11?'older 📖':'not this one')],i<12?String(i+1):'')}}
  });
  return {page,calls,visits,row,make};
}
test('Harmony 22 271 searches ten pages at a time, retains only coordinates, and restores the original pixel offset', async()=>{
  const {page,calls,visits} = fixture(), home=page.timeline;
  page.beginFind();page.find('📖');
  assert.equal(page.activeResult,'two');
  await page.searchOlder();assert.equal(calls.length,10);
  assert.equal(page.searchCursor,'11'); assert.match(page.searchNote,/10 页/);
  assert.equal(page.timeline,home);assert.equal(page.source.items[1].key,'two');
  await page.searchOlder();assert.equal(calls.length,11);
  assert.equal(page.activeResult,'row11');assert.equal(page.matches,2);
  assert(!JSON.stringify(page.hits).includes('older'));
  assert.equal(page.searchWindow.newerCursor(),'10');
  page.locateHit(1); assert.equal(page.activeResult,'two');
  page.locateHit(-1);await new Promise(setImmediate);
  assert.equal(page.activeResult,'row11');assert.equal(calls.at(-1),'11');
  page.endFind(false);assert.equal(page.timeline,home);assert.deepEqual(visits.at(-1),[1,13]);
  assert.equal(page.route.anchorKey,'two');assert.equal(page.finding,false);
});
test('Harmony 22 272 selects an older hit with its actual cursor and version, refuses an evicted changed answer',async()=>{
  for(const changed of [false,true]){
    const {page,row,make}=fixture();
    page.respond=cursor=>({page:make(cursor,[row('prev','older 📖')])});
    page.beginFind();page.find('📖');await page.searchOlder();
    page.locateHit(1);assert.equal(page.activeResult,'two');
    page.respond=cursor=>({page:make(cursor,[row('prev','older 📖',changed?'v2':'v')])});
    page.locateHit(-1);await new Promise(setImmediate);
    if(changed){
      assert.equal(page.searchIssue,'changed');assert.equal(page.source.items[1].key,'two');assert.equal(page.phrase,'📖');
      page.find(page.phrase);assert.equal(page.activeResult,'two');
    }else{
      page.endFind(true);assert.equal(page.historyOpen,true);assert.equal(page.newer,true);
      assert.equal(page.route.anchorKey,'prev');assert.equal(page.route.cursor,'1');assert.equal(page.timeline.newerCursor(),'');
    }
  }
});
test('Harmony 22 51 preserves the mounted transcript on a failed search page and ignores retired reads',async()=>{
  for(const action of ['input','hidden','owner','revision','denied','throw','repeat']){
    const {page,make,row}=fixture(), pending=Promise.withResolvers();
    page.respond=()=>pending.promise;page.beginFind();page.find('📖');
    const original=page.source.items, reading=page.searchOlder();
    if(action==='input')page.queryChanged('');
    if(action==='hidden')page.presented=false;
    if(action==='owner')page.proof={...page.proof};
    if(action==='revision')page.revision++;
    if(action==='throw')pending.reject(Error('temporary'));
    else pending.resolve(action==='denied'?{denied:true}:{page:make('1',[row('old','📖')],action==='repeat'?'1':'')});
    await reading;
    assert.equal(page.searchBusy,false);
    if(action==='denied'){assert(page.denied);assert.equal(page.source.totalCount(),0);continue}
    assert.equal(page.source.items,original);assert.equal(page.source.items[1].key,'two');
    if(action==='throw'){assert.equal(page.searchIssue,'retry');assert.equal(page.searchCursor,'1');}
    if(action==='repeat')assert.equal(page.searchIssue,'changed');
  }
});
test('Harmony 119 120 offline and side searches cannot start a gateway read or jump to a replacement row',async()=>{
  for(const side of [false,true]){
    const {page,calls}=fixture();page.side=side;page.snapshot=side;
    page.beginFind();page.find('📖');await page.searchOlder();
    assert.equal(calls.length,0);assert.equal(page.searchCursor,'');
    page.source.items[1].version='v2';page.locateHit(1);assert.equal(page.searchIssue,'changed');
    page.endFind(false);assert.equal(page.finding,true);assert.equal(page.searchIssue,'origin');
    page.endFind(false);assert.equal(page.finding,false);
  }
});
test('Harmony 21 51 local paging retains rows on ordinary failure but clears the transcript for an invalid owner',async()=>{
  for(const revoked of [true,false]){
    const {page}=fixture();page.snapshot=false;page.account={revision:3,status:'valid'};
    page.archive={serial:async run=>run(), current:async()=>revoked?null:page.account};
    page.reader={read:async()=>{throw new Error('gone')}};
    await page.extend(true);assert.equal(page.paging,false);
    if(revoked){assert.equal(page.source.totalCount(),0);assert(page.failed);}
    else {assert.equal(page.source.totalCount(),2);assert.match(page.pageIssue,/较早/);assert.equal(page.timeline.olderCursor(),'1');}
  }
});

test('Harmony 272 rechecks a rotated source only on request and never adopts a different owner',async()=>{
  for(const changed of [true,false]){
    const {page,make,row}=fixture(),original=page.timeline;
    let reads=0;
    page.respond=()=>({sourceAdvanced:true});
    page.online.refresh=async proof=>{
      reads++;return {...proof,writerScope:changed?'other':'owner',page:make('',[row('live','query')],'2')};
    };
    page.beginFind();page.find('query');await page.searchOlder();
    assert.equal(page.searchIssue,'changed');assert.equal(reads,0);
    await Promise.all([page.repeatFind(),page.repeatFind()]);assert.equal(reads,1);
    if(changed){assert.equal(page.timeline,original);assert.equal(page.activeResult,'');continue}
    assert.equal(page.activeResult,'live');assert.equal(page.searchCursor,'2');assert.equal(page.historyOpen,true);
    page.endFind(false);assert.equal(page.searchIssue,'origin');assert(page.finding);
    page.respond=cursor=>({page:make(cursor,[row('two','second 📖')])});
    await page.searchOlder(-1,true);assert.equal(page.finding,false);assert.equal(page.route.anchorKey,'two');
    assert.equal(page.route.offset,13);
  }
});

function passiveWindow() {
  const f=fixture(),{page}=f;
  Object.assign(page,{auxiliary:true,readingOnly:true,attached:true,initialProof:page.proof,
    windowCurrent:()=>true,following:()=>false,setReadingTitle(){},
    rejectReading(){this.rejected=true;this.source.load([])},
    setComposer(){assert.fail('an independent reading window must not bind an editor')},
    hint(){assert.fail('no subscription or automatic refresh in a passive window')}});
  page.online.ownsReading=proof=>proof.verifiedSession==='root' && !proof.denied;
  return f;
}

test('Harmony 9 a passive window can search and page, while a covered main reader or a replaced window cannot',async()=>{
  const {page,calls}=passiveWindow();
  page.auxiliary=false;page.beginFind();await page.extend(true);assert(!page.finding);assert.deepEqual(calls,[]);
  page.auxiliary=true;page.readingOnly=false;page.beginFind();assert(!page.finding);
  page.readingOnly=true;page.windowCurrent=()=>false;page.beginFind();await page.extend(true);
  assert(!page.finding);assert.deepEqual(calls,[]);
  page.windowCurrent=()=>true;page.beginFind();page.find('📖');await page.searchOlder();
  assert.equal(calls.length,10);page.endFind(false);
  assert.equal(page.route.anchorKey,'two');assert.equal(page.readingOnly,true);
  await page.extend(true);assert.equal(calls.length,11);assert.equal(page.source.items[0].key,'row1');
  assert.equal(page.readingOnly,true);assert.match(src,/this\.readingOnly \|\| this\.initialPage \|\| this\.historyOpen/);
  assert.match(read('pages/ConversationWindow'),/readingOnly: true, auxiliary: true/);
  assert.match(src,/if \(this\.auxiliary\) \{ return; \}\s*this\.acceptAgentPage\(proof, true\)/);
});

test('Harmony 9 explicit refresh preserves anchor, ignores a late result and rejects a changed owner',async()=>{
  for(const mode of ['same','changed','closed','disjoint','latest','temporary','denied']) {
    const {page,make,row}=passiveWindow(),before=page.source.items,pending=Promise.withResolvers();
    let reads=0;
    page.online.refresh=async()=>{reads++;return pending.promise;};
    const run=page.refreshWindow(mode==='latest');
    await page.refreshWindow();assert.equal(reads,1);
    if(mode==='closed')page.windowCurrent=()=>false;
    pending.resolve(mode==='temporary'?null:mode==='denied'?{denied:true}:{...page.proof,
      writerScope:mode==='changed'?'other':'owner',page:make('',[row(['disjoint','latest'].includes(mode)?'else':'two','fresh')])});
    await run;
    assert.equal(page.checking,false);assert.equal(page.readingOnly,true);
    if(mode==='same'){assert.equal(page.source.items[0].text,'fresh');assert.equal(page.route.offset,13);}
    if(mode==='changed'){assert.equal(page.rejected,true);assert.equal(page.source.totalCount(),0);}
    if(mode==='denied'){assert.equal(page.denied,true);assert.equal(page.source.totalCount(),0);}
    if(mode==='closed'||mode==='disjoint'||mode==='temporary')assert.equal(page.source.items,before);
    if(mode==='latest')assert.equal(page.source.items[0].key,'else');
  }
});
