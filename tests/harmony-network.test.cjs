'use strict';
const test=require('node:test'),assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm');
const {stripTypeScriptTypes}=require('node:module');
test('Harmony native network policy rejects cellular auto-transfer and fences stale network callbacks',async()=>{
 let address="10.0.0.2";
 let id=0,changed=0,handle=1,caps={networkCap:[1],bearerTypes:[1]},pending=null;
 const monitors=[],context=vm.createContext({setTimeout,clearTimeout,util:{generateRandomUUID:()=>String(++id)},connection:{
  NetCap:{NET_CAPABILITY_NOT_METERED:1},NetBearType:{BEARER_WIFI:1,BEARER_ETHERNET:2},
  createNetConnection(){const listeners=new Map(),monitor={listeners,unregistered:0,on:(name,callback)=>listeners.set(name,callback),
   register:callback=>callback(null),unregister:callback=>{monitor.unregistered++;callback(null);}};monitors.push(monitor);return monitor;},
  getConnectionPropertiesSync:()=>({interfaceName:"wifi",linkAddresses:[{address:{address},prefixLength:24}]}),
  getDefaultNet:async()=>({netId:handle}),getNetCapabilities:async()=>pending?await pending:caps
 }});
 const source=fs.readFileSync('mobile/harmony/entry/src/main/ets/services/NetworkPolicy.ets','utf8').replace(/^import .*;\r?\n/gm,'').replace('export class','class');
 vm.runInContext(stripTypeScriptTypes(source)+';globalThis.NetworkPolicy=NetworkPolicy;',context);
 const network=new context.NetworkPolicy(()=>changed++);await network.start();assert.equal(network.unmetered,true);const wifi=network.epoch;
 const route=network.route;
 caps={networkCap:[2],bearerTypes:[1]};monitors[0].listeners.get('netCapabilitiesChange')();await new Promise(setImmediate);
 assert.equal(network.route,route);assert.equal(network.unmetered,false);assert.notEqual(network.epoch,wifi);
 address='10.0.0.3';monitors[0].listeners.get('netConnectionPropertiesChange')();await new Promise(setImmediate);
 assert.notEqual(network.route,route);
 caps={networkCap:[1],bearerTypes:[3]};monitors[0].listeners.get('netCapabilitiesChange')();await new Promise(setImmediate);
 assert.equal(network.available,true);assert.equal(network.unmetered,false);assert.notEqual(network.epoch,wifi);
 caps={bearerTypes:[1]};monitors[0].listeners.get('netCapabilitiesChange')();await new Promise(setImmediate);
 assert.equal(network.available,true);assert.equal(network.unmetered,false);
 let resolve;pending=new Promise(done=>resolve=done);monitors[0].listeners.get('netCapabilitiesChange')();await new Promise(setImmediate);
 network.stop();const atStop=changed;resolve({networkCap:[1],bearerTypes:[1]});await new Promise(setImmediate);assert.equal(changed,atStop);assert.equal(network.unmetered,false);
 pending=null;handle=0;await network.start();assert.equal(network.available,false);assert.equal(monitors.length,2);assert.equal(monitors[0].unregistered,1);network.stop();
});

test('A failed network sample rechecks the current route and retry can refresh an existing monitor', async () => {
  const listeners = new Map(), changes = [];
  let registrations = 0, sequence = 0, handle = 1, failures = 0;
  const monitor = {
    on: (event, callback) => listeners.set(event, callback),
    register(callback) { registrations++; callback(null); },
    unregister(callback) { callback(null); }
  };
  function capabilities() {
    if (failures > 0) { failures--; throw Error('network service temporarily unavailable'); }
    return { networkCap: [1], bearerTypes: [1] };
  }
  const context = vm.createContext({
    setTimeout, clearTimeout,
    util: { generateRandomUUID: () => String(++sequence) },
    connection: {
      NetCap: { NET_CAPABILITY_NOT_METERED: 1 }, NetBearType: { BEARER_WIFI: 1 },
      createNetConnection: () => monitor,
      getDefaultNet: async () => ({ netId: handle }),
      getNetCapabilities: async () => capabilities(),
      getNetCapabilitiesSync: capabilities,
      getConnectionPropertiesSync: () => ({ interfaceName: 'wifi', linkAddresses: [] })
    }
  });
  const source = fs.readFileSync('mobile/harmony/entry/src/main/ets/services/NetworkPolicy.ets', 'utf8')
    .replace(/^import .*;$/gm, '').replace('export class', 'class');
  const Policy = vm.runInContext(stripTypeScriptTypes(source) + '\nNetworkPolicy', context);
  const network = new Policy(() => changes.push(network.available));
  await network.start();
  const original = network.route;
  failures = 1;
  listeners.get('netCapabilitiesChange')();
  await new Promise(setImmediate);
  assert.deepEqual(changes, [true]);
  assert.equal(network.route, original);
  failures = 2;
  listeners.get('netConnectionPropertiesChange')();
  await new Promise(setImmediate);
  assert.deepEqual(changes, [true, false]);
  assert(!network.available && !network.unmetered);
  handle = 2;
  await network.start();
  assert.deepEqual(changes, [true, false, true]);
  assert.notEqual(network.route, original);
  assert.equal(registrations, 1);
  handle = 0;
  listeners.get('netLost')();
  await new Promise(setImmediate);
  assert(!network.available && !network.unmetered);
  network.stop();
});

