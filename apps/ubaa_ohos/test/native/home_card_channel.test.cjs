const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const test = require('node:test');
const assert = require('node:assert/strict');
const ts = require(process.env.UBAA_TYPESCRIPT);
const root = path.resolve(__dirname, '../../ohos/entry/src/main/ets/homecard');

function load(name, dependencies = {}) {
  const module = { exports: {} };
  const source = ts.transpileModule(fs.readFileSync(path.join(root, name), 'utf8'), {
    compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2021 },
  }).outputText;
  vm.runInNewContext(source, {
    module, exports: module.exports, Map, Array, JSON, Date, Promise, Error,
    require(id) {
      if (!(id in dependencies)) throw new Error(`Unexpected dependency: ${id}`);
      return dependencies[id];
    },
  });
  return module.exports;
}

const link = 'ubaa://widget/open?owner=synthetic&target=home';

function inbox() {
  return load('HomeCardLaunch.ets');
}

test('router JSON params survive a cold launch and are consumed once', () => {
  const api = inbox();
  api.captureLaunch({ parameters: { params: JSON.stringify({ link }) } });
  api.attachLaunch(() => assert.fail('Cold launch must wait for take'));
  assert.equal(api.takeLaunch(), link);
  assert.equal(api.takeLaunch(), null);
});

test('无关或格式错误的 Want 保留待处理链接', () => {
  for (const want of [
    {}, { parameters: {} }, { parameters: { params: '{}' } },
    { parameters: { params: '{' } }, { parameters: { params: 'null' } },
    { parameters: { params: '[]' } },
    { parameters: { params: JSON.stringify({ link: 42 }) } },
    { parameters: { params: JSON.stringify({ link: 'https://invalid.example' }) } },
    { parameters: { params: 'x'.repeat(8193) } },
  ]) {
    const api = inbox();
    api.captureLaunch({ parameters: { link } });
    api.captureLaunch(want);
    assert.equal(api.takeLaunch(), link);
  }
});

test('malformed params cannot fall back to a stale top-level link', () => {
  const api = inbox();
  api.captureLaunch({ parameters: { params: '{', link } });
  assert.equal(api.takeLaunch(), null);
});

test('hot launches use JSON params and detach drops old pending data', () => {
  const api = inbox();
  const events = [];
  api.attachLaunch(value => events.push(value));
  api.takeLaunch();
  api.captureLaunch({ parameters: { params: JSON.stringify({ link }) } });
  assert.deepEqual(events, [link]);
  api.detachLaunch();
  api.captureLaunch({ parameters: { link } });
  api.detachLaunch();
  api.attachLaunch(() => {});
  assert.equal(api.takeLaunch(), null);
});

function pluginHarness() {
  const channels = new Map();
  const calls = [];
  class MethodChannel {
    constructor(messenger, name) { this.name = name; channels.set(name, this); }
    setMethodCallHandler(handler) { this.handler = handler; }
    invokeMethod(method, value) { calls.push([method, value]); }
  }
  const launch = inbox();
  const store = {
    async begin(context, owner) { calls.push(['begin', owner]); return 'scope'; },
    async publish(context, scope, raw) { calls.push(['publish', scope, raw]); return true; },
    formIds() { return []; },
  };
  const Plugin = load('HomeCardPlugin.ets', {
    '@ohos/flutter_ohos': { MethodChannel },
    '@kit.FormKit': { formProvider: {} },
    './HomeCardLaunch': launch,
    './HomeCardStore': store,
  }).default;
  const plugin = new Plugin({});
  const binding = { getBinaryMessenger() { return {}; } };
  plugin.onAttachedToEngine(binding);
  async function invoke(channel, method, args = {}) {
    return new Promise(resolve => channels.get(channel).handler.onMethodCall({
      method, args: new Map(Object.entries(args)), argument(key) { return args[key]; },
    }, {
      success(value) { resolve({ success: value }); },
      error(code) { resolve({ error: code }); },
      notImplemented() { resolve({ notImplemented: true }); },
    }));
  }
  return { plugin, binding, launch, store, calls, invoke, createPlugin() {
    const next = new Plugin({});
    next.onAttachedToEngine(binding);
    return next;
  } };
}

const schedule = 'cn.edu.buaa.ubaa/schedule-widgets';
const launchChannel = 'cn.edu.buaa.ubaa/app-launch';

