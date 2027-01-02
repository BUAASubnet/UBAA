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

import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { huks } from '@kit.UniversalKeystoreKit';
import KeyCipher from './KeyCipher';

export default class RSACipherOAEPImplementation implements KeyCipher {
  private readonly SECRET_RSA_KEY_ALIAS: string = 'ubaa.flutter.secure-storage.v2.rsa';
  protected context: Context | null = null;

  constructor(context: Context) {
    this.context = context;
  }

  async RSAEncrypt(key: cryptoFramework.Key): Promise<Uint8Array> {
    await this.createRSAKeysIfNeeded();
    const options: huks.HuksOptions = {
      properties: this.getRsaEncryptProperties(),
      inData: key.getEncoded().data,
    };
    return this.transform(options);
  }

  async RSADecrypt(wrappedKey: Uint8Array, algorithm: string): Promise<cryptoFramework.Key> {
    await this.createRSAKeysIfNeeded(false);
    const options: huks.HuksOptions = {
      properties: this.getRsaDecryptProperties(),
      inData: wrappedKey,
    };
    return this.getKey({ data: await this.transform(options) }, algorithm);
  }

  async removePreferencesKey(): Promise<void> {
    await huks.deleteKeyItem(this.SECRET_RSA_KEY_ALIAS, { properties: [] });
  }

  private async transform(options: huks.HuksOptions): Promise<Uint8Array> {
    const session = await huks.initSession(this.SECRET_RSA_KEY_ALIAS, options);
    try {
      const result = await huks.finishSession(session.handle, options);
      if (result.outData === undefined) throw new Error('unavailable');
      return result.outData;
    } catch (_) {
      try {
        await huks.abortSession(session.handle, { properties: [] });
      } catch (_) {}
      throw new Error('unavailable');
    }
  }

  private getKey(keyBlob: cryptoFramework.DataBlob, algorithm: string): cryptoFramework.Key {
    const symKeyGenerator = cryptoFramework.createSymKeyGenerator(algorithm);
    return symKeyGenerator.convertKeySync(keyBlob);
  }

  private async createRSAKeysIfNeeded(allowCreate: boolean = true): Promise<void> {
    // hasKeyItem 在密钥缺失时返回 false；isKeyItemExist 会抛出 12000011。
    const exists = await huks.hasKeyItem(this.SECRET_RSA_KEY_ALIAS, { properties: [] });
    if (exists) return;
    if (!allowCreate) throw new Error('unavailable');
    await huks.generateKeyItem(this.SECRET_RSA_KEY_ALIAS, {
      properties: this.getRsaGenerateProperties(),
    });
  }

  private getRsaGenerateProperties(): Array<huks.HuksParam> {
    return [{
      tag: huks.HuksTag.HUKS_TAG_ALGORITHM,
      value: huks.HuksKeyAlg.HUKS_ALG_RSA,
    }, {
      tag: huks.HuksTag.HUKS_TAG_KEY_SIZE,
      value: huks.HuksKeySize.HUKS_RSA_KEY_SIZE_2048,
    }, {
      tag: huks.HuksTag.HUKS_TAG_PURPOSE,
      value: huks.HuksKeyPurpose.HUKS_KEY_PURPOSE_ENCRYPT |
        huks.HuksKeyPurpose.HUKS_KEY_PURPOSE_DECRYPT,
    }];
  }

  private getRsaEncryptProperties(): Array<huks.HuksParam> {
    return [{
      tag: huks.HuksTag.HUKS_TAG_ALGORITHM,
      value: huks.HuksKeyAlg.HUKS_ALG_RSA,
    }, {
      tag: huks.HuksTag.HUKS_TAG_KEY_SIZE,
      value: huks.HuksKeySize.HUKS_RSA_KEY_SIZE_2048,
    }, {
      tag: huks.HuksTag.HUKS_TAG_PURPOSE,
      value: huks.HuksKeyPurpose.HUKS_KEY_PURPOSE_ENCRYPT,
    }, {
      tag: huks.HuksTag.HUKS_TAG_PADDING,
      value: huks.HuksKeyPadding.HUKS_PADDING_OAEP,
    }, {
      tag: huks.HuksTag.HUKS_TAG_BLOCK_MODE,
      value: huks.HuksCipherMode.HUKS_MODE_ECB,
    }, {
      tag: huks.HuksTag.HUKS_TAG_DIGEST,
      value: huks.HuksKeyDigest.HUKS_DIGEST_SHA256,
    }];
  }

  private getRsaDecryptProperties(): Array<huks.HuksParam> {
    return [{
      tag: huks.HuksTag.HUKS_TAG_ALGORITHM,
      value: huks.HuksKeyAlg.HUKS_ALG_RSA,
    }, {
      tag: huks.HuksTag.HUKS_TAG_KEY_SIZE,
      value: huks.HuksKeySize.HUKS_RSA_KEY_SIZE_2048,
    }, {
      tag: huks.HuksTag.HUKS_TAG_PURPOSE,
      value: huks.HuksKeyPurpose.HUKS_KEY_PURPOSE_DECRYPT,
    }, {
      tag: huks.HuksTag.HUKS_TAG_PADDING,
      value: huks.HuksKeyPadding.HUKS_PADDING_OAEP,
    }, {
      tag: huks.HuksTag.HUKS_TAG_BLOCK_MODE,
      value: huks.HuksCipherMode.HUKS_MODE_ECB,
    }, {
      tag: huks.HuksTag.HUKS_TAG_DIGEST,
      value: huks.HuksKeyDigest.HUKS_DIGEST_SHA256,
    }];
  }
}
