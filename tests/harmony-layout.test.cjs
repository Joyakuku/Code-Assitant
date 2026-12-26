'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const page = name => readFileSync('mobile/harmony/entry/src/main/ets/pages/' + name + '.ets', 'utf8');
const index = page('Index').replaceAll('\r\n', '\n');
const offline = page('AssistantWelcome');

test('Harmony text actions grow with labels and keep a minimum touch target', () => {
  const button = page('ActionButton');
  assert.match(button, /Text\(this.label\)[\s\S]*?wordBreak\(WordBreak.BREAK_ALL\)/);
  assert.match(page('TypeScale'), /readonly touch: number = 48/);
  assert.match(button, /minHeight: PageMetrics\.touch, minWidth: PageMetrics\.touch, maxWidth: '100%'/);
  assert.doesNotMatch(button, /\.(height|maxLines|minFontSize|textOverflow)\(/);
  for (const source of [index, page('DeliveryPanel').split('  build()')[1]]) {
    assert.doesNotMatch(source, /\bButton\((?!'×'\))|\.maxLines\(1\)/);
    assert.match(source, /FlexWrap.Wrap/);
  }
});

test('Harmony panels scroll in short windows and use only the native workspace', () => {
  for (const flag of ['choosingComputer && !this.diagnostics && !this.privatePage && !this.renaming', 'diagnostics', 'recordsOpen && !this.reading',
    'privateMessage', 'renaming']) {
    assert.ok(index.includes('if (this.' + flag + ') {\n        Scroll() {'), flag);
  }
  assert.doesNotMatch(index, /settingsOpen|updateOpen|releaseNotice|返回电脑列表|Text\(this.activeOrigin\)/);
  assert.doesNotMatch(index, /\bWeb\(|WebviewController|OfflinePage|loadUrl|runJavaScript/);
  assert.match(index, /WorkspacePage\(\{/);
  assert.match(index, /NativeReadingPage\(\{/);
  assert.match(offline, /Scroll\(\)/);
  assert.match(index, /private addAddress\(\) \{\s*Scroll\(\)/);
  assert.match(index, /bindSheet\(this.privatePage && !this.privateMessage, this.addAddress\(\)/);
  assert.match(offline, /private tools\(\) \{\s*Scroll\(\)/);
});

test('Harmony file approval displays all literal paths in order and retains structured changes untouched', () => {
  const { stripTypeScriptTypes } = require('node:module');
  const vm = require('node:vm');
  const source = page('../services/Approval').replace(/^import .*;$/gm, '').replaceAll('export ', '');
  const Approval = vm.runInNewContext(stripTypeScriptTypes(source) + '\nApproval');
  const from = changes => new Approval({
    method: 'item/fileChange/requestApproval', id: 'sample', supported: true, params: {changes}
  }, {id: 'sample', version:'a'.repeat(24), decisions:['decline']});
  const files = ['src/目录/example.txt', 'same', 'same'];
  const card = from(files);
  assert.deepEqual(Array.from(card.details[0].paths),files);
  assert.equal(card.details[0].text,JSON.stringify(files,null,2));
  assert.throws(() => card.reply('accept'));
  for (const changes of [[{path:'a',diff:'+x'}],['a',{path:'b'}],['x\ny'],['x\u202ey'],[' trailing '],Array(101).fill('file')]) {
    const detail = from(changes).details[0];
    assert.equal(detail.paths.length,0);
    assert.equal(detail.text,JSON.stringify(changes,null,2));
  }
  assert.match(page('ApprovalPanel'),/accessibilitySelected\(this.choices.includes/);
  assert.match(page('ApprovalPanel'),/Text\(detail.text\)/);
});

test('Light and dark themes cover all native surfaces and keep text legible', () => {
  const colors = mode => Object.fromEntries(JSON.parse(readFileSync(
    'mobile/harmony/entry/src/main/resources/' + mode + '/element/color.json', 'utf8'
  )).color.map(({name, value}) => [name, value]));
  const light = colors('base'), dark = colors('dark');
  assert.deepEqual(Object.keys(dark).sort(), Object.keys(light).sort());
  function luminance(hex) {
    assert.match(hex, /^#[a-f0-9]{6}$/i);
    const [r, g, b] = hex.slice(1).match(/../g).map(x => parseInt(x, 16) / 255)
      .map(v => v <= .04045 ? v / 12.92 : ((v + .055) / 1.055) ** 2.4);
    return .2126 * r + .7152 * g + .0722 * b + .05;
  }
  for (const palette of [light, dark]) {
    function legible(fg, bg) {
      const a = luminance(palette[fg]), b = luminance(palette[bg]);
      assert.ok(Math.max(a, b) / Math.min(a, b) >= 4.5, fg + ' on ' + bg);
    }
    legible('on_accent', 'accent');
    for (const bg of ['paper', 'panel', 'selection', 'navigation', 'user_message', 'composer', 'search_match']) {
      for (const fg of ['ink', 'subtle', 'accent', 'danger']) legible(fg, bg);
    }
  }
});
