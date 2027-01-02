const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const crypto = require('node:crypto');
const test = require('node:test');
const assert = require('node:assert/strict');
const ts = require(process.env.UBAA_TYPESCRIPT);
const root = path.resolve(__dirname, '../../../..');
const sourceRoot = path.join(root, 'apps/ubaa_ohos/ohos/entry/src/main/ets/homecard');
const fixture = JSON.parse(fs.readFileSync(path.join(root, 'fixtures/schedule_widget/snapshot_v2.json'), 'utf8'));
const context = {
  filesDir: '/module',
  getApplicationContext() { return {filesDir: '/application', preferencesDir: '/preferences'}; },
};

const snapshotFilePath = '/application/UBAA/schedule-widgets.json';
const formsFilePath = '/application/UBAA/home-card-forms.json';
const lockFilePath = '/application/UBAA/schedule-widgets.lock';
const legacyEncPath = '/application/schedule-widgets.enc';
const legacyFormsPrefsPath = '/preferences/ubaa_home_card_forms';

function harness({subarrayEncode = false, runningForms = undefined} = {}) {
  const dirs = new Set(['/application']);
  const files = new Map();
  const handles = new Map();
  const calls = [];
  const failures = new Set();
  const legacyKeys = new Set();
  let fd = 0;
  let lockTail = Promise.resolve();
  let activeLocks = 0;
  let maxLocks = 0;
  function fault(name) {
    if (failures.has(`${name}:null`)) throw null;
    if (failures.has(name)) throw new Error(name);
  }
  function missing() { const error = new Error('missing'); error.code = 13900002; return error; }
  function existsErr() { const error = new Error('exists'); error.code = 13900015; return error; }
  const fileIo = {
    OpenMode: {READ_ONLY: 1, READ_WRITE: 2, CREATE: 4, TRUNC: 8},
    accessSync(name) { return dirs.has(name) || files.has(name); },
    mkdirSync(name) {
      if (dirs.has(name)) throw existsErr();
      dirs.add(name);
    },
    openSync(name, mode) {
      const parent = path.posix.dirname(name);
      if (!dirs.has(parent)) throw missing();
      if (!files.has(name) && !(mode & 4)) throw missing();
      if ((mode & 4 && !files.has(name)) || (mode & 8)) files.set(name, Buffer.alloc(0));
      const file = {fd: ++fd, async lock(exclusive) {
        assert.equal(exclusive, true);
        assert.equal(name, lockFilePath);
        fault('lock');
        const previous = lockTail;
        let release;
        lockTail = new Promise(resolve => { release = resolve; });
        await previous;
        file.release = release;
        activeLocks++;
        maxLocks = Math.max(maxLocks, activeLocks);
      }, unlock() { activeLocks--; file.release(); }};
      handles.set(file.fd, name);
      return file;
    },
    closeSync(file) { handles.delete(typeof file === 'number' ? file : file.fd); },
    statSync(name) {
      fault('read');
      if (!files.has(name)) throw missing();
      return {size: files.get(name).length};
    },
    readSync(id, buffer) {
      fault('read');
      const bytes = files.get(handles.get(id));
      new Uint8Array(buffer).set(bytes);
      return bytes.length;
    },
    writeSync(id, buffer) {
      assert.ok(buffer instanceof ArrayBuffer, 'writeSync must receive a standalone ArrayBuffer');
      fault('write');
      const bytes = Buffer.from(new Uint8Array(buffer));
      files.set(handles.get(id), bytes);
      return failures.has('shortWrite') ? bytes.length - 1 : bytes.length;
    },
    fsyncSync() { fault('fsync'); },
    renameSync(from, to) { fault('rename'); files.set(to, files.get(from)); files.delete(from); },
    unlinkSync(name) { calls.push(['unlink', name]); fault('unlink'); if (!files.delete(name)) throw missing(); },
  };
  const huks = {
    async generateKeyItem() { throw new Error('HomeCardStore must not generate HUKS keys'); },
    async initSession() { throw new Error('HomeCardStore must not encrypt/decrypt widgets with HUKS'); },
    async deleteKeyItem(alias) {
      calls.push(['deleteKey', alias]);
      fault('deleteKey');
      if (!legacyKeys.delete(alias)) {
        const error = new Error('key missing');
        error.code = 12000011;
        throw error;
      }
    },
  };
  function processStore() {
    const channels = new Map();
    const modules = new Map();
    function load(name) {
      if (modules.has(name)) return modules.get(name);
      const module = {exports: {}};
      const text = ts.transpileModule(fs.readFileSync(path.join(sourceRoot, `${name}.ets`), 'utf8'), {
        compilerOptions: {module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2021},
      }).outputText;
      vm.runInNewContext(text, {module, exports: module.exports, console, Uint8Array, ArrayBuffer, TextEncoder, TextDecoder,
        require(dep) {
          if (dep.startsWith('./')) return load(dep.slice(2));
          if (dep === '@kit.CoreFileKit') return {fileIo};
          if (dep === '@kit.UniversalKeystoreKit') return {huks};
          if (dep === '@kit.ArkData') throw new Error('HomeCardStore must not import ArkData Preferences');
          if (dep === '@kit.CryptoArchitectureKit') throw new Error('HomeCardStore must not import CryptoArchitectureKit');
          if (dep === '@kit.ArkTS') return {util: {
            generateRandomUUID: () => crypto.randomUUID(),
            TextEncoder: class {
              encodeInto(raw) {
                const encoded = new TextEncoder().encode(raw);
                if (!subarrayEncode) return encoded;
                // 构造带前后填充字节的 subarray，验证 writeBytes 必须切片而非整块写 data.buffer。
                const backing = new Uint8Array(encoded.length + 17);
                backing.fill(0x58);
                backing.set(encoded, 7);
                return backing.subarray(7, 7 + encoded.length);
              }
            },
            TextDecoder: class {
              decodeWithStream(bytes) { return new TextDecoder('utf-8', {fatal: true}).decode(bytes); }
            },
          }};
          if (dep === '@kit.FormKit') return {
            FormExtensionAbility: class { context = context; },
            formInfo: {FormParam: {IDENTITY_KEY: 'id'}},
            formBindingData: {createFormBindingData: value => value},
            formProvider: {
              async getPublishedFormInfoById(id) { return {name: id === 'week' ? 'home_card_week' : 'home_card_up_next'}; },
              ...(runningForms !== undefined ? {
                async getPublishedRunningFormInfos() { return runningForms; },
              } : {}),
              async updateForm(id, value) { calls.push(['updateForm', id, value]); },
              async setFormNextRefreshTime(id, minutes) { calls.push(['refreshTime', id, minutes]); },
            },
          };
          if (dep === '@ohos/flutter_ohos') return {MethodChannel: class {
            constructor(messenger, id) { channels.set(id, this); }
            setMethodCallHandler(handler) { this.handler = handler; }
            invokeMethod(method, value) { calls.push(['callback', method, value]); }
          }};
          throw new Error(`unhandled ${dep}`);
        }});
      modules.set(name, module.exports);
      return module.exports;
    }
    const store = load('HomeCardStore');
    store.createAbility = () => new (load('HomeCardFormAbility').default)();
    store.createPlugin = () => {
      const plugin = new (load('HomeCardPlugin').default)(context);
      plugin.onAttachedToEngine({getBinaryMessenger() { return {}; }});
      return {
        invoke(channel, method, args = {}) {
          return new Promise(resolve => channels.get(channel).handler.onMethodCall({
            method,
            args: new Map(Object.entries(args)),
            argument(key) { return args[key]; },
          }, {
            success(value) { resolve({success: value}); },
            error(code) { resolve({error: code}); },
            notImplemented() { resolve({notImplemented: true}); },
          }));
        },
      };
    };
    return store;
  }
  return {processStore, files, dirs, calls, failures, legacyKeys, maxLocks: () => maxLocks};
}

