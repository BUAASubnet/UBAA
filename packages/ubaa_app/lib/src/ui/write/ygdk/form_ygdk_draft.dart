part of 'form.dart';

Future<YgdkSubmitInput?> uiCollectYgdkForm(
  BuildContext context, {
  required List<YgdkItem> items,
  required YgdkPhotoPicker? onPickPhoto,
  YgdkPhotoPicker? onCapturePhoto,
  YgdkFormContext? formContext,
  int? classifyId,
  YgdkSubmitAction? initialAction,
  ValueListenable<int>? generationSignal,
}) async {
  final data = formContext ?? YgdkFormContext(draft: YgdkFormDraft());
  final generation = data.draft.generation;
  final input = await showUiPage<YgdkSubmitInput>(
    context,
    builder: (_) => UiScopeBoundary.wrap(
      generationSignal,
      _YgdkFormPage(
        items: items,
        onPickPhoto: onPickPhoto,
        onCapturePhoto: onCapturePhoto,
        data: data,
        classifyId: classifyId,
        initialAction: initialAction,
      ),
    ),
  );
  final valid = generation == data.draft.generation;
  if (formContext == null) data.draft.dispose();
  return valid ? input : null;
}
