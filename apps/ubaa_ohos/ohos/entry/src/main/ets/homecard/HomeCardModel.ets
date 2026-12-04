export interface RawCourse {
  name?: string;
  day?: number;
  begin?: number;
  end?: number;
  startTime?: string | null;
  endTime?: string | null;
  place?: string | null;
}

export interface RawTime {
  section?: number;
  start?: string | null;
  end?: string | null;
}

export interface RawWeek {
  number?: number;
  name?: string;
  start?: string;
  end?: string;
  courses?: RawCourse[];
  times?: RawTime[];
}

export interface RawSemester {
  term?: string;
  name?: string;
  weeks?: RawWeek[];
}

export interface RawSegment {
  from?: number;
  state?: string;
  message?: string | null;
  cardLink?: string | null;
}

export interface RawRow {
  kind?: string;
  tag?: string | null;
  title?: string;
  place?: string | null;
  timeText?: string;
  endText?: string | null;
  rangeText?: string | null;
  ongoing?: boolean;
  link?: string | null;
  extraCount?: number;
}

export interface RawSecondary {
  kind?: string;
  text?: string;
  link?: string | null;
}

export interface RawUpNext extends RawSegment {
  primary?: RawRow | null;
  secondary?: RawSecondary | null;
}

export interface RawToday extends RawSegment {
  dayLabel?: string | null;
  rows?: RawRow[];
  dueLine?: string | null;
}

export interface RawTodoRow {
  kind?: string;
  title?: string;
  leftText?: string;
  sub?: string;
  urgent?: boolean;
  link?: string | null;
}

export interface RawTodo extends RawSegment {
  smallRow?: RawTodoRow | null;
  smallFooter?: string | null;
  mediumRows?: RawTodoRow[];
  mediumFooter?: string | null;
  staleText?: string | null;
}

export interface RawSnapshot {
  version?: number;
  owner?: string;
  semesters?: RawSemester[];
  horizonEnd?: number;
  upNext?: RawUpNext[];
  today?: RawToday[];
  todo?: RawTodo[];
}

export interface StoredStateRaw {
  owner?: string;
  scope?: string;
  snapshot?: RawSnapshot;
}

export interface WeekChoice {
  anchor?: string;
  week?: number;
  term?: string;
}

export class HomeCardRow {
  kind: string = '';
  tag: string = '';
  title: string = '';
  place: string = '';
  timeText: string = '';
  endText: string = '';
  rangeText: string = '';
  ongoing: boolean = false;
  link: string = '';
}

export class HomeCardSecondary {
  kind: string = '';
  text: string = '';
  link: string = '';
}

export class UpNextView {
  state: string = 'missing';
  message: string = '还没有安排，打开 UBAA 载入';
  updateHint: string = '';
  hasPrimary: boolean = false;
  primary: HomeCardRow = new HomeCardRow();
  hasSecondary: boolean = false;
  secondary: HomeCardSecondary = new HomeCardSecondary();
  extraCount: number = 0;
  cardLink: string = '';
}

export class TodayView {
  state: string = 'missing';
  message: string = '还没有安排，打开 UBAA 载入';
  updateHint: string = '';
  dayLabel: string = '';
  hasDayLabel: boolean = false;
  rows: Array<HomeCardRow> = [];
  total: number = 0;
  moreText: string = '';
  hasMore: boolean = false;
  dueLine: string = '';
  hasDue: boolean = false;
  cardLink: string = '';
}

export class TodoView {
  state: string = 'missing';
  message: string = '还没有待办，打开 UBAA 载入';
  updateHint: string = '';
  hasSmall: boolean = false;
  small: HomeCardRow = new HomeCardRow();
  rows: Array<HomeCardRow> = [];
  footer: string = '';
  hasFooter: boolean = false;
  cardLink: string = '';
}

export class WeekCell {
  title: string = '';
  time: string = '';
  place: string = '';
  color: number = 0;
  isFirst: boolean = true;
  isLast: boolean = true;
  entries: Array<WeekCell> = [];
}

