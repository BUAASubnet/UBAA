/*
 * Copyright (C) 2024 Huawei Device Co., Ltd.
 * Licensed under the Apache License, Version 2.0 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *     http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 */

import { preferences } from '@kit.ArkData';
import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { util } from '@kit.ArkTS';
import KeyCipher from './KeyCipher';
import StorageCipher from './StorageCipher';
import { mergeUint8Arrays, splitUint8Array } from '../utils';

export default class StorageCipherGCMImplementation implements StorageCipher {
  private readonly SECRET_KEY_PREFERENCES_NAME: string = 'ubaa-plugin-keys-v2';
  private readonly KEY_ALGORITHM: string = 'AES256';
  private readonly ivSize: number = 12;
  private readonly authTagSize: number = 16;
  private readonly random: cryptoFramework.Random = cryptoFramework.createRandom();
  private readonly base64: util.Base64Helper = new util.Base64Helper();
  private cipher: cryptoFramework.Cipher | null = null;
  private secretKey: cryptoFramework.Key | null = null;
  private preferences: preferences.Preferences | null = null;
  private readonly rsaCipher: KeyCipher;
  private readonly context: Context;

  constructor(context: Context, rsaCipher: KeyCipher) {
    this.context = context;
    this.rsaCipher = rsaCipher;
  }

  async getAESSecretKey(allowCreate: boolean = true): Promise<void> {
    if (this.secretKey && this.preferences) {
      return;
    }

    this.preferences = preferences.getPreferencesSync(this.context, {
      name: this.SECRET_KEY_PREFERENCES_NAME,
    });
    const aesPreferencesKey: string = this.getAESPreferencesKey();
    const aesKey: preferences.ValueType = this.preferences.getSync(aesPreferencesKey, null);
    if (aesKey != null) {
      const encrypted: Uint8Array = this.base64.decodeSync(aesKey as string);
      this.secretKey = await this.rsaCipher.RSADecrypt(encrypted, this.KEY_ALGORITHM);
      return;
    }

    if (!allowCreate) throw new Error('unavailable');
    const generated = this.genSymKeyByData();
    const encryptedKey: Uint8Array = await this.rsaCipher.RSAEncrypt(generated);
    const value: string = this.base64.encodeToStringSync(encryptedKey);
    this.preferences.putSync(aesPreferencesKey, value);
    await this.preferences.flush();
    this.secretKey = generated;
  }

  protected getAESPreferencesKey(): string {
    // 必须原样保留既有键名，保证升级时可解密旧 ubaa-plugin-keys-v2 包装密钥。
    return "VGhpcyBpcyB0aGUga2V5IGZvcihBIHNlY3XyZZBzdG9yYWdlIEFFUyBLZXkK";
  }

  async removePreferencesKey(): Promise<void> {
    this.preferences = preferences.getPreferencesSync(this.context, {
      name: this.SECRET_KEY_PREFERENCES_NAME,
    });
    const aesPreferencesKey: string = this.getAESPreferencesKey();
    const aesKey: preferences.ValueType = this.preferences.getSync(aesPreferencesKey, null);
    if (aesKey) {
      this.preferences.deleteSync(aesPreferencesKey);
      await this.preferences.flush();
    }
  }

  async encrypt(input: cryptoFramework.DataBlob): Promise<cryptoFramework.DataBlob> {
    await this.getAESSecretKey();
    if (!this.cipher) {
      this.cipher = cryptoFramework.createCipher("AES256|GCM|NoPadding");
    }
    const gcmParamsSpec = this.getParameterSpec();
    this.cipher.initSync(cryptoFramework.CryptoMode.ENCRYPT_MODE, this.secretKey, gcmParamsSpec);
    const encryptUpdate = this.cipher.updateSync(input);
    const authTag = this.cipher.doFinalSync(null);
    let combined = mergeUint8Arrays(authTag.data, gcmParamsSpec.iv.data);
    combined = mergeUint8Arrays(combined, encryptUpdate.data);
    return {
      data: combined,
    };
  }

  async decrypt(cipherText: cryptoFramework.DataBlob): Promise<cryptoFramework.DataBlob> {
    await this.getAESSecretKey(false);
    if (!this.cipher) {
      this.cipher = cryptoFramework.createCipher("AES256|GCM|NoPadding");
    }
    const gcmParamsSpec = this.getParameterSpec();
    const authTagData = splitUint8Array(cipherText.data, 0, this.authTagSize);
    gcmParamsSpec.authTag = {
      data: authTagData,
    };
    const ivPosition = this.authTagSize + this.ivSize;
    const ivData = splitUint8Array(cipherText.data, this.authTagSize, ivPosition);
    gcmParamsSpec.iv = {
      data: ivData,
    };
    const cipherData = splitUint8Array(cipherText.data, ivPosition, cipherText.data.length);
    this.cipher.initSync(cryptoFramework.CryptoMode.DECRYPT_MODE, this.secretKey, gcmParamsSpec);
    const decryptUpdate = this.cipher.updateSync({
      data: cipherData,
    });
    // gcm模式解密doFinal时传入空，验证init时传入的tag数据，如果验证失败会抛出异常。
    this.cipher.doFinalSync(null);
    return decryptUpdate;
  }

  private genSymKeyByData(): cryptoFramework.SymKey {
    const aesGenerator = cryptoFramework.createSymKeyGenerator(this.KEY_ALGORITHM);
    return aesGenerator.generateSymKeySync();
  }

  private getParameterSpec(): cryptoFramework.GcmParamsSpec {
    const ivBlob: cryptoFramework.DataBlob = this.random.generateRandomSync(this.ivSize);
    const aadBlob: cryptoFramework.DataBlob = {
      data: new Uint8Array([0, 0, 0, 0, 0, 0, 0, 0]),
    };
    const tagBlob: cryptoFramework.DataBlob = {
      data: new Uint8Array([0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]),
    };
    return {
      iv: ivBlob,
      aad: aadBlob,
      authTag: tagBlob,
      algName: "GcmParamsSpec",
    };
  }
}
