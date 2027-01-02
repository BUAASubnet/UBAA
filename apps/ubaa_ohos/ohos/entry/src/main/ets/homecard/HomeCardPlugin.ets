import {
  FlutterPlugin,
  FlutterPluginBinding,
  MethodCall,
  MethodCallHandler,
  MethodChannel,
  MethodResult,
} from '@ohos/flutter_ohos';
import { common } from '@kit.AbilityKit';
import { formProvider } from '@kit.FormKit';
import { attachLaunch, detachLaunch, takeLaunch } from './HomeCardLaunch';
import {
  begin,
  binding,
  formIds,
  publish,
  readViews,
} from './HomeCardStore';

const limit: number = 4 * 1024 * 1024;

async function formName(formId: string): Promise<string> {
  try {
    const info = await formProvider.getPublishedFormInfoById(formId);
    return info.name;
  } catch (_) {
  }
  return '';
}

async function runningFormNames(): Promise<Map<string, string>> {
  const discovered = new Map<string, string>();
  if (typeof formProvider.getPublishedRunningFormInfos !== 'function') {
    return discovered;
  }
  try {
    const infos = await formProvider.getPublishedRunningFormInfos();
    for (let index = 0; index < infos.length; index++) {
      const info = infos[index];
      if (typeof info?.formId === 'string' && info.formId.length > 0) {
        discovered.set(info.formId, typeof info.formName === 'string' ? info.formName : '');
      }
    }
  } catch (_) {
  }
  return discovered;
}

function encode(value: Object | null | undefined): string {
  if (value === null || value === undefined) return 'null';
  if (typeof value === 'string') return JSON.stringify(value);
  if (typeof value === 'number' || typeof value === 'boolean') return `${value}`;
  if (Array.isArray(value)) {
    const list: Array<Object> = value as Array<Object>;
    const parts: Array<string> = [];
    for (let index = 0; index < list.length; index++) {
      parts.push(encode(list[index]));
    }
    return `[${parts.join(',')}]`;
  }
  if (value instanceof Map) {
    const map: Map<Object, Object> = value as Map<Object, Object>;
    const parts: Array<string> = [];
    map.forEach((item: Object, key: Object) => {
      if (typeof key === 'string') {
        parts.push(`${JSON.stringify(key)}:${encode(item)}`);
      }
    });
    return `{${parts.join(',')}}`;
  }
  const text = JSON.stringify(value);
  return typeof text === 'string' ? text : 'null';
}

export default class HomeCardPlugin implements FlutterPlugin, MethodCallHandler {
  private static pending: Promise<void> = Promise.resolve();
  private generation: number = 0;
  private attached: boolean = false;
  private schedule: MethodChannel | null = null;
  private launch: MethodChannel | null = null;
  private context: common.UIAbilityContext;

  constructor(context: common.UIAbilityContext) {
    this.context = context;
  }

  getUniqueClassName(): string {
    return 'HomeCardPlugin';
  }

  onAttachedToEngine(binding: FlutterPluginBinding): void {
    this.attached = true;
    this.generation++;
    this.schedule = new MethodChannel(
      binding.getBinaryMessenger(),
      'cn.edu.buaa.ubaa/schedule-widgets',
    );
    this.schedule.setMethodCallHandler(this);
    this.launch = new MethodChannel(
      binding.getBinaryMessenger(),
      'cn.edu.buaa.ubaa/app-launch',
    );
    this.launch.setMethodCallHandler(new LaunchChannelHandler());
    attachLaunch((link: string) => {
      this.launch?.invokeMethod('launch', link);
    });
  }

  onDetachedFromEngine(binding: FlutterPluginBinding): void {
    this.attached = false;
    this.generation++;
    detachLaunch();
    this.schedule?.setMethodCallHandler(null);
    this.schedule = null;
    this.launch?.setMethodCallHandler(null);
    this.launch = null;
  }

  onMethodCall(call: MethodCall, result: MethodResult): void {
    if (call.method !== 'begin' && call.method !== 'publish') {
      result.notImplemented();
      return;
    }
    const generation = this.generation;
    const operation = HomeCardPlugin.pending.then(async (): Promise<void> => {
      if (!this.attached || this.generation !== generation) {
        throw new Error('widget engine detached');
      }
      await this.handle(call, result, generation);
    });
    HomeCardPlugin.pending = operation.catch(() => {});
    operation.catch(() => {
      result.error('widget_storage_failure', '桌面卡片安全存储暂不可用', null);
    });
  }

  private async handle(call: MethodCall, result: MethodResult, generation: number): Promise<void> {
    const args: Map<string, Object> = call.args as Map<string, Object>;
    if (call.method === 'begin') {
      const raw: Object | null = args.get('owner') ?? null;
      if (raw !== null && typeof raw !== 'string') {
        throw new Error('invalid widget owner');
      }
      const owner = typeof raw === 'string' ? raw : null;
      try {
        const scope = await begin(this.context, owner);
        await this.refresh();
        if (!this.attached || this.generation !== generation) throw new Error('widget engine detached');
        result.success(scope);
      } catch (_) {
        await this.refresh().catch(() => {});
        throw new Error('widget begin failed');
      }
      return;
    }
    if (call.method === 'publish') {
      const scopeValue: Object | undefined = args.get('scope');
      const snapshot: Object | null = args.get('snapshot') ?? null;
      if (typeof scopeValue !== 'string' || snapshot === null) {
        throw new Error('missing publish arguments');
      }
      const raw = encode(snapshot);
      if (raw.length > limit) throw new Error('snapshot too large');
      const accepted = await publish(this.context, scopeValue, raw);
      if (!accepted) throw new Error('stale widget scope');
      await this.refresh();
      if (!this.attached || this.generation !== generation) throw new Error('widget engine detached');
      result.success(null);
      return;
    }
    result.notImplemented();
  }

  private async refresh(): Promise<void> {
    const knownIds = await formIds(this.context);
    const discovered = await runningFormNames();
    const ids: Array<string> = [];
    for (let index = 0; index < knownIds.length; index++) {
      const id = knownIds[index];
      if (!ids.includes(id)) ids.push(id);
    }
    discovered.forEach((_name: string, id: string) => {
      if (!ids.includes(id)) ids.push(id);
    });
    if (ids.length === 0) return;
    const names: Array<string> = [];
    for (let index = 0; index < ids.length; index++) {
      const id = ids[index];
      const discoveredName = discovered.get(id);
      names.push(discoveredName && discoveredName.length > 0 ? discoveredName : await formName(id));
    }
    const views = await readViews(this.context, ids, Date.now() / 1000, names);
    for (let index = 0; index < ids.length; index++) {
      const id = ids[index];
      const view = views[index];
      await formProvider.updateForm(id, binding(view, names[index])).catch(() => {});
      if (view.nextRefreshMinutes >= 5) {
        await formProvider
          .setFormNextRefreshTime(id, view.nextRefreshMinutes)
          .catch(() => {});
      }
    }
  }
}

class LaunchChannelHandler implements MethodCallHandler {
  onMethodCall(call: MethodCall, result: MethodResult): void {
    if (call.method === 'take') {
      result.success(takeLaunch());
      return;
    }
    result.notImplemented();
  }
}
