import { FlutterPlugin, FlutterPluginBinding, MethodCall, MethodCallHandler,
  MethodChannel, MethodResult } from '@ohos/flutter_ohos';
import { common } from '@kit.AbilityKit';
import { picker, fileIo, fileUri } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { systemShare } from '@kit.ShareKit';
import { uniformTypeDescriptor } from '@kit.ArkData';

// 选择面板不接收日历内容。账号与路线核对通过后才创建并写入文件。
export default class AgendaFilePlugin implements FlutterPlugin, MethodCallHandler {
  private channel: MethodChannel | null = null;
  private target: string | null = null;
  private targetPreCreatedEmpty: boolean = false;
  private targetPreExistingNonEmpty: boolean = false;
  private folder: string | null = null;
  private writingFolder: boolean = false;
  private selection: number = 0;
  private selecting: boolean = false;
  private pickedFiles: Set<string> = new Set<string>();
  private activeWrites: Map<string, number> = new Map<string, number>();
  private context: common.UIAbilityContext;

  constructor(context: common.UIAbilityContext) { this.context = context; }
  getUniqueClassName(): string { return 'AgendaFilePlugin'; }
  onAttachedToEngine(binding: FlutterPluginBinding): void {
    this.channel = new MethodChannel(binding.getBinaryMessenger(), 'cn.edu.buaa.ubaa/agenda-file');
    this.channel.setMethodCallHandler(this);
  }
  onDetachedFromEngine(binding: FlutterPluginBinding): void {
    this.channel?.setMethodCallHandler(null);
    this.channel = null;
    this.target = null;
    this.targetPreCreatedEmpty = false;
    this.targetPreExistingNonEmpty = false;
    this.folder = null;
    this.writingFolder = false;
    this.activeWrites.clear();
    this.pickedFiles.forEach((path: string) => { try { fileIo.unlinkSync(path); } catch (_) {} });
    this.pickedFiles.clear();
  }
  onMethodCall(call: MethodCall, result: MethodResult): void {
    const args = call.args as Map<string, Object>;
    if (call.method === 'shareReport') { this.shareReport(args, result); return; }
    if (call.method === 'selectFolder') { this.selectFolder(result); return; }
    if (call.method === 'writeFolderFile') { this.writeFolderFile(args, result); return; }
    if (call.method === 'discardFolder') {
      if (this.writingFolder) { result.error('busy', '请先结束当前保存操作', null); return; }
      if (this.folder === null || args.get('selection') !== this.selection.toString()) {
        result.error('expired', '保存位置已失效', null); return;
      }
      this.folder = null;
      result.success(null); return;
    }
    if (call.method === 'pickFile' || call.method === 'pickFiles') {
      this.pickFiles(call.method === 'pickFiles', result); return;
    }
    if (call.method === 'releaseFile') {
      const path = args.get('path') as string;
      if (this.pickedFiles.delete(path)) { try { fileIo.unlinkSync(path); } catch (_) { result.error('cleanup_failed', '本机暂存文件未清理', null); return; } }
      result.success(null); return;
    }
    if (call.method === 'select') {
      this.select(args.get('name') as string, args.get('kind') === 'binary', result);
      return;
    }
    if (call.method !== 'write' && call.method !== 'writeFile' && call.method !== 'discard') {
      result.notImplemented(); return;
    }
    if (this.target === null || args.get('selection') !== this.selection.toString()) {
      result.error('expired', '保存位置已失效', null); return;
    }
    const uri = this.target;
    const preCreatedEmpty = this.targetPreCreatedEmpty;
    const preExistingNonEmpty = this.targetPreExistingNonEmpty;
    const selectionId = this.selection;
    this.target = null;
    this.targetPreCreatedEmpty = false;
    this.targetPreExistingNonEmpty = false;
    if (call.method === 'writeFile') {
      const sourcePath = args.get('path') as string;
      if (!sourcePath) {
        result.error('invalid', '缺少本机文件', null); return;
      }
      this.writeFile(sourcePath, uri, selectionId, preExistingNonEmpty, result);
      return;
    }
    if (call.method === 'discard') {
      if (preCreatedEmpty) this.cleanupPlaceholder(uri);
      result.success(null);
      return;
    }
    try {
      const bytes = args.get('bytes') as Uint8Array;
      const file = fileIo.openSync(uri, fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
      try {
        const count = fileIo.writeSync(file.fd, this.toExactBuffer(bytes));
        if (count !== bytes.byteLength) throw new Error('incomplete');
      } finally { fileIo.closeSync(file); }
      result.success(null);
    } catch (_) { result.error('write_failed', '日历文件未保存', null); }
  }
  private async shareReport(args: Map<string, Object>, result: MethodResult): Promise<void> {
    try {
      const name = args.get('name') as string;
      if (!/^UBAA-report-[0-9]+\.json$/.test(name)) { result.error('invalid', '错误报告不可用', null); return; }
      const directory = this.context.cacheDir + '/diagnostic_reports';
      if (!fileIo.accessSync(directory)) fileIo.mkdirSync(directory);
      for (const old of fileIo.listFileSync(directory)) {
        const path = directory + '/' + old;
        if (fileIo.statSync(path).mtime < Date.now() / 1000 - 7 * 86400) fileIo.unlinkSync(path);
      }
      const path = directory + '/' + name;
      const bytes = args.get('bytes') as Uint8Array;
      const file = fileIo.openSync(path, fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
      try {
        if (fileIo.writeSync(file.fd, this.toExactBuffer(bytes)) !== bytes.byteLength) throw new Error('报告写入不完整');
      } finally { fileIo.closeSync(file); }
      const data = new systemShare.SharedData({
        utd: uniformTypeDescriptor.UniformDataType.FILE,
        uri: fileUri.getUriFromPath(path),
        title: 'UBAA 错误报告',
      });
      await new systemShare.ShareController(data).show(this.context, {
        selectionMode: systemShare.SelectionMode.SINGLE,
        previewMode: systemShare.SharePreviewMode.DEFAULT,
      });
      result.success(null);
    } catch (_) { result.error('share_failed', '无法分享错误报告', null); }
  }
  private async pickFiles(multiple: boolean, result: MethodResult): Promise<void> {
    if (this.selecting || this.target !== null || this.folder !== null || this.writingFolder) {
      result.error('busy', '请先结束当前文件选择', null); return;
    }
    this.selecting = true;
    const staged: Array<string> = [];
    let delivered: boolean = false;
    try {
      const options = new picker.DocumentSelectOptions();
      options.maxSelectNumber = multiple ? 20 : 1;
      if (multiple) options.fileSuffixFilters = ['可打印文件|.jpg,.jpeg,.heic,.png,.pdf,.txt,.doc,.xls,.xslx,.ppt,.docx,.xlsx,.pptx,.wps,.wpt,.dot,.rtf,.dotx,.docm,.dotm,.xml,.mht,.mhtml,.html,.htm,.xps,.odt,.xlsm,.xlsb,.csv,.xltx,.xltm,.xlt,.prn,.dif,.slk,.xla,.xlam,.ods,.dps,.dpt,.pot,.pps,.pptm,.potm,.ppsm'];
      const locations = await new picker.DocumentViewPicker(this.context).select(options);
      if (locations.length === 0) {result.success(null); return;}
      const files: Array<Map<string, Object>> = [];
      for (const uri of locations) {
        if (this.channel === null) {result.error('closed', '文件选择已结束', null); return;}
        const name = new fileUri.FileUri(uri).name;
        const cached = this.context.cacheDir + '/selected_' + util.generateRandomUUID();
        staged.push(cached);
        const source = await fileIo.open(uri, fileIo.OpenMode.READ_ONLY);
        try { await fileIo.copyFile(source.fd, cached); }
        finally { fileIo.closeSync(source); }
        files.push(new Map<string, Object>([['path', cached], ['name', name]]));
      }
      if (this.channel === null) {result.error('closed', '文件选择已结束', null); return;}
      staged.forEach((path: string) => this.pickedFiles.add(path));
      result.success(multiple ? files : files[0]);
      delivered = true;
    } catch (_) {result.error('read_failed', '所选文件无法读取', null);}
    finally {
      if (!delivered) {
        staged.forEach((path: string) => {
          this.pickedFiles.delete(path);
          try { fileIo.unlinkSync(path); } catch (_) {}
        });
      }
      this.selecting = false;
    }
  }
  private toExactBuffer(bytes: Uint8Array): ArrayBuffer {
    return bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength);
  }
  private async selectFolder(result: MethodResult): Promise<void> {
    if (this.selecting || this.target !== null || this.folder !== null || this.writingFolder) {
      result.error('busy', '请先结束当前保存操作', null); return;
    }
    this.selecting = true;
    try {
      const viewPicker = new picker.DocumentViewPicker(this.context);
      let locations: Array<string>;
      if (canIUse('SystemCapability.FileManagement.UserFileService.FolderSelection')) {
        const options = new picker.DocumentSelectOptions();
        options.selectMode = picker.DocumentSelectMode.FOLDER;
        options.maxSelectNumber = 1;
        locations = await viewPicker.select(options);
      } else {
        const options = new picker.DocumentSaveOptions();
        options.pickerMode = picker.DocumentPickerMode.DOWNLOAD;
        locations = await viewPicker.save(options);
      }
      if (this.channel === null) { result.error('closed', '保存面板已关闭', null); return; }
      if (locations.length === 0) { result.success(null); return; }
      if (this.localDocsPath(locations[0]) === null) {
        result.error('unsupported_destination', '请选择本机文件保存位置', null); return;
      }
      this.folder = locations[0];
      this.selection++;
      result.success(this.selection.toString());
    } catch (_) { result.error('unavailable', '无法打开文件夹选择面板', null); }
    finally { this.selecting = false; }
  }
  private async writeFolderFile(args: Map<string, Object>, result: MethodResult): Promise<void> {
    if (this.writingFolder) { result.error('busy', '请先结束当前保存操作', null); return; }
    if (this.folder === null || args.get('selection') !== this.selection.toString()) {
      result.error('expired', '保存位置已失效', null); return;
    }
    const sourcePath = args.get('path') as string;
    const name = args.get('name') as string;
    if (!sourcePath || !name || name.trim().length === 0 || name === '.' || name === '..' ||
        name.indexOf('/') >= 0 || name.indexOf('\\') >= 0 || /[\x00-\x1f\x7f]/.test(name)) {
      result.error('invalid', '缺少本机文件或文件名无效', null); return;
    }
    if (this.localDocsPath(this.folder) === null) {
      result.error('unsupported_destination', '请选择本机文件保存位置', null); return;
    }
    this.writingFolder = true;
    let destination: fileIo.File | null = null;
    let opened = false;
    let candidatePath: string | null = null;
    try {
      const dot = name.lastIndexOf('.');
      const base = dot > 0 ? name.substring(0, dot) : name;
      const extension = dot > 0 ? name.substring(dot) : '';
      const folderBase = this.folder.replace(/\/+$/, '');
      let candidate = name;
      for (let suffix = 0; suffix < 10000; suffix++) {
        candidate = suffix === 0 ? name : `${base} (${suffix})${extension}`;
        const nextPath = this.localDocsPath(`${folderBase}/${encodeURIComponent(candidate)}`);
        if (nextPath === null) { result.error('invalid', '文件名无效', null); return; }
        if (!fileIo.accessSync(nextPath)) { candidatePath = nextPath; break; }
      }
      if (candidatePath === null) { result.error('write_failed', '文件未保存', null); return; }
      destination = await fileIo.open(
        candidatePath,
        fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC,
      );
      opened = true;
      await fileIo.copyFile(sourcePath, destination.fd);
      const completed = destination;
      destination = null;
      fileIo.closeSync(completed);
      result.success(candidate);
    } catch (_) {
      if (destination !== null) {
        try { fileIo.closeSync(destination); } catch (_) {}
      }
      if (opened && candidatePath !== null) {
        try {
          fileIo.unlinkSync(candidatePath);
        } catch (_) {
          result.error('cleanup_failed', '保存失败，部分文件未能清理，请在所选位置删除', null); return;
        }
      }
      result.error('write_failed', '文件未保存', null);
    } finally {
      this.writingFolder = false;
    }
  }
  private localDocsPath(uri: string): string | null {
    try {
      const selected = new fileUri.FileUri(uri);
      if (selected.scheme !== 'file' || selected.authority !== 'docs' || selected.isRemoteUri()) {
        return null;
      }
      return selected.path;
    } catch (_) {
      return null;
    }
  }
  private inspectSelectedTarget(uri: string): void {
    this.targetPreCreatedEmpty = false;
    this.targetPreExistingNonEmpty = false;
    if (this.localDocsPath(uri) === null) return;
    let probe: fileIo.File | null = null;
    try {
      probe = fileIo.openSync(uri, fileIo.OpenMode.READ_ONLY);
      const size = fileIo.statSync(probe.fd).size;
      this.targetPreCreatedEmpty = size === 0;
      this.targetPreExistingNonEmpty = size > 0;
    } catch (_) {
    } finally {
      if (probe !== null) {
        try { fileIo.closeSync(probe); } catch (_) {}
      }
    }
  }
  private cleanupPlaceholder(uri: string): void {
    const targetPath = this.localDocsPath(uri);
    if (targetPath === null || this.activeWrites.has(targetPath)) return;
    let probe: fileIo.File | null = null;
    try {
      probe = fileIo.openSync(uri, fileIo.OpenMode.READ_ONLY);
      if (fileIo.statSync(probe.fd).size === 0) {
        fileIo.closeSync(probe);
        probe = null;
        fileIo.unlinkSync(targetPath);
      }
    } catch (_) {
    } finally {
      if (probe !== null) {
        try { fileIo.closeSync(probe); } catch (_) {}
      }
    }
  }
  private async writeFile(
    sourcePath: string,
    uri: string,
    selectionId: number,
    existedNonEmpty: boolean,
    result: MethodResult,
  ): Promise<void> {
    const targetPath = this.localDocsPath(uri);
    if (targetPath === null) {
      result.error('unsupported_destination', '请选择本机文件保存位置', null); return;
    }
    this.activeWrites.set(targetPath, selectionId);
    let destination: fileIo.File | null = null;
    let opened = false;
    try {
      destination = await fileIo.open(
        uri,
        fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC,
      );
      opened = true;
      await fileIo.copyFile(sourcePath, destination.fd);
      const completed = destination;
      destination = null;
      fileIo.closeSync(completed);
      if (this.activeWrites.get(targetPath) === selectionId) {
        this.activeWrites.delete(targetPath);
      }
      result.success(null);
    } catch (_) {
      if (destination !== null) {
        try { fileIo.closeSync(destination); } catch (_) {}
      }
      const ownsTarget = this.activeWrites.get(targetPath) === selectionId;
      if (ownsTarget) {
        this.activeWrites.delete(targetPath);
      }
      if (opened && ownsTarget && !existedNonEmpty) {
        try {
          fileIo.unlinkSync(targetPath);
        } catch (_) {
          result.error('cleanup_failed', '保存失败，部分文件未能清理，请在所选位置删除', null); return;
        }
      }
      result.error('write_failed', '文件未保存', null);
    }
  }
  private async select(name: string, binary: boolean, result: MethodResult): Promise<void> {
    if (this.selecting || this.target !== null || this.folder !== null || this.writingFolder) {
      result.error('busy', '请先结束当前保存操作', null); return;
    }
    this.selecting = true;
    try {
      const options = new picker.DocumentSaveOptions();
      options.newFileNames = [name];
      if (!binary) options.fileSuffixChoices = ['日历|.ics'];
      if (canIUse('SystemCapability.FileManagement.UserFileService.FolderSelection')) {
        options.autoCreateEmptyFile = false;
      }
      const locations = await new picker.DocumentViewPicker(this.context).save(options);
      if (this.channel === null) { result.error('closed', '保存面板已关闭', null); return; }
      this.target = locations.length === 0 ? null : locations[0];
      this.targetPreCreatedEmpty = false;
      this.targetPreExistingNonEmpty = false;
      if (this.target !== null) {
        this.inspectSelectedTarget(this.target);
      }
      this.selection++;
      result.success(this.target === null ? null : this.selection.toString());
    } catch (_) { result.error('unavailable', '无法打开保存面板', null); }
    finally { this.selecting = false; }
  }
}
