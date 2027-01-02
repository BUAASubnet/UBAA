const assert = require('node:assert/strict');
const crypto = require('node:crypto');
const test = require('node:test');
const {setImmediate: drain} = require('node:timers/promises');
const {harness} = require('./notification_harness.cjs');

const pointer = '/app/UBAA/background-poll-active.json';
const grant = id => `/config/accounts/${id}/notification-grant.enc`;
const digest = bytes => crypto.createHash('sha256').update(bytes).digest('hex');
const args = (id, extra = {}) => new Map(Object.entries({
  accountId: id, configDir: '/config', grantJson: '{"synthetic":true}', enabled: true,
  intervalMinutes: 30, ...extra,
}));
const deliveries = ['one', 'two'].map(id => ({
  id, channel: 'mail', title: '标题', body: '内容', deepLink: 'ubaa://open?target=mail',
}));

function fixture() {
  const context = {
    applicationInfo: {name: 'cn.edu.ubaa'}, filesDir: '/extension',
    getApplicationContext: () => ({filesDir: '/app'}),
  };
  const started = [], stopped = [], finished = [], stopCalls = [], registered = new Set(), revoked = [], published = [], acks = [], polls = [];
  const workScheduler = {
    NetworkType: {NETWORK_TYPE_ANY: 0},
    startWork(work) { registered.add(work.workId); started.push(work); },
    stopWork(work, clear) {
      stopCalls.push([work.workId, clear]);
      if (!registered.has(work.workId)) {
        throw Object.assign(new Error('work missing'), {code: 9700004});
      }
      if (clear === true) {
        registered.delete(work.workId);
        stopped.push(work.workId);
      } else {
        assert.equal(clear, false);
        finished.push(work.workId);
      }
    },
  };
  const bg = {
    async revokeAccount(dir, account) { revoked.push([dir, account]); return true; },
    async runPoll(...values) {
      polls.push({values, data: Buffer.from(values[1]).toString(), locks: h.held.size});
      return JSON.stringify({status: 'ok', deliveries});
    },
    async ackDeliveries(dir, bytes, sha, ids) {
      acks.push([dir, Buffer.from(bytes).toString(), sha, JSON.parse(ids)]);
      return true;
    },
  };
  const wantAgent = {OperationType: {}, WantAgentFlags: {}, getWantAgent: async info => info};
  const manager = {
    ContentType: {}, SlotType: {}, isNotificationEnabled: async () => true,
    publish: async request => published.push(request),
    cancelAll: async () => { published.length = 0; },
  };
  const h = harness({
    '@kit.AbilityKit': {wantAgent},
    '@kit.BackgroundTasksKit': {workScheduler, WorkSchedulerExtensionAbility: class {}},
    '@kit.NotificationKit': {notificationManager: manager},
    '@ohos/flutter_ohos': {MethodChannel: class { setMethodCallHandler() {} }},
    'libubaa_bg_napi.so': {default: bg},
  });
  const Plugin = h.load('NotificationsPlugin').default;
  function attach() {
    const plugin = new Plugin(context);
    plugin.onAttachedToEngine({getBinaryMessenger: () => ({})});
    return (method, args) => new Promise((resolve, reject) => plugin.onMethodCall({method, args}, {
      success: resolve, error: code => reject(new Error(code)), notImplemented: () => reject(new Error(method)),
    }));
  }
  const invoke = attach();
  const ability = new (h.load('BackgroundPollWorkAbility').default)();
  ability.context = context;
  return {...h, bg, workScheduler, manager, wantAgent, started, stopped, finished, stopCalls, registered, revoked, published, polls, acks,
    invoke, attach, ability, sync: data => invoke('syncBackgroundGrant', data),
    revoke: data => invoke('revokeBackgroundGrant', data)};
}

