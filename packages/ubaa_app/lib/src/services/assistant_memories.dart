import 'package:flutter/foundation.dart';

import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_app/domain.dart';

Future<BridgeAiMemories> openAccountMemories({
  required BridgeAiHistory history,
}) => BridgeAiMemories.open(history: history);

final class AccountMemories extends ChangeNotifier implements AiMemoryService {
  void notifyChanged() => notifyListeners();
  AccountMemories(this._withMemories, {this.onChanged});
  final Future<T> Function<T>(Future<T> Function(BridgeAiMemories) action)
  _withMemories;
  final void Function()? onChanged;

  @override
  Future<List<AiMemory>> read() => _withMemories(
    (handle) async => [
      for (final item in await handle.list())
        AiMemory(
          id: item.id,
          content: item.content,
          updatedAt: DateTime.fromMillisecondsSinceEpoch(
            item.updatedAtMs.toInt(),
          ),
        ),
    ],
  );

  @override
  Future<void> save({String? id, required String content}) async {
    await _withMemories((handle) => handle.save(id: id, content: content));
    onChanged?.call();
  }

  @override
  Future<void> delete(String id) async {
    await _withMemories((handle) => handle.delete(id: id));
    onChanged?.call();
  }

  @override
  Future<void> clear() async {
    await _withMemories((handle) => handle.clear());
    onChanged?.call();
  }
}