test('stores pure JSON under filesDir/UBAA with exact ArrayBuffer slicing and zero HUKS/ArkData', async () => {
  const h = harness({subarrayEncode: true});
  const store = h.processStore();
  const formStore = h.processStore();
  h.files.set(legacyEncPath, Buffer.from('legacy-enc'));
  h.files.set(`${legacyEncPath}.tmp`, Buffer.from('legacy-tmp'));
  h.files.set(legacyFormsPrefsPath, Buffer.from('legacy-prefs'));
  h.files.set(`${legacyFormsPrefsPath}.bak`, Buffer.from('legacy-prefs-bak'));
  h.files.set(`${legacyFormsPrefsPath}.lock`, Buffer.from('legacy-prefs-lock'));
  h.legacyKeys.add('ubaa.schedule.widgets.v1');

  const scope = await store.begin(context, fixture.owner);
  assert.equal(h.files.has(legacyEncPath), false);
  assert.equal(h.files.has(`${legacyEncPath}.tmp`), false);
  assert.equal(h.files.has(legacyFormsPrefsPath), false);
  assert.equal(h.files.has(`${legacyFormsPrefsPath}.bak`), false);
  assert.equal(h.files.has(`${legacyFormsPrefsPath}.lock`), false);
  assert.equal(h.legacyKeys.has('ubaa.schedule.widgets.v1'), false);

  const twoWeekSnapshot = structuredClone(fixture);
  const firstWeek = twoWeekSnapshot.semesters[0].weeks[0];
  twoWeekSnapshot.semesters[0].weeks.push({...firstWeek, number: firstWeek.number + 1, start: '2026-11-23', end: '2026-11-29'});
  assert.equal(await store.publish(context, scope, JSON.stringify(twoWeekSnapshot)), true);
  assert.equal(h.files.has(snapshotFilePath), true);
  const parsed = JSON.parse(h.files.get(snapshotFilePath).toString('utf8'));
  assert.equal(parsed.owner, fixture.owner);
  assert.equal(parsed.scope, scope);
  assert.equal(parsed.snapshot.owner, fixture.owner);

  await formStore.rememberForm(context, 'week');
  await formStore.changeWeek(context, 'week', 1, fixture.dayStart);
  const formsParsed = JSON.parse(h.files.get(formsFilePath).toString('utf8'));
  assert.deepEqual(formsParsed.ids, ['week']);
  assert.equal(formsParsed.weeks[0].week, firstWeek.number + 1);

  const view = await formStore.readViewData(context, 'week', fixture.dayStart);
  assert.equal(view.week.hasCourses, true);
  assert.equal(view.week.index, 1);
});

