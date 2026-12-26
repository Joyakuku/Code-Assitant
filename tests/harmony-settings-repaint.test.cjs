'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const { stripTypeScriptTypes } = require('node:module');
const test = require('node:test');
const vm = require('node:vm');

const read = path => fs.readFileSync('mobile/harmony/entry/src/main/ets/' + path + '.ets', 'utf8');
const workspace = read('pages/WorkspacePage');
const delivery = read('pages/DeliveryPanel');
const applications = read('pages/ApplicationPanel');

// The controller and actual row property expressions run with synthetic
// inputs. Device redraws and accessibility focus still require ArkUI.
function controller(name) {
  const source = read('pages/' + name).split('  @Builder')[0]
    .replace(/^import .*;$/gm, '').replace('@Component', '')
    .replace('export struct ' + name, 'class ' + name).replace(/@(State|Prop|Link) /g, '') + '}';
  const list = read('services/ApplicationList').replace(/^import .*;$/gm, '').replaceAll('export ', '');
  const panel = vm.runInNewContext(stripTypeScriptTypes(list + source) + '\nnew ' + name + '()');
  panel.saving = false;
  return panel;
}

function inputs(needle) {
  const row = Array.from(workspace.matchAll(/PreferenceRow\((\{[^{}]+\})\)/g), match => match[1])
    .find(source => source.includes(needle));
  assert(row, needle);
  return vm.runInNewContext('(function () { return (' + row + '); })');
}