test('Harmony network registration handles callback errors and late success after stop', async () => {
  const monitors = [];
  let changed = 0, reads = 0, epoch = 0;
  const context = vm.createContext({
    setTimeout, clearTimeout,
    util: { generateRandomUUID: () => String(++epoch) },
    connection: {
      NetCap: { NET_CAPABILITY_NOT_METERED: 1 },
      NetBearType: { BEARER_WIFI: 1, BEARER_ETHERNET: 2 },
      createNetConnection() {
        const monitor = {
          listeners: new Map(), unregistered: 0, callback: null, registered: false,
          on(name, callback) { this.listeners.set(name, callback); },
          register(callback) {
            assert.equal(typeof callback, 'function');
            this.callback = callback;
          },
          unregister(callback) {
            assert.equal(typeof callback, 'function');
            this.unregistered++;
            if (!this.registered) { throw Error('not registered yet'); }
            this.registered = false;
            callback(null);
          }
        };
        monitors.push(monitor);
        return monitor;
      },
      getDefaultNet: async () => { reads++; return { netId: 1 }; },
      getNetCapabilities: async () => ({ networkCap: [1], bearerTypes: [1] })
    }
  });
  const source = fs.readFileSync('mobile/harmony/entry/src/main/ets/services/NetworkPolicy.ets', 'utf8')
    .replace(/^import .*;\r?\n/gm, '').replace('export class', 'class');
  vm.runInContext(stripTypeScriptTypes(source) + ';globalThis.NetworkPolicy=NetworkPolicy;', context);
  const network = new context.NetworkPolicy(() => changed++);
  const failed = network.start();
  monitors[0].callback(Error('register failed'));
  await failed;
  assert.equal(network.available, false);
  assert.equal(network.unmetered, false);
  assert.equal(reads, 0);

  const pending = network.start();
  network.stop();
  const active = network.start();
  monitors[2].registered = true;
  monitors[2].callback(null);
  await active;
  assert.equal(network.unmetered, true);

  const currentChanges = changed;
  monitors[1].registered = true;
  monitors[1].callback(null);
  await pending;
  assert.equal(monitors[1].unregistered, 2);
  assert.equal(monitors[1].registered, false);
  assert.equal(network.unmetered, true);
  monitors[0].listeners.get('netAvailable')();
  monitors[1].listeners.get('netAvailable')();
  await new Promise(setImmediate);
  assert.equal(changed, currentChanges);
  assert.equal(reads, 1);
  network.stop();
  assert.equal(network.available, false);
  assert.equal(network.unmetered, false);
});

function firstSample() {
  const monitors = [], reads = [], changes = [], timers = new Map();
  let id = 0;
  const source = fs.readFileSync('mobile/harmony/entry/src/main/ets/services/NetworkPolicy.ets', 'utf8')
    .replace(/^import .*;$/gm, '').replace('export class', 'class');
  const Policy = vm.runInNewContext(stripTypeScriptTypes(source + '\nNetworkPolicy'), {
    setTimeout(fn, delay) { timers.set(++id, {fn,delay}); return id; },
    clearTimeout(timer) { timers.delete(timer); },
    util:{generateRandomUUID:()=>String(++id)},
    connection:{
      NetCap:{NET_CAPABILITY_NOT_METERED:1}, NetBearType:{BEARER_WIFI:1},
      createNetConnection() {
        const monitor = {
          listeners: new Map(), stops:0,
          on(event, callback) { this.listeners.set(event,callback); },
          register(callback) { this.ready = callback; },
          unregister(callback) { this.stops++; callback(null); },
          signal() { this.listeners.get('netAvailable')(); }
        };
        monitors.push(monitor);
        return monitor;
      },
      getDefaultNet() {
        const sample = Promise.withResolvers();
        reads.push(id=>sample.resolve({netId:id}));
        return sample.promise;
      },
      getNetCapabilities: async () => ({networkCap:[1], bearerTypes:[1]}),
      getConnectionPropertiesSync: () => ({interfaceName:'wireless', linkAddresses:[]})
    }
  });
  const network = new Policy(()=>changes.push(network.available));
  return {network,monitors,reads,changes,timers};
}