test('independent process modules serialize begin/publish/revoke under the same flock and reject old scopes', async () => {
  const h = harness();
  const a = h.processStore();
  const b = h.processStore();
  const old = await a.begin(context, fixture.owner);
  const results = await Promise.all([
    a.publish(context, old, JSON.stringify(fixture)),
    b.begin(context, null),
    a.publish(context, old, JSON.stringify(fixture)),
  ]);
  assert.deepEqual(results.map((value, index) => index === 1 ? typeof value : value), [true, 'string', false]);
  assert.equal(h.maxLocks(), 1);
  assert.equal(h.files.has(snapshotFilePath), false);
});

test('cross-process form state file never resurrects cleared choices or loses form IDs', async () => {
  const h = harness();
  const a = h.processStore();
  const b = h.processStore();
  const snapshot = structuredClone(fixture);
  const first = snapshot.semesters[0].weeks[0];
  snapshot.semesters[0].weeks.push({...first, number: first.number + 1, start: '2026-11-23', end: '2026-11-29'});
  const scope = await a.begin(context, fixture.owner);
  await a.publish(context, scope, JSON.stringify(snapshot));
  await a.rememberForm(context, 'a');
  await b.rememberForm(context, 'b');
  assert.deepEqual(Array.from(await a.formIds(context)), ['a', 'b']);
  await a.changeWeek(context, 'a', 1, 1794758400);
  assert.equal((await b.readViewData(context, 'a', 1794758400)).week.index, 1);
  await a.begin(context, null);
  // 退出后快照已删除，翻周不得复活周次选择，且已登记卡片 ID 保留。
  await b.changeWeek(context, 'b', 1, 1794758400);
  const forms = JSON.parse(h.files.get(formsFilePath).toString('utf8'));
  assert.deepEqual(forms.weeks, []);
  assert.deepEqual(Array.from(await a.formIds(context)), ['a', 'b']);
});