test('A13 local alerts and appearance rows update their visible, spoken and enabled properties together', () => {
  const row = workspace.slice(workspace.indexOf('struct PreferenceRow'));
  for (const key of ['label', 'detail', 'available']) assert(row.includes('@Prop ' + key + ':'));
  assert.match(row, /Text\(this\.label\)/);
  assert.match(row, /Text\(this\.detail\)/);
  assert.match(row, /\.enabled\(this\.available\)/);
  assert.match(row, /\.accessibilityText\(this\.label .*this\.detail/);
  assert.doesNotMatch(workspace, /this\.preference\(/);
  const alerts = inputs('toggleAlerts');
  const page = { permission: () => true, values: {} };
  assert.equal(alerts.call(page).label, '开启任务提醒');
  page.savingAlerts = true;
  assert.equal(alerts.call(page).label, '正在保存');
  assert.equal(alerts.call(page).available, false);
  page.permission = () => false;
  page.savingAlerts = false;
  assert.equal(alerts.call(page).detail, '系统通知权限已关闭');
  assert.equal(alerts.call(page).available, true);
  page.alertsEnabled = true;
  page.savingDelivery = true;
  assert.equal(alerts.call(page).label, '关闭任务提醒');
  assert.equal(alerts.call(page).available, false);
  const option = read('pages/DisplayPreference');
  assert.doesNotMatch(workspace, /listDensity|listHeaderGap|layoutSuffix|对话与输入|代码字号|正文行距|显示文件缩略图/);
  const panel = workspace.slice(workspace.indexOf('private groupContents()'));
  const appearance = panel.slice(panel.indexOf('this.pageIndex() === 1)'), panel.indexOf('this.pageIndex() === 2)'));
  assert.deepEqual(Array.from(appearance.matchAll(/this\.modify\('([^']+)', v\)/g), m => m[1]),
    ['theme','fontSize','wrapBlocks','expandActivities']);
  assert.match(appearance, /choices: \['system', 'light', 'dark'\], labels: \['跟随系统', '浅色', '深色'\]/);
  assert.match(appearance, /choices: \['15', '17', '20'\], labels: \['小', '标准', '大'\]/);
  assert.match(appearance, /切换分支时，保留当前的滚动位置。'\).fontSize\(Number\(this.values\['fontSize'\]/);
  assert.match(option, /enabled\(this.available\)/);
  assert.match(option, /accessibilityText\(this.labels\[index\] .*this.value === value .*已选/);
  assert.match(option, /accessibilitySelected\(this.value === value\)/);
  assert.match(option, /select\(this.value === 'on'\)/);
});

test('A13 gateway pause and resume update a retained channel and recover from a failed read', async () => {
  assert.match(delivery, /Text\(this\.channelState\(item\)\)/);
  assert.match(delivery, /\.accessibilityText\(.*this\.channelState\(item\)/);
  assert.doesNotMatch(delivery, /this\.note\(this\./);
  const panel = controller('DeliveryPanel');
  const channel = { id: 'bark', configured: true, enabled: true };
  const snapshot = enabled => ({ channels: [channel], flags: { thirdPartyEnabled: enabled },
    state: key => key === 'thirdPartyEnabled' && enabled });
  let next = Promise.withResolvers();
  panel.reader = { delivery: () => next.promise };
  const pending = panel.refresh();
  assert.equal(panel.message, '正在读取通知设置');
  next.reject(new Error(''));
  await pending;
  assert.match(panel.message, /刷新重试/);
  assert.equal(panel.busy, false);
  next = Promise.withResolvers();
  const retry = panel.refresh();
  next.resolve(snapshot(true));
  await retry;
  assert.equal(panel.message, '');
  panel.expanded = channel.id;
  for (const enabled of [false, true]) {
    next = Promise.withResolvers();
    const save = panel.refresh('thirdPartyEnabled', enabled);
    assert.equal(panel.saving, true);
    assert.equal(panel.changed, 'thirdPartyEnabled');
    next.resolve(snapshot(enabled));
    await save;
    assert.equal(panel.expanded, channel.id);
    assert.equal(panel.channelState(channel), enabled ? '已开启' : '已开启，网关已暂停投递');
    assert.equal(panel.saving, false);
  }
});

test('A03 A13 application connections, icon preferences and failed refreshes replace all stale text', async () => {
  assert.match(applications, /Text\(group\.summary\(\)\)/);
  assert.match(applications, /JSON\.stringify\(\[group\.id, group\.name, group\.visible, group\.entries\]\)/);
  for (const source of [delivery, applications]) assert.match(source, /Text\(this\.message\)/);
  const panel = controller('ApplicationPanel');
  const app = { id: 'codex', name: 'Codex', enabled: true, connected: true };
  const icons = Promise.withResolvers();
  panel.preferences = { hiddenApplications: () => icons.promise };
  panel.reader = { applications: async () => [app] };
  const first = panel.refresh();
  assert.equal(panel.message, '正在核对应用');
  await new Promise(setImmediate);
  assert.equal(panel.message, '正在读取侧栏偏好');
  assert.equal(panel.groups[0].summary(), '已连接');
  icons.resolve([]);
  await first;
  assert.equal(panel.message, '');
  panel.reader.applications = async () => null;
  await panel.refresh();
  assert.equal(panel.groups.length, 0);
  assert.match(panel.message, /暂时无法核对/);
  panel.reader.applications = async () => [{ ...app, connected: false, connectionState: 'timeout' }];
  await panel.refresh();
  assert.equal(panel.groups[0].summary(), '连接超时');
  assert.equal(panel.message, '');
});

test('A13 missing online readers provide a way back to settings without a dead retry action', () => {
  for (const name of ['ApplicationPanel', 'DeliveryPanel']) {
    const panel = controller(name);
    panel.aboutToAppear();
    assert.match(panel.message, /请重新连接/);
    assert.equal(panel.reader, null);
    assert.doesNotMatch(panel.message, /工作台|重试|刷新/);
    assert.equal(panel.busy, false);
    assert.equal(panel.saving, false);
  }
});

test('A14 diagnostics expose one active sheet and Back restores the exact source without a second action', () => {
  const source = read('pages/Index');
  const build = source.slice(source.indexOf('  build() {'));
  const guards = ['AssistantWelcome({', "this.pageHeader('切换电脑'", "this.pageHeader('本次运行耗时'"].map(node => {
    const before = build.slice(0, build.indexOf(node));
    return vm.runInNewContext('(function () { return ' + before.slice(before.lastIndexOf('      if (') + 9).split(' {')[0] + '; })');
  });
  const method = (name, end) => source.slice(source.indexOf(name), source.indexOf(end, source.indexOf(name)));
  const close = method('  private closeDiagnostics()', '\n  }') + '\n  }';
  const back = method('  onBackPress(): boolean {', '    if (this.privatePage)') + '    return false;\n  }';
  const page = vm.runInNewContext(stripTypeScriptTypes('class Page {' + close + back + '} new Page()'));
  for (const [connected, choosingComputer] of [[false, false], [false, true], [true, true]]) {
    const cancellations = [];
    Object.assign(page, { connected, choosingComputer, diagnostics: 'sample', recoverySaving: true,
      windowTicket: 7, runtime: { cancelPendingFocus: (ticket, dismiss) => cancellations.push([ticket, dismiss]) } });
    const shown = () => guards.map(guard => Boolean(guard.call(page)));
    assert.deepEqual(shown(), [false, false, true]);
    assert(page.onBackPress());
    assert.deepEqual(shown(), [false, false, true]);
    page.recoverySaving = false;
    assert(page.onBackPress());
    assert.deepEqual(cancellations, [[7, true], [7, true]]);
    assert.deepEqual(shown(), [!choosingComputer, choosingComputer, false]);
    assert.equal(page.choosingComputer, choosingComputer);
    assert.equal(page.connected, connected);
  }
});

test('General shows all three native modes separately from the last restricted result and notification choice',()=>{
  const panel=workspace.slice(workspace.indexOf('private groupContents()'));
  const general=panel.slice(panel.indexOf('this.pageIndex() === 0)'),panel.indexOf('this.pageIndex() === 1)'));
  assert.match(general,/choices: \['off', 'smart', 'always'\], labels: \['关闭', '智能保持', '持久在线'\]/);
  assert.deepEqual(Array.from(general.matchAll(/this\.modify\('([^']+)', v\)/g),m=>m[1]),['connect','preview','startup','background']);
  assert.match(general,/上次退到后台：' \+ this\.backgroundResult/);
  assert.match(workspace,/@Prop backgroundResult: string/);
  assert.match(general,/当前系统限制后台联网/);
  const alerts=inputs('toggleAlerts');
  assert.match(alerts.call({permission:()=>true}).detail,/独立于后台保持/);
});

test('P2 92/93 pickers use the fresh value, ignore stale sheets and consume one explicit choice', () => {
  const source=read('pages/DisplayPreference').split('  @Builder')[0].replace(/^import .*;$/gm,'')
    .replace('@Component','').replace('export struct DisplayOption','class DisplayOption').replace(/@(State|Prop) /g,'')+'}';
  const option=vm.runInNewContext(stripTypeScriptTypes(source)+'\nnew DisplayOption()'),events=[];
  Object.assign(option,{value:'18',expected:'18',opened:true,choices:['15','17','20'],labels:['小','标准','大'],changed:v=>events.push(v)});
  assert.equal(option.detail(),'18 fp');
  option.choose('20');option.choose('17');
  assert.deepEqual(events,['20']);assert.equal(option.value,'18');
  option.opened=true;option.value='15';option.choose('17');assert.deepEqual(events,['20']);
  assert.equal(option.detail(),'小');
  option.opened=true;option.expected='15';option.choose('24');assert.deepEqual(events,['20']);
  option.opened=true;option.available=false;option.choose('20');assert.deepEqual(events,['20']);
  option.value='';assert.equal(option.detail(),'待核对');
});
