import { common } from '@kit.AbilityKit';
import { formBindingData } from '@kit.FormKit';
import { preferences } from '@kit.ArkData';
import { util } from '@kit.ArkTS';
import { fileIo } from '@kit.CoreFileKit';
import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { huks } from '@kit.UniversalKeystoreKit';
import { BusinessError } from '@kit.BasicServicesKit';
import {
  HomeCardViewData,
  RawSnapshot,
  TodayView,
  TodoView,
  UpNextView,
  WeekChoice,
  WeekRow,
  WeekView,
  buildViewData,
  parseSnapshot,
  parseStoredState,
} from './HomeCardModel';

const keyAlias: string = 'ubaa.schedule.widgets.v1';
const aad: Uint8Array = new util.TextEncoder().encodeInto(keyAlias);
const snapshotFile: string = 'schedule-widgets.enc';
const formStore: string = 'ubaa_home_card_forms';
const weekChoicesKey: string = 'weeks';
const limit: number = 4 * 1024 * 1024;

interface StoredState {
  owner: string;
  scope: string;
  snapshot?: RawSnapshot;
}

interface WeekChoiceEntry {
  formId: string;
  anchor: string;
  week: number;
  term?: string;
}

class WeekBinding {
  state: string;
  message: string;
  label: string;
  dates: Array<string>;
  todayWeekday: number;
  current: boolean;
  rows: Array<WeekRow>;
  hasRows: boolean;
  hasCourses: boolean;
  weekCount: number;
  index: number;
  canGoBack: boolean;
  canGoForward: boolean;

  constructor(view: WeekView) {
    this.state = view.state;
    this.message = view.message;
    this.label = view.label;
    this.dates = view.dates;
    this.todayWeekday = view.todayWeekday;
    this.current = view.current;
    this.rows = view.rows;
    this.hasRows = view.hasRows;
    this.hasCourses = view.hasCourses;
    this.weekCount = view.weekCount;
    this.index = view.index;
    this.canGoBack = view.canGoBack;
    this.canGoForward = view.canGoForward;
  }
}

class HomeCardBinding {
  upNext?: UpNextView;
  today?: TodayView;
  todo?: TodoView;
  week?: WeekBinding;
  bundleName: string;

  constructor(view: HomeCardViewData, name: string) {
    const known = name === 'home_card_up_next' || name === 'home_card_today' ||
      name === 'home_card_todo' || name === 'home_card_week';
    if (!known || name === 'home_card_up_next') this.upNext = view.upNext;
    if (!known || name === 'home_card_today') this.today = view.today;
    if (!known || name === 'home_card_todo') this.todo = view.todo;
    if (!known || name === 'home_card_week') this.week = new WeekBinding(view.week);
    this.bundleName = view.bundleName;
  }
}

function snapshotPath(context: common.Context): string {
  return `${context.getApplicationContext().filesDir}/${snapshotFile}`;
}

let pending: Promise<void> = Promise.resolve();

