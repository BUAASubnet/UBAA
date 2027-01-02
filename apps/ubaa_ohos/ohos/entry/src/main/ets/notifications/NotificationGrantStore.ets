import { util } from '@kit.ArkTS';
import { BusinessError } from '@kit.BasicServicesKit';
import { fileIo } from '@kit.CoreFileKit';
import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { huks } from '@kit.UniversalKeystoreKit';

const keyAliasPrefix: string = 'ubaa.notification.grant.v1.';
const aadPrefix: string = 'ubaa.notification.grant.v1:';
const versionByte: number = 1;
const nonceSize: number = 12;
const tagSize: number = 16;
const minEnvelopeSize: number = 1 + nonceSize + tagSize;
const envelopeOverhead: number = 64;
const chunkSize: number = 16 * 1024;
const limit: number = 1 * 1024 * 1024;

export function validateAccountId(accountId: string): void {
  if (typeof accountId !== 'string' ||
      accountId.trim().length === 0 || accountId === '.' || accountId === '..' ||
      accountId.length > 128 ||
      accountId.includes(':') ||
      accountId.includes('/') ||
      accountId.includes('\\')) {
    throw new Error('invalid account id');
  }
}

export function grantKeyAlias(accountId: string): string {
  validateAccountId(accountId);
  return `${keyAliasPrefix}${accountId}`;
}

function grantAad(accountId: string): Uint8Array {
  validateAccountId(accountId);
  return new util.TextEncoder().encodeInto(`${aadPrefix}${accountId}`);
}

function parentDir(filePath: string): string {
  const index = filePath.lastIndexOf('/');
  return index > 0 ? filePath.slice(0, index) : '';
}

function ensureParentDir(filePath: string): void {
  const dir = parentDir(filePath);
  if (dir.length === 0 || fileIo.accessSync(dir)) return;
  try {
    fileIo.mkdirSync(dir, true);
  } catch (error) {
    if ((error as BusinessError)?.code !== 13900015) {
      throw new Error('grant dir failed');
    }
  }
}

function exactBuffer(data: Uint8Array): ArrayBuffer {
  return data.buffer.slice(data.byteOffset, data.byteOffset + data.byteLength);
}

function concat(parts: Array<Uint8Array>): Uint8Array {
  let size = 0;
  for (let index = 0; index < parts.length; index++) size += parts[index].byteLength;
  const output = new Uint8Array(size);
  let offset = 0;
  for (let index = 0; index < parts.length; index++) {
    output.set(parts[index], offset);
    offset += parts[index].byteLength;
  }
  return output;
}

function generateProperties(): Array<huks.HuksParam> {
  return [
    {
      tag: huks.HuksTag.HUKS_TAG_ALGORITHM,
      value: huks.HuksKeyAlg.HUKS_ALG_AES,
    },
    {
      tag: huks.HuksTag.HUKS_TAG_KEY_SIZE,
      value: huks.HuksKeySize.HUKS_AES_KEY_SIZE_256,
    },
    {
      tag: huks.HuksTag.HUKS_TAG_PURPOSE,
      value:
        huks.HuksKeyPurpose.HUKS_KEY_PURPOSE_ENCRYPT |
        huks.HuksKeyPurpose.HUKS_KEY_PURPOSE_DECRYPT,
    },
  ];
}

function encryptProperties(nonce: Uint8Array, aad: Uint8Array): Array<huks.HuksParam> {
  return [
    {
      tag: huks.HuksTag.HUKS_TAG_ALGORITHM,
      value: huks.HuksKeyAlg.HUKS_ALG_AES,
    },
    {
      tag: huks.HuksTag.HUKS_TAG_KEY_SIZE,
      value: huks.HuksKeySize.HUKS_AES_KEY_SIZE_256,
    },
    {
      tag: huks.HuksTag.HUKS_TAG_PURPOSE,
      value: huks.HuksKeyPurpose.HUKS_KEY_PURPOSE_ENCRYPT,
    },
    {
      tag: huks.HuksTag.HUKS_TAG_PADDING,
      value: huks.HuksKeyPadding.HUKS_PADDING_NONE,
    },
    {
      tag: huks.HuksTag.HUKS_TAG_BLOCK_MODE,
      value: huks.HuksCipherMode.HUKS_MODE_GCM,
    },
    {
      tag: huks.HuksTag.HUKS_TAG_NONCE,
      value: nonce,
    },
    {
      tag: huks.HuksTag.HUKS_TAG_ASSOCIATED_DATA,
      value: aad,
    },
  ];
}