test('解密和复查均在授权锁内计算完整密文的摘要', async () => {
  const h = harness();
  const store = h.createStore();
  const file = grant('a');
  await store.write('a', file, Buffer.from('测试'));
  const snapshot = await store.readWithSha256('a', file);
  assert.equal(Buffer.from(snapshot.plaintext).toString(), '测试');
  assert.equal(snapshot.sealedSha256Hex, digest(h.files.get(file)));
  assert.equal(await store.readSealedSha256Hex(file), snapshot.sealedSha256Hex);
  assert.deepEqual(h.lockPaths, Array(3).fill('/config/accounts/a/.notification-grant.lock'));
  await store.delete('a', file);
  assert.equal(await store.readSealedSha256Hex(file), null);
});

test('无代理提醒权限也可轮询，按系统下限注册持久化任务，切换账号后冷启动通配撤销', async () => {
  const h = fixture();
  const caps = await h.invoke('getCapabilities');
  assert.equal(caps.get('supportsBackgroundPoll'), true);
  assert.equal(caps.get('canScheduleLocal'), false);
  assert.equal(await h.sync(args('a')), true);
  const work = h.started[0];
  assert.deepEqual({...work}, {
    workId: work.workId, bundleName: 'cn.edu.ubaa', abilityName: 'BackgroundPollWorkAbility',
    networkType: 0, isRepeat: true, repeatCycleTime: 7200000, isPersisted: true,
  });
  assert.ok(Number.isInteger(work.workId));
  assert.deepEqual(JSON.parse(h.files.get(pointer)), {accountId: 'a', configDir: '/config', intervalMinutes: 30});
  await h.sync(args('b', {clearForeignActive: true, intervalMinutes: 300}));
  assert.equal(h.started[1].repeatCycleTime, 18000000);
  assert.equal(h.started[1].workId, work.workId);
  assert.equal(h.keys.has('ubaa.notification.grant.v1.a'), false);
  assert.equal(h.files.has(grant('a')), false);
  assert.deepEqual(h.revoked, [['/config', 'a']]);
  assert.equal(await h.attach()('revokeBackgroundGrant', args('', {configDir: '/other'})), null);
  assert.deepEqual(h.revoked.at(-1), ['/config', 'b']);
  assert.equal(h.keys.size, 0);
  assert.ok(!h.files.has(pointer) && !h.files.has(grant('b')));
  assert.equal(h.stopped.at(-1), work.workId);
});

test('精确撤销保留其他账号，clearForeignActive 同时清理两方，禁用同步也撤销', async () => {
  const h = fixture();
  await h.sync(args('a'));
  await h.revoke(args('b'));
  assert.ok(h.files.has(grant('a')) && h.files.has(pointer));
  assert.equal(h.stopped.length, 0);
  await h.revoke(args('b', {clearForeignActive: true}));
  assert.deepEqual(h.revoked, [['/config', 'b'], ['/config', 'a'], ['/config', 'b']]);
  assert.equal(h.keys.size, 0);
  assert.equal(h.files.has(pointer), false);
  await h.sync(args('b'));
  assert.equal(await h.sync(args('b', {enabled: false})), true);
  assert.equal(h.keys.size, 0);
  assert.equal(h.files.has(pointer), false);
});

test('不同引擎的同步等待撤销结束，调度失败返回 false', async () => {
  const h = fixture();
  await h.sync(args('a'));
  let release;
  h.bg.revokeAccount = () => new Promise(resolve => { release = resolve; });
  const revoke = h.revoke(args('a'));
  const second = h.attach();
  let probed = false;
  const probe = second('getCapabilities').then(() => { probed = true; });
  const sync = second('syncBackgroundGrant', args('b'));
  await drain();
  assert.equal(h.started.length, 1);
  assert.equal(probed, false);
  release(true);
  await Promise.all([revoke, probe]);
  assert.equal(await sync, true);
  h.workScheduler.startWork = () => { throw new Error('系统拒绝'); };
  assert.equal(await h.sync(args('b')), false);
});