function serial<T>(context: common.Context, operation: () => Promise<T>): Promise<T> {
  const result = pending.then(async (): Promise<T> => {
    const file = fileIo.openSync(`${snapshotPath(context)}.lock`,
      fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE);
    try {
      await file.lock(true);
      try {
        return await operation();
      } finally {
        file.unlock();
      }
    } finally {
      fileIo.closeSync(file);
    }
  });
  pending = result.then(() => {}, () => {});
  return result;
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

function encryptProperties(nonce: Uint8Array): Array<huks.HuksParam> {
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

async function hasKey(): Promise<boolean> {
  return huks.isKeyItemExist(keyAlias, { properties: [] }).catch((error: BusinessError): boolean => {
    if (error?.code === 12000011) return false;
    throw new Error('snapshot key query failed');
  });
}

async function ensureKey(): Promise<void> {
  if (await hasKey()) return;
  await huks.generateKeyItem(keyAlias, {
    properties: generateProperties(),
  });
}

async function runSession(
  properties: Array<huks.HuksParam>,
  data: Uint8Array,
): Promise<Uint8Array> {
  const options: huks.HuksOptions = {
    properties: properties,
  };
  const session = await huks.initSession(keyAlias, options);
  try {
    const parts: Array<Uint8Array> = [];
    for (let offset = 0; offset < data.length; offset += 16 * 1024) {
      const updated = await huks.updateSession(session.handle, {
        properties: properties,
        inData: data.slice(offset, offset + 16 * 1024),
      });
      const chunk = updated?.outData;
      if (chunk !== undefined && chunk !== null) parts.push(chunk);
    }
    const finishOptions: huks.HuksOptions = {
      properties: properties,
      inData: new Uint8Array(0),
    };
    const result = await huks.finishSession(session.handle, finishOptions);
    const tail = result?.outData;
    if (tail !== undefined && tail !== null) parts.push(tail);
    return concat(parts);
  } catch (_) {
    try {
      await huks.abortSession(session.handle, options);
    } catch (_) {
    }
    throw new Error('cipher failed');
  }
}

function concat(parts: Array<Uint8Array>): Uint8Array {
  let size = 0;
  for (let index = 0; index < parts.length; index++) size += parts[index].length;
  const output = new Uint8Array(size);
  let offset = 0;
  for (let index = 0; index < parts.length; index++) {
    output.set(parts[index], offset);
    offset += parts[index].length;
  }
  return output;
}

async function encrypt(plain: string): Promise<Uint8Array> {
  const data = new util.TextEncoder().encodeInto(plain);
  if (data.length > limit) throw new Error('snapshot too large');
  await ensureKey();
  const nonce = cryptoFramework.createRandom().generateRandomSync(12).data;
  const cipher = await runSession(encryptProperties(nonce), data);
  return concat([new Uint8Array([1]), nonce, cipher]);
}

async function decrypt(bytes: Uint8Array): Promise<string> {
  if (bytes.length < 29 || bytes[0] !== 1) throw new Error('invalid snapshot');
  if (bytes.length > limit + 64) throw new Error('snapshot too large');
  const nonce = bytes.slice(1, 13);
  const payload = bytes.slice(13);
  const tag = payload.slice(payload.length - 16);
  const cipher = payload.slice(0, payload.length - 16);
  const plain = await runSession(decryptProperties(nonce, tag), cipher);
  return new util.TextDecoder('utf-8').decodeWithStream(plain);
}

async function readBytes(context: common.Context): Promise<Uint8Array | undefined> {
  const path = snapshotPath(context);
  const stat = await Promise.resolve().then((): fileIo.Stat => fileIo.statSync(path))
    .catch((error: BusinessError): undefined => {
      if (error?.code === 13900002) return undefined;
      throw new Error('snapshot stat failed');
    });
  if (stat === undefined) return undefined;
  if (stat.size < 29 || stat.size > limit + 64) {
    throw new Error('invalid snapshot size');
  }
  const buffer = new ArrayBuffer(stat.size);
  const file = fileIo.openSync(path, fileIo.OpenMode.READ_ONLY);
  try {
    const count = fileIo.readSync(file.fd, buffer);
    if (count !== stat.size) throw new Error('incomplete snapshot');
    return new Uint8Array(buffer);
  } finally {
    fileIo.closeSync(file);
  }
}

async function writeBytes(context: common.Context, data: Uint8Array): Promise<void> {
  const path = snapshotPath(context);
  const temporary = `${path}.tmp`;
  try {
    const file = fileIo.openSync(
      temporary,
      fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC,
    );
    try {
      const count = fileIo.writeSync(file.fd, data.buffer);
      if (count !== data.length) throw new Error('incomplete snapshot');
      fileIo.fsyncSync(file.fd);
    } finally {
      fileIo.closeSync(file);
    }
    fileIo.renameSync(temporary, path);
  } finally {
    await removeFile(temporary);
  }
}

async function removeFile(path: string): Promise<void> {
  await Promise.resolve().then((): void => fileIo.unlinkSync(path))
    .catch((error: BusinessError): void => {
      if (error?.code !== 13900002) throw new Error('snapshot cleanup failed');
    });
}

async function revokeState(context: common.Context): Promise<void> {
  let failed = false;
  try {
    const store = await freshPreferences(context);
    store.putSync(weekChoicesKey, '[]');
    await store.flush();
  } catch (_) {
    failed = true;
  }
  await Promise.resolve().then((): Promise<void> => huks.deleteKeyItem(keyAlias, { properties: [] }))
    .catch((error: BusinessError): void => {
      if (error?.code !== 12000011) failed = true;
    });
  try {
    await removeFile(snapshotPath(context));
  } catch (_) {
    failed = true;
  }
  try {
    await removeFile(`${snapshotPath(context)}.tmp`);
  } catch (_) {
    failed = true;
  }
  if (failed) throw new Error('snapshot revoke failed');
}

export function revoke(context: common.Context): Promise<void> {
  return serial<void>(context, async (): Promise<void> => {
    await revokeState(context);
  });
}

async function readState(context: common.Context): Promise<StoredState | undefined> {
  const bytes = await readBytes(context);
  if (bytes === undefined) return undefined;
  const raw = await decrypt(bytes);
  const parsed = parseStoredState(raw);
  if (parsed === undefined || parsed.owner === undefined || parsed.scope === undefined) {
    throw new Error('invalid snapshot state');
  }
  if (parsed.snapshot !== undefined && parsed.snapshot.owner !== parsed.owner) {
    throw new Error('snapshot owner mismatch');
  }
  return {
    owner: parsed.owner,
    scope: parsed.scope,
    snapshot: parsed.snapshot,
  };
}

async function writeState(context: common.Context, state: StoredState): Promise<void> {
  const raw = JSON.stringify(state);
  const bytes = await encrypt(raw);
  await writeBytes(context, bytes);
  const readBack = await readState(context);
  if (readBack === undefined ||
      readBack.owner !== state.owner ||
      readBack.scope !== state.scope) {
    throw new Error('snapshot read back failed');
  }
}

export async function begin(context: common.Context, owner: string | null): Promise<string> {
  return serial<string>(context, async (): Promise<string> => {
    const scope = util.generateRandomUUID(false);
    if (owner === null) {
      await revokeState(context);
      return scope;
    }
    if (owner.length === 0 || owner.length > 128) throw new Error('invalid owner');
    let previous: StoredState | undefined = undefined;
    try {
      previous = await readState(context);
    } catch (_) {
      previous = undefined;
    }
    if (previous === undefined || previous.owner !== owner) {
      await revokeState(context);
      previous = undefined;
    }
    try {
      await writeState(context, {
        owner: owner,
        scope: scope,
        snapshot: previous === undefined ? undefined : previous.snapshot,
      });
    } catch (_) {
      await revokeState(context);
      throw new Error('snapshot begin failed');
    }
    return scope;
  });
}

export async function publish(
  context: common.Context,
  scope: string,
  rawSnapshot: string,
): Promise<boolean> {
  return serial<boolean>(context, async (): Promise<boolean> => {
    if (rawSnapshot.length > limit) throw new Error('snapshot too large');
    const snapshot = parseSnapshot(rawSnapshot);
    if (snapshot === undefined || snapshot.owner === undefined) {
      throw new Error('invalid snapshot');
    }
    const state = await readState(context);
    if (state === undefined || state.scope !== scope || state.owner !== snapshot.owner) {
      return false;
    }
    await writeState(context, {
      owner: state.owner,
      scope: state.scope,
      snapshot: snapshot,
    });
    return true;
  });
}

function bundleName(context: common.Context): string {
  try {
    const value = context.applicationInfo.name;
    return typeof value === 'string' && value.length > 0 ? value : 'cn.edu.ubaa';
  } catch (_) {
    return 'cn.edu.ubaa';
  }
}

export async function readViewData(
  context: common.Context,
  formId?: string,
  nowSeconds: number = Date.now() / 1000,
  name: string = '',
): Promise<HomeCardViewData> {
  const views = await readViews(context, [formId === undefined ? '' : formId], nowSeconds, [name]);
  return views[0];
}

function statusSnapshot(snapshot: RawSnapshot | undefined, name: string): RawSnapshot | undefined {
  if (snapshot === undefined || (name !== 'home_card_up_next' &&
      name !== 'home_card_today' && name !== 'home_card_todo')) return snapshot;
  return {
    version: snapshot.version,
    owner: snapshot.owner,
    semesters: [],
    horizonEnd: snapshot.horizonEnd,
    upNext: snapshot.upNext,
    today: snapshot.today,
    todo: snapshot.todo,
  };
}

function unreadableView(context: common.Context, nowSeconds: number): HomeCardViewData {
  const view = buildViewData(undefined, nowSeconds, bundleName(context));
  view.upNext.state = 'needsUpdate';
  view.today.state = 'needsUpdate';
  view.todo.state = 'needsUpdate';
  view.week.state = 'needsUpdate';
  view.upNext.message = '需要更新，打开 UBAA 更新今日安排';
  view.today.message = '需要更新，打开 UBAA 更新今日安排';
  view.todo.message = '需要更新，打开 UBAA 更新待办';
  view.week.message = '需要更新，打开 UBAA 更新课程表';
  return view;
}

export function readViews(
  context: common.Context,
  ids: Array<string>,
  nowSeconds: number = Date.now() / 1000,
  names: Array<string> = [],
): Promise<Array<HomeCardViewData>> {
  return serial<Array<HomeCardViewData>>(context, async (): Promise<Array<HomeCardViewData>> => {
    const state = await readState(context);
    const choices = await loadWeekChoices(context);
    const views: Array<HomeCardViewData> = [];
    for (let index = 0; index < ids.length; index++) {
      views.push(buildViewData(statusSnapshot(state?.snapshot, names[index] ?? ''),
        nowSeconds, bundleName(context), choices.get(ids[index])));
    }
    return views;
  }).catch((): Array<HomeCardViewData> => {
    return ids.map((): HomeCardViewData => unreadableView(context, nowSeconds));
  });
}

export function emptyBinding(context: common.Context): formBindingData.FormBindingData {
  return binding(
    buildViewData(undefined, Date.now() / 1000, bundleName(context)),
  );
}

export function binding(view: HomeCardViewData, name: string = ''): formBindingData.FormBindingData {
  return formBindingData.createFormBindingData(new HomeCardBinding(view, name));
}

async function freshPreferences(context: common.Context): Promise<preferences.Preferences> {
  const application = context.getApplicationContext();
  await preferences.removePreferencesFromCache(application, formStore);
  return preferences.getPreferencesSync(application, { name: formStore });
}

async function loadFormIds(context: common.Context): Promise<Array<string>> {
  const store = await freshPreferences(context);
  const raw = store.getSync('ids', '[]');
  if (typeof raw !== 'string') throw new Error('invalid form ids');
  const parsed: Array<string> = JSON.parse(raw);
  if (!Array.isArray(parsed)) throw new Error('invalid form ids');
  return parsed.filter((id: string) => typeof id === 'string' && id.length > 0);
}

async function saveFormIds(context: common.Context, ids: Array<string>): Promise<void> {
  const store = await freshPreferences(context);
  store.putSync('ids', JSON.stringify(ids));
  await store.flush();
}

export function rememberForm(context: common.Context, formId: string): Promise<void> {
  return serial<void>(context, async (): Promise<void> => {
    const ids = await loadFormIds(context);
    if (!ids.includes(formId)) {
      ids.push(formId);
      await saveFormIds(context, ids);
    }
  });
}

export function forgetForm(context: common.Context, formId: string): Promise<void> {
  return serial<void>(context, async (): Promise<void> => {
    const ids = (await loadFormIds(context)).filter((id: string) => id !== formId);
    await saveFormIds(context, ids);
    const choices = await loadWeekChoices(context);
    choices.delete(formId);
    await persistWeekChoices(context, choices);
  });
}

export function formIds(context: common.Context): Promise<Array<string>> {
  return serial<Array<string>>(context, async (): Promise<Array<string>> => {
    return await loadFormIds(context);
  });
}

async function persistWeekChoices(
  context: common.Context,
  choices: Map<string, WeekChoice>,
): Promise<void> {
  const entries: Array<WeekChoiceEntry> = [];
  choices.forEach((choice: WeekChoice, formId: string) => {
    if (typeof choice.anchor === 'string' &&
        choice.anchor.length === 10 &&
        typeof choice.week === 'number' &&
        choice.week > 0) {
      entries.push({
        formId: formId,
        anchor: choice.anchor,
        week: choice.week,
        term: choice.term,
      });
    }
  });
  const store = await freshPreferences(context);
  store.putSync(weekChoicesKey, JSON.stringify(entries));
  await store.flush();
}

async function loadWeekChoices(context: common.Context): Promise<Map<string, WeekChoice>> {
  const choices = new Map<string, WeekChoice>();
  const store = await freshPreferences(context);
  const raw = store.getSync(weekChoicesKey, '[]');
  if (typeof raw !== 'string') throw new Error('invalid week choices');
  const parsed: Array<WeekChoiceEntry> = JSON.parse(raw);
  if (!Array.isArray(parsed)) throw new Error('invalid week choices');
  for (let index = 0; index < parsed.length && index < 64; index++) {
    const entry = parsed[index];
    if (typeof entry.formId === 'string' &&
        entry.formId.length > 0 &&
        typeof entry.anchor === 'string' &&
        entry.anchor.length === 10 &&
        typeof entry.week === 'number' &&
        entry.week > 0) {
      choices.set(entry.formId, {
        anchor: entry.anchor,
        week: entry.week,
        term: typeof entry.term === 'string' ? entry.term : undefined,
      });
    }
  }
  return choices;
}

export function readWeekChoice(
  context: common.Context,
  formId: string,
): Promise<WeekChoice | undefined> {
  return serial<WeekChoice | undefined>(context, async (): Promise<WeekChoice | undefined> => {
    return (await loadWeekChoices(context)).get(formId);
  });
}

export function saveWeekChoice(
  context: common.Context,
  formId: string,
  choice: WeekChoice,
): Promise<void> {
  return serial<void>(context, async (): Promise<void> => {
    if (typeof choice.anchor !== 'string' ||
        choice.anchor.length !== 10 ||
        typeof choice.week !== 'number' ||
        choice.week < 1) {
      return;
    }
    const choices = await loadWeekChoices(context);
    choices.set(formId, {
      anchor: choice.anchor,
      week: choice.week,
      term: choice.term,
    });
    await persistWeekChoices(context, choices);
  });
}

export function clearWeekChoice(context: common.Context, formId: string): Promise<void> {
  return serial<void>(context, async (): Promise<void> => {
    const choices = await loadWeekChoices(context);
    choices.delete(formId);
    await persistWeekChoices(context, choices);
  });
}

export function changeWeek(
  context: common.Context,
  formId: string,
  step: number,
  nowSeconds: number = Date.now() / 1000,
): Promise<void> {
  return serial<void>(context, async (): Promise<void> => {
    if (!Number.isInteger(step) || step < -1 || step > 1) return;
    const choices = await loadWeekChoices(context);
    if (step === 0) {
      choices.delete(formId);
    } else {
      const state = await readState(context);
      if (state === undefined || state.snapshot === undefined) return;
      const view = buildViewData(state.snapshot, nowSeconds,
        bundleName(context), choices.get(formId));
      const next = Math.max(0, Math.min(view.week.weeks.length - 1, view.week.index + step));
      if (next === view.week.index || next < 0) return;
      choices.set(formId, {
        anchor: view.week.anchor,
        week: view.week.weeks[next].number,
        term: view.week.term,
      });
    }
    await persistWeekChoices(context, choices);
  });
}
