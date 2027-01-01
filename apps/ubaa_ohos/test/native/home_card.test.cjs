const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const test = require('node:test');
const assert = require('node:assert/strict');
const ts = require(process.env.UBAA_TYPESCRIPT);
const root = path.resolve(__dirname, '../../../..');
const etsRoot = path.join(root, 'apps/ubaa_ohos/ohos/entry/src/main/ets/homecard');
const fixture = JSON.parse(
  fs.readFileSync(path.join(root, 'fixtures/schedule_widget/snapshot_v2.json'), 'utf8'),
);

test('桌面卡片清单保留基线四种卡片、尺寸和默认项', () => {
  const profile = path.join(etsRoot, '../../resources/base/profile/home_card.json');
  const {forms} = JSON.parse(fs.readFileSync(profile, 'utf8'));
  assert.deepEqual(forms.map(form => [form.name, form.defaultDimension, form.supportDimensions, form.isDefault]), [
    ['home_card_up_next', '2*2', ['2*2'], true],
    ['home_card_today', '2*4', ['2*4'], false],
    ['home_card_todo', '2*4', ['2*4'], false],
    ['home_card_week', '6*4', ['6*4'], false],
  ]);
});

function compile(file) {
  return ts.transpileModule(fs.readFileSync(path.join(etsRoot, file), 'utf8'), {
    compilerOptions: {module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2021},
  }).outputText;
}

function run(source, requireStub = () => {
  throw new Error('未声明的平台依赖');
}) {
  const moduleValue = {exports: {}};
  vm.runInNewContext(source, {
    module: moduleValue,
    exports: moduleValue.exports,
    JSON,
    Math,
    Number,
    Date,
    Array,
    Map,
    Error,
    TextEncoder,
    require: requireStub,
  });
  return moduleValue.exports;
}

const model = run(compile('HomeCardModel.ets'));
const bundle = 'cn.edu.ubaa';

function build(now, dark = false, snapshot = fixture) {
  return model.buildViewData(snapshot, now, bundle);
}

test('同一份三端样例在相同时刻取出同一段状态表', () => {
  const morning = build(1794758400);
  assert.equal(morning.upNext.state, 'item');
  assert.equal(morning.upNext.hasPrimary, true);
  assert.equal(morning.upNext.primary.title, '高等数学');
  assert.equal(morning.upNext.primary.timeText, '8:00');
  assert.equal(morning.upNext.primary.place, '主楼 A201');
  assert.match(morning.upNext.primary.link, /^ubaa:\/\/widget\/open\?/);

  const ongoing = build(1794787200);
  assert.equal(ongoing.upNext.primary.ongoing, true);
  assert.equal(ongoing.upNext.primary.timeText, '至 9:35');
  assert.equal(ongoing.upNext.hasSecondary, true);
  assert.equal(ongoing.upNext.secondary.kind, 'next');

  const later = build(1794800700);
  assert.equal(later.upNext.primary.title, '研讨室预约');
  assert.equal(later.upNext.primary.tag, '预约');
});

test('每个状态表分段在 from 当刻都按同一份样例选中，不提前也不延后', () => {
  for (const segment of fixture.upNext) {
    const view = build(segment.from);
    if (segment.state === 'item' && segment.primary !== null) {
      assert.equal(view.upNext.hasPrimary, true);
      assert.equal(view.upNext.primary.title, segment.primary.title);
      assert.equal(view.upNext.primary.timeText,
        segment.primary.ongoing && segment.primary.endText !== null
          ? `至 ${segment.primary.endText}`
          : segment.primary.timeText);
    } else {
      assert.equal(view.upNext.hasPrimary, false);
      assert.equal(view.upNext.message, segment.message);
    }
  }
  for (const segment of fixture.today) {
    const view = build(segment.from);
    if (segment.state === 'items' && segment.rows.length > 0) {
      assert.equal(view.today.hasDayLabel, true);
      assert.equal(view.today.dayLabel, segment.dayLabel);
      assert.equal(view.today.rows[0].title, segment.rows[0].title);
    } else {
      assert.equal(view.today.rows.length, 0);
      assert.equal(view.today.message, segment.message);
    }
  }
  for (const segment of fixture.todo) {
    const view = build(segment.from);
    if (segment.state === 'items' && segment.smallRow !== null && segment.mediumRows.length > 0) {
      assert.equal(view.todo.hasSmall, true);
      assert.equal(view.todo.small.title, segment.smallRow.title);
      assert.equal(view.todo.rows[0].title, segment.mediumRows[0].title);
    } else {
      assert.equal(view.todo.rows.length, 0);
      assert.equal(view.todo.message, segment.message);
    }
  }
});