export class WeekRow {
  section: number = 0;
  time: string = '';
  endTime: string = '';
  cells: Array<WeekCell> = [];
}

export class WeekPage {
  number: number = 0;
  label: string = '';
  dates: Array<string> = [];
  current: boolean = false;
  rows: Array<WeekRow> = [];
  hasRows: boolean = false;
  hasCourses: boolean = false;
}

export class WeekView {
  state: string = 'missing';
  message: string = '还没有课表，打开 UBAA 载入课表';
  label: string = '课程表';
  dates: Array<string> = [];
  todayWeekday: number = 1;
  current: boolean = false;
  rows: Array<WeekRow> = [];
  hasRows: boolean = false;
  hasCourses: boolean = false;
  weeks: Array<WeekPage> = [];
  index: number = 0;
  currentIndex: number = 0;
  weekCount: number = 0;
  canGoBack: boolean = false;
  canGoForward: boolean = false;
  anchor: string = '';
  term: string = '';
}

export class HomeCardViewData {
  upNext: UpNextView = new UpNextView();
  today: TodayView = new TodayView();
  todo: TodoView = new TodoView();
  week: WeekView = new WeekView();
  bundleName: string = 'cn.edu.ubaa';
  nextRefreshMinutes: number = 0;
}

const WIDGET_LINK: string = 'ubaa://widget/open?';
const DAY_SECONDS: number = 86400;
const MAX_ROWS: number = 16;

function text(value: string | null | undefined, limit: number = 128): string {
  if (typeof value !== 'string') return '';
  return value.length > limit ? value.slice(0, limit) : value;
}

function safeLink(value: string | null | undefined): string {
  const link = text(value, 2048);
  return link.startsWith(WIDGET_LINK) ? link : '';
}

function pad2(value: number): string {
  return value < 10 ? `0${value}` : `${value}`;
}

function dayText(date: Date): string {
  return `${date.getUTCFullYear()}-${pad2(date.getUTCMonth() + 1)}-${pad2(date.getUTCDate())}`;
}

function campusDay(seconds: number): string {
  return dayText(new Date((seconds + 8 * 3600) * 1000));
}

function parseDay(value: string): Date | undefined {
  if (value.length !== 10) return undefined;
  const date = new Date(`${value}T00:00:00.000Z`);
  if (!Number.isFinite(date.getTime()) || dayText(date) !== value) return undefined;
  return date;
}

function isoWeekday(day: string): number {
  const date = parseDay(day);
  if (date === undefined) return 1;
  return ((date.getUTCDay() + 6) % 7) + 1;
}

function validOwner(value: string | undefined): boolean {
  return typeof value === 'string' && value.length > 0 && value.length <= 128;
}

export function validSnapshot(value: RawSnapshot | undefined): boolean {
  if (value === undefined || value === null || typeof value !== 'object' ||
      (value.version !== 1 && value.version !== 2) ||
      !validOwner(value.owner) ||
      (value.semesters !== undefined &&
        value.semesters !== null &&
        !Array.isArray(value.semesters))) {
    return false;
  }
  return true;
}

export function parseStoredState(raw: string): StoredStateRaw | undefined {
  try {
    const value: StoredStateRaw = JSON.parse(raw) as StoredStateRaw;
    if (!validOwner(value.owner) || typeof value.scope !== 'string') return undefined;
    if (value.snapshot !== undefined && !validSnapshot(value.snapshot)) return undefined;
    return value;
  } catch (_) {
    return undefined;
  }
}

export function parseSnapshot(raw: string): RawSnapshot | undefined {
  try {
    const value: RawSnapshot = JSON.parse(raw) as RawSnapshot;
    return validSnapshot(value) ? value : undefined;
  } catch (_) {
    return undefined;
  }
}

