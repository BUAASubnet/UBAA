const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const test = require('node:test');
const assert = require('node:assert/strict');
const ts = require(process.env.UBAA_TYPESCRIPT);
const root = path.resolve(__dirname, '../../ohos/entry/src/main/ets/notifications');
const storePath = '/files/UBAA/pending-reminders.json';

function fixture(grant, options = {}) {
  const files = new Map();
  const published = new Map();
  const cancelled = [];
  const immediate = [];
  const activeStorePath = options.useAppContext ? '/app-files/UBAA/pending-reminders.json' : storePath;
  let locked = false;
  let counter = 100;
  let enabled = false;
  let channel;
  const fileIo = {
    OpenMode: {READ_WRITE: 1, CREATE: 2, TRUNC: 4},
    accessSync: name => files.has(name),
    mkdirSync: name => files.set(name, ''),
    openSync(name) {
      return {
        fd: name,
        async lock(exclusive) { assert.ok(exclusive && !locked); locked = true; },
        unlock() { assert.ok(locked); locked = false; },
      };
    },
    closeSync() {},
    readTextSync(name) { assert.ok(locked); return files.get(name); },
    writeSync(name, text) {
      assert.ok(locked && name !== activeStorePath);
      files.set(name, text);
      return Buffer.byteLength(text);
    },
    fsyncSync() {},
    renameSync(from, to) { assert.ok(locked); files.set(to, files.get(from)); files.delete(from); },
    unlinkSync(name) { assert.ok(locked); files.delete(name); },
  };
  const deps = {
    './BackgroundPollScheduler': {},
    '@kit.CoreFileKit': {fileIo},
    '@kit.AbilityKit': {
      abilityAccessCtrl: {
        GrantStatus: {PERMISSION_GRANTED: 0},
        createAtManager: () => ({
          checkAccessTokenSync(token, permission) {
            assert.equal(token, 777);
            assert.equal(permission, 'ohos.permission.PUBLISH_AGENT_REMINDER');
            if (grant === 'throws') throw new Error('权限未声明');
            return grant ? 0 : -1;
          },
        }),
      },
      wantAgent: {
        OperationType: {START_ABILITY: 1}, WantAgentFlags: {UPDATE_PRESENT_FLAG: 3},
        getWantAgent: async info => {
          if (options.getWantAgentDelay) await options.getWantAgentDelay();
          return info;
        },
      },
    },
    '@kit.NotificationKit': {notificationManager: {
      ContentType: {NOTIFICATION_CONTENT_BASIC_TEXT: 0},
      SlotType: {SOCIAL_COMMUNICATION: 1, SERVICE_INFORMATION: 2},
      isNotificationEnabled: async () => enabled,
      requestEnableNotification: async () => { enabled = true; },
      publish: async req => { immediate.push(req); },
      cancelAll: async () => { immediate.length = 0; },
    }},
    '@kit.BackgroundTasksKit': {reminderAgentManager: {
      ReminderType: {REMINDER_TYPE_CALENDAR: 1},
      async publishReminder(req) {
        assert.ok(locked);
        if (req.title === '模拟失败') throw new Error('发布失败');
        published.set(++counter, req);
        return counter;
      },
      async cancelReminder(id) {
        assert.ok(locked);
        cancelled.push(id);
        if (!published.delete(id)) throw Object.assign(new Error('已触发'), {code: 1700003});
      },
    }},
    '@ohos/flutter_ohos': {MethodChannel: class {
      constructor(_, name) { assert.equal(name, 'cn.edu.buaa.ubaa/notifications'); channel = this; }
      setMethodCallHandler(handler) { this.handler = handler; }
    }},
  };
  function load(name) {
    const module = {exports: {}};
    const js = ts.transpileModule(fs.readFileSync(path.join(root, name + '.ets'), 'utf8'), {
      compilerOptions: {module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2021},
    }).outputText;
    vm.runInNewContext(js, {
      module, exports: module.exports, Map, Date, JSON, Promise,
      require(id) {
        if (id.startsWith('./')) return deps[id] ??= load(id);
        assert.ok(deps[id], id);
        return deps[id];
      },
    });
    return module.exports;
  }
  const Plugin = load('NotificationsPlugin').default;
  function attach() {
    const context = {filesDir: '/files', applicationInfo: {name: 'cn.edu.ubaa', accessTokenId: 777}};
    if (options.useAppContext) {
      context.getApplicationContext = () => ({filesDir: '/app-files'});
    }
    const plugin = new Plugin(context);
    plugin.onAttachedToEngine({getBinaryMessenger: () => ({})});
  }
  attach();
  function invoke(method, args = new Map()) {
    return new Promise((resolve, reject) => channel.handler.onMethodCall({method, args}, {
      success: resolve, error: code => reject(new Error(code)), notImplemented: () => reject(new Error(method)),
    }));
  }
  return {invoke, attach, files, published, cancelled, immediate, storePath: activeStorePath};
}

const base = Date.now() + 3600000;
function item(i, channel = 'agenda_ddl') {
  return new Map(Object.entries({
    id: 'item-' + i, channel, fireAtMs: base + i * 60000,
    title: '标题' + i, body: '内容', redactedTitle: '提醒', redactedBody: '请打开应用',
    deepLink: 'ubaa://open?target=mail&index=' + i,
  }));
}
function payload(items) {
  return new Map([['accountId', 'synthetic'], ['hideDetailsOnLockScreen', false], ['items', items]]);
}