test('今天卡片保留表格里的空态与截止行，不自行判定没有日程', () => {
  const today = build(1794758400);
  assert.equal(today.today.state, 'items');
  assert.equal(today.today.hasDayLabel, true);
  assert.equal(today.today.dayLabel, '今天');
  assert.deepEqual(Array.from(today.today.rows, row => row.title),
    ['高等数学', '大学英语', '研讨室预约']);
  assert.equal(today.today.total, 4);
  assert.equal(today.today.hasMore, true);
  assert.equal(today.today.moreText, '还有 1 项');
  assert.equal(today.today.rows[1].endText, '11:45');
  assert.equal(today.today.hasDue, true);
  assert.equal(today.today.dueLine, '今天 1 项截止');
});

test('待办卡片使用共享的 small/medium 选法和已截止过滤结果', () => {
  const todo = build(1794758400);
  assert.equal(todo.todo.state, 'items');
  assert.equal(todo.todo.hasSmall, true);
  assert.equal(todo.todo.small.title, '合成考试');
  assert.deepEqual(Array.from(todo.todo.rows, row => row.title),
    ['合成考试', '合成作业', '合成待办']);
  assert.equal(todo.todo.rows[1].kind, 'judge');
  assert.match(todo.todo.rows[1].link, /judgeDetail/);

  const stale = build(1794832200);
  assert.equal(stale.todo.hasFooter, true);
  assert.match(stale.todo.footer, /截至/);
});

test('周课表从共享 semesters 取当前周并高亮今天', () => {
  const week = build(1794758400);
  assert.equal(week.week.label, '第一周');
  assert.equal(week.week.current, true);
  assert.equal(week.week.todayWeekday, 1);
  assert.deepEqual(Array.from(week.week.dates),
    ['11-16', '11-17', '11-18', '11-19', '11-20', '11-21', '11-22']);
  assert.equal(week.week.hasCourses, true);
  assert.equal(week.week.hasRows, true);
  assert.equal(week.week.rows.length, 2);
  assert.equal(week.week.rows[0].time, '08:00');
  assert.equal(week.week.rows[0].cells[0].title, '高等数学');
  assert.equal(week.week.rows[0].cells[0].time, '09:35');
  assert.equal(week.week.rows[0].cells[0].place, '主楼 A201');
  assert.equal(week.week.rows[0].cells[1].title, '');
  assert.equal(week.week.rows[1].time, '08:55');
  assert.equal(week.week.rows[0].endTime, '08:45');
  assert.equal(week.week.rows[1].endTime, '09:35');
  assert.equal(week.week.rows[1].cells[0].title, '高等数学');
  assert.equal(week.week.rows[0].cells[0].isFirst, true);
  assert.equal(week.week.rows[0].cells[0].isLast, false);
  assert.equal(week.week.rows[1].cells[0].isFirst, false);
  assert.equal(week.week.rows[1].cells[0].isLast, true);
});

test('周课表暴露上一周/本周/下一周，并按实例保存选择', () => {
  const snapshot = {
    version: 2,
    owner: 'synthetic',
    semesters: [{
      term: 'synthetic',
      name: 'Synthetic',
      weeks: [
        {number: 1, name: '第1周', start: '2026-11-16', end: '2026-11-22',
          courses: [], times: []},
        {number: 2, name: '第2周', start: '2026-11-23', end: '2026-11-29',
          courses: [], times: []},
        {number: 3, name: '第3周', start: '2026-11-30', end: '2026-12-06',
          courses: [], times: []},
      ],
    }],
    horizonEnd: 1797000000,
    upNext: null,
    today: null,
    todo: null,
  };
  const current = build(1794758400, false, snapshot);
  assert.equal(current.week.weekCount, 3);
  assert.equal(current.week.index, 0);
  assert.equal(current.week.currentIndex, 0);
  assert.equal(current.week.canGoBack, false);
  assert.equal(current.week.canGoForward, true);

  const saved = model.buildViewData(
    snapshot, 1794758400, 'cn.edu.ubaa',
    {anchor: '2026-11-16', term: 'synthetic', week: 2},
  );
  assert.equal(saved.week.index, 1);
  assert.equal(saved.week.label, '第2周');
  assert.equal(saved.week.canGoBack, true);
  assert.equal(saved.week.canGoForward, true);

  const stale = model.buildViewData(
    snapshot, 1794758400, 'cn.edu.ubaa',
    {anchor: '2026-11-09', term: 'synthetic', week: 2},
  );
  assert.equal(stale.week.index, 0);
});