test('无头轮询不持锁，只确认已发布项，确认后清零明文', async () => {
  const h = fixture();
  await h.sync(args('a'));
  h.manager.publish = async request => {
    if (request.label === 'one') throw new Error('发布失败');
    h.published.push(request);
  };
  const before = Date.now();
  h.ability.onWorkStart(h.started[0]);
  await drain();
  const {values: [dir, bytes, sha, now, budget], data, locks} = h.polls[0];
  assert.equal(locks, 0);
  assert.equal(dir, '/config');
  assert.equal(sha, digest(h.files.get(grant('a'))));
  assert.ok(now >= before && now <= Date.now());
  assert.equal(budget, 90000);
  assert.equal(data, args('a').get('grantJson'));
  assert.equal(h.published[0].content.normal.title, '标题');
  assert.equal(h.published[0].content.normal.text, '内容');
  assert.deepEqual(h.acks, [[dir, data, sha, ['two']]]);
  assert.deepEqual(h.finished, [h.started[0].workId]);
  assert.equal(h.registered.has(h.started[0].workId), true);
  assert.ok(bytes.every(byte => byte === 0));
});

for (const change of ['撤销', '替换密文', '更换指针', '系统停止', '创建 WantAgent 时停止', '轮询异常']) {
  test(`轮询期间${change}，阻止投递并清零明文`, async () => {
    const h = fixture();
    await h.sync(args('a'));
    const work = h.started[0];
    const run = h.bg.runPoll;
    h.bg.runPoll = async (...values) => {
      const output = await run(...values);
      if (change === '撤销') await h.revoke(args('a'));
      if (change === '替换密文') await h.createStore().write('a', grant('a'), Buffer.from('新授权'));
      if (change === '更换指针') h.files.set(pointer, Buffer.from(JSON.stringify({
        accountId: 'b', configDir: '/config', intervalMinutes: 30,
      })));
      if (change === '系统停止') h.ability.onWorkStop(work);
      if (change === '轮询异常') throw new Error('轮询失败');
      return output;
    };
    if (change === '创建 WantAgent 时停止') {
      h.wantAgent.getWantAgent = async info => { h.ability.onWorkStop(work); return info; };
    }
    h.ability.onWorkStart(work);
    await drain();
    assert.equal(h.published.length, 0);
    assert.equal(h.acks.length, 0);
    const finishCalls = h.stopCalls.filter(([, clear]) => clear === false);
    if (change === '系统停止' || change === '创建 WantAgent 时停止') {
      assert.deepEqual(finishCalls, []);
      assert.deepEqual(h.finished, []);
    } else if (change === '撤销') {
      // 撤销已注销任务；finally 中的 stopWork(work, false) 收到 9700004 后被忽略。
      assert.deepEqual(finishCalls, [[work.workId, false]]);
      assert.deepEqual(h.finished, []);
    } else {
      assert.deepEqual(finishCalls, [[work.workId, false]]);
      assert.deepEqual(h.finished, [work.workId]);
    }
    assert.ok(h.polls[0].values[1].every(byte => byte === 0));
  });
}

test('指针写入失败时清除未启用的密文与密钥', async () => {
  const h = fixture();
  h.failures.add('pointerRename');
  await assert.rejects(h.sync(args('a')), /notification_failed/);
  assert.equal(h.files.has(grant('a')), false);
  assert.equal(h.keys.size, 0);
  assert.equal(h.started.length, 0);
});

test('首条发布后授权变更，停止后续投递并仅确认首条', async () => {
  const h = fixture();
  await h.sync(args('a'));
  h.manager.publish = async request => {
    h.published.push(request.label);
    await h.createStore().write('a', grant('a'), Buffer.from('新授权'));
  };
  h.ability.onWorkStart(h.started[0]);
  await drain();
  assert.deepEqual(h.published, ['one']);
  assert.deepEqual(h.acks[0][3], ['one']);
  assert.ok(h.polls[0].values[1].every(byte => byte === 0));
});

test('冷启动无活跃任务、重复撤销与禁用同步均忽略 9700004', async () => {
  const h = fixture();
  await h.revoke(args('a', {clearForeignActive: true}));
  await h.revoke(args('a'));
  assert.equal(await h.sync(args('a', {enabled: false})), true);
  assert.deepEqual(h.revoked, [['/config', 'a'], ['/config', 'a'], ['/config', 'a']]);
  // active === null 时即使调度服务抛出其他错误也吞掉，避免阻断冷启动和退出登录。
  h.workScheduler.stopWork = () => { throw Object.assign(new Error('scheduler down'), {code: 100001}); };
  await h.revoke(args('a', {clearForeignActive: true}));
  assert.equal(h.revoked.length, 4);
});