test('schedule and launch handlers reject cross-channel methods without effects', async () => {
  const h = pluginHarness();
  h.launch.captureLaunch({ parameters: { link } });
  assert.deepEqual(await h.invoke(schedule, 'take'), { notImplemented: true });
  assert.deepEqual(await h.invoke(launchChannel, 'begin', { owner: 'synthetic' }), { notImplemented: true });
  assert.deepEqual(await h.invoke(launchChannel, 'publish', { scope: 'scope', snapshot: {} }), { notImplemented: true });
  assert.deepEqual(h.calls, []);
  assert.deepEqual(await h.invoke(launchChannel, 'take'), { success: link });
  const deepLink = 'ubaa://open?target=mail';
  h.launch.captureLaunch({ parameters: { deepLink } });
  assert.deepEqual(h.calls, [['launch', deepLink]]);
  assert.deepEqual(await h.invoke(launchChannel, 'take'), { success: null });
});

test('begin and publish preserve their native arguments and report storage errors', async () => {
  const h = pluginHarness();
  assert.deepEqual(await h.invoke(schedule, 'begin', { owner: 'synthetic' }), { success: 'scope' });
  assert.deepEqual(await h.invoke(schedule, 'publish', { scope: 'scope', snapshot: new Map([['version', 2]]) }), { success: null });
  assert.deepEqual(h.calls, [['begin', 'synthetic'], ['publish', 'scope', '{"version":2}']]);
  h.store.begin = async () => { throw new Error('Sensitive detail must not escape'); };
  assert.deepEqual(await h.invoke(schedule, 'begin', { owner: null }), { error: 'widget_storage_failure' });
});

test('detached queued calls cannot mutate storage and a new engine can recover', async () => {
  const h = pluginHarness();
  let entered;
  const started = new Promise(resolve => { entered = resolve; });
  let release;
  const gate = new Promise(resolve => { release = resolve; });
  let count = 0;
  h.store.begin = async () => {
    count++;
    entered();
    await gate;
    return 'scope';
  };
  const first = h.invoke(schedule, 'begin', { owner: 'synthetic' });
  await started;
  const queued = h.invoke(schedule, 'begin', { owner: 'other' });
  h.plugin.onDetachedFromEngine(h.binding);
  h.plugin.onAttachedToEngine(h.binding);
  release();
  assert.deepEqual(await first, { error: 'widget_storage_failure' });
  assert.deepEqual(await queued, { error: 'widget_storage_failure' });
  assert.equal(count, 1);
  assert.deepEqual(await h.invoke(schedule, 'begin', { owner: 'synthetic' }), { success: 'scope' });
  assert.equal(count, 2);
});

test('invalid begin owner is not interpreted as logout', async () => {
  const h = pluginHarness();
  assert.deepEqual(await h.invoke(schedule, 'begin', { owner: 42 }), { error: 'widget_storage_failure' });
  assert.deepEqual(h.calls, []);
});

test('plugin instances share a serial queue rather than racing begin calls', async () => {
  const h = pluginHarness();
  let release;
  const gate = new Promise(resolve => { release = resolve; });
  let entered;
  const started = new Promise(resolve => { entered = resolve; });
  const owners = [];
  h.store.begin = async (context, owner) => {
    owners.push(owner);
    if (owner === 'first') {
      entered();
      await gate;
    }
    return 'scope';
  };
  const first = h.invoke(schedule, 'begin', { owner: 'first' });
  await started;
  h.createPlugin();
  const second = h.invoke(schedule, 'begin', { owner: 'second' });
  await Promise.resolve();
  assert.deepEqual(owners, ['first']);
  release();
  assert.deepEqual(await first, { success: 'scope' });
  assert.deepEqual(await second, { success: 'scope' });
  assert.deepEqual(owners, ['first', 'second']);
});

test('a stale publish fails without success and the queue remains usable', async () => {
  const h = pluginHarness();
  h.store.publish = async () => false;
  assert.deepEqual(await h.invoke(schedule, 'publish', { scope: 'old', snapshot: {} }), { error: 'widget_storage_failure' });
  assert.deepEqual(await h.invoke(schedule, 'begin', { owner: 'synthetic' }), { success: 'scope' });
});
