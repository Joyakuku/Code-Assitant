'use strict';

// Run with node --expose-gc scripts/bench-harmony-reading.cjs
// Synthetic, local CPU work only. No archive, device, transport or rendering.
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { stripTypeScriptTypes } = require('node:module');
const { cpus } = require('node:os');
const { join } = require('node:path');
const { performance } = require('node:perf_hooks');
const { runInThisContext, runInNewContext } = require('node:vm');

function load(file) {
  return readFileSync(join(__dirname, '../mobile/harmony/entry/src/main/ets', file + '.ets'), 'utf8')
    .replace(/^import .*;\r?\n/gm, '').replaceAll('export ', '');
}
const pageCode = load('pages/ReadingPage');
const controller = pageCode.split('@Component')[0];
const projection = pageCode.slice(pageCode.indexOf('  private projectRows('), pageCode.indexOf('  private protectSelection('));
const code = stripTypeScriptTypes([load('services/ArchiveReader'), load('services/OnlineReader'), pageCode.includes('patchRows(') ? load('services/RowUpdates') : '', controller,
  'class Projection {\n' + projection + '\n}'].join('\n'));
const { ReadingWindow, ReadingRoute, foldReadingTurns, ProcessChoices, ReadingSource, OnlineReader,
  ReaderSnapshot, SessionTarget, recentDelta, readingBlocks, Projection, ReadingMarkup, ReadingRow } = runInThisContext(`(() => {
  ${code}
  return { ReadingWindow, ReadingRoute, foldReadingTurns, ProcessChoices, ReadingSource, OnlineReader,
    ReaderSnapshot, SessionTarget, recentDelta, readingBlocks, Projection, ReadingMarkup, ReadingRow };
})()`);

// Only call the synchronous page projection. Avoid constructing an HTTP client.
const reader = Object.create(OnlineReader.prototype);
const id = '01234567-89ab-4cde-8123-0123456789ab';
const session = JSON.stringify(['codex', 'local', id]);
const target = new SessionTarget(session);
const digest = i => i.toString(16).padStart(24, '0');
const choices = new ProcessChoices();
const visibleRows = rows => foldReadingTurns(rows, choices, session, true, false);
const warmup = 8, samples = 60, ticks = 120;
function stats(series) {
  const sorted = series.slice().sort((a,b) => a-b);
  const rank = p => +sorted[Math.ceil(sorted.length * p) - 1].toFixed(4);
  return { n: series.length, p50: rank(.5), p95: rank(.95), p99: rank(.99), max: rank(1) };
}

function history(size) {
  const rows = Array.from({ length: size }, (_, i) => {
    const turn = Math.floor(i / 2), user = i % 2 === 0;
    const row = { key: digest(turn) + '-' + i, version: digest(i + 1), order: i,
      turnId: 't' + turn, role: user ? 'user' : 'assistant', phase: user ? '' : 'final_answer',
      turnStatus: i >= size - 2 ? 'inProgress' : 'completed', turnCompletionKnown: true,
      text: user ? '检查示例 ' + turn : '## 结果\n\n' + '中文和 **代码** 示例。'.repeat(12) +
        '\n\n| 列 | 值 |\n| --- | ---: |\n| 结果 | 1 |\n\n~~~js\nlet i = ' + i + ';\n~~~' };
    if (i % 10 === 0) row.attachments = [{ type: 'image', name: 'example.png' }];
    return row;
  });
  const pages = [];
  for (let end = size; end > 0;) {
    const start = Math.max(0, end - (pages.length ? 20 : 40));
    pages.push({ cursor: rows[end]?.key || '', rows: rows.slice(start, end),
      before: start ? rows[start].key : '' });
    end = start;
  }
  return pages;
}

function payload(page, tail, tick = 0) {
  const rows = page.rows.slice();
  if (tail !== undefined) rows[rows.length - 1] = { ...rows.at(-1), text: tail, version: digest(10000 + tick) };
  const index = rows.map(({ text, attachments, ...fields }) => fields);
  return JSON.stringify({ meta: { id, host: 'local' }, version: digest(20000 + tick), before: page.before,
    hasMore: !!page.before, index, unchanged: tick ? index.slice(0, -1).map(r => r.key) : [],
    rows: tick ? rows.slice(-1) : rows });
}