function validTable<T extends RawSegment>(
  table: T[] | undefined,
  horizon: number | undefined,
): boolean {
  if (table === undefined || table === null) return false;
  if (!Array.isArray(table) || table.length === 0) return false;
  if (typeof horizon !== 'number' || !Number.isFinite(horizon)) return false;
  let previous = -Number.MAX_SAFE_INTEGER;
  for (let index = 0; index < table.length; index++) {
    const segment = table[index];
    if (segment === null || typeof segment !== 'object') return false;
    const from = segment.from;
    if (typeof from !== 'number' || !Number.isFinite(from) || from <= previous || from >= horizon) {
      return false;
    }
    previous = from;
  }
  return true;
}

function pick<T extends RawSegment>(
  table: T[] | undefined,
  horizon: number | undefined,
  now: number,
): T | undefined {
  if (!validTable(table, horizon)) return undefined;
  if (!Array.isArray(table) || table.length === 0) return undefined;
  if (typeof horizon !== 'number' || now >= horizon) return undefined;
  let chosen: T | undefined = undefined;
  for (let index = 0; index < table.length; index++) {
    const value = table[index];
    if (typeof value.from !== 'number') continue;
    if (value.from <= now) chosen = value;
    else break;
  }
  return chosen ?? table[0];
}

function readRow(raw: RawRow | null | undefined): HomeCardRow {
  const row = new HomeCardRow();
  if (raw === null || raw === undefined) return row;
  row.kind = text(raw.kind, 32);
  row.tag = text(raw.tag, 32);
  row.title = text(raw.title, 80);
  row.place = text(raw.place, 80);
  row.timeText = text(raw.timeText, 32);
  row.endText = text(raw.endText, 32);
  row.rangeText = text(raw.rangeText, 32);
  row.ongoing = raw.ongoing === true;
  row.link = safeLink(raw.link);
  return row;
}

function readTodoRow(raw: RawTodoRow | null | undefined): HomeCardRow {
  const row = new HomeCardRow();
  if (raw === null || raw === undefined) return row;
  row.kind = text(raw.kind, 32);
  row.title = text(raw.title, 80);
  row.timeText = text(raw.leftText, 32);
  row.place = text(raw.sub, 80);
  row.ongoing = raw.urgent === true;
  row.link = safeLink(raw.link);
  return row;
}

function fillUpNext(view: HomeCardViewData, snapshot: RawSnapshot, now: number): void {
  const segment = pick(snapshot.upNext, snapshot.horizonEnd, now);
  if (segment === undefined) return;
  const state = text(segment.state, 16);
  if (['item', 'none', 'empty', 'termEnd', 'partial', 'noData'].indexOf(state) < 0) return;
  const primary = segment.primary;
  if (state === 'item' && (primary === null || primary === undefined ||
      text(primary.title, 80).length === 0)) return;
  view.upNext.state = state;
  view.upNext.updateHint = state === 'partial' ? '打开 UBAA 更新' : '';
  view.upNext.cardLink = safeLink(segment.cardLink);
  const secondary = segment.secondary;
  if (secondary !== null && secondary !== undefined) {
    const value = new HomeCardSecondary();
    value.kind = text(secondary.kind, 16);
    value.text = text(secondary.text, 80);
    value.link = safeLink(secondary.link);
    if (value.text.length > 0) {
      view.upNext.hasSecondary = true;
      view.upNext.secondary = value;
    }
  }
  if (view.upNext.state !== 'item' || primary === null || primary === undefined) {
    view.upNext.message = text(segment.message, 80) || '近期没有安排';
    return;
  }
  const row = readRow(primary);
  if (row.title.length === 0) {
    view.upNext.message = text(segment.message, 80) || '近期没有安排';
    return;
  }
  view.upNext.hasPrimary = true;
  if (row.ongoing && row.endText.length > 0) row.timeText = `至 ${row.endText}`;
  view.upNext.primary = row;
  if (typeof primary.extraCount === 'number' && Number.isFinite(primary.extraCount) && primary.extraCount > 0) {
    view.upNext.extraCount = Math.floor(primary.extraCount);
  }
}

