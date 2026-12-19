'use strict';
// Measure production CSS and JS through the repository's loopback-only fixture.
const assert = require('node:assert/strict');
const {spawn} = require('node:child_process');
const {once} = require('node:events');
const {createInterface} = require('node:readline');
const {chromium} = require('playwright');

async function measure(browser, origin, width, iteration, variant) {
  const page = await browser.newPage({viewport: {width, height: 900}});
  try {
    await page.goto(origin + '/?case=success', {waitUntil: 'domcontentloaded'});
    await page.waitForFunction(() => window.__startupTest?.readyAt > 0, undefined, {timeout: 10000});
    const sample = await page.evaluate(() => {
      const assets = performance.getEntriesByType('resource').filter(entry => {
        const path = new URL(entry.name).pathname;
        return entry.responseEnd > 0 && /\.(css|js)$/.test(path) && !path.startsWith('/__');
      });
      return {
        readyMs: window.__startupTest.readyAt,
        requests: assets.length,
        decoded: assets.reduce((n, entry) => n + entry.decodedBodySize, 0),
        encoded: assets.reduce((n, entry) => n + entry.encodedBodySize, 0),
        heap: performance.memory.usedJSHeapSize,
        duplicates: assets.length - new Set(assets.map(entry => new URL(entry.name).pathname)).size,
        errors: window.__startupTest.errors.length + window.__startupTest.rejections.length,
      };
    });
    assert(sample.requests && sample.decoded);
    assert.equal(sample.duplicates, 0);
    assert.equal(sample.errors, 0);
    console.log(JSON.stringify({variant, width, iteration, ...sample}));
  } finally {
    await page.close();
  }
}

async function main() {
  const sources = process.argv[2] ? [process.argv[2], '.'] : ['.'];
  const fixtures = [];
  let browser;
  try {
    for (const cwd of sources) {
      const child = spawn(process.env.PYTHON || 'python3', ['-B', 'tests/browser/bootstrap-fixture.py'],
        {cwd, stdio: ['ignore', 'pipe', 'inherit']});
      const closed = once(child, 'close');
      const lines = createInterface({input: child.stdout});
      const fixture = {child, closed, lines};
      fixtures.push(fixture);
      const {value: origin} = await lines[Symbol.asyncIterator]().next();
      assert.match(origin, /^http:\/\/127\.0\.0\.1:\d+$/);
      fixture.origin = origin;
    }
    browser = await chromium.launch({executablePath: process.env.CHROMIUM_EXECUTABLE_PATH,
      args: ['--enable-precise-memory-info']});
    for (const width of [390, 1280]) {
      for (let i = 0; i < 20; i++) {
        for (const variant of fixtures.length === 1 ? [0] : [i % 2, 1 - i % 2]) {
          await measure(browser, fixtures[variant].origin, width, i, variant);
        }
      }
    }
  } finally {
    for (const {child, lines} of fixtures) {
      lines.close();
      if (child.exitCode === null && child.signalCode === null) child.kill();
    }
    await Promise.allSettled(fixtures.map(fixture => fixture.closed));
    await browser?.close();
  }
}
main().catch(error => { console.error(error); process.exitCode = 1; });