const flush = () => new Promise(setImmediate);

test('concurrent starters share the committed sample, even while the original OS read is stuck',async()=>{
  const {network,monitors,reads,changes,timers} = firstSample();
  const opening = network.start(), joined = network.start(), finished = [];
  opening.then(id=>finished.push(id)); joined.then(id=>finished.push(id));
  assert.equal(monitors.length,1);
  const monitor = monitors[0];
  monitor.ready(null); monitor.ready(null);
  assert.equal(reads.length,1);
  assert.equal(network.start(),opening);
  monitor.signal();
  reads[1](1);
  await flush();
  const original = network.route, ticket = network.routeRevision;
  assert(ticket > 0);
  assert.deepEqual(finished,[ticket,ticket]);
  assert.equal(timers.size,0);
  reads[0](2); await flush();
  assert.equal(network.route,original);
  assert.deepEqual(changes,[true]);
  monitor.signal(); reads[2](1); await flush();
  assert.equal(network.routeRevision,ticket);
  monitor.signal(); reads[3](2); await flush();
  monitor.signal(); reads[4](1); await flush();
  assert.equal(network.route,original);
  assert.notEqual(network.routeRevision,ticket);
  network.stop();
});

test('stopping or expiring a registration or read releases every waiter and retires late events',async()=>{
  for(const phase of ['register','sample']) for(const reason of ['stop','timeout']){
    const {network,monitors,reads,timers} = firstSample();
    const finished = [];
    network.start().then(result=>finished.push(result));
    network.start().then(result=>finished.push(result));
    const old = monitors[0], timer = [...timers.values()][0];
    if (phase==='sample') old.ready(null);
    if (reason==='stop') network.stop();
    else {
      assert(timer.delay > 0 && timer.delay <= 5000);
      timer.fn();
    }
    await flush();
    assert.deepEqual(finished,[0,0]);
    assert.equal(timers.size,0);
    assert.equal(network.available,false);
    const opening = network.start(), retained = phase==='sample' && reason==='timeout';
    assert.equal(monitors.length,retained?1:2);
    if(!retained) monitors[1].ready(null);
    timer.fn();
    if (phase==='register') {
      old.ready(null);
      assert.equal(old.stops,2);
    } else reads[0](3);
    if(!retained) old.signal();
    await flush();
    assert.equal(network.available,false);
    assert.equal(timers.size,1);
    assert.equal(reads.length,phase==='sample'?2:1);
    reads.at(-1)(1);
    assert.equal((await opening)>0,!retained);
    assert(network.available);
    assert.equal(timers.size,0);
    network.stop();
  }
});

test('a real offline first sample or registration failure cannot fast-track a manual retry',async()=>{
  const {network,monitors,reads,timers} = firstSample();
  const failed = network.start(), duplicate = network.start();
  monitors[0].ready(Error('unavailable'));
  assert.deepEqual(await Promise.all([failed,duplicate]),[0,0]);
  const first = network.start();
  monitors[1].ready(null);
  reads[0](0);
  assert.equal(await first,0);
  assert.equal(network.available,false);
  const unchanged = network.start();
  reads[1](0);
  assert.equal(await unchanged,0);
  const retry = network.start();
  reads[2](1);
  assert.equal(await retry,0);
  assert.equal(network.available,true);
  assert.equal(timers.size,0);
  network.stop();
});

test('an unopposed late sample still signals a normal route after the startup deadline',async()=>{
  const {network,monitors,reads,timers,changes} = firstSample();
  const first = network.start();
  monitors[0].ready(null);
  [...timers.values()][0].fn();
  assert.equal(await first,0);
  assert.deepEqual(changes,[]);
  reads[0](1);
  await flush();
  assert.deepEqual(changes,[true]);
  assert.equal(await network.start(),0);
  assert.equal(monitors.length,1);
  network.stop();
});
