part of 'resource_store.dart';

extension ResourceStoreWrites on ResourceStore {
  /// 撤下受影响的旧操作，并只读核对学校结果。
  Future<void> reconcileAfterWrite(String resource, {int? mutationSeq}) async {
    if (mutationSeq != null && mutationSeq > _lastSeenCacheMutationSeq) {
      _lastSeenCacheMutationSeq = mutationSeq;
    }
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