test('北京时间 16:00 跨日只换算一次，周日深夜不会提前切到下周', () => {
  const snapshot = {
    version: 2,
    owner: 'synthetic',
    semesters: [{
      term: 'synthetic',
      name: 'Synthetic',
      weeks: [
        {number: 1, name: '第1周', start: '2026-11-23', end: '2026-11-29',
          courses: [], times: []},
        {number: 2, name: '第2周', start: '2026-11-30', end: '2026-12-06',
          courses: [], times: []},
      ],
    }],
    horizonEnd: 1797000000,
    upNext: null,
    today: null,
    todo: null,
  };
  const before = build(Date.UTC(2026, 10, 29, 15, 59) / 1000, false, snapshot);
  assert.equal(before.week.label, '第1周');
  assert.equal(before.week.current, true);
  const after = build(Date.UTC(2026, 10, 29, 16, 0) / 1000, false, snapshot);
  assert.equal(after.week.label, '第2周');
  assert.equal(after.week.current, true);
});

test('超过 horizonEnd 后状态表失效，但离线课表仍可查看', () => {
  const expired = build(1795968000);
  assert.equal(expired.upNext.hasPrimary, false);
  assert.equal(expired.today.rows.length, 0);
  assert.equal(expired.todo.rows.length, 0);
  assert.match(expired.today.message, /更新|载入/);
  assert.notEqual(expired.today.message, '今天没有日程');
  assert.equal(expired.week.hasCourses, true);
});

test('部分载入态和未载入态沿用 Dart 给出的文案', () => {
  const now = 1794758400;
  const snapshot = {
    version: 2,
    owner: '合成账号',
    semesters: [],
    horizonEnd: now + 3600,
    upNext: [{from: now, state: 'partial', message: '部分课表未载入', primary: null, secondary: null, cardLink: null}],
    today: [{from: now, state: 'partial', message: '部分课表未载入', dayLabel: null, rows: [], dueLine: null, cardLink: null}],
    todo: [{from: now, state: 'noData', message: '打开 UBAA 载入待办', smallRow: null, smallFooter: null, mediumRows: [], mediumFooter: null, staleText: null, cardLink: null}],
  };
  const view = build(now, false, snapshot);
  assert.equal(view.upNext.message, '部分课表未载入');
  assert.equal(view.today.message, '部分课表未载入');
  assert.equal(view.todo.message, '打开 UBAA 载入待办');
  assert.equal(view.week.hasCourses, false);
  assert.equal(view.week.message, '还没有课表，打开 UBAA 载入课表');
});

test('损坏快照、旧版本与外部链接都安全降级', () => {
  const invalid = build(1794758400, false, {version: 3, owner: 'x', semesters: []});
  assert.equal(invalid.upNext.hasPrimary, false);
  assert.equal(invalid.week.hasCourses, false);

  const external = {
    version: 2,
    owner: '合成账号',
    semesters: [],
    horizonEnd: 1794758400 + 3600,
    upNext: [{from: 1794758400, state: 'item', message: null,
      primary: {kind: 'course', title: '课程', place: null, timeText: '8:00', endText: null,
        ongoing: false, extraCount: 0, link: 'https://evil.example/'},
      secondary: null, cardLink: 'javascript:alert(1)'}],
    today: [],
    todo: [],
  };
  const view = build(1794758400, false, external);
  assert.equal(view.upNext.hasPrimary, true);
  assert.equal(view.upNext.primary.link, '');
  assert.equal(view.upNext.cardLink, '');
});