test('write failure preserves old JSON snapshot and removes temporary data', async () => {
  const h = harness();
  const store = h.processStore();
  const scope = await store.begin(context, fixture.owner);
  const previous = Buffer.from(h.files.get(snapshotFilePath));
  for (const error of ['write', 'shortWrite', 'rename', 'fsync']) {
    h.failures.add(error);
    await assert.rejects(store.publish(context, scope, JSON.stringify(fixture)));
    assert.deepEqual(h.files.get(snapshotFilePath), previous);
    assert.equal(h.files.has(`${snapshotFilePath}.tmp`), false);
    h.failures.delete(error);
  }
});

test('atomic week changes cannot restore choices after concurrent logout', async () => {
  const h = harness();
  const a = h.processStore();
  const b = h.processStore();
  const snapshot = structuredClone(fixture);
  const first = snapshot.semesters[0].weeks[0];
  snapshot.semesters[0].weeks.push({...first, number: first.number + 1, start: '2026-11-23', end: '2026-11-29'});
  const scope = await a.begin(context, fixture.owner);
  await a.publish(context, scope, JSON.stringify(snapshot));
  await a.changeWeek(context, 'a', 1, 1794758400);
  assert.equal((await b.readViewData(context, 'a', 1794758400)).week.index, 1);
  await Promise.all([a.begin(context, null), b.changeWeek(context, 'a', 1, 1794758400)]);
  const forms = JSON.parse(h.files.get(formsFilePath).toString('utf8'));
  assert.deepEqual(forms.weeks, []);
});

test('same owner begin preserves snapshot but invalidates old scope; owner switch clears choices', async () => {
  const h = harness();
  const store = h.processStore();
  const snapshot = structuredClone(fixture);
  const first = snapshot.semesters[0].weeks[0];
  snapshot.semesters[0].weeks.push({...first, number: first.number + 1, start: '2026-11-23', end: '2026-11-29'});
  const old = await store.begin(context, fixture.owner);
  await store.publish(context, old, JSON.stringify(snapshot));
  const fresh = await store.begin(context, fixture.owner);
  assert.notEqual(old, fresh);
  assert.equal(await store.publish(context, old, JSON.stringify(snapshot)), false);
  assert.equal((await store.readViewData(context, undefined, 1794758400)).week.hasCourses, true);
  await store.changeWeek(context, 'a', 1, 1794758400);
  assert.equal((await store.readViewData(context, 'a', 1794758400)).week.index, 1);
  await store.begin(context, 'other-synthetic');
  const forms = JSON.parse(h.files.get(formsFilePath).toString('utf8'));
  assert.deepEqual(forms.weeks, []);
  assert.equal((await store.readViewData(context, undefined, 1794758400)).week.hasCourses, false);
});

test('oversized multibyte snapshots leave prior JSON state untouched', async () => {
  const h = harness();
  const store = h.processStore();
  const scope = await store.begin(context, fixture.owner);
  const previous = Buffer.from(h.files.get(snapshotFilePath));
  const snapshot = structuredClone(fixture);
  snapshot.semesters[0].name = '\u4e00'.repeat(1500000);
  await assert.rejects(store.publish(context, scope, JSON.stringify(snapshot)));
  assert.deepEqual(h.files.get(snapshotFilePath), previous);
});

