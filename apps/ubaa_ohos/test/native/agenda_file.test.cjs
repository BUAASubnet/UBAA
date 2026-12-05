// 执行实际 ArkTS 插件，验证保存面板授权、原生 URI 写入、失败清理与一次性选择。
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const test = require('node:test');
const assert = require('node:assert/strict');
const {createTestTempDirectory} = require('../../../../scripts/tests/test_tmp.cjs');
const ts = require(process.env.UBAA_TYPESCRIPT);
const root = path.resolve(__dirname, '../../../..');
const sourcePath = path.join(root, 'apps/ubaa_ohos/ohos/entry/src/main/ets/platform/AgendaFilePlugin.ets');
const compiled = ts.transpileModule(fs.readFileSync(sourcePath, 'utf8'), {
  compilerOptions: {module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2021},
}).outputText;

function fixture(t, mode = 'local') {
  const directory = createTestTempDirectory('ubaa_ohos_agenda_file');
  let plugin;
  t.after(() => {
    try {
      plugin?.onDetachedFromEngine({});
    } finally {
      fs.rmSync(directory, {recursive: true, force: true});
    }
  });
  const source = path.join(directory, 'source.pdf');
  const destination = path.join(directory, '报告.pdf');
  const body = Buffer.from('synthetic pdf payload');
  fs.writeFileSync(source, body, {mode: 0o600});
  const host = mode === 'media' ? 'media' : 'docs';
  const supportsFolderSelection = !mode.startsWith('placeholder');
  const uri = 'file://' + host + encodeURI(destination) + (mode === 'remote' ? '?networkid=synthetic' : '');
  const events = [], opened = new Set();
  class FileUri {
    constructor(value) {this.url = new URL(value);}
    get path() {return decodeURIComponent(this.url.pathname);}
    get authority() {return this.url.host;}
    get scheme() {return this.url.protocol.slice(0, -1);}
    isRemoteUri() {return this.url.searchParams.has('networkid');}
  }
  const openLocal = (value, flags) => {
    const filePath = value === uri ? destination : value;
    assert.ok(!filePath.includes('://'));
    events.push('open');
    const nativeFlags =
      (flags & 2 ? fs.constants.O_RDWR : fs.constants.O_RDONLY) |
      (flags & 64 ? fs.constants.O_CREAT : 0) |
      (flags & 512 ? fs.constants.O_TRUNC : 0);
    const fd = fs.openSync(filePath, nativeFlags, 0o600);
    opened.add(fd);
    return {fd};
  };
  let shared;
  const copyPause = {};
  const core = {
    fileIo: {
      OpenMode: {READ_ONLY: 0, READ_WRITE: 2, CREATE: 64, TRUNC: 512},
      accessSync: fs.existsSync,
      mkdirSync: fs.mkdirSync,
      listFileSync: fs.readdirSync,
      statSync: value => ({
        mtime: typeof value === 'number'
          ? fs.fstatSync(value).mtimeMs / 1000
          : fs.statSync(value).mtimeMs / 1000,
        size: typeof value === 'number'
          ? fs.fstatSync(value).size
          : fs.statSync(value).size,
      }),
      unlinkSync(value) {
        assert.ok(!value.includes('://'));
        assert.equal(opened.size, 0);
        events.push('unlink');
        if (mode === 'cleanup' || mode === 'placeholder-no-delete') throw Error('合成清理失败');
        fs.unlinkSync(value);
      },
      openSync: openLocal,
      async open(value, flags) {return openLocal(value, flags);},
      async copyFile(input, output) {
        assert.equal(input, source);
        events.push('copy');
        if (mode === 'race' && !copyPause.firstDone) {
          copyPause.firstDone = true;
          fs.writeSync(output, body.subarray(0, 4));
          copyPause.onStarted?.();
          await copyPause.release;
          throw Object.assign(new Error('合成复制 I/O 失败'), {code: 13900005});
        }
        const fail = mode === 'partial' || mode === 'partial-existing' || mode === 'cleanup';
        fs.writeSync(output, fail ? body.subarray(0, 4) : body);
        if (fail) throw Object.assign(new Error('合成复制 I/O 失败'), {code: 13900005});
      },
      writeSync: (fd, bytes) => fs.writeSync(fd, Buffer.from(bytes)),
      closeSync(file) {
        events.push('close');
        fs.closeSync(file.fd);
        opened.delete(file.fd);
      },
    },
    fileUri: {FileUri, getUriFromPath: value => 'file://' + value},
    picker: {
      DocumentSaveOptions: class {},
      DocumentViewPicker: class {
        async save(options) {
          if (supportsFolderSelection) {
            assert.equal(options.autoCreateEmptyFile, false);
          } else {
            assert.equal(options.autoCreateEmptyFile, undefined);
            fs.writeFileSync(destination, '');
          }
          return [uri];
        }
      },
    },
  };
  const moduleValue = {exports: {}};
  vm.runInNewContext(compiled, {
    canIUse(syscap) {
      return syscap === 'SystemCapability.FileManagement.UserFileService.FolderSelection'
        ? supportsFolderSelection
        : false;
    },
    module: moduleValue,
    exports: moduleValue.exports,
    require(name) {
    if (name === '@kit.CoreFileKit') return core;
    if (name === '@kit.ArkTS') return {util: {}};
    if (name === '@kit.AbilityKit') return {};
    if (name === '@kit.ArkData') return {uniformTypeDescriptor: {UniformDataType: {FILE: 'general.file'}}};
    if (name === '@kit.ShareKit') return {systemShare: {
      SharedData: class {constructor(data) {this.data = data;}},
      ShareController: class {
        constructor(data) {this.data = data;}
        async show() {shared = this.data.data;}
      },
      SelectionMode: {SINGLE: 0}, SharePreviewMode: {DEFAULT: 0},
    }};
    if (name === '@ohos/flutter_ohos') return {MethodChannel: class {setMethodCallHandler() {}}};
    throw Error('未声明的平台依赖');
  }});
  plugin = new moduleValue.exports.default({cacheDir: directory});
  plugin.onAttachedToEngine({getBinaryMessenger() {return {};}});
  async function invoke(method, args) {
    return new Promise((resolve, reject) => plugin.onMethodCall({method, args: new Map(Object.entries(args))}, {
      success(value) {events.push('success');resolve({value, openFiles: opened.size});},
      error(code) {events.push('error');reject(Object.assign(Error('原生文件交付失败'), {code}));},
      notImplemented() {reject(Error('未实现的入口'));},
    }));
  }
  return {
    source,
    destination,
    body,
    events,
    copyPause,
    reportDirectory: path.join(directory, 'diagnostic_reports'),
    get shared() {return shared;},
    share: (name, bytes) => invoke('shareReport', {name, bytes}),
    select: async () => (await invoke('select', {name: '报告.pdf', kind: 'binary'})).value,
    writeFile: (selection, file = source) => invoke('writeFile', {selection, path: file}),
    discard: selection => invoke('discard', {selection}),
  };
}