test('乱序或越过 horizon 的状态表不会被选中', () => {
  const broken = {
    ...fixture,
    upNext: [fixture.upNext[1], fixture.upNext[0], ...fixture.upNext.slice(2)],
  };
  const view = build(1794758400, false, broken);
  assert.equal(view.upNext.hasPrimary, false);
  assert.equal(view.upNext.state, 'needsUpdate');
  assert.match(view.upNext.message, /需要更新/);
});

test('快照缺少状态表时只缺状态表，不清空离线课表', () => {
  const view = build(1794758400, false, {...fixture, upNext: null, today: null, todo: null});
  assert.equal(view.upNext.hasPrimary, false);
  assert.equal(view.today.rows.length, 0);
  assert.equal(view.todo.rows.length, 0);
  assert.equal(view.week.hasCourses, true);
});

test('模型区分未载入和需要更新，并让坏状态表局部降级', () => {
  const missing = build(1794758400, false, undefined);
  const empty = model.buildViewData(undefined, 1794758400, bundle);
  assert.match(empty.today.message, /还没有|载入/);
  assert.equal(empty.today.state, 'missing');
  assert.match(empty.week.message, /还没有|载入/);
  const expired = build(fixture.horizonEnd);
  assert.equal(expired.today.state, 'needsUpdate');
  assert.match(expired.today.message, /需要更新/);
  for (const broken of [{}, [null], [{from: NaN}], [{from: Infinity}]]) {
    const snapshot = {...fixture, upNext: broken};
    const parsed = model.parseSnapshot(JSON.stringify(snapshot));
    assert.ok(parsed);
    const view = build(1794758400, false, parsed);
    assert.equal(view.upNext.state, 'needsUpdate');
    assert.equal(view.week.hasCourses, true);
    assert.equal(view.today.rows[0].title, missing.today.rows[0].title);
  }
});

test('partial 状态保留原消息并独立提示更新', () => {
  const snapshot = {...fixture,
    upNext: [{from: 1794758400, state: 'partial', message: '部分课表未载入'}],
    today: [{from: 1794758400, state: 'partial', message: '部分课表未载入'}],
    todo: [{from: 1794758400, state: 'partial', message: '部分待办未载入'}],
  };
  const view = build(1794758400, false, snapshot);
  for (const card of [view.upNext, view.today, view.todo]) {
    assert.equal(card.updateHint, '打开 UBAA 更新');
    assert.match(card.message, /部分/);
  }
});

test('同日多学期选最新起始，保存选择带 term 且只显示周展开课程', () => {
  const week = {number: 2, start: '2026-11-16', end: '2026-11-22',
    courses: [{day: 1, name: '新学期课程', startTime: '08:00'}]};
  const snapshot = {...fixture, semesters: [
    {term: 'old', weeks: [
      {number: 1, start: '2026-11-09', end: '2026-11-15'},
      {...week, name: '旧学期'},
    ]},
    {term: 'new', weeks: [{...week, name: '新学期'},
      {number: 3, name: '下一周', start: '2026-11-23', end: '2026-11-29',
        courses: [{day: 1, name: '不展开', startTime: '08:00'}]},
    ]},
  ]};
  const current = build(1794758400, false, snapshot).week;
  assert.equal(current.term, 'new');
  assert.equal(current.label, '新学期');
  assert.equal(current.weeks[1].number, 3);
  assert.equal(current.weeks[1].rows.length, 0);
  const explicit = model.buildViewData(snapshot, 1794758400, bundle,
    {anchor: '2026-11-16', term: 'old', week: 1}).week;
  assert.equal(explicit.term, 'old');
  assert.equal(explicit.weeks[explicit.index].number, 1);
  const missingWeek = model.buildViewData(snapshot, 1794758400, bundle,
    {anchor: '2026-11-16', term: 'old', week: 3}).week;
  assert.equal(missingWeek.term, 'old');
  assert.equal(missingWeek.label, '旧学期');
  for (const choice of [
    {anchor: '2026-11-16', term: 'removed', week: 3},
    {anchor: '2026-11-09', term: 'old', week: 1},
    {anchor: '2026-11-16', week: 3},
  ]) {
    const fallback = model.buildViewData(snapshot, 1794758400, bundle, choice).week;
    assert.equal(fallback.term, 'new');
    assert.equal(fallback.label, '新学期');
  }
  const saved = model.buildViewData(snapshot, 1794758400, bundle,
    {anchor: '2026-11-16', term: 'new', week: 3}).week;
  assert.equal(saved.label, '下一周');
  assert.equal(saved.rows[0].cells[0].title, '不展开');
  assert.equal(saved.weeks[0].rows.length, 0);
});