function project(cursor, json, prior) {
  const wire = JSON.parse(json);
  if (prior && !recentDelta(wire, prior)) throw Error('Unexpected full reload');
  const route = new ReadingRoute('recent', session, '', '', cursor);
  const state = new ReaderSnapshot();
  state.sourceVersion = digest(1);
  reader.page(route, target, wire, state, 1);
  if (!state.page) throw Error(state.message);
  state.originals = wire.rows.slice(-state.page.rows.length);
  return { route, state };
}

function walk(pages, size) {
  const source = new ReadingSource();
  const begin = performance.now();
  const { route, state } = project('', pages[0].json);
  const window = new ReadingWindow(state.page, route);
  source.load(visibleRows(window.rows()));
  for (let i = Math.max(0, source.totalCount() - 8); i < source.totalCount(); i++) source.getData(i).presentation();
  const first = performance.now() - begin;
  let held = source.totalCount(), seen = held;
  const start = performance.now();
  for (const page of pages.slice(1)) {
    const older = project(page.cursor, page.json).state.page;
    window.extend(older, true);
    source.load(visibleRows(window.rows()));
    held = Math.max(held, source.totalCount());
    seen += older.rows.length;
  }
  const backward = performance.now() - start;
  assert.equal(seen, size);
  assert.equal(source.getData(0).order, 0);
  assert(held <= 120);
  return { first, backward, held };
}

function stream(page, codeBlock) {
  const source = new ReadingSource(), times = [], update = [], decode = [];
  // Use equal UTF-8 body lengths. Stay within sync._bounded_rows (6000
  // bytes), otherwise the native page would correctly skip Markdown.
  let text = codeBlock ? '~~~ts\n' + 'x++;\n'.repeat(840) : 'x'.repeat(4204) + '\n\n';
  const { route, state } = project('', payload(page, text));
  source.load(visibleRows(new ReadingWindow(state.page, route).rows()));
  const last = source.totalCount() - 1;
  source.getData(last).presentation();
  let changes = 0, appends = 0;
  source.getData(last).watchAppend?.(() => { appends++; });
  source.registerDataChangeListener({
    onDataChange(i) { if (i !== last) throw Error('Unchanged row invalidated'); changes++; },
    onDataAdd() { throw Error('Unexpected row insertion'); },
    onDataReloaded() { throw Error('Unexpected list reload'); }
  });
  let prior = state;
  for (let tick = 1; tick <= ticks; tick++) {
    text += codeBlock ? 'x++;\nx++;\n' : tick % 2 ? '0123456789' : '01234567\n\n';
    assert.equal(Buffer.byteLength(text), 4206 + tick * 10);
    assert(Buffer.byteLength(text) <= 6000);
    const json = payload(page, text, tick);
    const start = performance.now();
    const next = project('', json, prior);
    const projected = performance.now();
    const rows = visibleRows(new ReadingWindow(next.state.page, next.route).rows());
    source.update(rows);
    source.getData(last).presentation();
    const finish = performance.now();
    times.push(finish - start);
    decode.push(projected - start);
    update.push(finish - projected);
    if (tick % 20 === 0) {
      assert.deepEqual(source.getData(last).presentation(), readingBlocks(text));
    }
    prior = next.state;
  }
  if (!process.argv.includes('--baseline')) {
    assert.equal(changes, 0);
    assert.equal(appends, ticks);
  }
  assert.equal(source.getData(last).text, text);
  return { times, decode, update };
}

