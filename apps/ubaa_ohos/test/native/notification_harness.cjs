const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const crypto = require('node:crypto');
const assert = require('node:assert/strict');
const ts = require(process.env.UBAA_TYPESCRIPT);

const root = path.resolve(__dirname, '../../ohos/entry/src/main/ets/notifications');

function harness(deps = {}) {
  const dirs = new Set(['/config']);
  const files = new Map();
  const handles = new Map();
  const keys = new Map();
  const sessions = new Map();
  const calls = [];
  const lockPaths = [];
  const failures = new Set();
  let fd = 0;
  const lockTails = new Map();
  const held = new Set();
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
          assert.ok(name.endsWith('/.notification-grant.lock') || name.endsWith('/background-poll-active.json.lock'));
          lockPaths.push(name);
          fault('lock');
          const previous = lockTails.get(name);
          let release;
          lockTails.set(name, new Promise(resolve => { release = resolve; }));
          await previous;
          file.release = release;
          held.add(name);
          activeLocks++;
          maxLocks = Math.max(maxLocks, activeLocks);
        },
        unlock() { held.delete(name); activeLocks--; file.release(); },
      };
      handles.set(file.fd, name);
      return file;
    },
    closeSync(file) { handles.delete(typeof file === 'number' ? file : file.fd); },
    readTextSync(name) {
      assert.ok(held.has(name + '.lock'));
      return files.get(name).toString();
    },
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
      if (handles.get(id).endsWith('active.json.tmp')) {
        assert.ok(held.has(handles.get(id).slice(0, -4) + '.lock'));
      }
      fault('write');
      const bytes = Buffer.from(new Uint8Array(buffer));
      files.set(handles.get(id), bytes);
      return failures.has('shortWrite') ? bytes.length - 1 : bytes.length;
    },
    fsyncSync() { fault('fsync'); },
    renameSync(from, to) {
      if (to.endsWith('active.json')) fault('pointerRename');
      fault('rename');
      files.set(to, files.get(from));
      files.delete(from);
    },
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

  function load(name) {
    const mod = {exports: {}};
    const code = ts.transpileModule(fs.readFileSync(path.join(root, name + '.ets'), 'utf8'), {
      compilerOptions: {module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2021},
    }).outputText;
    vm.runInNewContext(code, {
      module: mod, exports: mod.exports, console, Map, JSON, Uint8Array, ArrayBuffer, TextEncoder, TextDecoder,
      require(dep) {
        if (dep.startsWith('./')) return deps[dep] ??= load(dep);
        if (deps[dep]) return deps[dep];
        if (dep === '@kit.CoreFileKit') return {fileIo};
        if (dep === '@kit.UniversalKeystoreKit') return {huks};
        if (dep === '@kit.ArkData') throw new Error('NotificationGrantStore must NEVER use ArkData Preferences');
        if (dep === '@kit.CryptoArchitectureKit') {
          return {
            cryptoFramework: {
              createMd(algorithm) {
                assert.equal(algorithm, 'SHA256');
                assert.ok([...held].some(name => name.endsWith('/.notification-grant.lock')));
                const hash = crypto.createHash('sha256');
                return {
                  updateSync: input => hash.update(input.data),
                  digestSync: () => ({data: hash.digest()}),
                };
              },
              createRandom: () => ({generateRandomSync: size => ({data: crypto.randomBytes(size)})}),
            },
          };
        }
        if (dep === '@kit.ArkTS') {
          return {
            util: {
              TextEncoder: class {
                encodeInto(text) {
                  const bytes = new TextEncoder().encode(text);
                  const view = new Uint8Array(bytes.length + 2);
                  view.set(bytes, 1);
                  return view.subarray(1, -1);
                }
              },
            },
          };
        }
        throw new Error(`unhandled ${dep}`);
      },
    });
    return mod.exports;
  }

  function createStore() {
    return new (load('NotificationGrantStore').NotificationGrantStore)();
  }
  return {load, held, createStore, files, dirs, keys, sessions, calls, lockPaths, failures, maxLocks: () => maxLocks};
}

module.exports = {harness};