test('重叠课程各自从起始节次显示，输入逆序不改变展示顺序', () => {
  const courses = [
    {day: 1, name: '先开始', begin: 1, end: 3},
    {day: 1, name: '后开始', begin: 2, end: 3},
    {day: 1, name: '同节独立', begin: 2, end: 2},
  ];
  const snapshot = {...fixture, semesters: [{term: 'overlap', weeks: [{
    number: 1, start: '2026-11-16', end: '2026-11-22', courses,
    times: [1, 2, 3].map(section => ({section, start: `0${section + 7}:00`, end: `0${section + 7}:45`})),
  }]}]};
  const rows = build(1794758400, false, snapshot).week.rows;
  const starts = Array.from(rows).flatMap(row => Array.from(row.cells[0].entries)
    .filter(cell => cell.isFirst).map(cell => [row.section, cell.title]));
  assert.deepEqual(starts, [[1, '先开始'], [2, '同节独立'], [2, '后开始']]);
  snapshot.semesters[0].weeks[0].courses = courses.slice().reverse();
  const reversed = build(1794758400, false, snapshot).week.rows;
  assert.deepEqual(JSON.parse(JSON.stringify(reversed)), JSON.parse(JSON.stringify(rows)));
});

test('存储层可显式创建损坏后的更新态，不与从未载入混淆', () => {
  const view = model.createView(bundle, true);
  assert.equal(view.today.state, 'needsUpdate');
  assert.equal(view.week.state, 'needsUpdate');
  assert.match(view.week.message, /需要更新/);
  assert.equal(model.createView(bundle).today.state, 'missing');
});

test('坏条目和未知状态不冒充空闲，也不影响其他卡片', () => {
  for (const upNext of [
    [{from: 1794758400, state: 'item', primary: null}],
    [{from: 1794758400, state: 'item', primary: {title: ''}}],
    [{from: 1794758400, state: 'broken'}],
  ]) {
    const view = build(1794758400, false, {...fixture, upNext});
    assert.equal(view.upNext.state, 'needsUpdate');
    assert.match(view.upNext.message, /需要更新/);
    assert.equal(view.week.hasCourses, true);
    assert.equal(view.today.rows.length, 3);
  }
  const view = build(1794758400, false, {...fixture,
    today: [{from: 1794758400, state: 'items', rows: [null]}],
    todo: [{from: 1794758400, state: 'items', smallRow: null, mediumRows: []}],
  });
  assert.equal(view.today.state, 'needsUpdate');
  assert.equal(view.todo.state, 'needsUpdate');
});

test('标签、并行数量和次要条目独立链接保留', () => {
  const primaryLink = 'ubaa://widget/open?target=primary';
  const secondaryLink = 'ubaa://widget/open?target=secondary';
  const snapshot = {...fixture, upNext: [{from: 1794758400, state: 'item',
    primary: {title: '预约', tag: '预约', extraCount: 2, link: primaryLink},
    secondary: {text: '下一项', link: secondaryLink},
    cardLink: 'ubaa://widget/open?target=home'}]};
  const view = build(1794758400, false, snapshot);
  assert.equal(view.upNext.primary.tag, '预约');
  assert.equal(view.upNext.extraCount, 2);
  assert.equal(view.upNext.primary.link, primaryLink);
  assert.equal(view.upNext.secondary.link, secondaryLink);
  assert.notEqual(view.upNext.cardLink, primaryLink);
});

test('没有主条目的学期结束段仍保留独立考试提醒', () => {
  const segment = fixture.upNext.find(value => value.state === 'termEnd' && value.secondary);
  assert.ok(segment);
  const view = build(segment.from).upNext;
  assert.equal(view.hasPrimary, false);
  assert.equal(view.hasSecondary, true);
  assert.equal(view.secondary.text, segment.secondary.text);
  assert.equal(view.secondary.link, segment.secondary.link);
});

