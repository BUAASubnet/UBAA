export interface CardParams {
  link: string;
}

export interface CardAction {
  action: string;
  bundleName: string;
  abilityName: string;
  moduleName: string;
  params?: CardParams;
}

export function openCard(component: Object, bundleName: string, link: string): void {
  const action: CardAction = {
    action: 'router',
    bundleName: bundleName,
    abilityName: 'EntryAbility',
    moduleName: 'entry',
  };
  if (link.length > 0) action.params = { link: link };
  postCardAction(component, action);
}

export interface WeekEventParams {
  event: string;
  step: string;
}

export interface WeekMessageAction {
  action: string;
  params: WeekEventParams;
}

export function switchWeek(component: Object, step: number): void {
  const action: WeekMessageAction = {
    action: 'message',
    params: {
      event: 'week',
      step: `${step}`,
    },
  };
  postCardAction(component, action);
}

export class CardPalette {
  ink: ResourceColor;
  secondary: ResourceColor;
  muted: ResourceColor;
  accent: ResourceColor;
  accentSoft: ResourceColor;
  violet: ResourceColor;
  violetSoft: ResourceColor;
  orange: ResourceColor;
  orangeSoft: ResourceColor;
  line: ResourceColor;
  surface: ResourceColor;

  constructor() {
    this.surface = $r('app.color.widget_surface');
    this.ink = $r('app.color.widget_ink');
    this.secondary = $r('app.color.widget_secondary');
    this.muted = $r('app.color.widget_muted');
    this.accent = $r('app.color.widget_accent');
    this.accentSoft = $r('app.color.widget_accent_soft');
    this.violet = $r('app.color.widget_violet');
    this.violetSoft = $r('app.color.widget_violet_soft');
    this.orange = $r('app.color.widget_orange');
    this.orangeSoft = $r('app.color.widget_orange_soft');
    this.line = $r('app.color.widget_line');
  }

  course(index: number): ResourceColor {
    switch (index) {
      case 1: return $r('app.color.widget_course_1');
      case 2: return $r('app.color.widget_course_2');
      case 3: return $r('app.color.widget_course_3');
      case 4: return $r('app.color.widget_course_4');
      case 5: return $r('app.color.widget_course_5');
      case 6: return $r('app.color.widget_course_6');
      case 7: return $r('app.color.widget_course_7');
      default: return $r('app.color.widget_course_0');
    }
  }

  kindColor(kind: string): ResourceColor {
    if (kind === 'exam') return this.accent;
    if (kind === 'judge' || kind === 'spoc') return this.violet;
    return this.orange;
  }
}