test('real FormAbility awaits real Store registration, atomic week changes and removal', async () => {
  const h = harness();
  const store = h.processStore();
  const snapshot = structuredClone(fixture);
  const first = snapshot.semesters[0].weeks[0];
  snapshot.semesters[0].weeks.push({...first, number: first.number + 1, start: '2026-11-23', end: '2026-11-29'});
  const scope = await store.begin(context, fixture.owner);
  await store.publish(context, scope, JSON.stringify(snapshot));
  const ability = store.createAbility();
  ability.onAddForm({parameters: {id: 'form-a'}});
  await new Promise(resolve => setImmediate(resolve));
  assert.deepEqual(Array.from(await store.formIds(context)), ['form-a']);
  assert.ok(h.calls.some(call => call[0] === 'updateForm' && call[1] === 'form-a'));
  await store.changeWeek(context, 'form-a', 1, 1794758400);
  assert.equal(JSON.parse(h.files.get(formsFilePath).toString('utf8')).weeks.length, 1);
  ability.onFormEvent('form-a', 'week:0');
  await new Promise(resolve => setImmediate(resolve));
  assert.deepEqual(JSON.parse(h.files.get(formsFilePath).toString('utf8')).weeks, []);
  ability.onConfigurationUpdate({});
  await new Promise(resolve => setImmediate(resolve));
  ability.onRemoveForm('form-a');
  await new Promise(resolve => setImmediate(resolve));
  assert.deepEqual(Array.from(await store.formIds(context)), []);

  // 升级后旧卡片不会重触发 onAddForm，首次 update/event 必须自注册。
  ability.onUpdateForm('form-legacy-update');
  await new Promise(resolve => setImmediate(resolve));
  ability.onFormEvent('form-legacy-event', 'week:0');
  await new Promise(resolve => setImmediate(resolve));
  assert.deepEqual(Array.from(await store.formIds(context)), ['form-legacy-update', 'form-legacy-event']);
});

test('failed system lock never falls back to unprotected storage', async () => {
  const h = harness();
  const store = h.processStore();
  h.failures.add('lock');
  await assert.rejects(store.begin(context, fixture.owner));
  assert.equal(h.files.has(snapshotFilePath), false);
  h.failures.delete('lock');
  await store.begin(context, fixture.owner);
});

test('begin(null) is idempotent for missing files, cleans legacy artifacts, and propagates unlink failures', async () => {
  const h = harness();
  const store = h.processStore();
  h.legacyKeys.add('ubaa.schedule.widgets.v1');
  h.files.set(legacyEncPath, Buffer.from('legacy'));
  h.files.set(legacyFormsPrefsPath, Buffer.from('legacy-prefs'));
  h.files.set(`${legacyFormsPrefsPath}.bak`, Buffer.from('legacy-prefs-bak'));
  h.files.set(`${legacyFormsPrefsPath}.lock`, Buffer.from('legacy-prefs-lock'));
  await store.begin(context, null);
  assert.equal(h.legacyKeys.has('ubaa.schedule.widgets.v1'), false);
  assert.equal(h.files.has(legacyEncPath), false);
  assert.equal(h.files.has(legacyFormsPrefsPath), false);
  assert.equal(h.files.has(`${legacyFormsPrefsPath}.bak`), false);
  assert.equal(h.files.has(`${legacyFormsPrefsPath}.lock`), false);
  await store.begin(context, null);

  await store.begin(context, fixture.owner);
  h.failures.add('unlink');
  await assert.rejects(store.begin(context, null), /snapshot revoke failed/);
  h.failures.delete('unlink');
  await store.begin(context, null);
  assert.equal(h.files.has(snapshotFilePath), false);
});

test('a failed replacement begin revokes the previous scope instead of leaving it live', async () => {
  const h = harness();
  const store = h.processStore();
  const old = await store.begin(context, fixture.owner);
  h.failures.add('rename');
  await assert.rejects(store.begin(context, fixture.owner));
  h.failures.delete('rename');
  assert.equal(h.files.has(snapshotFilePath), false);
  assert.equal(await store.publish(context, old, JSON.stringify(fixture)), false);
});

test('missing and corrupted JSON produce distinct user states', async () => {
  const h = harness();
  const store = h.processStore();
  assert.equal((await store.readViewData(context)).upNext.state, 'missing');
  h.dirs.add('/application/UBAA');
  h.files.set(snapshotFilePath, Buffer.from('{corrupt'));
  const view = await store.readViewData(context);
  assert.equal(view.upNext.state, 'needsUpdate');
  assert.equal(view.week.state, 'needsUpdate');
});

