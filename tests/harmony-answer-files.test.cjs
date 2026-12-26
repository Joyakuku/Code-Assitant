'use strict';
const {test} = require('node:test');
const assert = require('node:assert/strict');
const {createHash} = require('node:crypto');
const {readFileSync} = require('node:fs');
const {stripTypeScriptTypes} = require('node:module');
const vm = require('node:vm');
const read = path => readFileSync('mobile/harmony/entry/src/main/ets/' + path + '.ets', 'utf8')
  .replaceAll('\r\n', '\n').replace(/^import .*;$/gm, '').replaceAll('export ', '');
const service = name => read('services/' + name);
const menu = read('pages/SessionMenu').split('  @Builder\n')[0].replace('@Component', '')
  .replace('struct SessionMenu', 'class SessionMenu').replace(/@(State|Prop) /g, '') + '}';
const code = stripTypeScriptTypes([service('ReadingCode'), service('ArchiveReader'),
  service('AnswerReferences'), service('AnswerFile'), service('AnswerBranch'),
  service('SessionAction'), read('pages/ReadingDocument').split('@Component')[0], menu].join('\n'));
function fixture() {
  const io = {output: [], size: 0, paths: []};
  const exports = vm.runInNewContext(code +
    '\n({AnswerReference, answerReferences, AnswerFile, AnswerBranch, ReadingRow, ReadingFile, DocumentLines, SourceLines, SessionMenu})', {
    DirectoryItem: class {}, SessionTarget: class {provider = 'codex'; host = 'local';},
    Digest: {sha256: async data => createHash('sha256').update(data).digest('hex')},
    picker: {DocumentSaveOptions: class {}, DocumentViewPicker: class {
      async save(options) {io.paths.push(options.newFileNames[0]); return io.choose?.() ?? ['chosen'];}
    }},
    fileIo: {OpenMode: {READ_WRITE: 1}, openSync: path => {assert.equal(path, 'chosen'); return {fd: 2};},
      statSync: () => ({size: io.size}), writeSync: (_fd, bytes) => {
        const n = Math.min(3, bytes.byteLength); io.output.push(...new Uint8Array(bytes).slice(0, n)); return n;
      }, closeSync: () => {io.closed = true;}}
  });
  const proof = {verifiedSession: 'main', page: {session: 'main'}, draftAccount: 'account', directory: 'dir',
    draftGateway: 'gateway', binding: {}, writerScope: 'scope', attachEpoch: 3, sourceVersion: 'stamp'};
  const make = (key, text) => new exports.ReadingRow({role: 'assistant', key, version: 'one',
    phase: 'final_answer', turnStatus: 'completed', turnId: 'answer', text});
  const row = make('row', '[说明](note.md#L2)');
  const file = new exports.ReadingFile('note.md#L2', 'note.md', 'a'.repeat(64), false, 'main', 'stamp');
  row.files.push(file);
  return {...exports, make, io, row, file, proof};
}
test('P0 107/109 authenticated answer fragments retain only their own references and never grant a path read', () => {
  const {make, row, file, answerReferences} = fixture();
  const other = make('other', '| 栏 | 行 |\n| --- | --- |\n| [路径](relative.ts) | [说明](note.md#L2) |');
  const end = make('last', '在代码里写成 ' + String.fromCharCode(96) + '[文字](code.ts)' + String.fromCharCode(96));
  end.answer = [row.text, other.text, end.text].join('\n\n');
  const refs = answerReferences([row, other, end], end);
  assert.deepEqual(Array.from(refs, r => r.span.reference), ['note.md#L2', 'relative.ts']);
  assert.equal(refs[0].row, row); assert.equal(refs[0].file, file);
  assert.equal(refs[0].title, 'note.md · 第 2 行');
  assert.equal(refs[1].file, undefined);
  assert.equal(answerReferences([row, end], end).length, 0);
  row.text = '[更换](note.md#L2)'; assert.equal(refs[0].current(), false);
  assert.equal(answerReferences([row, other, end], end).length, 0);
});
test('P0 107/109 a later verified file replaces a bare path with its own row, version and span', () => {
  const {make, row, file, answerReferences} = fixture();
  const bare = make('first', '| 目标 | 链接 |\n| --- | --- |\n| [路径](note.md#L2) | [别处](other.cc) |');
  bare.version = 'version-first';
  row.version = 'version-with-descriptor';
  row.answer = [bare.text,row.text].join('\n\n');
  const refs = answerReferences([bare,row],row);
  assert.deepEqual(Array.from(refs, r=>r.span.reference), ['note.md#L2','other.cc']);
  const paths = refs.filter(r=>!!r.file);
  assert.equal(paths.length,1); assert.equal(paths[0].file,file); assert.equal(paths[0].row,row);
  assert.equal(paths[0].span,row.presentation()[0].spans.find(item=>item.reference === file.reference));
  assert.equal(bare.file(file.reference),undefined); assert.equal(paths[0].current(),true);
  bare.version = 'new-first'; assert.equal(paths[0].current(),true);
  row.version = 'new-owner'; assert.equal(paths[0].current(),false);
  row.version = 'version-with-descriptor'; file.version = 'new-file'; assert.equal(paths[0].current(),false);
  file.version = 'stamp'; row.files = []; assert.equal(paths[0].current(),false);
  assert.equal(answerReferences([bare,row],row).filter(r=>!!r.file).length,0);
});
test('P0 109 one target is listed once, with incompatible approvals rejected even if repeated later', () => {
  for (const changed of ['', 'id', 'name', 'project', 'session', 'version', 'image']) {
    const {make, row, file, ReadingFile, answerReferences} = fixture();
    const other = make('other', '[第二段](note.md#L2)');
    const end = make('last','[第三段](note.md#L2)\n[不同目标](other/note.md#L2)');
    const another = new ReadingFile(file.reference,file.name,file.id,file.image,file.session,file.version);
    if (changed) { another[changed] = changed === 'image' ? true : 'changed'; }
    other.files.push(another);
    end.files.push(file, new ReadingFile('other/note.md#L2',file.name,'b'.repeat(64),false,'main','stamp'));
    end.answer = [row.text,other.text,end.text].join('\n\n');
    const paths = answerReferences([row,other,end],end).filter(r=>!!r.file);
    assert.equal(paths.length,changed ? 1 : 2,changed);
    assert.equal(paths.at(-1).row,end); assert.equal(paths.at(-1).file,end.files[1]);
    if (!changed) { assert.equal(paths[0].row,row); assert.equal(paths[0].file,file); }
  }
});
test('P0 110/111 literal filtering preserves original line numbers, CRLF, blank lines and split supplementary characters', () => {
  const {DocumentLines, SourceLines} = fixture();
  const long = 'a'.repeat(2047) + '😀.*\rx' + 'b'.repeat(2051);
  const page = new DocumentLines('标题\r\n\r\n' + long + '\r\n大小写\n.*', 3, 'note.md');
  const source = new SourceLines();
  source.replace(page, '');
  assert.equal(source.start, 2); assert.equal(source.getData(0).text, '标题'); assert.equal(source.getData(1).text, '');
  source.replace(page, '.*');
  const rows = Array.from({length: source.totalCount()}, (_, i) => source.getData(i));
  assert.equal(rows[0].numberLabel, '3'); assert.equal(rows.at(-1).numberLabel, '5');
  assert.equal(rows.filter(r => r.highlight).map(r => r.text).join(''), long);
  assert(rows.every(r => r.text.length <= 2048 && !/[\ud800-\udbff]$/.test(r.text)));
  source.replace(page, 'not in the file'); assert.equal(source.totalCount(), 0);
  source.replace(page, '大小写'); assert.equal(source.getData(0).numberLabel, '4');
  assert.equal(page.sourceTop, page.start);
});
test('P0 110/184 save verifies before and after picking, keeps UTF-8 BOM and exact artifact bytes, never overwrites files', async () => {
  const {io, AnswerFile, file, proof, row} = fixture();
  const reply = Buffer.from('\ufeff# 标题\r\n😀\n');
  const loaded = {artifactBytes: Uint8Array.from(reply)}, prior = loaded.artifactBytes;
  const grant = await AnswerFile.capture(proof, row, file, loaded);
  assert(grant); assert.equal(loaded.artifactBytes, null); assert(prior.every(n => n === 0));
  let reads = 0;
  const read = async () => {reads++; return {artifactBytes: Uint8Array.from(reply)};};
  const current = () => grant.matches(proof, row);
  assert.equal(await grant.save({}, read, current), '已另存答复文件');
  assert.equal(reads, 2); assert.equal(io.closed, true); assert.deepEqual(io.output, [...reply]);
  assert.deepEqual(io.paths, ['note.md']);
  io.output = []; io.size = 1;
  assert.match(await grant.save({}, read, current), /已有内容/); assert.equal(io.output.length, 0);
  io.choose = () => []; const before = reads;
  assert.equal(await grant.save({}, read, current), ''); assert.equal(reads, before + 1);
  assert.equal(await AnswerFile.capture(proof, row, file, {project: {}, artifactBytes: Uint8Array.from(reply)}), null);
});
test('P0 184 a changed account, host, file, epoch or digest invalidates an export while the picker is open', async () => {
  for (const key of ['binding', 'verifiedSession', 'draftAccount', 'draftGateway', 'directory', 'writerScope',
    'sourceVersion', 'attachEpoch', 'parentAccount', 'sideParent', 'denied', 'row', 'file', 'bytes']) {
    const {io, AnswerFile, file, proof, row} = fixture();
    let body = 'abc';
    const read = async () => ({artifactBytes: Uint8Array.from(Buffer.from(body))});
    const grant = await AnswerFile.capture(proof, row, file, await read());
    io.choose = () => {
      if (key === 'bytes') body = 'def';
      else if (key === 'row') row.version = 'other';
      else if (key === 'file') row.files = [];
      else proof[key] = key === 'binding' ? {} : 'other';
      return ['chosen'];
    };
    const message = await grant.save({}, read, () => grant.matches(proof, row));
    assert.match(message, /变化/, key); assert.equal(io.output.length, 0, key); assert(!io.closed);
  }
});
test('P0 107 targeted branch offers only the selected reply, confirms it again and does not retry unknown outcomes', async () => {
  for (const stale of ['none', 'wrong-owner', 'wrong-version', 'wrong-turn', 'wrong-key', 'duplicate', 'unknown']) {
    const {AnswerBranch, SessionMenu, row, proof} = fixture();
    const target = new AnswerBranch(proof, row), calls = [];
    const point = {key: row.key, version: row.version, turn: row.turn, nativeEnd: ''};
    const published = { ...point, key: 'other' };
    const page = Object.assign(new SessionMenu(), {item: {key: 'main', fork: true}, answerBranch: target,
      current: () => true, finish: () => {}, reader: {
        async branchPoints(session, _offset, accepts) {
          calls.push('read'); assert.equal(session, 'main');
          const fresh = calls.length === 1;
          if (!accepts(!fresh && stale === 'wrong-owner' ? {...proof, draftAccount: 'other'} : proof)) throw Error('变化');
          if (!fresh && stale === 'duplicate') return [point, point];
          const field = stale.split('-')[1];
          return [published, !fresh && field ? {...point, [field]: 'changed'} : point];
        },
        async sessionAction(action, current) {
          assert.equal(action.branch, point); assert(current()); calls.push('write');
          if (stale === 'unknown') throw Error('结果待确认');
          return {id: 'child'};
        }
      }});
    await page.open('message-action');
    assert.equal(page.points.length, 1); assert.equal(page.points[0].key, 'row');
    assert.deepEqual(calls, ['read']);
    await page.apply('message-action', '', point);
    if (stale === 'unknown') await page.apply('message-action', '', point);
    assert.deepEqual(calls, stale === 'none' || stale === 'unknown' ? ['read', 'read', 'write'] : ['read', 'read']);
    assert.equal(page.writing, false);
  }
});