function fillToday(view: HomeCardViewData, snapshot: RawSnapshot, now: number): void {
  const segment = pick(snapshot.today, snapshot.horizonEnd, now);
  if (segment === undefined) return;
  const state = text(segment.state, 16);
  if (['items', 'none', 'empty', 'termEnd', 'partial', 'noData'].indexOf(state) < 0) return;
  const rows = Array.isArray(segment.rows) ? segment.rows : [];
  if (state === 'items' && !rows.slice(0, 8).some((row: RawRow): boolean =>
    row !== null && row !== undefined && text(row.title, 80).length > 0)) return;
  view.today.state = state;
  view.today.updateHint = state === 'partial' ? '打开 UBAA 更新' : '';
  view.today.cardLink = safeLink(segment.cardLink);
  view.today.dueLine = text(segment.dueLine, 40);
  view.today.hasDue = view.today.dueLine.length > 0;
  if (view.today.state !== 'items' || rows.length === 0) {
    view.today.message = text(segment.message, 80) || '近期没有安排';
    return;
  }
  const dayLabel = text(segment.dayLabel, 24);
  if (dayLabel.length > 0) {
    view.today.dayLabel = dayLabel;
    view.today.hasDayLabel = true;
  }
  const output: Array<HomeCardRow> = [];
  for (let index = 0; index < rows.length && index < 8; index++) {
    const row = readRow(rows[index]);
    if (row.title.length > 0) output.push(row);
  }
  if (output.length === 0) {
    view.today.message = text(segment.message, 80) || '近期没有安排';
    return;
  }
  view.today.total = output.length;
  view.today.rows = output.slice(0, 3);
  if (output.length > 3) {
    view.today.moreText = `还有 ${output.length - 3} 项`;
    view.today.hasMore = true;
  }
}

function fillTodo(view: HomeCardViewData, snapshot: RawSnapshot, now: number): void {
  const segment = pick(snapshot.todo, snapshot.horizonEnd, now);
  if (segment === undefined) return;
  const state = text(segment.state, 16);
  if (['items', 'none', 'empty', 'partial', 'noData'].indexOf(state) < 0) return;
  const rows = Array.isArray(segment.mediumRows) ? segment.mediumRows : [];
  const small = readTodoRow(segment.smallRow);
  if (state === 'items' && (small.title.length === 0 ||
      !rows.slice(0, 3).some((row: RawTodoRow): boolean =>
        row !== null && row !== undefined && text(row.title, 80).length > 0))) return;
  view.todo.state = state;
  view.todo.updateHint = state === 'partial' ? '打开 UBAA 更新' : '';
  view.todo.cardLink = safeLink(segment.cardLink);
  if (view.todo.state === 'items' && rows.length > 0 && small.title.length > 0) {
    view.todo.hasSmall = true;
    view.todo.small = small;
    const output: Array<HomeCardRow> = [];
    for (let index = 0; index < rows.length && index < 3; index++) {
      const row = readTodoRow(rows[index]);
      if (row.title.length > 0) output.push(row);
    }
    view.todo.rows = output;
    const footer: Array<string> = [];
    const mediumFooter = text(segment.mediumFooter, 40);
    const staleText = text(segment.staleText, 40);
    if (mediumFooter.length > 0) footer.push(mediumFooter);
    if (staleText.length > 0) footer.push(staleText);
    view.todo.footer = footer.join(' · ');
    view.todo.hasFooter = view.todo.footer.length > 0;
    return;
  }
  view.todo.message = text(segment.message, 80) || '近期没有待办';
}

class SelectedWeek {
  semester: RawSemester;
  week: RawWeek;
  constructor(semester: RawSemester, week: RawWeek) {
    this.semester = semester;
    this.week = week;
  }
}

function validWeek(week: RawWeek): boolean {
  if (typeof week.number !== 'number' || week.number < 1) return false;
  const start = parseDay(text(week.start, 10));
  const end = parseDay(text(week.end, 10));
  if (start === undefined || end === undefined) return false;
  return start.getUTCDay() === 1 &&
    end.getTime() - start.getTime() === 6 * DAY_SECONDS * 1000;
}

