import {
  FormExtensionAbility,
  formBindingData,
  formInfo,
  formProvider,
} from '@kit.FormKit';
import { Configuration, Want } from '@kit.AbilityKit';
import {
  binding,
  changeWeek,
  emptyBinding,
  forgetForm,
  formIds,
  readViewData,
  rememberForm,
} from './HomeCardStore';

interface WeekEvent {
  event?: string;
  step?: number | string;
}

async function formName(formId: string): Promise<string> {
  try {
    const info = await formProvider.getPublishedFormInfoById(formId);
    return info.name;
  } catch (_) {
  }
  return '';
}

function parseWeekStep(message: string): number | undefined {
  try {
    const value: WeekEvent = JSON.parse(message);
    if (value.event === 'week') {
      const step = typeof value.step === 'number'
        ? value.step
        : Number.parseInt(`${value.step}`, 10);
      if (Number.isFinite(step) && step >= -1 && step <= 1) return step;
    }
  } catch (_) {
  }
  const parts = message.split(':');
  const raw = parts.length > 1 ? parts[parts.length - 1] : message;
  const step = Number.parseInt(raw, 10);
  return Number.isFinite(step) && step >= -1 && step <= 1 ? step : undefined;
}

export default class HomeCardFormAbility extends FormExtensionAbility {
  onAddForm(want: Want): formBindingData.FormBindingData {
    const formId = this.formId(want);
    if (formId !== null) {
      rememberForm(this.context, formId)
        .then(() => this.refresh(formId)).catch(() => {});
    }
    return emptyBinding(this.context);
  }

  onUpdateForm(formId: string): void {
    rememberForm(this.context, formId)
      .catch(() => {})
      .then(() => this.refresh(formId));
  }

  onRemoveForm(formId: string): void {
    forgetForm(this.context, formId).catch(() => {});
  }

  onFormEvent(formId: string, message: string): void {
    this.updateWeek(formId, message).catch(() => {});
  }

  onConfigurationUpdate(_newConfig: Configuration): void {
    this.refreshAll().catch(() => {});
  }

  private formId(want: Want): string | null {
    const parameters = want.parameters;
    if (parameters === undefined) return null;
    const value = parameters[formInfo.FormParam.IDENTITY_KEY];
    return typeof value === 'string' ? value : null;
  }

  private async updateWeek(formId: string, message: string): Promise<void> {
    await rememberForm(this.context, formId).catch(() => {});
    const step = parseWeekStep(message);
    if (step === undefined) return;
    await changeWeek(this.context, formId, step);
    this.refresh(formId);
  }

  private async refreshAll(): Promise<void> {
    const ids = await formIds(this.context);
    for (let index = 0; index < ids.length; index++) {
      this.refresh(ids[index]);
    }
  }

  private refresh(formId: string): void {
    this.loadView(formId).catch(() => {});
  }

  private async loadView(formId: string): Promise<void> {
    const name = await formName(formId);
    const view = await readViewData(this.context, formId, Date.now() / 1000, name);
    await formProvider.updateForm(formId, binding(view, name)).catch(() => {});
    if (view.nextRefreshMinutes >= 5) {
      await formProvider
        .setFormNextRefreshTime(formId, view.nextRefreshMinutes)
        .catch(() => {});
    }
  }
}