test('real Plugin and Store publish to registered forms, clear choices on logout, and surface errors', async () => {
  const h = harness();
  const main = h.processStore();
  const form = h.processStore();
  const snapshot = structuredClone(fixture);
  const first = snapshot.semesters[0].weeks[0];
  snapshot.semesters[0].weeks.push({...first, number: first.number + 1, start: '2026-11-23', end: '2026-11-29'});
  await form.rememberForm(context, 'small');
  await form.rememberForm(context, 'week');
  const plugin = main.createPlugin();
  const channel = 'cn.edu.buaa.ubaa/schedule-widgets';
  const opened = await plugin.invoke(channel, 'begin', {owner: fixture.owner});
  assert.equal(typeof opened.success, 'string');
  h.calls.length = 0;
  assert.deepEqual(await plugin.invoke(channel, 'publish', {
    scope: opened.success, snapshot,
  }), {success: null});
  const updates = h.calls.filter(call => call[0] === 'updateForm');
  assert.deepEqual(updates.map(call => call[1]), ['small', 'week']);
  assert.equal(updates[0][2].week, undefined);
  assert.ok(updates[1][2].week.hasCourses);

  await form.changeWeek(context, 'week', 1, fixture.dayStart);
  assert.equal(JSON.parse(h.files.get(formsFilePath).toString('utf8')).weeks.length, 1);
  h.files.set(`${snapshotFilePath}.tmp`, Buffer.from('interrupted'));
  assert.equal(typeof (await plugin.invoke(channel, 'begin', {owner: null})).success, 'string');
  assert.equal(h.files.has(snapshotFilePath), false);
  assert.equal(h.files.has(`${snapshotFilePath}.tmp`), false);
  assert.deepEqual(JSON.parse(h.files.get(formsFilePath).toString('utf8')).weeks, []);
  assert.deepEqual(Array.from(await main.formIds(context)), ['small', 'week']);
  const view = await form.readViewData(context, 'week', fixture.dayStart);
  assert.deepEqual([view.upNext.state, view.today.state, view.todo.state, view.week.state],
    ['missing', 'missing', 'missing', 'missing']);
  assert.deepEqual(await plugin.invoke(channel, 'publish', {
    scope: opened.success, snapshot,
  }), {error: 'widget_storage_failure'});
});

test('Plugin discovers upgraded pinned forms via getPublishedRunningFormInfos even with empty local registry', async () => {
  const h = harness({
    runningForms: [
      {formId: 'upgraded-week', formName: 'home_card_week'},
      {formId: 'upgraded-today', formName: 'home_card_today'},
    ],
  });
  const main = h.processStore();
  const plugin = main.createPlugin();
  const channel = 'cn.edu.buaa.ubaa/schedule-widgets';
  const opened = await plugin.invoke(channel, 'begin', {owner: fixture.owner});
  assert.equal(typeof opened.success, 'string');
  h.calls.length = 0;

  assert.deepEqual(await plugin.invoke(channel, 'publish', {
    scope: opened.success, snapshot: fixture,
  }), {success: null});
  const updates = h.calls.filter(call => call[0] === 'updateForm');
  assert.deepEqual(updates.map(call => call[1]), ['upgraded-week', 'upgraded-today']);
  assert.ok(updates[0][2].week?.hasCourses);
  assert.equal(updates[0][2].today, undefined);
  assert.ok(updates[1][2].today !== undefined);
  assert.equal(updates[1][2].week, undefined);

  // 退出登录也能主动刷新升级前已固定的卡片。
  h.calls.length = 0;
  assert.equal(typeof (await plugin.invoke(channel, 'begin', {owner: null})).success, 'string');
  const logoutUpdates = h.calls.filter(call => call[0] === 'updateForm');
  assert.deepEqual(logoutUpdates.map(call => call[1]), ['upgraded-week', 'upgraded-today']);
  assert.equal(logoutUpdates[0][2].week.state, 'missing');
  assert.equal(logoutUpdates[1][2].today.state, 'missing');
});