function weeksOf(semester: RawSemester): Array<RawWeek> {
  const values = Array.isArray(semester.weeks) ? semester.weeks : [];
  const output: Array<RawWeek> = [];
  for (let index = 0; index < values.length && output.length < 80; index++) {
    const week = values[index];
    if (validWeek(week)) output.push(week);
  }
  output.sort((left: RawWeek, right: RawWeek): number =>
    (left.number ?? 0) - (right.number ?? 0));
  return output;
}

function firstStart(weeks: Array<RawWeek>): string {
  let value = '9999-12-31';
  for (let index = 0; index < weeks.length; index++) {
    const start = text(weeks[index].start, 10);
    if (start.length > 0 && start < value) value = start;
  }
  return value;
}

function containsDay(weeks: Array<RawWeek>, day: string): boolean {
  for (let index = 0; index < weeks.length; index++) {
    const start = text(weeks[index].start, 10);
    const end = text(weeks[index].end, 10);
    if (day >= start && day <= end) return true;
  }
  return false;
}

function selectWeek(snapshot: RawSnapshot, day: string, term: string): SelectedWeek | undefined {
  const semesters = Array.isArray(snapshot.semesters) ? snapshot.semesters : [];
  const available: Array<RawSemester> = [];
  for (let index = 0; index < semesters.length && index < 32; index++) {
    if (weeksOf(semesters[index]).length > 0) available.push(semesters[index]);
  }
  if (available.length === 0) return undefined;
  let semester: RawSemester | undefined = undefined;
  let latestStart = '';
  for (let index = 0; index < available.length; index++) {
    if (term.length > 0 && available[index].term === term) {
      semester = available[index];
      break;
    }
    const candidateWeeks = weeksOf(available[index]);
    const start = firstStart(candidateWeeks);
    if (containsDay(candidateWeeks, day) && start > latestStart) {
      semester = available[index];
      latestStart = start;
    }
  }
  if (semester === undefined) {
    let best = firstStart(weeksOf(available[0]));
    semester = available[0];
    for (let index = 1; index < available.length; index++) {
      const start = firstStart(weeksOf(available[index]));
      if (start > best) {
        best = start;
        semester = available[index];
      }
    }
  }
  const weeks = weeksOf(semester);
  if (weeks.length === 0) return undefined;
  for (let index = 0; index < weeks.length; index++) {
    const start = text(weeks[index].start, 10);
    const end = text(weeks[index].end, 10);
    if (day >= start && day <= end) return new SelectedWeek(semester, weeks[index]);
  }
  if (day < text(weeks[0].start, 10)) return new SelectedWeek(semester, weeks[0]);
  return new SelectedWeek(semester, weeks[weeks.length - 1]);
}

function minuteValue(value: string): number {
  const parts = value.split(':');
  if (parts.length !== 2) return 0;
  const hour = Number.parseInt(parts[0], 10);
  const minute = Number.parseInt(parts[1], 10);
  if (!Number.isFinite(hour) || !Number.isFinite(minute)) return 0;
  return hour * 60 + minute;
}

function courseStart(week: RawWeek, course: RawCourse): string {
  const explicit = text(course.startTime, 8);
  if (explicit.length > 0) return explicit;
  const times = Array.isArray(week.times) ? week.times : [];
  const section = typeof course.begin === 'number' ? course.begin : 0;
  for (let index = 0; index < times.length; index++) {
    if (times[index].section === section) return text(times[index].start, 8);
  }
  return '';
}

function courseEnd(week: RawWeek, course: RawCourse): string {
  const explicit = text(course.endTime, 8);
  if (explicit.length > 0) return explicit;
  const times = Array.isArray(week.times) ? week.times : [];
  const section = typeof course.end === 'number' ? course.end : 0;
  for (let index = 0; index < times.length; index++) {
    if (times[index].section === section) return text(times[index].end, 8);
  }
  return '';
}

function colorIndex(title: string): number {
  let hash = 0;
  for (let index = 0; index < title.length; index++) {
    hash = (hash * 31 + title.charCodeAt(index)) & 0x7fffffff;
  }
  return hash % 8;
}