function decryptProperties(
  nonce: Uint8Array,
  aad: Uint8Array,
  tag: Uint8Array,
): Array<huks.HuksParam> {
  return [
    {
      tag: huks.HuksTag.HUKS_TAG_ALGORITHM,
      value: huks.HuksKeyAlg.HUKS_ALG_AES,
    },
    {
      tag: huks.HuksTag.HUKS_TAG_KEY_SIZE,
      value: huks.HuksKeySize.HUKS_AES_KEY_SIZE_256,
    },
    {
      tag: huks.HuksTag.HUKS_TAG_PURPOSE,
      value: huks.HuksKeyPurpose.HUKS_KEY_PURPOSE_DECRYPT,
    },
    {
      tag: huks.HuksTag.HUKS_TAG_PADDING,
      value: huks.HuksKeyPadding.HUKS_PADDING_NONE,
    },
    {
      tag: huks.HuksTag.HUKS_TAG_BLOCK_MODE,
      value: huks.HuksCipherMode.HUKS_MODE_GCM,
    },
    {
      tag: huks.HuksTag.HUKS_TAG_NONCE,
      value: nonce,
    },
    {
      tag: huks.HuksTag.HUKS_TAG_ASSOCIATED_DATA,
      value: aad,
    },
    {
      tag: huks.HuksTag.HUKS_TAG_AE_TAG,
      value: tag,
    },
  ];
}

async function hasKey(alias: string): Promise<boolean> {
  return huks.hasKeyItem(alias, { properties: [] });
}

async function ensureKey(alias: string): Promise<void> {
  if (await hasKey(alias)) return;
  await huks.generateKeyItem(alias, { properties: generateProperties() });
}

async function runSession(
  alias: string,
  properties: Array<huks.HuksParam>,
  data: Uint8Array,
): Promise<Uint8Array> {
  const options: huks.HuksOptions = { properties: properties };
  const session = await huks.initSession(alias, options);
  try {
    const parts: Array<Uint8Array> = [];
    for (let offset = 0; offset < data.byteLength; offset += chunkSize) {
      const updated = await huks.updateSession(session.handle, {
        properties: properties,
        inData: data.slice(offset, offset + chunkSize),
      });
      const chunk = updated?.outData;
      if (chunk !== undefined && chunk !== null) parts.push(chunk);
    }
    const result = await huks.finishSession(session.handle, {
      properties: properties,
      inData: new Uint8Array(0),
    });
    const tail = result?.outData;
    if (tail !== undefined && tail !== null) parts.push(tail);
    return concat(parts);
  } catch (_) {
    try {
      await huks.abortSession(session.handle, options);
    } catch (_) {
    }
    throw new Error('grant cipher failed');
  }
}

async function readFileBytes(filePath: string): Promise<Uint8Array | undefined> {
  const stat = await Promise.resolve().then((): fileIo.Stat => fileIo.statSync(filePath))
    .catch((error: BusinessError): undefined => {
      if (error?.code === 13900002) return undefined;
      throw new Error('grant stat failed');
    });
  if (stat === undefined) return undefined;
  if (stat.size <= minEnvelopeSize || stat.size > limit + envelopeOverhead) {
    throw new Error('invalid grant size');
  }
  const buffer = new ArrayBuffer(stat.size);
  const file = fileIo.openSync(filePath, fileIo.OpenMode.READ_ONLY);
  try {
    const count = fileIo.readSync(file.fd, buffer);
    if (count !== stat.size) throw new Error('incomplete grant');
    return new Uint8Array(buffer);
  } finally {
    fileIo.closeSync(file);
  }
}

async function removeFile(filePath: string): Promise<void> {
  await Promise.resolve().then((): void => fileIo.unlinkSync(filePath))
    .catch((error: BusinessError): void => {
      if (error?.code !== 13900002) throw new Error('grant cleanup failed');
    });
}

export async function writeFileBytes(filePath: string, data: Uint8Array): Promise<void> {
  const temporary = `${filePath}.tmp`;
  const buffer = exactBuffer(data);
  try {
    const file = fileIo.openSync(
      temporary,
      fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC,
    );
    try {
      const count = fileIo.writeSync(file.fd, buffer);
      if (count !== data.byteLength) throw new Error('incomplete grant');
      fileIo.fsyncSync(file.fd);
    } finally {
      fileIo.closeSync(file);
    }
    fileIo.renameSync(temporary, filePath);
  } finally {
    await removeFile(temporary);
  }
}

export interface GrantSnapshot {
  plaintext: Uint8Array;
  sealedSha256Hex: string;
}

function sha256Hex(bytes: Uint8Array): string {
  const md = cryptoFramework.createMd('SHA256');
  md.updateSync({ data: bytes });
  let hex = '';
  for (const byte of md.digestSync().data) hex += byte.toString(16).padStart(2, '0');
  return hex;
}

