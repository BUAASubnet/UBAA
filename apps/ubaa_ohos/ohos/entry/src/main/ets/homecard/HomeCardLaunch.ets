import { Want } from '@kit.AbilityKit';

const linkPrefix: string = 'ubaa://widget/open?';
interface CardLaunchParams {
  link?: string;
}

class AppLaunchInbox {
  private ready: boolean = false;
  private taken: boolean = false;
  private pending: string | null = null;
  private listener: ((link: string) => void) | null = null;

  attach(listener: (link: string) => void): void {
    this.listener = listener;
    this.ready = this.taken;
  }

  detach(): void {
    this.listener = null;
    this.ready = false;
    this.taken = false;
    this.pending = null;
  }

  offer(raw: string): void {
    if (raw.length > 2048 || (!raw.startsWith(linkPrefix) && !raw.startsWith('ubaa://open?'))) return;
    if (this.ready && this.listener !== null) {
      this.listener(raw);
      this.pending = null;
      return;
    }
    this.pending = raw;
  }

  take(): string | null {
    this.taken = true;
    this.ready = true;
    const value = this.pending;
    this.pending = null;
    return value;
  }

  capture(want: Want): void {
    const parameters = want.parameters;
    if (parameters === undefined) {
      if (want.uri !== undefined) this.offer(want.uri);
      return;
    }
    const raw = parameters['params'];
    if (raw !== undefined) {
      if (typeof raw !== 'string' || raw.length > 8192) return;
      try {
        const parsed: CardLaunchParams | null = JSON.parse(raw);
        if (parsed === null || typeof parsed !== 'object' || Array.isArray(parsed)) return;
        if (typeof parsed.link === 'string') this.offer(parsed.link);
      } catch (_) {
      }
      return;
    }
    const value = parameters['deepLink'] ?? parameters['link'] ?? want.uri;
    if (typeof value === 'string') this.offer(value);
  }
}

const inbox: AppLaunchInbox = new AppLaunchInbox();

export function captureLaunch(want: Want): void {
  inbox.capture(want);
}

export function attachLaunch(listener: (link: string) => void): void {
  inbox.attach(listener);
}

export function detachLaunch(): void {
  inbox.detach();
}

export function takeLaunch(): string | null {
  return inbox.take();
}