function mondayOf(day: string): string {
  const date = parseDay(day);
  if (date === undefined) return day;
  const value = new Date(
    date.getTime() - (isoWeekday(day) - 1) * DAY_SECONDS * 1000,
  );
  return dayText(value);
}

function courseSection(week: RawWeek, course: RawCourse): number {
  if (typeof course.begin === 'number' && course.begin > 0) return course.begin;
  const start = text(course.startTime, 8);
  if (start.length === 0) return 0;
  const times = Array.isArray(week.times) ? week.times : [];
  for (let index = 0; index < times.length; index++) {
    if (text(times[index].start, 8) === start) {
      const section = times[index].section;
      return typeof section === 'number' ? section : 0;
    }
  }
  return 0;
}

function buildCell(
  week: RawWeek,
  values: Array<RawCourse>,
  fallbackEnd: string,
): WeekCell {
  const cell = new WeekCell();
  values.sort((left: RawCourse, right: RawCourse): number => {
    const start = minuteValue(courseStart(week, left)) - minuteValue(courseStart(week, right));
    if (start !== 0) return start;
    const section = courseSection(week, left) - courseSection(week, right);
    if (section !== 0) return section;
    const leftTitle = text(left.name);
    const rightTitle = text(right.name);
    const title = leftTitle === rightTitle ? 0 : (leftTitle < rightTitle ? -1 : 1);
    if (title !== 0) return title;
    const end = (left.end ?? 0) - (right.end ?? 0);
    return end !== 0 ? end : text(left.place).localeCompare(text(right.place));
  });
  const titles: Array<string> = [];
  let end = '';
  let place = '';
  for (let index = 0; index < values.length; index++) {
    const entry = new WeekCell();
    entry.title = text(values[index].name, 40);
    entry.time = courseEnd(week, values[index]) || fallbackEnd;
    entry.place = text(values[index].place, 32);
    entry.color = colorIndex(entry.title);
    if (entry.title.length > 0) cell.entries.push(entry);
    const title = text(values[index].name, 40);
    if (title.length > 0 && titles.indexOf(title) < 0) titles.push(title);
    if (end.length === 0) {
      const value = courseEnd(week, values[index]);
      end = value.length > 0 ? value : fallbackEnd;
    }
    if (place.length === 0) place = text(values[index].place, 32);
  }
  cell.title = titles.join(' / ');
  cell.time = end;
  cell.place = place;
  cell.color = titles.length > 0 ? colorIndex(titles[0]) : 0;
  return cell;
}

function buildRowsFromTimes(week: RawWeek, courses: Array<RawCourse>): Array<WeekRow> {
  const times = Array.isArray(week.times) ? week.times : [];
  const seen = new Set<number>();
  const slots: Array<RawTime> = [];
  for (let index = 0; index < times.length; index++) {
    const section = times[index].section;
    if (typeof section !== 'number' || section < 1 || seen.has(section)) continue;
    if (text(times[index].start, 8).length === 0) continue;
    seen.add(section);
    slots.push(times[index]);
  }
  if (slots.length === 0) return buildRowsFromCourses(week, courses);
  slots.sort((left: RawTime, right: RawTime): number =>
    (left.section ?? 0) - (right.section ?? 0));
  const rows: Array<WeekRow> = [];
  for (let index = 0; index < slots.length && index < 32; index++) {
    const slot = slots[index];
    const section = typeof slot.section === 'number' ? slot.section : 0;
    const row = new WeekRow();
    row.section = section;
    row.time = text(slot.start, 8);
    row.endTime = text(slot.end, 8);
    const cells: Array<WeekCell> = [];
    for (let weekday = 1; weekday <= 7; weekday++) {
      const values: Array<RawCourse> = [];
      for (let item = 0; item < courses.length; item++) {
        if (courses[item] === null || typeof courses[item] !== 'object' ||
            text(courses[item].name).length === 0) continue;
        const begin = courseSection(week, courses[item]);
        const finish = courses[item].end ?? begin;
        if (courses[item].day === weekday && begin > 0 &&
            begin <= section && section <= finish) {
          values.push(courses[item]);
        }
      }
      const cell = buildCell(week, values, text(slot.end, 8));
      for (let item = 0; item < values.length; item++) {
        const begin = courseSection(week, values[item]);
        const finish = values[item].end ?? begin;
        const entry = cell.entries[item];
        if (entry !== undefined) {
          entry.isFirst = section === begin;
          entry.isLast = section === finish;
        }
      }
      cell.isFirst = cell.entries.some((entry: WeekCell): boolean => entry.isFirst);
      cell.isLast = cell.entries.every((entry: WeekCell): boolean => entry.isLast);
      cells.push(cell);
    }
    row.cells = cells;
    rows.push(row);
  }
  return rows;
}