test('具备 FolderSelection 能力且未预建空文件时 writeFile 通过授权 URI 创建并写入完整正文，且选择只能消费一次', async t => {
  const f = fixture(t);
  const selection = await f.select();
  assert.equal(fs.existsSync(f.destination), false);
  await assert.rejects(f.writeFile('invalid-selection'), {code: 'expired'});
  const res = await f.writeFile(selection);
  assert.equal(res.openFiles, 0);
  assert.deepEqual(fs.readFileSync(f.destination), f.body);
  assert.deepEqual(f.events.slice(-2), ['close', 'success']);
  await assert.rejects(f.writeFile(selection), {code: 'expired'});
});

test('手机端无 FolderSelection 能力并预建 0 字节占位文件时，writeFile 仍能直接覆盖写入', async t => {
  const f = fixture(t, 'placeholder');
  const selection = await f.select();
  assert.equal(fs.statSync(f.destination).size, 0);
  const res = await f.writeFile(selection);
  assert.equal(res.openFiles, 0);
  assert.deepEqual(fs.readFileSync(f.destination), f.body);
});

test('预建 0 字节占位后调用 discard 会清理空文件而不留残留', async t => {
  const f = fixture(t, 'placeholder-discard');
  const selection = await f.select();
  assert.equal(fs.existsSync(f.destination), true);
  await f.discard(selection);
  assert.equal(fs.existsSync(f.destination), false);
});

