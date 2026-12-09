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
  const folderPath = path.join(directory, 'picked_folder');
  const host = mode === 'media' ? 'media' : 'docs';
  const supportsFolderSelection = !mode.startsWith('placeholder') && !mode.startsWith('no-folder-syscap');
  const uri = 'file://' + host + encodeURI(destination) + (mode === 'remote' ? '?networkid=synthetic' : '');
  const folderUri = 'file://' + host + encodeURI(folderPath) + (mode === 'folder-remote' ? '?networkid=synthetic' : '');
  const events = [], opened = new Set();
  class FileUri {
    constructor(value) {this.url = new URL(value);}
    get path() {return decodeURIComponent(this.url.pathname);}
    get name() {return path.posix.basename(decodeURIComponent(this.url.pathname));}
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
  let shared, lastPickerMode;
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
      DocumentSelectMode: {FILE: 0, FOLDER: 1, MIXED: 2},
      DocumentPickerMode: {DEFAULT: 0, DOWNLOAD: 1},
      DocumentSelectOptions: class {},
      DocumentSaveOptions: class {},
      DocumentViewPicker: class {
        async select(options) {
          if (options.selectMode === 1) {
            assert.equal(supportsFolderSelection, true);
            assert.equal(options.maxSelectNumber, 1);
            if (mode === 'folder-cancel') return [];
            fs.mkdirSync(folderPath, {recursive: true});
            lastPickerMode = 'select-folder';
            return [folderUri];
          }
          return [uri];
        }
        async save(options) {
          if (options.pickerMode === 1) {
            assert.equal(supportsFolderSelection, false);
            if (mode === 'no-folder-syscap-cancel') return [];
            fs.mkdirSync(folderPath, {recursive: true});
            lastPickerMode = 'save-download';
            return [folderUri];
          }
          if (supportsFolderSelection) {
            assert.equal(options.autoCreateEmptyFile, false);
          } else {
            assert.equal(options.autoCreateEmptyFile, undefined);
            fs.writeFileSync(destination, '');
          }
          lastPickerMode = 'save-file';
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
    if (name === '@kit.ArkTS') return {util: {generateRandomUUID: () => 'uuid-1'}};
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
    folderPath,
    body,
    events,
    copyPause,
    reportDirectory: path.join(directory, 'diagnostic_reports'),
    get shared() {return shared;},
    get lastPickerMode() {return lastPickerMode;},
    share: (name, bytes) => invoke('shareReport', {name, bytes}),
    select: async (name = '报告.pdf', kind = 'binary') => (await invoke('select', {name, kind})).value,
    write: (selection, bytes) => invoke('write', {selection, bytes}),
    writeFile: (selection, file = source) => invoke('writeFile', {selection, path: file}),
    discard: selection => invoke('discard', {selection}),
    selectFolder: async () => (await invoke('selectFolder', {})).value,
    writeFolderFile: (selection, name, file = source) => invoke('writeFolderFile', {selection, name, path: file}),
    discardFolder: selection => invoke('discardFolder', {selection}),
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

test('具备 FolderSelection 时 selectFolder 走 FOLDER 模式，writeFolderFile 避让重名并在 discardFolder 后失效', async t => {
  const f = fixture(t);
  const selection = await f.selectFolder();
  assert.equal(f.lastPickerMode, 'select-folder');
  assert.ok(selection);
  assert.equal((await f.writeFolderFile(selection, '报告.pdf')).value, '报告.pdf');
  assert.equal((await f.writeFolderFile(selection, '报告.pdf')).value, '报告 (1).pdf');
  assert.deepEqual(fs.readFileSync(path.join(f.folderPath, '报告.pdf')), f.body);
  assert.deepEqual(fs.readFileSync(path.join(f.folderPath, '报告 (1).pdf')), f.body);
  await f.discardFolder(selection);
  await assert.rejects(f.writeFolderFile(selection, '报告.pdf'), {code: 'expired'});
  await assert.rejects(f.discardFolder(selection), {code: 'expired'});
});

test('手机端无 FolderSelection 时 selectFolder 回退 DOWNLOAD 模式写入目录且拒绝非法目标或名称', async t => {
  const f = fixture(t, 'no-folder-syscap');
  const selection = await f.selectFolder();
  assert.equal(f.lastPickerMode, 'save-download');
  assert.equal((await f.writeFolderFile(selection, '扫描件.pdf')).value, '扫描件.pdf');
  assert.deepEqual(fs.readFileSync(path.join(f.folderPath, '扫描件.pdf')), f.body);
  for (const invalid of ['', '   ', '.', '..', 'sub/a.pdf', 'sub\\a.pdf', 'a\nb.pdf']) {
    await assert.rejects(f.writeFolderFile(selection, invalid), {code: 'invalid'});
  }
  await assert.rejects(f.selectFolder(), {code: 'busy'});
  await f.discardFolder(selection);

  const canceled = fixture(t, 'no-folder-syscap-cancel');
  assert.equal(await canceled.selectFolder(), null);

  const remote = fixture(t, 'folder-remote');
  await assert.rejects(remote.selectFolder(), {code: 'unsupported_destination'});
});

test('writeFolderFile 部分复制失败时先关闭再清理新建文件', async t => {
  const f = fixture(t, 'partial');
  const selection = await f.selectFolder();
  f.events.length = 0;
  await assert.rejects(f.writeFolderFile(selection, '失败件.pdf'), {code: 'write_failed'});
  assert.equal(fs.existsSync(path.join(f.folderPath, '失败件.pdf')), false);
  assert.deepEqual(f.events.slice(-3), ['close', 'unlink', 'error']);

  const unlinkedFail = fixture(t, 'cleanup');
  const sel2 = await unlinkedFail.selectFolder();
  await assert.rejects(unlinkedFail.writeFolderFile(sel2, '失败件.pdf'), {code: 'cleanup_failed'});
  assert.equal(fs.statSync(path.join(unlinkedFail.folderPath, '失败件.pdf')).size, 4);
});

test('write 与 shareReport 接收非零 byteOffset 的 Uint8Array 子视图时只写入精确切片字节', async t => {
  const f = fixture(t);
  const ics = 'BEGIN:VCALENDAR\r\nEND:VCALENDAR\r\n';
  const icsBytes = Buffer.from(ics, 'utf8');
  const paddedIcs = new Uint8Array(icsBytes.length + 8);
  paddedIcs.fill(0x58);
  paddedIcs.set(icsBytes, 4);
  const icsView = new Uint8Array(paddedIcs.buffer, 4, icsBytes.length);
  const selection = await f.select('课程表.ics', 'ics');
  await f.write(selection, icsView);
  assert.equal(fs.readFileSync(f.destination, 'utf8'), ics);

  const report = '{"schema_version":3,"events":[]}';
  const reportBytes = Buffer.from(report, 'utf8');
  const paddedReport = new Uint8Array(reportBytes.length + 10);
  paddedReport.fill(0x5a);
  paddedReport.set(reportBytes, 5);
  const reportView = new Uint8Array(paddedReport.buffer, 5, reportBytes.length);
  await f.share('UBAA-report-42.json', reportView);
  assert.equal(fs.readFileSync(new URL(f.shared.uri), 'utf8'), report);
});