test('账号顶替时旧任务缺失或停止报错仍完成清理并启用新账号', async () => {
  const h = fixture();
  await h.sync(args('a'));
  h.registered.clear();
  assert.equal(await h.sync(args('b')), true);
  assert.deepEqual(h.revoked, [['/config', 'a']]);
  assert.equal(h.keys.has('ubaa.notification.grant.v1.a'), false);
  assert.equal(h.files.has(grant('a')), false);
  assert.equal(JSON.parse(h.files.get(pointer)).accountId, 'b');

  h.workScheduler.stopWork = () => { throw Object.assign(new Error('scheduler down'), {code: 100001}); };
  assert.equal(await h.sync(args('c')), true);
  assert.deepEqual(h.revoked, [['/config', 'a'], ['/config', 'b']]);
  assert.equal(JSON.parse(h.files.get(pointer)).accountId, 'c');
  // 显式撤销仍活跃账号时，非 9700004 错误先清理制品再向上抛出。
  await assert.rejects(h.revoke(args('c')), /notification_failed/);
  assert.deepEqual(h.revoked.at(-1), ['/config', 'c']);
  assert.equal(h.files.has(grant('c')), false);
  assert.equal(h.keys.size, 0);
});

test('startWork 临时失败后同账号重试不被 stopWork 9700004 或其他错误卡死', async () => {
  const h = fixture();
  const originalStart = h.workScheduler.startWork;
  h.workScheduler.startWork = () => { throw new Error('系统拒绝'); };
  assert.equal(await h.sync(args('a')), false);
  assert.equal(h.registered.size, 0);
  h.workScheduler.startWork = originalStart;
  assert.equal(await h.sync(args('a')), true);
  assert.equal(h.registered.size, 1);

  h.workScheduler.stopWork = () => { throw Object.assign(new Error('scheduler down'), {code: 100001}); };
  assert.equal(await h.sync(args('a', {intervalMinutes: 180})), true);
  assert.equal(h.started.at(-1).repeatCycleTime, 10800000);
});

test('损坏的活跃指针文件会被自动清理并允许恢复同步与撤销', async () => {
  const corruptSamples = [
    '{broken-json',
    'null',
    JSON.stringify({accountId: '', configDir: '/config', intervalMinutes: 30}),
    JSON.stringify({accountId: 'a', configDir: '', intervalMinutes: 30}),
    JSON.stringify({accountId: 'a', configDir: 'relative', intervalMinutes: 30}),
    JSON.stringify({accountId: 'a', configDir: '/config', intervalMinutes: 0}),
    JSON.stringify({accountId: 'a', configDir: '/config', intervalMinutes: -5}),
    JSON.stringify({accountId: 'a', configDir: '/config', intervalMinutes: 1.5}),
    JSON.stringify({accountId: 'a', configDir: '/config', intervalMinutes: '30'}),
  ];
  for (const sample of corruptSamples) {
    const h = fixture();
    h.files.set(pointer, Buffer.from(sample));
    await h.revoke(args('a', {clearForeignActive: true}));
    assert.equal(h.files.has(pointer), false, sample);

    h.files.set(pointer, Buffer.from(sample));
    assert.equal(await h.sync(args('a')), true, sample);
    assert.deepEqual(JSON.parse(h.files.get(pointer)), {accountId: 'a', configDir: '/config', intervalMinutes: 30});
  }
});

test('首条发布后 canPublish 读取异常时停止后续投递，仍确认首条并清零明文', async () => {
  const h = fixture();
  await h.sync(args('a'));
  h.manager.publish = async request => {
    h.published.push(request.label);
    h.failures.add('read');
  };
  h.ability.onWorkStart(h.started[0]);
  await drain();
  assert.deepEqual(h.published, ['one']);
  assert.deepEqual(h.acks[0][3], ['one']);
  assert.deepEqual(h.finished, [h.started[0].workId]);
  assert.ok(h.polls[0].values[1].every(byte => byte === 0));
});