test('手机端无删除权限时，discard 清理预建 0 字节占位失败但仍正常返回', async t => {
  const f = fixture(t, 'placeholder-no-delete');
  const selection = await f.select();
  assert.equal(fs.existsSync(f.destination), true);
  await f.discard(selection);
  assert.equal(fs.existsSync(f.destination), true);
});

test('已有非空文件且在系统保存面板确认后可正常覆盖写入', async t => {
  const f = fixture(t);
  fs.writeFileSync(f.destination, 'existing-content');
  const selection = await f.select();
  await f.writeFile(selection);
  assert.deepEqual(fs.readFileSync(f.destination), f.body);
});

test('已有非空文件且复制失败时，报 write_failed 且不删除目标文件', async t => {
  const f = fixture(t, 'partial-existing');
  fs.writeFileSync(f.destination, 'existing-content');
  const selection = await f.select();
  f.events.length = 0;
  await assert.rejects(f.writeFile(selection), {code: 'write_failed'});
  assert.equal(fs.existsSync(f.destination), true);
  assert.equal(f.events.includes('unlink'), false);
});

test('部分复制失败先关闭再清理本次新建文件', async t => {
  const f = fixture(t, 'partial');
  const selection = await f.select();
  f.events.length = 0;
  await assert.rejects(f.writeFile(selection), {code: 'write_failed'});
  assert.equal(fs.existsSync(f.destination), false);
  assert.deepEqual(f.events.slice(-3), ['close', 'unlink', 'error']);
});

test('旧保存失败返回时保留已经完成的后继同名文件', async t => {
  const f = fixture(t, 'race');
  let releaseFirst;
  f.copyPause.release = new Promise(resolve => {releaseFirst = resolve;});
  const firstStarted = new Promise(resolve => {f.copyPause.onStarted = resolve;});
  const firstSelection = await f.select();
  const firstWrite = f.writeFile(firstSelection);
  await firstStarted;
  const secondSelection = await f.select();
  await f.writeFile(secondSelection);
  assert.deepEqual(fs.readFileSync(f.destination), f.body);
  releaseFirst();
  await assert.rejects(firstWrite, {code: 'write_failed'});
  assert.deepEqual(fs.readFileSync(f.destination), f.body);
});

test('清理失败明确报告部分文件未能清理', async t => {
  const f = fixture(t, 'cleanup');
  const selection = await f.select();
  await assert.rejects(f.writeFile(selection), {code: 'cleanup_failed'});
  assert.equal(fs.statSync(f.destination).size, 4);
});

for (const mode of ['remote', 'media']) {
  test(`拒绝非本机 docs 保存 URI：${mode}`, async t => {
    const f = fixture(t, mode);
    await assert.rejects(f.writeFile(await f.select()), {code: 'unsupported_destination'});
    assert.equal(fs.existsSync(f.destination), false);
  });
}

test('分享诊断使用实际 UTF-8 文件并保留最近附件', async t => {
  const f = fixture(t);
  fs.mkdirSync(f.reportDirectory);
  const expired = path.join(f.reportDirectory, 'UBAA-report-1.json');
  const recent = path.join(f.reportDirectory, 'UBAA-report-2.json');
  fs.writeFileSync(expired, '{}');fs.writeFileSync(recent, '{}');
  fs.utimesSync(expired, new Date(0), new Date(0));
  const report = '{"schema_version":3,"events":[{"upstream_message":"报名失败，该课程人数已满"}]}';
  await f.share('UBAA-report-3.json', new Uint8Array(Buffer.from(report)));
  assert.equal(fs.readFileSync(new URL(f.shared.uri), 'utf8'), report);
  assert.equal(f.shared.utd, 'general.file');
  assert.equal(fs.existsSync(expired), false);
  assert.equal(fs.existsSync(recent), true);
});
