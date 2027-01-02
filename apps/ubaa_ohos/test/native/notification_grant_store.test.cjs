const crypto = require('node:crypto');
const test = require('node:test');
const assert = require('node:assert/strict');
const {harness} = require('./notification_harness.cjs');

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
