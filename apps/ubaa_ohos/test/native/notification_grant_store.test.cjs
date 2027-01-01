const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const crypto = require('node:crypto');
const test = require('node:test');
const assert = require('node:assert/strict');
const ts = require(process.env.UBAA_TYPESCRIPT);

const root = path.resolve(__dirname, '../../../..');
const sourceFile = path.join(
  root,
  'apps/ubaa_ohos/ohos/entry/src/main/ets/notifications/NotificationGrantStore.ets',
);

function harness() {
  const dirs = new Set(['/config']);
  const files = new Map();
  const handles = new Map();
  const keys = new Map();
  const sessions = new Map();
  const calls = [];
  const lockPaths = [];
  const failures = new Set();
  let fd = 0;
  let lockTail = Promise.resolve();
  let activeLocks = 0;
  let maxLocks = 0;

  function fault(name) {
    if (failures.has(name)) throw new Error(name);
  }
  function missing() { const error = new Error('missing'); error.code = 13900002; return error; }
  function existsErr() { const error = new Error('exists'); error.code = 13900015; return error; }

  function mkdirRecursive(dir) {
    const parts = dir.split('/').filter(Boolean);
    let current = '';
    for (const part of parts) {
      current += `/${part}`;
      dirs.add(current);
    }
  }

  const fileIo = {
    OpenMode: {READ_ONLY: 1, READ_WRITE: 2, CREATE: 4, TRUNC: 8},
    accessSync(name) { return dirs.has(name) || files.has(name); },
    mkdirSync(name, recursion) {
      if (dirs.has(name)) throw existsErr();
      if (recursion) mkdirRecursive(name);
      else dirs.add(name);
    },
    openSync(name, mode) {
      const parent = path.posix.dirname(name);
      if (!dirs.has(parent)) throw missing();
      if (!files.has(name) && !(mode & 4)) throw missing();
      if ((mode & 4 && !files.has(name)) || (mode & 8)) files.set(name, Buffer.alloc(0));
      const file = {
        fd: ++fd,
        async lock(exclusive) {
          assert.equal(exclusive, true);
          assert.equal(name, `${path.posix.dirname(name)}/.notification-grant.lock`);
          lockPaths.push(name);
          fault('lock');
          const previous = lockTail;
          let release;
          lockTail = new Promise(resolve => { release = resolve; });
          await previous;
          file.release = release;
          activeLocks++;
          maxLocks = Math.max(maxLocks, activeLocks);
        },
        unlock() { activeLocks--; file.release(); },
      };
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
    HuksTag: {HUKS_TAG_PURPOSE: 1, HUKS_TAG_NONCE: 2, HUKS_TAG_ASSOCIATED_DATA: 3, HUKS_TAG_AE_TAG: 4},
    HuksKeyAlg: {}, HuksKeySize: {}, HuksKeyPadding: {}, HuksCipherMode: {},
    HuksKeyPurpose: {HUKS_KEY_PURPOSE_ENCRYPT: 1, HUKS_KEY_PURPOSE_DECRYPT: 2},
    async isKeyItemExist() {
      throw new Error('NotificationGrantStore must use hasKeyItem (API 26) instead of isKeyItemExist');
    },
    async hasKeyItem(alias) {
      calls.push(['hasKey', alias]);
      fault('hasKey');
      return keys.has(alias);
    },
    async generateKeyItem(alias) {
      calls.push(['generate', alias]);
      fault('generate');
      keys.set(alias, crypto.randomBytes(32));
    },
    async deleteKeyItem(alias) {
      calls.push(['deleteKey', alias]);
      fault('deleteKey');
      if (!keys.delete(alias)) {
        const error = new Error('key missing');
        error.code = 12000011;
        throw error;
      }
    },
    async initSession(alias, options) {
      assert.equal(options.inData, undefined, 'init must not include inData');
      fault('init');
      const key = keys.get(alias);
      if (!key) throw new Error('missing key');
      const prop = tag => options.properties.find(p => p.tag === tag)?.value;
      const encrypt = prop(1) === 1;
      calls.push(['init', alias, encrypt ? 'encrypt' : 'decrypt']);
      const cipher = encrypt
        ? crypto.createCipheriv('aes-256-gcm', key, prop(2))
        : crypto.createDecipheriv('aes-256-gcm', key, prop(2));
      cipher.setAAD(Buffer.from(prop(3)));
      if (!encrypt) cipher.setAuthTag(Buffer.from(prop(4)));
      const handle = ++fd;
      sessions.set(handle, {cipher, encrypt});
      return {handle};
    },
    async updateSession(handle, options) {
      assert.ok(options.inData.byteLength <= 16384);
      calls.push(['update', options.inData.byteLength]);
      fault('update');
      return {outData: sessions.get(handle).cipher.update(options.inData)};
    },
    async finishSession(handle, options) {
      assert.ok(options.inData instanceof Uint8Array);
      assert.equal(options.inData.byteLength, 0);
      fault('finish');
      const session = sessions.get(handle);
      const final = session.cipher.final();
      sessions.delete(handle);
      if (session.encrypt) return {outData: Buffer.concat([final, session.cipher.getAuthTag()])};
      return final.length === 0 ? undefined : {outData: final};
    },
    async abortSession(handle) {
      calls.push(['abort']);
      sessions.delete(handle);
    },
  };

  function createStore() {
    const mod = {exports: {}};
    const code = ts.transpileModule(fs.readFileSync(sourceFile, 'utf8'), {
      compilerOptions: {module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2021},
    }).outputText;
    vm.runInNewContext(code, {
      module: mod, exports: mod.exports, console, Uint8Array, ArrayBuffer, TextEncoder, TextDecoder,
      require(dep) {
        if (dep === '@kit.CoreFileKit') return {fileIo};
        if (dep === '@kit.UniversalKeystoreKit') return {huks};
        if (dep === '@kit.ArkData') throw new Error('NotificationGrantStore must NEVER use ArkData Preferences');
        if (dep === '@kit.CryptoArchitectureKit') {
          return {
            cryptoFramework: {
              createRandom: () => ({generateRandomSync: size => ({data: crypto.randomBytes(size)})}),
            },
          };
        }
        if (dep === '@kit.ArkTS') {
          return {
            util: {
              TextEncoder: class { encodeInto(text) { return new TextEncoder().encode(text); } },
            },
          };
        }
        throw new Error(`unhandled ${dep}`);
      },
    });
    return new mod.exports.NotificationGrantStore();
  }

  return {createStore, files, dirs, keys, sessions, calls, lockPaths, failures, maxLocks: () => maxLocks};
}

test('roundtrips small and >16 KiB payloads via HUKS AES-256-GCM streaming and exact subarray slicing', async () => {
  const h = harness();
  const store = h.createStore();
  const accountId = '0123456789abcdef0123456789abcdef';
  const grantPath = `/config/accounts/${accountId}/notification-grant.enc`;

  assert.equal(await store.read(accountId, grantPath), null);

  // 构造带前后偏移的 subarray，验证只加密并落盘精确切片内容。
  const backing = new Uint8Array(40 * 1024 + 25);
  backing.fill(0xaa);
  const payload = crypto.randomBytes(40 * 1024 + 7);
  backing.set(payload, 9);
  const subarray = backing.subarray(9, 9 + payload.length);

  await store.write(accountId, grantPath, subarray);
  assert.equal(h.keys.has(`ubaa.notification.grant.v1.${accountId}`), true);
  assert.equal(h.files.has(`/config/accounts/${accountId}/.notification-grant.lock`), true);
  assert.equal(h.files.has(`${grantPath}.lock`), false);
  const envelope = h.files.get(grantPath);
  assert.equal(envelope[0], 1);
  assert.equal(envelope.length, 1 + 12 + payload.length + 16);

  const encStart = h.calls.findIndex(c => c[0] === 'init' && c[2] === 'encrypt');
  const encChunks = h.calls.slice(encStart + 1).filter(c => c[0] === 'update').map(c => c[1]);
  assert.deepEqual(encChunks, [16384, 16384, payload.length - 32768]);

  const roundtrip = await store.read(accountId, grantPath);
  assert.deepEqual(Buffer.from(roundtrip), payload);
  assert.equal(h.sessions.size, 0);
});

test('rejects AAD account mismatch, tampered tag/ciphertext, and invalid version', async () => {
  const h = harness();
  const store = h.createStore();
  const accountA = 'acc-a';
  const accountB = 'acc-b';
  const pathA = '/config/accounts/acc-a/notification-grant.enc';
  const pathB = '/config/accounts/acc-b/notification-grant.enc';
  const plaintext = Buffer.from('{"generation":2,"dbKey":"synthetic"}');

  await store.write(accountA, pathA, plaintext);
  // 即使两个账号共享同一把底层对称密钥，AAD 不同也必须拒绝解密。
  h.keys.set(`ubaa.notification.grant.v1.${accountB}`, h.keys.get(`ubaa.notification.grant.v1.${accountA}`));
  await assert.rejects(store.read(accountB, pathA), /grant cipher failed/);

  // 独立密钥的不同账号也无法解密。
  await store.write(accountB, pathB, Buffer.from('other'));
  await assert.rejects(store.read(accountB, pathA), /grant cipher failed/);

  // 篡改 tag。
  const original = Buffer.from(h.files.get(pathA));
  const tamperedTag = Buffer.from(original);
  tamperedTag[tamperedTag.length - 1] ^= 1;
  h.files.set(pathA, tamperedTag);
  await assert.rejects(store.read(accountA, pathA), /grant cipher failed/);

  // 篡改版本号。
  const wrongVersion = Buffer.from(original);
  wrongVersion[0] = 2;
  h.files.set(pathA, wrongVersion);
  await assert.rejects(store.read(accountA, pathA), /invalid grant/);

  // 截断密文。
  h.files.set(pathA, original.subarray(0, 28));
  await assert.rejects(store.read(accountA, pathA), /invalid grant size/);
});

test('delete removes file and revokes HUKS key alias cleanly and idempotently', async () => {
  const h = harness();
  const store = h.createStore();
  const accountId = 'acc-revoke';
  const grantPath = `/config/accounts/${accountId}/notification-grant.enc`;

  // 目录、文件、密钥均不存在时 delete 幂等。
  await store.delete(accountId, grantPath);

  await store.write(accountId, grantPath, Buffer.from('secret-grant'));
  h.files.set(`${grantPath}.tmp`, Buffer.from('stale-tmp'));
  assert.equal(h.keys.has(`ubaa.notification.grant.v1.${accountId}`), true);
  assert.equal(h.files.has(grantPath), true);

  await store.delete(accountId, grantPath);
  assert.equal(h.keys.has(`ubaa.notification.grant.v1.${accountId}`), false);
  assert.equal(h.files.has(grantPath), false);
  assert.equal(h.files.has(`${grantPath}.tmp`), false);
  assert.equal(await store.read(accountId, grantPath), null);

  // 重复 delete 幂等。
  await store.delete(accountId, grantPath);
});

test('write failures preserve existing grant, abort sessions cleanly, and cross-process flock serializes access', async () => {
  const h = harness();
  const a = h.createStore();
  const b = h.createStore();
  const accountId = 'acc-serial';
  const grantPath = `/config/accounts/${accountId}/notification-grant.enc`;

  await a.write(accountId, grantPath, Buffer.from('v1'));
  const previous = Buffer.from(h.files.get(grantPath));

  for (const fault of ['write', 'shortWrite', 'fsync', 'rename']) {
    h.failures.add(fault);
    await assert.rejects(a.write(accountId, grantPath, Buffer.from('v2')));
    assert.deepEqual(h.files.get(grantPath), previous);
    assert.equal(h.files.has(`${grantPath}.tmp`), false);
    h.failures.delete(fault);
  }

  h.failures.add('update');
  await assert.rejects(a.write(accountId, grantPath, Buffer.from('v3')), /grant cipher failed/);
  assert.ok(h.calls.some(c => c[0] === 'abort'));
  h.failures.delete('update');

  await Promise.all([
    a.write(accountId, grantPath, Buffer.from('v4')),
    b.read(accountId, grantPath),
    b.delete(accountId, grantPath),
  ]);
  assert.equal(h.maxLocks(), 1);
  assert.deepEqual(
    Array.from(new Set(h.lockPaths)),
    [`/config/accounts/${accountId}/.notification-grant.lock`],
  );
  assert.equal(await a.read(accountId, grantPath), null);
});

test('rejects 0-byte plaintext and minEnvelopeSize-byte envelopes', async () => {
  const h = harness();
  const store = h.createStore();
  const accountId = 'acc-empty';
  const grantPath = `/config/accounts/${accountId}/notification-grant.enc`;

  await assert.rejects(store.write(accountId, grantPath, new Uint8Array(0)), /empty grant/);
  assert.equal(h.files.has(grantPath), false);
  assert.equal(h.keys.has(`ubaa.notification.grant.v1.${accountId}`), false);

  h.dirs.add(`/config/accounts/${accountId}`);
  h.files.set(grantPath, Buffer.concat([Buffer.from([1]), Buffer.alloc(12 + 16)]));
  await assert.rejects(store.read(accountId, grantPath), /invalid grant size/);
});
