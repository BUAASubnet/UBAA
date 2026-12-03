import { Want } from '@kit.AbilityKit';

const linkPrefix: string = 'ubaa://widget/open?';
interface CardLaunchParams {
  link?: string;
}

class LaunchInbox {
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
    if (!raw.startsWith(linkPrefix) || raw.length > 2048) return;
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
    this.pending = null;
    const parameters = want.parameters;
    if (parameters === undefined) return;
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
    const value = parameters['link'];
    if (typeof value === 'string') this.offer(value);
  }
}

const inbox: LaunchInbox = new LaunchInbox();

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
