use super::*;
use crate::{
    HistoryCard, HistorySession,
    task::{AgendaKind, VerifiedReceipt},
};

fn add_card(d: &Device, id: &str, service: &str) {
    let session = HistorySession::saved(&d.history, &d.alias, id, service, &d.guard).unwrap();
    let card = HistoryCard::receipt(
        &VerifiedReceipt::Created {
            kind: AgendaKind::Todo,
        },
        123,
    );
    session
        .begin()
        .unwrap()
        .finish("同样问题", "同样答案", 2, vec![card])
        .unwrap();
}

#[tokio::test]
async fn cloud_rename_and_append_keep_cards_without_grants_or_private_details() {
    let a = Device::new(1);
    let b = Device::new(2);
    let id = a.history.create("A", "初始标题").unwrap();
    add_card(&a, &id, "A");
    let secret = "SyntheticMedicalRecord";
    let private = a.history.create("A", secret).unwrap();
    let mut turn = HistorySession::saved(&a.history, &a.alias, &private, "A", &a.guard)
        .unwrap()
        .begin()
        .unwrap();
    turn.mark_once().unwrap();
    turn.finish(secret, secret, 1, vec![]).unwrap();
    let key = SyncKey::generate().unwrap();
    let sa = a.sync(&key);
    let sb = b.sync(&key);
    sa.enable().unwrap();
    sb.enable().unwrap();
    let mut cloud = Fake::default();
    sa.exchange(&mut cloud, false).await.unwrap();
    let (name, bytes) = cloud.files.first_key_value().unwrap();
    let data = sa.cipher.open(name.as_bytes(), bytes).unwrap();
    let text = std::str::from_utf8(&data).unwrap();
    for word in [secret, "fetched_at_ms", "local_meta"] {
        assert!(!text.contains(word));
    }
    sb.exchange(&mut cloud, false).await.unwrap();
    let (rev, entries) = b.history.preview_cards(&id).unwrap();
    assert_eq!(entries[0].cards.len(), 0);
    assert!(b.history.begin(&id, "A").is_err());
    b.history.rename(&id, "改名").unwrap();
    sb.exchange(&mut cloud, false).await.unwrap();
    sa.exchange(&mut cloud, false).await.unwrap();
    assert_eq!(a.history.preview_cards(&id).unwrap().1[0].cards.len(), 1);
    assert!(a.history.begin(&id, "A").is_err());
    b.history.authorize(&id, "B", rev).unwrap();
    add_card(&b, &id, "B");
    sb.exchange(&mut cloud, false).await.unwrap();
    sa.exchange(&mut cloud, false).await.unwrap();
    let (_, entries) = a.history.preview_cards(&id).unwrap();
    assert_eq!(entries.len(), 2);
    assert_eq!(entries[0].cards.len(), 1);
    assert_eq!(entries[1].cards.len(), 0);
    b.history.delete(&id).unwrap();
    sb.exchange(&mut cloud, false).await.unwrap();
    sa.exchange(&mut cloud, false).await.unwrap();
    assert!(a.history.preview_cards(&id).is_err());
}

#[tokio::test]
async fn concurrent_renames_keep_cards_on_own_branch_even_after_remote_split() {
    let a = Device::new(1);
    let b = Device::new(2);
    let (id, _) = a.seed();
    let key = SyncKey::generate().unwrap();
    let sa = a.sync(&key);
    let sb = b.sync(&key);
    sa.enable().unwrap();
    sb.enable().unwrap();
    let mut cloud = Fake::default();
    sa.exchange(&mut cloud, false).await.unwrap();
    sb.exchange(&mut cloud, false).await.unwrap();
    b.history
        .authorize(&id, "B", b.history.preview(&id).unwrap().0)
        .unwrap();
    for (d, service) in [(&a, "private-service"), (&b, "B")] {
        add_card(d, &id, service);
        d.history.rename(&id, service).unwrap();
    }
    sa.exchange(&mut cloud, false).await.unwrap();
    sb.exchange(&mut cloud, false).await.unwrap();
    sa.exchange(&mut cloud, false).await.unwrap();
    for (d, service) in [(&a, "private-service"), (&b, "B")] {
        let list = d.history.list().unwrap();
        assert_eq!(list.len(), 2);
        for chat in list {
            let entries = d.history.preview_cards(&chat.id).unwrap().1;
            assert_eq!(entries[1].cards.len(), usize::from(chat.title == service));
        }
    }
}
