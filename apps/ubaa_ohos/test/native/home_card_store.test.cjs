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
const context = {filesDir: '/module', getApplicationContext() { return {filesDir: '/application'}; }};

function harness() {
  const files = new Map();
  const disk = new Map();
  const handles = new Map();
  const sessions = new Map();
  const calls = [];
  const failures = new Set();
  let key;
  let fd = 0;
  let lockTail = Promise.resolve();
  let activeLocks = 0;
  let maxLocks = 0;
  function fault(name) {
    if (failures.has(`${name}:null`)) throw null;
    if (failures.has(name)) throw new Error(name);
  }
  function missing() { const error = new Error('missing'); error.code = 13900002; return error; }
  const fileIo = {
    OpenMode: {READ_ONLY: 1, READ_WRITE: 2, CREATE: 4, TRUNC: 8},
    openSync(name, mode) {
      if (!files.has(name) && !(mode & 4)) throw missing();
      if (mode & 4 && !files.has(name) || mode & 8) files.set(name, Buffer.alloc(0));
      const file = {fd: ++fd, async lock(exclusive) {
        assert.equal(exclusive, true);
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
    accessSync(name) { fault('read'); return files.has(name); },
    statSync(name) { fault('read'); if (!files.has(name)) throw missing(); return {size: files.get(name).length}; },
    readSync(id, buffer) { fault('read'); const bytes = files.get(handles.get(id)); new Uint8Array(buffer).set(bytes); return bytes.length; },
    writeSync(id, buffer) { fault('write'); const bytes = Buffer.from(buffer); files.set(handles.get(id), bytes); return failures.has('shortWrite') ? bytes.length - 1 : bytes.length; },
    fsyncSync() { fault('fsync'); },
    renameSync(from, to) { fault('rename'); files.set(to, files.get(from)); files.delete(from); },
    unlinkSync(name) { calls.push(['unlink', name]); fault('unlink'); if (!files.delete(name)) throw missing(); },
  };
  const huks = {
    HuksTag: {HUKS_TAG_PURPOSE: 1, HUKS_TAG_NONCE: 2, HUKS_TAG_ASSOCIATED_DATA: 3, HUKS_TAG_AE_TAG: 4},
    HuksKeyAlg: {}, HuksKeySize: {}, HuksKeyPadding: {}, HuksCipherMode: {},
    HuksKeyPurpose: {HUKS_KEY_PURPOSE_ENCRYPT: 1, HUKS_KEY_PURPOSE_DECRYPT: 2},
    async isKeyItemExist() {
      fault('keyExists');
      if (key === undefined) { const error = new Error('key missing'); error.code = 12000011; throw error; }
      return true;
    },
    async generateKeyItem() { calls.push(['generate']); fault('generate'); key = crypto.randomBytes(32); },
    async deleteKeyItem() {
      calls.push(['deleteKey']); fault('deleteKey');
      if (key === undefined) { const error = new Error('key missing'); error.code = 12000011; throw error; }
      key = undefined;
    },
    async initSession(alias, options) {
      assert.equal(options.inData, undefined, 'init must not include inData');
      fault('init');
      const prop = tag => options.properties.find(p => p.tag === tag)?.value;
      const encrypt = prop(1) === 1;
      calls.push(['init', encrypt ? 'encrypt' : 'decrypt']);
      const cipher = encrypt ? crypto.createCipheriv('aes-256-gcm', key, prop(2)) : crypto.createDecipheriv('aes-256-gcm', key, prop(2));
      cipher.setAAD(prop(3));
      if (!encrypt) cipher.setAuthTag(prop(4));
      const handle = ++fd;
      sessions.set(handle, {cipher, encrypt});
      return {handle};
    },
    async updateSession(handle, options) {
      assert.ok(options.inData.length <= 16384);
      calls.push(['update', options.inData.length]);
      fault('update');
      return {outData: sessions.get(handle).cipher.update(options.inData)};
    },
    async finishSession(handle, options) {
      assert.ok(options.inData instanceof Uint8Array);
      assert.equal(options.inData.length, 0, 'finish must carry empty inData');
      fault('finish');
      const session = sessions.get(handle);
      const final = session.cipher.final();
      sessions.delete(handle);
      if (session.encrypt) return {outData: Buffer.concat([final, session.cipher.getAuthTag()])};
      return final.length === 0 ? undefined : {outData: final};
    },
    async abortSession(handle, options) {
      assert.equal(options.inData, undefined, 'abort must not include inData');
      calls.push(['abort']); sessions.delete(handle);
    },
  };
  function processStore() {
    const cache = new Map();
    const channels = new Map();
    const preferences = {
      async removePreferencesFromCache(ctx, name) { fault('cache'); cache.delete(name); },
      getPreferencesSync(ctx, options) {
        if (!cache.has(options.name)) cache.set(options.name, new Map(disk.get(options.name) ?? []));
        const values = cache.get(options.name);
        return {getSync(k, fallback) { return values.get(k) ?? fallback; }, putSync(k, value) { values.set(k, value); },
          async flush() { calls.push(['flush']); await Promise.resolve(); fault('flush'); disk.set(options.name, new Map(values)); }};
      },
    };
    const modules = new Map();
    function load(name) {
      if (modules.has(name)) return modules.get(name);
      const module = {exports: {}};
      const text = ts.transpileModule(fs.readFileSync(path.join(sourceRoot, `${name}.ets`), 'utf8'), {
        compilerOptions: {module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2021},
      }).outputText;
      vm.runInNewContext(text, {module, exports: module.exports, console, Uint8Array, ArrayBuffer, TextEncoder, TextDecoder,
        require(name) {
          if (name.startsWith('./')) return load(name.slice(2));
          if (name === '@kit.CoreFileKit') return {fileIo};
          if (name === '@kit.ArkData') return {preferences};
          if (name === '@kit.UniversalKeystoreKit') return {huks};
          if (name === '@kit.CryptoArchitectureKit') return {cryptoFramework: {createRandom: () => ({generateRandomSync: size => ({data: crypto.randomBytes(size)})})}};
          if (name === '@kit.ArkTS') return {util: {generateRandomUUID: () => crypto.randomUUID(), TextEncoder: class {encodeInto(text) {return new TextEncoder().encode(text);}}, TextDecoder: class {decodeWithStream(bytes) {return new TextDecoder('utf-8', {fatal: true}).decode(bytes);}}}};
          if (name === '@kit.FormKit') return {
            FormExtensionAbility: class { context = context; },
            formInfo: {FormParam: {IDENTITY_KEY: 'id'}},
            formBindingData: {createFormBindingData: value => value},
            formProvider: {
              async getPublishedFormInfoById(id) { return {name: id === 'week' ? 'home_card_week' : 'home_card_up_next'}; },
              async updateForm(id, value) { calls.push(['updateForm', id, value]); },
              async setFormNextRefreshTime(id, minutes) { calls.push(['refreshTime', id, minutes]); },
            },
          };
          if (name === '@ohos/flutter_ohos') return {MethodChannel: class {
            constructor(messenger, id) { channels.set(id, this); }
            setMethodCallHandler(handler) { this.handler = handler; }
            invokeMethod(method, value) { calls.push(['callback', method, value]); }
          }};
          throw new Error(`unhandled ${name}`);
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
  return {processStore, files, disk, calls, failures, maxLocks: () => maxLocks,
    hasKey: () => key !== undefined};
}

test('real store encrypts large snapshots in 16 KiB updates and preserves envelope', async () => {
  const h = harness(); const store = h.processStore(); const formStore = h.processStore();
  const scope = await store.begin(context, fixture.owner);
  const snapshot = structuredClone(fixture);
  const semester = snapshot.semesters[0];
  const seed = semester.weeks[0];
  const day = (offset) => new Date(Date.parse(`${seed.start}T00:00:00Z`) + offset * 86400000)
    .toISOString().slice(0, 10);
  semester.weeks = Array.from({length: 20}, (_, week) => ({
    ...seed,
    number: week + 1,
    start: day(week * 7),
    end: day(week * 7 + 6),
    courses: Array.from({length: 35}, (_, index) => ({
      ...seed.courses[0],
      name: `虚构课程-${week + 1}-${index + 1}`,
      day: index % 7 + 1,
      begin: Math.floor(index / 7) * 2 + 1,
      end: Math.floor(index / 7) * 2 + 2,
    })),
  }));
  const json = JSON.stringify(snapshot);
  assert.ok(Buffer.byteLength(json, 'utf8') > 100 * 1024);
  h.calls.length = 0;
  assert.equal(await store.publish(context, scope, json), true);
  const bytes = h.files.get('/application/schedule-widgets.enc');
  assert.equal(bytes[0], 1);
  assert.ok(!bytes.includes(Buffer.from('虚构课程-1-1')));
  const start = h.calls.findIndex(call => call[0] === 'init' && call[1] === 'encrypt');
  assert.ok(start >= 0);
  const end = h.calls.findIndex((call, index) => index > start && call[0] === 'init');
  assert.ok(end > start);
  const chunks = h.calls.slice(start + 1, end).filter(call => call[0] === 'update').map(call => call[1]);
  const plaintextBytes = bytes.length - 29;
  assert.deepEqual(chunks, Array.from({length: Math.ceil(plaintextBytes / 16384)},
    (_, index) => Math.min(16384, plaintextBytes - index * 16384)));
  const view = await formStore.readViewData(context, undefined, fixture.dayStart);
  assert.equal(view.week.hasCourses, true);
  assert.equal(view.week.weekCount, 20);
  assert.equal(view.week.rows[0].cells[0].title, '虚构课程-1-1');
});

test('independent process modules serialize begin/publish/revoke and reject old scopes', async () => {
  const h = harness(); const a = h.processStore(); const b = h.processStore();
  const old = await a.begin(context, fixture.owner);
  const results = await Promise.all([a.publish(context, old, JSON.stringify(fixture)), b.begin(context, null), a.publish(context, old, JSON.stringify(fixture))]);
  assert.deepEqual(results.map((value, index) => index === 1 ? typeof value : value), [true, 'string', false]);
  assert.equal(h.maxLocks(), 1);
  assert.equal(h.files.has('/application/schedule-widgets.enc'), false);
});

test('independent preferences caches never resurrect cleared choices or lose form IDs', async () => {
  const h = harness(); const a = h.processStore(); const b = h.processStore();
  await a.rememberForm(context, 'a');
  await b.rememberForm(context, 'b');
  assert.deepEqual(Array.from(await a.formIds(context)), ['a', 'b']);
  await a.saveWeekChoice(context, 'a', {anchor: '2026-11-16', week: 2, term: 'synthetic'});
  assert.equal((await b.readWeekChoice(context, 'a')).week, 2);
  await a.begin(context, null);
  await b.saveWeekChoice(context, 'b', {anchor: '2026-11-16', week: 3});
  assert.equal(await a.readWeekChoice(context, 'a'), undefined);
});

test('revoke attempts all cleanup and propagates failures', async () => {
  const h = harness(); const store = h.processStore();
  await store.begin(context, fixture.owner);
  h.files.set('/application/schedule-widgets.enc.tmp', Buffer.from('temporary'));
  h.failures.add('flush'); h.failures.add('deleteKey');
  await assert.rejects(store.begin(context, null));
  assert.ok(h.calls.some(call => call[0] === 'deleteKey'));
  assert.equal(h.files.has('/application/schedule-widgets.enc'), false);
  assert.equal(h.files.has('/application/schedule-widgets.enc.tmp'), false);
});

test('an unclassified key deletion failure still attempts file cleanup', async () => {
  const h = harness(); const store = h.processStore();
  await store.begin(context, fixture.owner);
  h.failures.add('deleteKey:null');
  await assert.rejects(store.revoke(context), /snapshot revoke failed/);
  assert.equal(h.files.has('/application/schedule-widgets.enc'), false);
});

test('corrupt previous state is revoked before key rotation and preference reset', async () => {
  const h = harness(); const store = h.processStore();
  await store.begin(context, fixture.owner);
  h.files.set('/application/schedule-widgets.enc', Buffer.from('corrupt'));
  h.calls.length = 0;
  await store.begin(context, fixture.owner);
  assert.ok(h.calls.findIndex(call => call[0] === 'deleteKey') < h.calls.findIndex(call => call[0] === 'generate'));
  assert.ok(h.calls.some(call => call[0] === 'deleteKey'));
});

test('write failure preserves old encrypted snapshot and removes temporary data', async () => {
  const h = harness(); const store = h.processStore();
  const scope = await store.begin(context, fixture.owner);
  const previous = Buffer.from(h.files.get('/application/schedule-widgets.enc'));
  for (const error of ['write', 'shortWrite', 'rename', 'fsync']) {
    h.failures.add(error);
    await assert.rejects(store.publish(context, scope, JSON.stringify(fixture)));
    assert.deepEqual(h.files.get('/application/schedule-widgets.enc'), previous);
    assert.equal(h.files.has('/application/schedule-widgets.enc.tmp'), false);
    h.failures.delete(error);
  }
});

test('stream failure aborts without plaintext and queue remains usable', async () => {
  const h = harness(); const store = h.processStore();
  h.failures.add('update');
  await assert.rejects(store.begin(context, fixture.owner));
  assert.ok(h.calls.some(call => call[0] === 'abort'));
  h.failures.delete('update');
  await store.begin(context, fixture.owner);
});

test('key existence and non-missing file errors are not treated as absence', async () => {
  const h = harness(); const store = h.processStore();
  h.failures.add('keyExists');
  await assert.rejects(store.begin(context, fixture.owner));
  assert.ok(!h.calls.some(call => call[0] === 'generate'));
});

test('non-missing read errors force revocation rather than preserving old state', async () => {
  const h = harness(); const store = h.processStore();
  await store.begin(context, fixture.owner);
  h.failures.add('read');
  await assert.rejects(store.begin(context, fixture.owner));
  assert.ok(h.calls.some(call => call[0] === 'deleteKey'));
});

test('failed key existence query still attempts key destruction during revoke', async () => {
  const h = harness(); const store = h.processStore();
  await store.begin(context, fixture.owner);
  h.failures.add('keyExists');
  await store.revoke(context);
  assert.ok(h.calls.some(call => call[0] === 'deleteKey'));
  assert.equal(h.files.has('/application/schedule-widgets.enc'), false);
});

test('atomic week changes cannot restore choices after concurrent logout', async () => {
  const h = harness(); const a = h.processStore(); const b = h.processStore();
  const snapshot = structuredClone(fixture);
  const first = snapshot.semesters[0].weeks[0];
  snapshot.semesters[0].weeks.push({...first, number: first.number + 1, start: '2026-11-23', end: '2026-11-29'});
  const scope = await a.begin(context, fixture.owner);
  await a.publish(context, scope, JSON.stringify(snapshot));
  await a.changeWeek(context, 'a', 1, 1794758400);
  assert.equal((await b.readWeekChoice(context, 'a')).week, first.number + 1);
  await Promise.all([a.revoke(context), b.changeWeek(context, 'a', 1, 1794758400)]);
  assert.equal(await a.readWeekChoice(context, 'a'), undefined);
});

test('same owner begin preserves snapshot but invalidates old scope; owner switch clears choices', async () => {
  const h = harness(); const store = h.processStore();
  const old = await store.begin(context, fixture.owner);
  await store.publish(context, old, JSON.stringify(fixture));
  const fresh = await store.begin(context, fixture.owner);
  assert.notEqual(old, fresh);
  assert.equal(await store.publish(context, old, JSON.stringify(fixture)), false);
  assert.equal((await store.readViewData(context, undefined, 1794758400)).week.hasCourses, true);
  await store.saveWeekChoice(context, 'a', {anchor: '2026-11-16', week: 2});
  await store.begin(context, 'other-synthetic');
  assert.equal(await store.readWeekChoice(context, 'a'), undefined);
  assert.equal((await store.readViewData(context, undefined, 1794758400)).week.hasCourses, false);
});

test('preferences flush failures propagate and failed instances are discarded on next read', async () => {
  const h = harness(); const store = h.processStore();
  h.failures.add('flush');
  await assert.rejects(store.rememberForm(context, 'not-persisted'));
  h.failures.delete('flush');
  assert.deepEqual(Array.from(await store.formIds(context)), []);
  await store.rememberForm(context, 'persisted');
  assert.deepEqual(Array.from(await store.formIds(context)), ['persisted']);
});

test('oversized multibyte snapshots leave prior encrypted state untouched', async () => {
  const h = harness(); const store = h.processStore();
  const scope = await store.begin(context, fixture.owner);
  const previous = Buffer.from(h.files.get('/application/schedule-widgets.enc'));
  const snapshot = structuredClone(fixture);
  snapshot.semesters[0].name = '\u4e00'.repeat(1500000);
  await assert.rejects(store.publish(context, scope, JSON.stringify(snapshot)));
  assert.deepEqual(h.files.get('/application/schedule-widgets.enc'), previous);
});

test('real FormAbility awaits real Store registration, atomic week changes and removal', async () => {
  const h = harness(); const store = h.processStore();
  const scope = await store.begin(context, fixture.owner);
  await store.publish(context, scope, JSON.stringify(fixture));
  const ability = store.createAbility();
  ability.onAddForm({parameters: {id: 'form-a'}});
  await new Promise(resolve => setImmediate(resolve));
  assert.deepEqual(Array.from(await store.formIds(context)), ['form-a']);
  assert.ok(h.calls.some(call => call[0] === 'updateForm' && call[1] === 'form-a'));
  await store.saveWeekChoice(context, 'form-a', {anchor: '2026-11-16', week: 2});
  ability.onFormEvent('form-a', 'week:0');
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(await store.readWeekChoice(context, 'form-a'), undefined);
  ability.onConfigurationUpdate({});
  await new Promise(resolve => setImmediate(resolve));
  ability.onRemoveForm('form-a');
  await new Promise(resolve => setImmediate(resolve));
  assert.deepEqual(Array.from(await store.formIds(context)), []);
});

test('unsupported or failed system lock never falls back to unprotected storage', async () => {
  const h = harness(); const store = h.processStore();
  h.failures.add('lock');
  await assert.rejects(store.begin(context, fixture.owner));
  assert.ok(!h.calls.some(call => call[0] === 'generate' || call[0] === 'flush'));
  h.failures.delete('lock');
  await store.begin(context, fixture.owner);
});

test('revoke is idempotent for missing key/files but file removal failures remain visible', async () => {
  const h = harness(); const store = h.processStore();
  await store.revoke(context);
  await store.revoke(context);
  await store.begin(context, fixture.owner);
  h.failures.add('unlink');
  h.calls.length = 0;
  await assert.rejects(store.revoke(context));
  assert.equal(h.calls.filter(call => call[0] === 'unlink').length, 2);
  assert.ok(h.calls.some(call => call[0] === 'deleteKey'));
});

test('a failed replacement begin revokes the previous scope instead of leaving it live', async () => {
  const h = harness(); const store = h.processStore();
  const old = await store.begin(context, fixture.owner);
  h.failures.add('rename');
  await assert.rejects(store.begin(context, fixture.owner));
  h.failures.delete('rename');
  assert.equal(h.files.has('/application/schedule-widgets.enc'), false);
  assert.equal(await store.publish(context, old, JSON.stringify(fixture)), false);
});

test('missing and corrupted encrypted data produce distinct user states', async () => {
  const h = harness(); const store = h.processStore();
  assert.equal((await store.readViewData(context)).upNext.state, 'missing');
  h.files.set('/application/schedule-widgets.enc', Buffer.from('corrupt'));
  const view = await store.readViewData(context);
  assert.equal(view.upNext.state, 'needsUpdate');
  assert.equal(view.week.state, 'needsUpdate');
});

test('batch refresh decrypts once and small card bindings exclude the week data', async () => {
  const h = harness(); const store = h.processStore();
  const scope = await store.begin(context, fixture.owner);
  await store.publish(context, scope, JSON.stringify(fixture));
  h.calls.length = 0;
  const views = await store.readViews(context, ['a', 'b'], 1794758400,
    ['home_card_up_next', 'home_card_today']);
  const reads = h.calls.filter(call => call[0] === 'init' && call[1] === 'decrypt').length;
  assert.equal(reads, 1);
  const binding = store.binding(views[0], 'home_card_up_next');
  assert.ok(binding.upNext.hasPrimary);
  assert.equal(binding.week, undefined);
  assert.equal(binding.today, undefined);
  assert.equal(binding.dark, undefined);
});

test('real Plugin and Store publish to newly registered forms and expose revoke failure to Dart', async () => {
  const h = harness(); const main = h.processStore(); const form = h.processStore();
  assert.deepEqual(Array.from(await main.formIds(context)), []);
  await form.rememberForm(context, 'small');
  await form.rememberForm(context, 'week');
  const plugin = main.createPlugin();
  const channel = 'cn.edu.buaa.ubaa/schedule-widgets';
  const opened = await plugin.invoke(channel, 'begin', {owner: fixture.owner});
  assert.equal(typeof opened.success, 'string');
  h.calls.length = 0;
  assert.deepEqual(await plugin.invoke(channel, 'publish', {
    scope: opened.success, snapshot: fixture,
  }), {success: null});
  const updates = h.calls.filter(call => call[0] === 'updateForm');
  assert.deepEqual(updates.map(call => call[1]), ['small', 'week']);
  assert.equal(updates[0][2].week, undefined);
  assert.ok(updates[1][2].week.hasCourses);
  assert.equal(h.calls.filter(call => call[0] === 'init' && call[1] === 'decrypt').length, 3);
  h.failures.add('deleteKey');
  assert.deepEqual(await plugin.invoke(channel, 'begin', {owner: null}), {error: 'widget_storage_failure'});
  h.failures.delete('deleteKey');
  const next = await plugin.invoke(channel, 'begin', {owner: 'other-synthetic'});
  assert.equal(typeof next.success, 'string');
  assert.deepEqual(await plugin.invoke(channel, 'publish', {
    scope: opened.success, snapshot: fixture,
  }), {error: 'widget_storage_failure'});
});

test('begin with no readable owner rotates an orphaned key after failed revoke', async () => {
  const h = harness(); const store = h.processStore();
  await store.begin(context, fixture.owner);
  h.failures.add('deleteKey');
  await assert.rejects(store.revoke(context));
  h.failures.delete('deleteKey');
  h.calls.length = 0;
  await store.begin(context, 'other-synthetic');
  assert.ok(h.calls.some(call => call[0] === 'deleteKey'));
  assert.ok(h.calls.some(call => call[0] === 'generate'));
});

test('logout removes the key, ciphertext and saved week in both process stores', async () => {
  const h = harness();
  const main = h.processStore();
  const form = h.processStore();
  const plugin = main.createPlugin();
  const channel = 'cn.edu.buaa.ubaa/schedule-widgets';
  const {success: scope} = await plugin.invoke(channel, 'begin', {owner: fixture.owner});
  assert.equal(typeof scope, 'string');
  await form.rememberForm(context, 'week');
  assert.deepEqual(await plugin.invoke(channel, 'publish', {scope, snapshot: fixture}), {success: null});
  const week = {anchor: '2026-11-16', term: fixture.semesters[0].term, week: 2};
  await form.saveWeekChoice(context, 'week', week);
  assert.equal((await form.readWeekChoice(context, 'week')).week, 2);
  assert.equal(h.hasKey(), true);
  const path = '/application/schedule-widgets.enc';
  assert.equal(h.files.has(path), true);
  h.files.set(`${path}.tmp`, Buffer.from('synthetic interrupted write'));

  const {success: revokedScope} = await plugin.invoke(channel, 'begin', {owner: null});
  assert.equal(typeof revokedScope, 'string');
  assert.equal(h.hasKey(), false);
  assert.equal(h.files.has(path), false);
  assert.equal(h.files.has(`${path}.tmp`), false);
  assert.equal(await form.readWeekChoice(context, 'week'), undefined);
  assert.equal(await h.processStore().readWeekChoice(context, 'week'), undefined);
  const view = await form.readViewData(context, 'week', fixture.dayStart);
  assert.deepEqual([view.upNext.state, view.today.state, view.todo.state, view.week.state],
    ['missing', 'missing', 'missing', 'missing']);
  assert.deepEqual(Array.from(await main.formIds(context)), ['week']);
  assert.deepEqual(await plugin.invoke(channel, 'publish', {scope, snapshot: fixture}),
    {error: 'widget_storage_failure'});
  assert.equal(h.files.has(path), false);
});
