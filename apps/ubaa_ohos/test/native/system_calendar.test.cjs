// 编译并执行实际 SystemCalendarPlugin.ets，验证鸿蒙权限、专属日历管理与日程 CRUD。
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const test = require('node:test');
const assert = require('node:assert/strict');
const ts = require(process.env.UBAA_TYPESCRIPT);

const root = path.resolve(__dirname, '../../../..');
const sourcePath = path.join(
  root,
  'apps/ubaa_ohos/ohos/entry/src/main/ets/platform/SystemCalendarPlugin.ets',
);
const compiled = ts.transpileModule(fs.readFileSync(sourcePath, 'utf8'), {
  compilerOptions: {
    module: ts.ModuleKind.CommonJS,
    target: ts.ScriptTarget.ES2021,
  },
}).outputText;

function createFixture() {
  let granted = false;
  let nextCalendarId = 10;
  let nextEventId = 100;
  let settingsOpened = false;
  const calendars = new Map();

  function makeCalendar(id, account) {
    const events = new Map();
    let config = null;
    return {
      id,
      getAccount: () => account,
      setConfig: async c => {
        config = c;
      },
      getConfig: () => config,
      getEvents: async filter => {
        const list = [];
        for (const event of events.values()) {
          if (event.endTime >= filter.start && event.startTime <= filter.end) {
            list.push(event);
          }
        }
        return list;
      },
      addEvent: async event => {
        const eventId = nextEventId++;
        events.set(eventId, {...event, id: eventId});
        return eventId;
      },
      updateEvent: async event => {
        assert.ok(events.has(event.id), 'event must exist for update');
        events.set(event.id, {...event});
      },
      deleteEvent: async eventId => {
        events.delete(eventId);
      },
      _events: events,
    };
  }

  const abilityKit = {
    bundleManager: {
      BundleFlag: {GET_BUNDLE_INFO_WITH_APPLICATION: 1},
      getBundleInfoForSelf: async () => ({appInfo: {accessTokenId: 777}}),
    },
    abilityAccessCtrl: {
      GrantStatus: {PERMISSION_GRANTED: 0, PERMISSION_DENIED: -1},
      createAtManager: () => ({
        checkAccessToken: async () => (granted ? 0 : -1),
        requestPermissionsFromUser: async (_ctx, perms) => ({
          authResults: perms.map(() => (granted ? 0 : -1)),
        }),
        requestPermissionOnSetting: async () => {
          settingsOpened = true;
          return [0, 0];
        },
      }),
    },
  };

  const calendarKit = {
    calendarManager: {
      CalendarType: {LOCAL: 'local'},
      EventType: {NORMAL: 0},
      EventFilter: {
        filterByTime: (start, end) => ({start, end}),
      },
      getCalendarManager: () => ({
        getAllCalendars: async () => Array.from(calendars.values()),
        createCalendar: async account => {
          const cal = makeCalendar(nextCalendarId++, account);
          calendars.set(cal.id, cal);
          return cal;
        },
        deleteCalendar: async cal => {
          calendars.delete(cal.id);
        },
      }),
    },
  };

  let registeredHandler = null;
  const flutterOhos = {
    MethodChannel: class {
      constructor(_messenger, name) {
        this.name = name;
      }
      setMethodCallHandler(handler) {
        registeredHandler = handler;
      }
    },
  };

  const moduleExports = {exports: {}};
  const sandbox = {
    module: moduleExports,
    exports: moduleExports.exports,
    require: id => {
      if (id === '@ohos/flutter_ohos') return flutterOhos;
      if (id === '@kit.AbilityKit') return abilityKit;
      if (id === '@kit.CalendarKit') return calendarKit;
      throw new Error(`unexpected module: ${id}`);
    },
  };
  vm.runInNewContext(compiled, sandbox);
  const Plugin = moduleExports.exports.default;
  const plugin = new Plugin({});
  plugin.onAttachedToEngine({getBinaryMessenger: () => ({})});

  const invoke = (method, args) =>
    new Promise((resolve, reject) => {
      registeredHandler.onMethodCall(
        {method, args},
        {
          success: value => resolve(value),
          error: (code, message) => reject(Object.assign(new Error(message), {code})),
          notImplemented: () => reject(new Error('notImplemented')),
        },
      );
    });

  return {
    invoke,
    setGranted: value => {
      granted = value;
    },
    isSettingsOpened: () => settingsOpened,
    calendars,
  };
}

