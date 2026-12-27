use super::*;

#[test]
fn selected_sources_preserve_local_items_overlays_and_only_requested_observations() {
    let (_root, cache, agenda) = opened(ACCOUNT);
    fixture(&cache);
    local(&agenda);
    let mut q = query();
    let all = cache.query_agenda(&agenda, &q).unwrap();
    assert_eq!(all.sources.len(), 8);
    let selected = [
        ReadonlyFeature::Judge,
        ReadonlyFeature::Spoc,
        ReadonlyFeature::Judge,
    ];
    let result = cache.query_agenda_sources(&agenda, &q, &selected).unwrap();
    let mut expected = all;
    expected.sources.retain(|s| selected.contains(&s.feature));
    expected.entries.retain(|e| match &e.item {
        AgendaEntryItem::Local(_) => true,
        AgendaEntryItem::School(item) => matches!(item.key.source.as_str(), "spoc" | "judge"),
    });
    assert_eq!(result, expected);
    let key = result
        .entries
        .iter()
        .find_map(|entry| match &entry.item {
            AgendaEntryItem::School(item) if item.key.source == "spoc" => Some(item.key.clone()),
            AgendaEntryItem::Local(_) | AgendaEntryItem::School(_) => None,
        })
        .unwrap();
    agenda
        .set_overlay(
            SchoolAgendaOverlay {
                key: key.clone(),
                completed_at: Some(q.now),
                completion_override: true,
                hidden: true,
                note: None,
                updated_at: q.now,
                deleted_at: None,
                locally_modified: true,
            },
            q.now,
        )
        .unwrap();
    let hidden = cache.query_agenda_sources(&agenda, &q, &selected).unwrap();
    assert_eq!(hidden.entries.len() + 1, expected.entries.len());
    q.include_hidden = true;
    let shown = cache.query_agenda_sources(&agenda, &q, &selected).unwrap();
    assert!(shown.entries.iter().any(|e| e.hidden
        && e.completed
        && matches!(&e.item, AgendaEntryItem::School(item) if item.key == key)));
}

#[test]
fn requested_sources_keep_missing_and_degraded_states_and_reject_wrong_accounts() {
    let (_root, cache, agenda) = opened(ACCOUNT);
    let q = query();
    let schedule = [ReadonlyFeature::Schedule];
    let missing = cache.query_agenda_sources(&agenda, &q, &schedule).unwrap();
    assert_eq!(missing.sources.len(), 1);
    assert_eq!(missing.sources[0].state, AgendaSourceState::Unobserved);
    fixture(&cache);
    let partial = cache.query_agenda_sources(&agenda, &q, &schedule).unwrap();
    assert_eq!(partial.sources.len(), 1);
    assert_eq!(partial.sources[0].state, AgendaSourceState::Degraded);
    assert_eq!(partial.sources[0].missing_scopes.len(), 1);
    let (_other_root, _other_cache, other) = opened("00000000000000000000000000000002");
    assert_eq!(
        cache.query_agenda_sources(&other, &q, &schedule),
        Err(CacheError::InvalidInput)
    );
    for unsupported in [ReadonlyFeature::Network, ReadonlyFeature::Ygdk] {
        assert_eq!(
            cache.query_agenda_sources(&agenda, &q, &[unsupported]),
            Err(CacheError::InvalidInput)
        );
    }
}