function measure(size) {
  const pages = history(size);
  for (const page of pages) page.json = payload(page);
  for (let i = 0; i < warmup; i++) walk(pages, size);
  stream(pages[0], true);
  stream(pages[0], false);
  global.gc();
  const heap = () => process.memoryUsage().heapUsed;
  const before = heap(), walks = [];
  let peak = before;
  const groups = [false, true].map(() => ({ times: [], decode: [], update: [] }));
  for (let i = 0; i < samples; i++) {
    walks.push(walk(pages, size));
    if (i % 10 !== 0) continue;
    for (const which of (i % 20 ? [0, 1] : [1, 0])) {
      const result = stream(pages[0], !!which);
      for (const key of Object.keys(result)) groups[which][key].push(...result[key]);
      peak = Math.max(peak, heap());
    }
  }
  const summary = g => ({ total: stats(g.times), project: stats(g.decode), present: stats(g.update) });
  const report = { size, pages: pages.length, maxRows: Math.max(...walks.map(w => w.held)),
    first: stats(walks.map(w => w.first)), olderAll: pages.length > 1 ? stats(walks.map(w => w.backward)) : null,
    paragraphs: summary(groups[0]), openCode: summary(groups[1]) };
  return { report, before, peak };
}

// Exercise the page's actual block grouping before LazyForEach diffing.
// Keep counters in the fixture, never in the shipped reader.
function longReplies(count) {
  const page = history(40)[0], source = new ReadingSource();
  const body = '一段普通内容，包含 **中文** 和代码。\n\n'.repeat(80);
  assert(Buffer.byteLength(body) <= 6000);
  for (let i = 0; i < count; i++) page.rows[2 * i + 1].text = body;
  const first = project('', payload(page, 'tail starts'));
  const view = Object.assign(new Projection(), { source, disclosures: choices, route: first.route });
  const visible = ({route, state}) => view.projectRows(new ReadingWindow(state.page, route), state, true);
  source.load(visible(first));
  const last = source.totalCount() - 1;
  let prior = first.state, parses = 0, groups = 0, rebuilt = 0, invalid = 0;
  const times = [], total = [], heap = [];
  const parse = ReadingMarkup.prototype.update, split = ReadingRow.prototype.readingParts;
  ReadingMarkup.prototype.update = function(text, completed) {
    if (completed && text === body) parses++;
    return parse.call(this, text, completed);
  };
  ReadingRow.prototype.readingParts = function(preview) {
    const parts = split.call(this, preview);
    if (parts.length > 1) groups += parts.length;
    return parts;
  };
  source.registerDataChangeListener({
    onDataChange(i) { if (i !== last) invalid++; },
    onDataAdd() { invalid++; }, onDataReloaded() { invalid++; }
  });
  const tail = () => source.getData(last);
  tail().presentation();
  try {
    for (let tick = 1; tick <= warmup + samples; tick++) {
      if (tick === warmup + 1) parses = groups = rebuilt = invalid = 0;
      const text = 'tail starts' + ' new words'.repeat(tick);
      const before = tail().renderId;
      const json = payload(page, text, tick);
      const start = performance.now(), next = project('', json, prior);
      const a = performance.now(), rows = visible(next), b = performance.now();
      source.bindOrigins?.(rows, next.state.page.rows);
      source.update(rows, true, true);
      if (tail().renderId !== before) rebuilt++;
      tail().presentation();
      if (tick > warmup) {
        times.push(b - a); total.push(performance.now() - start);
        heap.push(Math.round(process.memoryUsage().heapUsed / 1024));
      }
      assert.equal(tail().text, text);
      assert.equal(source.totalCount(), 40 + 4 * count);
      prior = next.state;
    }
    assert.deepEqual(tail().presentation(), readingBlocks(tail().text));
    assert.equal(invalid, 0);
    if (!process.argv.includes('--baseline')) {
      assert.deepEqual({parses, groups, rebuilt}, {parses:0, groups:0, rebuilt:0});
    }
    return { historyAnswers: count, parses, parsedUnits: parses * body.length, groups, rebuilt,
      projection: stats(times), total: stats(total), maxSampledHeap: Math.max(...heap) };
  } finally {
    ReadingMarkup.prototype.update = parse;
    ReadingRow.prototype.readingParts = split;
  }
}

