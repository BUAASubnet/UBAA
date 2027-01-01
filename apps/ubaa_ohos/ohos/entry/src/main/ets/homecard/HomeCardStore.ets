import { common } from '@kit.AbilityKit';
import { formBindingData } from '@kit.FormKit';
import { util } from '@kit.ArkTS';
import { fileIo } from '@kit.CoreFileKit';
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

const legacyKeyAlias: string = 'ubaa.schedule.widgets.v1';
const legacySnapshotFile: string = 'schedule-widgets.enc';
const legacyFormsPrefsFile: string = 'ubaa_home_card_forms';
const storageSubdir: string = 'UBAA';
const snapshotFile: string = 'schedule-widgets.json';
const formsFile: string = 'home-card-forms.json';
const lockFile: string = 'schedule-widgets.lock';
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

interface FormStateFile {
  ids?: Array<string>;
  weeks?: Array<WeekChoiceEntry>;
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

function storageDir(context: common.Context): string {
  return `${context.getApplicationContext().filesDir}/${storageSubdir}`;
}

function snapshotPath(context: common.Context): string {
  return `${storageDir(context)}/${snapshotFile}`;
}

function formsPath(context: common.Context): string {
  return `${storageDir(context)}/${formsFile}`;
}

function lockPath(context: common.Context): string {
  return `${storageDir(context)}/${lockFile}`;
}

function ensureStorageDir(context: common.Context): void {
  const dir = storageDir(context);
  if (fileIo.accessSync(dir)) return;
  try {
    fileIo.mkdirSync(dir, true);
  } catch (error) {
    if ((error as BusinessError)?.code !== 13900015) {
      throw new Error('storage dir failed');
    }
  }
}

let pending: Promise<void> = Promise.resolve();
let legacyKeyCleaned: boolean = false;

function serial<T>(context: common.Context, operation: () => Promise<T>): Promise<T> {
  const result = pending.then(async (): Promise<T> => {
    ensureStorageDir(context);
    const file = fileIo.openSync(lockPath(context),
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

function exactBuffer(data: Uint8Array): ArrayBuffer {
  return data.buffer.slice(data.byteOffset, data.byteOffset + data.byteLength);
}

async function readBytes(path: string, maxSize: number): Promise<Uint8Array | undefined> {
  const stat = await Promise.resolve().then((): fileIo.Stat => fileIo.statSync(path))
    .catch((error: BusinessError): undefined => {
      if (error?.code === 13900002) return undefined;
      throw new Error('snapshot stat failed');
    });
  if (stat === undefined) return undefined;
  if (stat.size <= 0 || stat.size > maxSize) {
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

async function writeBytes(path: string, data: Uint8Array): Promise<void> {
  const temporary = `${path}.tmp`;
  const buffer = exactBuffer(data);
  try {
    const file = fileIo.openSync(
      temporary,
      fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC,
    );
    try {
      const count = fileIo.writeSync(file.fd, buffer);
      if (count !== data.byteLength) throw new Error('incomplete snapshot');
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

async function cleanupLegacy(context: common.Context): Promise<void> {
  const appContext = context.getApplicationContext();
  const root = appContext.filesDir;
  const prefsDir: string = appContext.preferencesDir;
  const legacyPaths: Array<string> = [
    `${root}/${legacySnapshotFile}`,
    `${root}/${legacySnapshotFile}.tmp`,
    `${root}/${legacySnapshotFile}.lock`,
  ];
  if (typeof prefsDir === 'string' && prefsDir.length > 0) {
    legacyPaths.push(
      `${prefsDir}/${legacyFormsPrefsFile}`,
      `${prefsDir}/${legacyFormsPrefsFile}.bak`,
      `${prefsDir}/${legacyFormsPrefsFile}.lock`,
    );
  }
  for (let index = 0; index < legacyPaths.length; index++) {
    try {
      fileIo.unlinkSync(legacyPaths[index]);
    } catch (_) {
    }
  }
  if (!legacyKeyCleaned) {
    try {
      await huks.deleteKeyItem(legacyKeyAlias, { properties: [] });
      legacyKeyCleaned = true;
    } catch (error) {
      if ((error as BusinessError)?.code === 12000011) {
        legacyKeyCleaned = true;
      }
    }
  }
}

function decodeText(bytes: Uint8Array): string {
  return new util.TextDecoder('utf-8').decodeWithStream(bytes);
}

function encodeText(text: string): Uint8Array {
  return new util.TextEncoder().encodeInto(text);
}

async function readFormState(context: common.Context): Promise<FormStateFile> {
  const bytes = await readBytes(formsPath(context), limit);
  if (bytes === undefined) return { ids: [], weeks: [] };
  const parsed: FormStateFile = JSON.parse(decodeText(bytes)) as FormStateFile;
  if (parsed === null || typeof parsed !== 'object') {
    throw new Error('invalid form state');
  }
  const rawIds = parsed.ids ?? [];
  const rawWeeks = parsed.weeks ?? [];
  if (!Array.isArray(rawIds) || !Array.isArray(rawWeeks)) {
    throw new Error('invalid form state');
  }
  const ids = rawIds.filter((id: string): boolean => typeof id === 'string' && id.length > 0);
  const weeks: Array<WeekChoiceEntry> = [];
  for (let index = 0; index < rawWeeks.length && index < 64; index++) {
    const entry = rawWeeks[index];
    if (entry !== null &&
        typeof entry === 'object' &&
        typeof entry.formId === 'string' &&
        entry.formId.length > 0 &&
        typeof entry.anchor === 'string' &&
        entry.anchor.length === 10 &&
        typeof entry.week === 'number' &&
        entry.week > 0) {
      weeks.push({
        formId: entry.formId,
        anchor: entry.anchor,
        week: entry.week,
        term: typeof entry.term === 'string' ? entry.term : undefined,
      });
    }
  }
  return { ids: ids, weeks: weeks };
}

async function writeFormState(
  context: common.Context,
  ids: Array<string>,
  weeks: Array<WeekChoiceEntry>,
): Promise<void> {
  const data = encodeText(JSON.stringify({ ids: ids, weeks: weeks }));
  if (data.byteLength > limit) throw new Error('form state too large');
  await writeBytes(formsPath(context), data);
}

async function revokeState(context: common.Context): Promise<void> {
  let failed = false;
  let ids: Array<string> = [];
  let shouldRewriteForms = false;
  try {
    const forms = await readFormState(context);
    ids = forms.ids ?? [];
    shouldRewriteForms = (forms.weeks ?? []).length > 0;
  } catch (_) {
    shouldRewriteForms = true;
  }
  if (shouldRewriteForms) {
    try {
      await writeFormState(context, ids, []);
    } catch (_) {
      failed = true;
    }
  }
  await cleanupLegacy(context);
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
  const bytes = await readBytes(snapshotPath(context), limit);
  if (bytes === undefined) return undefined;
  const parsed = parseStoredState(decodeText(bytes));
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
  await cleanupLegacy(context);
  const bytes = encodeText(JSON.stringify(state));
  if (bytes.byteLength > limit) throw new Error('snapshot too large');
  await writeBytes(snapshotPath(context), bytes);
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

function choicesMapFromState(forms: FormStateFile): Map<string, WeekChoice> {
  const choices = new Map<string, WeekChoice>();
  const weeks = forms.weeks ?? [];
  for (let index = 0; index < weeks.length; index++) {
    const entry = weeks[index];
    choices.set(entry.formId, {
      anchor: entry.anchor,
      week: entry.week,
      term: entry.term,
    });
  }
  return choices;
}

function choicesEntriesFromMap(choices: Map<string, WeekChoice>): Array<WeekChoiceEntry> {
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
  return entries;
}

export function readViews(
  context: common.Context,
  ids: Array<string>,
  nowSeconds: number = Date.now() / 1000,
  names: Array<string> = [],
): Promise<Array<HomeCardViewData>> {
  return serial<Array<HomeCardViewData>>(context, async (): Promise<Array<HomeCardViewData>> => {
    const state = await readState(context);
    const choices = choicesMapFromState(await readFormState(context));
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

export function rememberForm(context: common.Context, formId: string): Promise<void> {
  return serial<void>(context, async (): Promise<void> => {
    const forms = await readFormState(context);
    const ids = forms.ids ?? [];
    if (!ids.includes(formId)) {
      ids.push(formId);
      await writeFormState(context, ids, forms.weeks ?? []);
    }
  });
}

export function forgetForm(context: common.Context, formId: string): Promise<void> {
  return serial<void>(context, async (): Promise<void> => {
    const forms = await readFormState(context);
    const ids = (forms.ids ?? []).filter((id: string): boolean => id !== formId);
    const weeks = (forms.weeks ?? []).filter((entry: WeekChoiceEntry): boolean => entry.formId !== formId);
    await writeFormState(context, ids, weeks);
  });
}

export function formIds(context: common.Context): Promise<Array<string>> {
  return serial<Array<string>>(context, async (): Promise<Array<string>> => {
    return (await readFormState(context)).ids ?? [];
  });
}

export function readWeekChoice(
  context: common.Context,
  formId: string,
): Promise<WeekChoice | undefined> {
  return serial<WeekChoice | undefined>(context, async (): Promise<WeekChoice | undefined> => {
    return choicesMapFromState(await readFormState(context)).get(formId);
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
    const forms = await readFormState(context);
    const choices = choicesMapFromState(forms);
    choices.set(formId, {
      anchor: choice.anchor,
      week: choice.week,
      term: choice.term,
    });
    await writeFormState(context, forms.ids ?? [], choicesEntriesFromMap(choices));
  });
}

export function clearWeekChoice(context: common.Context, formId: string): Promise<void> {
  return serial<void>(context, async (): Promise<void> => {
    const forms = await readFormState(context);
    const choices = choicesMapFromState(forms);
    choices.delete(formId);
    await writeFormState(context, forms.ids ?? [], choicesEntriesFromMap(choices));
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
    const forms = await readFormState(context);
    const choices = choicesMapFromState(forms);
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
    await writeFormState(context, forms.ids ?? [], choicesEntriesFromMap(choices));
  });
}