test('鸿蒙系统日历插件支持权限状态流转与打开设置', async () => {
  const f = createFixture();
  assert.equal(await f.invoke('permissionStatus', new Map()), 'notDetermined');
  assert.equal(await f.invoke('requestPermission', new Map()), 'denied');
  assert.equal(await f.invoke('permissionStatus', new Map()), 'denied');

  await f.invoke('openAppSettings', new Map());
  assert.equal(f.isSettingsOpened(), true);

  f.setGranted(true);
  assert.equal(await f.invoke('permissionStatus', new Map()), 'granted');
});

test('鸿蒙系统日历插件支持专属日历与日程增删改查', async () => {
  const f = createFixture();
  f.setGranted(true);

  const calId = await f.invoke(
    'createCalendar',
    new Map([
      ['name', 'UBAA 日程'],
      ['accountName', 'UBAA'],
      ['colorHex', '#1A56DB'],
    ]),
  );
  assert.equal(calId, '10');
  assert.deepEqual({...f.calendars.get(10).getConfig()}, {enableReminder: true, color: 0xff1a56db});
  const plainCalId = await f.invoke(
    'createCalendar',
    new Map([
      ['name', 'UBAA 无配色'],
      ['accountName', 'UBAA_PLAIN'],
    ]),
  );
  assert.deepEqual({...f.calendars.get(Number(plainCalId)).getConfig()}, {enableReminder: true});
  await f.invoke('deleteCalendar', new Map([['calendarId', plainCalId]]));

  const listed = await f.invoke('listCalendars', new Map());
  assert.equal(listed.length, 1);
  assert.equal(listed[0].get('name'), 'UBAA 日程');

  const eventId = await f.invoke(
    'createEvent',
    new Map([
      ['calendarId', calId],
      ['title', '高等数学'],
      ['reminderMinutes', 15],
      ['startMs', 1000],
      ['endMs', 2000],
      ['isAllDay', false],
      ['location', '主M101'],
      ['description', '[UBAA#0123456789abcdef]'],
      ['timeZone', 'Asia/Shanghai'],
    ]),
  );
  assert.equal(eventId, '100');
  const reminders = () => Array.from(f.calendars.get(10)._events.get(100).reminderTime);
  const listEvents = () =>
    f.invoke(
      'listEvents',
      new Map([
        ['calendarId', calId],
        ['startMs', 0],
        ['endMs', 5000],
      ]),
    );
  assert.deepEqual(reminders(), [15]);
  assert.equal((await listEvents())[0].get('reminderMinutes'), 15);

  await f.invoke(
    'updateEvent',
    new Map([
      ['calendarId', calId],
      ['eventId', eventId],
      ['title', '高等数学（调课）'],
      ['startMs', 1500],
      ['endMs', 2500],
      ['isAllDay', false],
      ['location', '新主楼F201'],
      ['description', '[UBAA#0123456789abcdef]'],
      ['timeZone', 'Asia/Shanghai'],
    ]),
  );

  assert.deepEqual(reminders(), []);
  assert.equal((await listEvents())[0].get('reminderMinutes'), null);
  const edit = new Map([
    ['calendarId', calId], ['eventId', eventId], ['title', '高等数学（调课）'],
    ['startMs', 1500], ['endMs', 2500], ['location', '新主楼F201'],
  ]);
  await f.invoke('updateEvent', edit.set('reminderMinutes', 30));
  assert.deepEqual(reminders(), [30]);
  assert.equal((await listEvents())[0].get('reminderMinutes'), 30);
  await f.invoke('updateEvent', edit.set('reminderMinutes', 0));
  assert.deepEqual(reminders(), [0]);
  assert.equal((await listEvents())[0].get('reminderMinutes'), 0);
  await f.invoke('updateEvent', edit.set('reminderMinutes', null));
  assert.deepEqual(reminders(), []);
  for (const invalid of [-1, -5, 1.5]) {
    await assert.rejects(f.invoke('updateEvent', edit.set('reminderMinutes', invalid)), {code: 'invalid_arguments'});
  }

  const events = await listEvents();
  assert.equal(events.length, 1);
  assert.equal(events[0].get('title'), '高等数学（调课）');
  assert.equal(events[0].get('location'), '新主楼F201');
  assert.equal(events[0].get('reminderMinutes'), null);

  await f.invoke(
    'deleteEvent',
    new Map([
      ['calendarId', calId],
      ['eventId', eventId],
    ]),
  );
  const afterDelete = await f.invoke(
    'listEvents',
    new Map([
      ['calendarId', calId],
      ['startMs', 0],
      ['endMs', 5000],
    ]),
  );
  assert.equal(afterDelete.length, 0);

  await f.invoke('deleteCalendar', new Map([['calendarId', calId]]));
  assert.equal(f.calendars.size, 0);
});
