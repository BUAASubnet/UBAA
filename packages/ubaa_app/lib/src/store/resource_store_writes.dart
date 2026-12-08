part of 'resource_store.dart';

extension ResourceStoreWrites on ResourceStore {
  /// 本机失效失败后撤下旧操作，关联页面只读核对学校结果。
  Future<void> reconcileAfterWrite(String resource) async {
    final reads = <Future<void>>[];
    for (final id in coreSlotsForResource(resource)) {
      if (id == CoreSlotId.homeTodos) continue;
      coreSlot(id).reset();
      reads.add(refreshCoreSlot(id, userInitiated: false, forceRefresh: true));
    }
    for (final entry in _dynamicSlots.entries.toList()) {
      if (!matchesDynamicResource(entry.key, resource)) continue;
      final slot = entry.value.slot;
      slot.reset();
      if (slot.isVisible) {
        reads.add(
          _loadDynamicEntry(
            entry.key,
            slot,
            userInitiated: false,
            forceRefresh: true,
          ),
        );
      }
    }
    await Future.wait(reads);
  }
}