test('系统定时回调和翻周事件会重新读取并推送卡片', async () => {
  const updates = [];
  const refreshes = [];
  const choices = [];
  const cleared = [];
  const remembered = [];
  const view = {
    nextRefreshMinutes: 5,
    state: 'fresh',
    week: {
      weeks: [{number: 1}, {number: 2}, {number: 3}],
      index: 0,
      anchor: '2026-11-16',
    },
  };
  const ability = compile('HomeCardFormAbility.ets');
  const abilityModule = run(ability, name => {
    if (name === '@kit.FormKit') {
      return {
        FormExtensionAbility: class { context = {filesDir: '/data'}; },
        formInfo: {FormParam: {IDENTITY_KEY: 'ohos.extra.param.key.form_identity'}},
        formBindingData: {createFormBindingData: value => value},
        formProvider: {
          async updateForm(id, data) { updates.push([id, data]); },
          async setFormNextRefreshTime(id, minute) { refreshes.push([id, minute]); },
          async getPublishedFormInfoById() { return {colorMode: 0}; },
        },
      };
    }
    if (name === './HomeCardStore') {
      return {
        emptyBinding: () => ({state: 'empty'}),
        binding: value => value,
        async rememberForm(context, formId) { remembered.push(formId); },
        forgetForm() {},
        formIds: () => ['form-1'],
        readViewData: async () => view,
        changeWeek(context, formId, step) { choices.push([formId, step]); },
        clearWeekChoice(context, formId) { cleared.push(formId); },
      };
    }
    throw new Error(`未声明的平台依赖: ${name}`);
  });
  const form = new abilityModule.default();
  const created = form.onAddForm({parameters: {}});
  assert.deepEqual(created, {state: 'empty'});
  form.onUpdateForm('form-1');
  await new Promise(resolve => setImmediate(resolve));
  assert.deepEqual(remembered, ['form-1']);
  assert.deepEqual(updates, [['form-1', view]]);
  assert.deepEqual(refreshes, [['form-1', 5]]);

  remembered.length = 0;
  updates.length = 0;
  refreshes.length = 0;
  form.onConfigurationUpdate({colorMode: 0});
  await new Promise(resolve => setImmediate(resolve));
  assert.deepEqual(updates, [['form-1', view]]);

  updates.length = 0;
  form.onFormEvent('form-1', '{"event":"week","step":1}');
  await new Promise(resolve => setImmediate(resolve));
  assert.deepEqual(remembered, ['form-1']);
  assert.deepEqual(JSON.parse(JSON.stringify(choices)), [['form-1', 1]]);
  assert.deepEqual(updates, [['form-1', view]]);

  form.onFormEvent('form-1', 'week:0');
  await new Promise(resolve => setImmediate(resolve));
  assert.deepEqual(remembered, ['form-1', 'form-1']);
  assert.deepEqual(JSON.parse(JSON.stringify(choices)), [['form-1', 1], ['form-1', 0]]);
  assert.deepEqual(cleared, []);
});

test('卡片链接只在应用内链接且未就绪时排队', () => {
  const launch = run(compile('HomeCardLaunch.ets'));
  launch.captureLaunch({parameters: {link: 'ubaa://widget/open?owner=a&target=home'}});
  launch.captureLaunch({});
  assert.equal(launch.takeLaunch(), 'ubaa://widget/open?owner=a&target=home');
  launch.captureLaunch({uri: 'ubaa://open?target=mail'});
  launch.captureLaunch({parameters: {link: 'ubaa://opened?target=mail'}});
  assert.equal(launch.takeLaunch(), 'ubaa://open?target=mail');

  launch.captureLaunch({parameters: {link: 'https://evil.example/'}});
  assert.equal(launch.takeLaunch(), null);

  const delivered = [];
  launch.attachLaunch(link => delivered.push(link));
  launch.captureLaunch({parameters: {link: 'ubaa://widget/open?owner=a&target=agendaTodo'}});
  assert.deepEqual(delivered, ['ubaa://widget/open?owner=a&target=agendaTodo']);
  assert.equal(launch.takeLaunch(), null);
});
