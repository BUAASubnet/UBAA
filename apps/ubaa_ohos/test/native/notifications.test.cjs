const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const test = require('node:test');
const assert = require('node:assert/strict');
const ts = require(process.env.UBAA_TYPESCRIPT);
const root = path.resolve(__dirname, '../../ohos/entry/src/main/ets/notifications');

function fixture(grant, options = {}) {
  const published = new Map();
  const immediate = [];
  let cancelAllRemindersCalls = 0;
  let cancelAllNotificationsCalls = 0;
  let counter = 100;
  let enabled = false;
  let channel;
  const deps = {
    './BackgroundPollScheduler': {
      BackgroundPollScheduler: {
        withPollLock: (_context, operation) => operation(),
      },
    },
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
      cancelAll: async () => { cancelAllNotificationsCalls += 1; immediate.length = 0; },
    }},
    '@kit.BackgroundTasksKit': {reminderAgentManager: {
      ReminderType: {REMINDER_TYPE_CALENDAR: 1},
      async publishReminder(req) {
        if (req.title === '模拟失败') throw new Error('发布失败');
        published.set(++counter, req);
        return counter;
      },
      async cancelAllReminders() {
        cancelAllRemindersCalls += 1;
        if (options.cancelAllRemindersError) {
          throw options.cancelAllRemindersError;
        }
        if (published.size === 0 && options.emptyCancelCode) {
          throw Object.assign(new Error('no reminders'), {code: options.emptyCancelCode});
        }
        published.clear();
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
  const Presenter = load('NotificationPresenter').NotificationPresenter;
  let context;
  function attach() {
    context = {filesDir: '/files', applicationInfo: {name: 'cn.edu.ubaa', accessTokenId: 777}};
    const plugin = new Plugin(context);
    plugin.onAttachedToEngine({getBinaryMessenger: () => ({})});
  }
  attach();
  function invoke(method, args = new Map()) {
    return new Promise((resolve, reject) => channel.handler.onMethodCall({method, args}, {
      success: resolve, error: code => reject(new Error(code)), notImplemented: () => reject(new Error('notImplemented:' + method)),
    }));
  }
  const createPresenter = () => new Presenter(context);
  return {
    invoke, attach, createPresenter, published, immediate,
    cancelAllRemindersCalls: () => cancelAllRemindersCalls,
    cancelAllNotificationsCalls: () => cancelAllNotificationsCalls,
  };
}

const base = Date.now() + 3600000;
function item(i, channel = 'agenda_ddl') {
  return new Map(Object.entries({
    id: 'item-' + i, channel, fireAtMs: base + i * 60000,
    title: '标题' + i, body: '内容' + i,
    deepLink: 'ubaa://open?target=mail&index=' + i,
  }));
}
function payload(items) {
  return new Map([['accountId', 'synthetic'], ['items', items]]);
}

test('缺少代理提醒权限或探测抛错时日常刷新跳过代理提醒且保留已有后台通知', async () => {
  for (const grant of [false, 'throws']) {
    const h = fixture(grant);
    const capabilities = await h.invoke('getCapabilities');
    assert.equal(capabilities.get('supportsAgentReminder'), false);
    assert.equal(capabilities.get('canScheduleLocal'), false);
    assert.equal(await h.invoke('requestPermission'), true);
    assert.equal((await h.invoke('getCapabilities')).get('permissionStatus'), 'granted');

    // 模拟后台轮询已发布 1 条即时通知。
    const presenter = h.createPresenter();
    await presenter.showImmediate(item(1, 'mail'));
    assert.equal(h.immediate.length, 1);
    assert.equal(h.immediate[0].content.normal.title, '标题1');
    assert.equal(h.immediate[0].content.normal.text, '内容1');
    assert.equal(h.immediate[0].wantAgent.wants[0].abilityName, 'EntryAbility');
    assert.equal(h.immediate[0].wantAgent.wants[0].parameters.deepLink, item(1).get('deepLink'));

    // 日常排期刷新（有项或空项）不得清空通知中心中的已有后台通知。
    assert.equal(await h.invoke('syncLocalReminders', payload([item(1)])), 0);
    assert.equal(await h.invoke('syncLocalReminders', payload([])), 0);
    assert.equal(h.published.size, 0);
    assert.equal(h.cancelAllRemindersCalls(), 0);
    assert.equal(h.cancelAllNotificationsCalls(), 0);
    assert.equal(h.immediate.length, 1);

    // 闲置 MethodChannel showImmediate 已移除。
    await assert.rejects(h.invoke('showImmediate', item(1)), /notImplemented:showImmediate/);

    // 仅显式 cancelAll（关闭/退出/清账号）清空通知中心。
    await h.invoke('cancelAll');
    assert.equal(h.cancelAllNotificationsCalls(), 1);
    assert.equal(h.immediate.length, 0);
  }
});

test('按时间保留最近 30 条，替换和退出通过 cancelAllReminders 完整撤销系统提醒', async () => {
  const h = fixture(true, {emptyCancelCode: 1700004});
  assert.equal((await h.invoke('getCapabilities')).get('supportsAgentReminder'), true);
  await h.invoke('requestPermission');
  const count = await h.invoke('syncLocalReminders', payload([item(-100), ...Array.from({length: 35}, (_, i) => item(34 - i))]));
  assert.equal(count, 30);
  assert.deepEqual([...h.published.values()].map(r => r.title), Array.from({length: 30}, (_, i) => '标题' + i));
  assert.deepEqual([...h.published.values()].map(r => r.content), Array.from({length: 30}, (_, i) => '内容' + i));
  assert.equal(new Set([...h.published.values()].map(r => r.notificationId)).size, 30);
  assert.equal(h.published.get(101).wantAgent.parameters.deepLink, item(0).get('deepLink'));

  // 即使不依赖本地编号记录（如冷重启或遗留系统提醒），替换与退出也能撤销全部系统提醒。
  h.published.set(999, {title: '孤立系统提醒'});
  h.attach();
  assert.equal(await h.invoke('syncLocalReminders', payload([item(40)])), 1);
  assert.equal(h.published.size, 1);
  assert.equal(h.published.has(999), false);
  assert.equal(h.published.get(131).title, '标题40');

  await h.createPresenter().showImmediate(item(8, 'campus_updates'));
  await h.invoke('cancelAll');
  assert.equal(h.published.size, 0);
  assert.equal(h.immediate.length, 0);
  // 空列表时 1700004 / 1700003 均视为幂等成功。
  await h.invoke('cancelAll');
  assert.equal(h.published.size, 0);
});

test('cancelAllReminders 返回 1700003 视为幂等成功，其他错误向上抛出', async () => {
  const ok = fixture(true, {emptyCancelCode: 1700003});
  await ok.invoke('cancelAll');
  assert.equal(ok.cancelAllRemindersCalls(), 1);

  const failing = fixture(true, {
    cancelAllRemindersError: Object.assign(new Error('ipc failed'), {code: 1700099}),
  });
  await assert.rejects(failing.invoke('cancelAll'), /notification_failed/);
  assert.equal(failing.cancelAllNotificationsCalls(), 1);
});

test('批量发布隔离单条错误，不中止后续有效提醒并返回实际成功数', async () => {
  const h = fixture(true);
  await h.invoke('requestPermission');
  const publishedCount = await h.invoke('syncLocalReminders', payload([
    item(1),
    item(2).set('title', '模拟失败'),
    item(3),
  ]));
  assert.equal(publishedCount, 2);
  assert.deepEqual([...h.published.values()].map(r => r.title), ['标题1', '标题3']);
  await h.invoke('cancelAll');
  assert.equal(h.published.size, 0);
});

test('按通道映射 slotType 并拒绝非法通道与参数', async () => {
  const h = fixture(true);
  await h.invoke('requestPermission');
  const publishedCount = await h.invoke('syncLocalReminders', payload([
    item(1, 'schedule_exam'),
    item(2, 'agenda_ddl'),
    item(3, 'mail'),
    item(4, 'campus_updates'),
  ]));
  assert.equal(publishedCount, 4);
  const published = [...h.published.values()];
  assert.deepEqual(published.map(r => r.slotType), [1, 1, 2, 2]);

  const presenter = h.createPresenter();
  await presenter.showImmediate(item(10, 'schedule_exam').set('deepLink', 'ubaa://open?same=1'));
  await presenter.showImmediate(item(11, 'mail').set('deepLink', 'ubaa://open?same=1'));
  assert.equal(h.immediate[0].notificationSlotType, 1);
  assert.equal(h.immediate[1].notificationSlotType, 2);
  const rc0 = h.immediate[0].wantAgent.requestCode;
  const rc1 = h.immediate[1].wantAgent.requestCode;
  assert.ok(Number.isInteger(rc0) && rc0 >= 0 && rc0 <= 0x7fffffff);
  assert.ok(Number.isInteger(rc1) && rc1 >= 0 && rc1 <= 0x7fffffff);
  assert.notEqual(rc0, rc1);

  await assert.rejects(presenter.showImmediate(item(12, 'unknown')));
  await assert.rejects(h.invoke('syncLocalReminders', payload([item(13, 'unknown')])));
  // 参数校验失败时不得清空已有代理提醒。
  assert.equal(h.published.size, 4);
  await assert.rejects(h.invoke('syncLocalReminders', payload('not-array')));
  await assert.rejects(h.invoke('syncLocalReminders', payload([item(14).set('fireAtMs', Number.NaN)])));
  await assert.rejects(h.invoke('syncLocalReminders', payload([item(15).set('fireAtMs', 'bad')])));
});