async function toolSummary() {
  const component = load('pages/ReadingProcess').split('  build() {')[0].split('@Component')[1]
    .replace('struct ReadingProcess', 'class ReadingProcess').replaceAll('@BuilderParam ', '').replace(/@Watch\('[a-zA-Z]+'\) /g, '').replace(/@(State|Prop) /g, '');
  const script = stripTypeScriptTypes(load('services/ArchiveReader') + '\n' + component + '}');
  const panel = runInNewContext(script + '\nnew ReadingProcess()', {setTimeout, clearTimeout});
  const rows = Array.from({length:100}, (_,i)=>new ReadingRow({key:'cmd-'+i, turnId:'t', role:'activity',
    kind:'commandExecution', status:'completed', text:'example'}));
  Object.assign(panel, {visible:true, online:true, session, item:new ReadingRow({key:'g', turnId:'t',
    role:'process', processCount:rows.length, turnStatus:'inProgress'}), read:async()=>rows});
  panel.aboutToAppear();
  await panel.load();
  assert.equal(panel.summary(),'已运行 100 条命令');
  let reads = 0;
  // Count status reads after load, not the initial classification of commands.
  for (const row of rows) Object.defineProperty(row, 'status', {get(){ reads++; return 'completed'; }});
  for (let i = 0; i < ticks; i++) assert.equal(panel.summary(),'已运行 100 条命令');
  panel.aboutToDisappear();
  if (!process.argv.includes('--baseline')) assert.equal(reads,0);
  return {toolSteps:rows.length, summaryRequests:ticks, repeatedStatusReads:reads};
}

// Validate the production hint gate with a deterministic clock. Do not
// include the simulated delay in the CPU samples.
function checkHints() {
  const begin = pageCode.indexOf('  private cancelBodyRecovery(');
  const end = pageCode.indexOf('  private async refreshRecent(', begin);
  assert(begin > 0 && end > begin);
  const tasks = new Map();
  let id = 0, reads = 0;
  const method = stripTypeScriptTypes(load('services/ReadRecovery') + '\nclass Gate {\n' +
    'recentRecovery = new ReadRecovery(); historyRecovery = new ReadRecovery();\n' + pageCode.slice(begin, end) + '}');
  const gate = runInNewContext(method + '\nnew Gate()', {
    setTimeout(fn, delay) { tasks.set(++id, { fn, delay }); return id; },
    clearTimeout(key) { tasks.delete(key); }
  });
  Object.assign(gate, {
    attached: true, liveTimer: -1, liveBusy: false, liveGeneration: 0,
    motion: { stop() {}, paragraphs: {skip() {}} }, cancelChunk() {},
    closeBlock() {}, setComposer() {}, refreshRecent() { reads++; }
  });
  const hints = 100;
  for (let i = 0; i < hints; i++) gate.hint(true);
  assert.equal(tasks.size, 1);
  const first = tasks.get(id);
  tasks.clear();
  first.fn();
  assert.equal(reads, 1);
  gate.hint(true);
  gate.bodyTimer = ++id;
  tasks.set(id, { fn() { throw Error('stale recovery'); }, delay: 600 });
  gate.hint(false);
  assert.equal(gate.bodyTimer, -1);
  assert.equal(tasks.size, 0);
  assert.equal(gate.dirty, false);
  return { hints, scheduledMs: first.delay, reads, queuedAfterDisconnect: tasks.size };
}

if (!global.gc) throw Error('Run with node --expose-gc scripts/bench-harmony-reading.cjs');
console.log(JSON.stringify({ node: process.version, cpu: cpus()[0].model, platform: process.platform,
  arch: process.arch, coalescing: checkHints(), warmup, samples, ticks, time: 'ms, nearest rank', memory: 'KiB, process-wide' }));
for (const count of [0, 1, 8, 19]) {
  global.gc();
  console.log(JSON.stringify(longReplies(count)));
}
for (const size of [10, 100, 500, 1000, 1200]) {
  const { report, before, peak } = measure(size);
  global.gc();
  const kib = bytes => Math.round(bytes / 1024);
  console.log(JSON.stringify({ ...report, heapWithInput: kib(before), maxSampledHeap: kib(peak),
    heapAfterRelease: kib(process.memoryUsage().heapUsed), processMaxRSS: process.resourceUsage().maxRSS }));
}
toolSummary().then(report => console.log(JSON.stringify(report))).catch(error => {
  console.error(error);
  process.exitCode = 1;
});