export async function withNotificationLock<T>(lockPath: string, operation: () => Promise<T>): Promise<T> {
  ensureParentDir(lockPath);
  const lock = fileIo.openSync(lockPath, fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE);
  try {
    await lock.lock(true);
    try {
      return await operation();
    } finally {
      lock.unlock();
    }
  } finally {
    fileIo.closeSync(lock);
  }
}

/**
 * 后台通知授权包硬件密封存储（专供 `<config_dir>/accounts/<id>/notification-grant.enc`，
 * 与桌面卡片及 ArkData Preferences 完全解耦）。
 * 使用 HUKS AES-256-GCM（16 KiB 分块流式加解密）+ fileIo 排他锁 + 原子重命名。
 */
export class NotificationGrantStore {
  private static pending: Promise<void> = Promise.resolve();

  private serial<T>(
    filePath: string,
    createDir: boolean,
    operation: () => Promise<T>,
  ): Promise<T> {
    const result = NotificationGrantStore.pending.then(async (): Promise<T> => {
      const dir = parentDir(filePath);
      if (!createDir && dir.length > 0 && !fileIo.accessSync(dir)) return await operation();
      const lockPath = dir.length > 0 ? `${dir}/.notification-grant.lock` : '.notification-grant.lock';
      return await withNotificationLock<T>(lockPath, operation);
    });
    NotificationGrantStore.pending = result.then(() => {}, () => {});
    return result;
  }

  public write(accountId: string, filePath: string, plaintext: Uint8Array): Promise<void> {
    const alias = grantKeyAlias(accountId);
    const aad = grantAad(accountId);
    if (plaintext.byteLength === 0) {
      return Promise.reject(new Error('empty grant'));
    }
    if (plaintext.byteLength > limit) {
      return Promise.reject(new Error('grant too large'));
    }
    const payload = new Uint8Array(exactBuffer(plaintext));
    return this.serial<void>(filePath, true, async (): Promise<void> => {
      await ensureKey(alias);
      const nonce = cryptoFramework.createRandom().generateRandomSync(nonceSize).data;
      if (nonce.byteLength !== nonceSize) throw new Error('invalid nonce');
      const sealed = await runSession(alias, encryptProperties(nonce, aad), payload);
      const envelope = concat([new Uint8Array([versionByte]), nonce, sealed]);
      await writeFileBytes(filePath, envelope);
    }).finally((): void => { payload.fill(0); });
  }

  public async read(accountId: string, filePath: string): Promise<Uint8Array | null> {
    return (await this.readWithSha256(accountId, filePath))?.plaintext ?? null;
  }

  public readSealedSha256Hex(filePath: string): Promise<string | null> {
    return this.serial<string | null>(filePath, false, async (): Promise<string | null> => {
      const bytes = await readFileBytes(filePath);
      return bytes === undefined ? null : sha256Hex(bytes);
    });
  }

  public readWithSha256(accountId: string, filePath: string): Promise<GrantSnapshot | null> {
    const alias = grantKeyAlias(accountId);
    const aad = grantAad(accountId);
    return this.serial<GrantSnapshot | null>(filePath, false, async (): Promise<GrantSnapshot | null> => {
      const bytes = await readFileBytes(filePath);
      if (bytes === undefined) return null;
      if (!(await hasKey(alias))) return null;
      if (bytes.byteLength <= minEnvelopeSize ||
          bytes.byteLength > limit + envelopeOverhead ||
          bytes[0] !== versionByte) {
        throw new Error('invalid grant');
      }
      const nonce = bytes.slice(1, 1 + nonceSize);
      const payload = bytes.slice(1 + nonceSize);
      const tag = payload.slice(payload.byteLength - tagSize);
      const ciphertext = payload.slice(0, payload.byteLength - tagSize);
      const digest = sha256Hex(bytes);
      const plaintext = await runSession(alias, decryptProperties(nonce, aad, tag), ciphertext);
      return { plaintext: plaintext, sealedSha256Hex: digest };
    });
  }

  public delete(accountId: string, filePath: string): Promise<void> {
    const alias = grantKeyAlias(accountId);
    return this.serial<void>(filePath, false, async (): Promise<void> => {
      let failed = false;
      await Promise.resolve()
        .then((): Promise<void> => huks.deleteKeyItem(alias, { properties: [] }))
        .catch((error: BusinessError): void => {
          if (error?.code !== 12000011) failed = true;
        });
      const dir = parentDir(filePath);
      if (dir.length === 0 || fileIo.accessSync(dir)) {
        try {
          await removeFile(filePath);
        } catch (_) {
          failed = true;
        }
        try {
          await removeFile(`${filePath}.tmp`);
        } catch (_) {
          failed = true;
        }
      }
      if (failed) throw new Error('grant delete failed');
    });
  }
}

export default NotificationGrantStore;