test('缺少代理提醒权限或探测抛错时保留日历降级和即时通知', async () => {
  for (const grant of [false, 'throws']) {
    const h = fixture(grant);
    const capabilities = await h.invoke('getCapabilities');
    assert.equal(capabilities.get('supportsAgentReminder'), false);
    assert.equal(capabilities.get('canScheduleLocal'), false);
    assert.equal(await h.invoke('syncLocalReminders', payload([item(1)])), null);
    assert.equal(h.files.size, 0);
    assert.equal(h.published.size, 0);
    assert.equal(await h.invoke('requestPermission'), true);
    assert.equal((await h.invoke('getCapabilities')).get('permissionStatus'), 'granted');
    await h.invoke('showImmediate', item(1).set('hideDetailsOnLockScreen', true));
    const req = h.immediate[0];
    assert.equal(req.content.normal.text, '请打开应用');
    assert.equal(req.wantAgent.wants[0].abilityName, 'EntryAbility');
    assert.equal(req.wantAgent.wants[0].parameters.deepLink, item(1).get('deepLink'));
    await h.invoke('cancelAll');
    assert.equal(h.immediate.length, 0);
  }
});

test('按时间保留最近 30 条，重建插件后按系统编号撤销并清理', async () => {
  const h = fixture(true);
  assert.equal((await h.invoke('getCapabilities')).get('supportsAgentReminder'), true);
  await h.invoke('requestPermission');
  await h.invoke('syncLocalReminders', payload([item(-100), ...Array.from({length: 35}, (_, i) => item(34-i))]));
  assert.deepEqual([...h.published.values()].map(r => r.title), Array.from({length: 30}, (_, i) => '标题' + i));
  assert.equal(new Set([...h.published.values()].map(r => r.notificationId)).size, 30);
  assert.equal(h.published.get(101).wantAgent.parameters.deepLink, item(0).get('deepLink'));
  assert.deepEqual(JSON.parse(h.files.get(storePath)), [...h.published.keys()]);
  const old = [...h.published.keys()];
  h.published.delete(old[0]);
  h.attach();
  await h.invoke('syncLocalReminders', payload([item(40)]).set('hideDetailsOnLockScreen', true));
  assert.deepEqual(h.cancelled, old);
  assert.equal(h.published.get(131).title, '提醒');
  assert.deepEqual(JSON.parse(h.files.get(storePath)), [131]);
  await h.invoke('showImmediate', item(8).set('hideDetailsOnLockScreen', false));
  await h.invoke('cancelAll');
  assert.equal(h.published.size, 0);
  assert.equal(h.files.has(storePath), false);
  assert.equal(h.immediate.length, 0);
});

test('批量发布中断后仍可撤销已发布项', async () => {
  const h = fixture(true);
  await h.invoke('requestPermission');
  await assert.rejects(h.invoke('syncLocalReminders', payload([item(1), item(2).set('title', '模拟失败')])));
  await h.invoke('cancelAll');
  assert.equal(h.published.size, 0);
});

test('按通道映射 slotType 并拒绝非法通道与参数', async () => {
  const h = fixture(true);
  await h.invoke('requestPermission');
  await h.invoke('syncLocalReminders', payload([
    item(1, 'schedule_exam'),
    item(2, 'agenda_ddl'),
    item(3, 'mail'),
    item(4, 'campus_updates'),
  ]));
  const published = [...h.published.values()];
  assert.deepEqual(published.map(r => r.slotType), [1, 1, 2, 2]);

  await h.invoke('showImmediate', item(10, 'schedule_exam').set('deepLink', 'ubaa://open?same=1'));
  await h.invoke('showImmediate', item(11, 'mail').set('deepLink', 'ubaa://open?same=1'));
  assert.equal(h.immediate[0].notificationSlotType, 1);
  assert.equal(h.immediate[1].notificationSlotType, 2);
  const rc0 = h.immediate[0].wantAgent.requestCode;
  const rc1 = h.immediate[1].wantAgent.requestCode;
  assert.ok(Number.isInteger(rc0) && rc0 >= 0 && rc0 <= 0x7fffffff);
  assert.ok(Number.isInteger(rc1) && rc1 >= 0 && rc1 <= 0x7fffffff);
  assert.notEqual(rc0, rc1);

  await assert.rejects(h.invoke('showImmediate', item(12, 'unknown')));
  await assert.rejects(h.invoke('syncLocalReminders', payload([item(13, 'unknown')])));
  await assert.rejects(h.invoke('syncLocalReminders', payload('not-array')));
  await assert.rejects(h.invoke('syncLocalReminders', payload([item(14).set('fireAtMs', Number.NaN)])));
  await assert.rejects(h.invoke('syncLocalReminders', payload([item(15).set('fireAtMs', 'bad')])));
});

test('插件调用串行化避免 cancelAll 与 showImmediate 竞态且支持应用目录与损坏文件自愈', async () => {
  let releaseWantAgent;
  const h = fixture(true, {
    useAppContext: true,
    getWantAgentDelay: () => new Promise(resolve => { releaseWantAgent = resolve; }),
  });
  await h.invoke('requestPermission');

  const showPromise = h.invoke('showImmediate', item(1, 'agenda_ddl'));
  const cancelPromise = h.invoke('cancelAll');
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(typeof releaseWantAgent, 'function');
  releaseWantAgent();
  await Promise.all([showPromise, cancelPromise]);
  assert.equal(h.immediate.length, 0);

  // 损坏的提醒文件在 syncLocalReminders 和 cancelAll 中自愈，使用 getApplicationContext().filesDir。
  h.files.set('/app-files/UBAA', '');
  h.files.set(h.storePath, '{corrupt');
  await h.invoke('syncLocalReminders', payload([item(1, 'campus_updates')]));
  assert.equal(h.published.size, 1);
  assert.deepEqual(JSON.parse(h.files.get(h.storePath)), [101]);

  h.files.set(h.storePath, '{"bad":true}');
  await h.invoke('cancelAll');
  assert.equal(h.files.has(h.storePath), false);
});