function buildRowsFromCourses(week: RawWeek, courses: Array<RawCourse>): Array<WeekRow> {
  const grouped = new Map<string, Map<number, RawCourse[]>>();
  for (let index = 0; index < courses.length && index < 512; index++) {
    const course = courses[index];
    const dayOfWeek = typeof course.day === 'number' ? course.day : 0;
    if (dayOfWeek < 1 || dayOfWeek > 7) continue;
    if (text(course.name, 80).length === 0) continue;
    const time = courseStart(week, course);
    if (time.length === 0) continue;
    let slots = grouped.get(time);
    if (slots === undefined) {
      slots = new Map<number, RawCourse[]>();
      grouped.set(time, slots);
    }
    let values = slots.get(dayOfWeek);
    if (values === undefined) {
      values = [];
      slots.set(dayOfWeek, values);
    }
    values.push(course);
  }
  const times: Array<string> = [];
  grouped.forEach((_value: Map<number, RawCourse[]>, key: string) => {
    times.push(key);
  });
  times.sort((left: string, right: string): number => {
    const delta = minuteValue(left) - minuteValue(right);
    return delta !== 0 ? delta : left.localeCompare(right);
  });
  const rows: Array<WeekRow> = [];
  for (let index = 0; index < times.length && index < MAX_ROWS; index++) {
    const time = times[index];
    const slots = grouped.get(time);
    const row = new WeekRow();
    row.section = index + 1;
    row.time = time;
    const cells: Array<WeekCell> = [];
    for (let weekday = 1; weekday <= 7; weekday++) {
      const values = slots === undefined ? undefined : slots.get(weekday);
      cells.push(buildCell(
        week,
        values === undefined ? [] : values,
        '',
      ));
    }
    row.cells = cells;
    rows.push(row);
  }
  return rows;
}

function buildWeekPage(week: RawWeek, day: string, expand: boolean): WeekPage {
  const page = new WeekPage();
  page.number = typeof week.number === 'number' ? week.number : 0;
  page.label = text(week.name, 32) || `第${page.number}周`;
  const start = parseDay(text(week.start, 10));
  const end = parseDay(text(week.end, 10));
  if (start !== undefined && end !== undefined) {
    page.current = day >= dayText(start) && day <= dayText(end);
  }
  if (start !== undefined) {
    const dates: Array<string> = [];
    for (let offset = 0; offset < 7; offset++) {
      const value = new Date(start.getTime() + offset * DAY_SECONDS * 1000);
      dates.push(`${pad2(value.getUTCMonth() + 1)}-${pad2(value.getUTCDate())}`);
    }
    page.dates = dates;
  }
  if (!expand) return page;
  const courses = Array.isArray(week.courses) ? week.courses : [];
  const rows = buildRowsFromTimes(week, courses);
  page.rows = rows;
  page.hasRows = rows.length > 0;
  let hasCourses = false;
  for (let index = 0; index < rows.length && !hasCourses; index++) {
    for (let cell = 0; cell < rows[index].cells.length; cell++) {
      if (rows[index].cells[cell].title.length > 0) {
        hasCourses = true;
        break;
      }
    }
  }
  page.hasCourses = hasCourses;
  return page;
}