test('BackgroundPollWorkAbility 重入取消旧执行时不误停新任务', async () => {
  const h = fixture();
  await h.sync(args('a'));
  const work = h.started[0];
  let firstEntered;
  const entered = new Promise(resolve => { firstEntered = resolve; });
  let resolveFirst;
  let callCount = 0;
  h.bg.runPoll = () => {
    callCount += 1;
    if (callCount === 1) {
      firstEntered();
      return new Promise(resolve => { resolveFirst = () => resolve(JSON.stringify({status: 'ok', deliveries: []})); });
    }
    return Promise.resolve(JSON.stringify({status: 'ok', deliveries: []}));
  };
  h.ability.onWorkStart(work);
  await entered;
  h.ability.onWorkStart(work);
  await drain();
  assert.equal(callCount, 2);
  assert.deepEqual(h.stopCalls.filter(([, clear]) => clear === false), [[work.workId, false]]);
  assert.equal(h.finished.length, 1);
  resolveFirst();
  await drain();
  assert.deepEqual(h.stopCalls.filter(([, clear]) => clear === false), [[work.workId, false]]);
  assert.equal(h.finished.length, 1);
});

test('BackgroundPollWorkAbility 回调 work 含脏 parameters 时 stopWork 仅传递纯净 WorkInfo 且 needCancel=false', async () => {
  const h = fixture();
  await h.sync(args('a'));
  const registeredWork = h.started[0];
  const received = [];
  const originalStopWork = h.workScheduler.stopWork;
  h.workScheduler.stopWork = (work, clear) => {
    received.push({work: {...work}, clear});
    assert.equal('parameters' in work, false);
    originalStopWork(work, clear);
  };
  h.bg.runPoll = async () => JSON.stringify({status: 'ok', deliveries: []});
  const dirtyWork = {
    ...registeredWork,
    parameters: {nested: {bad: true}},
    extraSystemField: 'ignored',
  };
  h.ability.onWorkStart(dirtyWork);
  await drain();
  assert.equal(received.length, 1);
  assert.equal(received[0].clear, false);
  assert.deepEqual(received[0].work, {
    workId: registeredWork.workId,
    bundleName: 'cn.edu.ubaa',
    abilityName: 'BackgroundPollWorkAbility',
    networkType: 0,
    isRepeat: true,
    repeatCycleTime: 7200000,
    isPersisted: true,
  });
});

test('系统通知权限关闭时 executeWorkPoll 直接返回，不读取授权包也不调用 runPoll', async () => {
  const h = fixture();
  await h.sync(args('a'));
  const lockCountAfterSync = h.lockPaths.length;
  h.manager.isNotificationEnabled = async () => false;

  h.ability.onWorkStart(h.started[0]);
  await drain();

  assert.equal(h.polls.length, 0);
  assert.equal(h.published.length, 0);
  assert.equal(h.acks.length, 0);
  assert.equal(h.lockPaths.length, lockCountAfterSync);
});

test('退出撤销与 cancelAll 等待已进入的 publish 完成，不残留旧通知', async () => {
  const h = fixture();
  await h.sync(args('a'));
  let enteredPublish;
  const publishStarted = new Promise(resolve => { enteredPublish = resolve; });
  let releasePublish;
  const publishedLabels = [];
  h.manager.publish = async request => {
    publishedLabels.push(request.label);
    if (request.label === 'one') {
      enteredPublish();
      await new Promise(resolve => { releasePublish = resolve; });
    }
    h.published.push(request);
  };

  h.ability.onWorkStart(h.started[0]);
  await publishStarted;

  let logoutFinished = false;
  const logout = (async () => {
    await h.revoke(args('a'));
    await h.invoke('cancelAll');
    logoutFinished = true;
  })();
  await drain();
  assert.equal(logoutFinished, false, 'publish 仍在执行时退出撤销不得提前返回');

  releasePublish();
  await logout;
  await drain();
  assert.equal(h.published.length, 0, 'cancelAll 返回后通知中心不得残留旧通知');
  assert.deepEqual(publishedLabels, ['one'], '第二条投递必须因撤销而终止');
});