function fillWeek(
  view: HomeCardViewData,
  snapshot: RawSnapshot,
  now: number,
  saved?: WeekChoice,
): void {
  const day = campusDay(now);
  view.week.todayWeekday = isoWeekday(day);
  const anchor = mondayOf(day);
  const savedTerm = saved?.anchor === anchor ? text(saved?.term) : '';
  const selected = selectWeek(snapshot, day, savedTerm);
  if (selected === undefined) return;
  const weeks = weeksOf(selected.semester);
  if (weeks.length === 0) return;
  const baseIndex = weeks.findIndex(
    (week: RawWeek): boolean => week.number === selected.week.number,
  );
  const term = text(selected.semester.term);
  const currentIndex = baseIndex < 0 ? 0 : baseIndex;
  let index = currentIndex;
  if (
    saved !== undefined &&
    savedTerm.length > 0 && savedTerm === term &&
    typeof saved.week === 'number'
  ) {
    for (let candidate = 0; candidate < weeks.length; candidate++) {
      if (weeks[candidate].number === saved.week) {
        index = candidate;
        break;
      }
    }
  }
  const pages: Array<WeekPage> = [];
  for (let candidate = 0; candidate < weeks.length; candidate++) {
    pages.push(buildWeekPage(weeks[candidate], day, candidate === index));
  }
  view.week.term = term;
  view.week.weeks = pages;
  view.week.index = index;
  view.week.currentIndex = currentIndex;
  view.week.weekCount = pages.length;
  view.week.canGoBack = index > 0;
  view.week.canGoForward = index < pages.length - 1;
  view.week.anchor = anchor;
  const page = pages[index];
  view.week.label = page.label;
  view.week.dates = page.dates;
  view.week.current = page.current;
  view.week.rows = page.rows;
  view.week.hasRows = page.hasRows;
  view.week.hasCourses = page.hasCourses;
  view.week.state = page.hasRows ? 'items' : 'empty';
  view.week.message = page.hasRows ? '' : '本周没有已安排课程';
}

function nextRefresh(snapshot: RawSnapshot, now: number): number {
  const horizon = snapshot.horizonEnd;
  if (typeof horizon !== 'number' || !Number.isFinite(horizon) || horizon <= now) return 0;
  let next = horizon;
  const tables: Array<RawSegment[] | undefined> = [
    snapshot.upNext,
    snapshot.today,
    snapshot.todo,
  ];
  for (let index = 0; index < tables.length; index++) {
    const table = tables[index];
    if (table === undefined || table === null) continue;
    if (!Array.isArray(table)) continue;
    if (!validTable(table, horizon)) continue;
    for (let item = 0; item < table.length; item++) {
      const from = table[item].from;
      if (typeof from === 'number' && from > now) {
        if (from < next) next = from;
        break;
      }
    }
  }
  return Math.max(5, Math.ceil((next - now) / 60));
}

export function createView(
  bundleName: string,
  needsUpdate: boolean = false,
): HomeCardViewData {
  const view = new HomeCardViewData();
  view.bundleName = bundleName;
  if (needsUpdate) {
    view.upNext.state = 'needsUpdate';
    view.today.state = 'needsUpdate';
    view.todo.state = 'needsUpdate';
    view.week.state = 'needsUpdate';
    view.upNext.message = '需要更新，打开 UBAA 更新今日安排';
    view.today.message = '需要更新，打开 UBAA 更新今日安排';
    view.todo.message = '需要更新，打开 UBAA 更新待办';
    view.week.message = '需要更新，打开 UBAA 更新课程表';
  }
  return view;
}

export function buildViewData(
  snapshot: RawSnapshot | undefined,
  now: number,
  bundleName: string,
  savedWeek?: WeekChoice,
): HomeCardViewData {
  const view = createView(bundleName, snapshot !== undefined);
  if (snapshot === undefined) return view;
  if (!validSnapshot(snapshot)) return view;
  view.week = new WeekView();
  view.week.todayWeekday = isoWeekday(campusDay(now));
  fillUpNext(view, snapshot, now);
  fillToday(view, snapshot, now);
  fillTodo(view, snapshot, now);
  fillWeek(view, snapshot, now, savedWeek);
  view.nextRefreshMinutes = nextRefresh(snapshot, now);
  return view;
}
