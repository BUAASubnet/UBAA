use super::*;
use crate::{History, VisibleMessage, agenda_tools::AgendaDestination};

fn unresolved(mut plan: Value) -> Value {
    plan["missing"] = json!("selection");
    plan
}

#[tokio::test]
async fn a_new_action_on_a_verified_receipt_does_not_require_a_pending_question() {
    for reverse in [false, true] {
        let (mut first, mut second) = (continuation(cancel()), cancel());
        if reverse {
            std::mem::swap(&mut first, &mut second);
        }
        let (_root, host, http, chat, ai) = chat(&[proposal(), moved(), second]);
        let id = chat
            .handle(binding(&ai), 1, Full, user(CREATE, proposal()), now())
            .await
            .unwrap()
            .item_id
            .unwrap();
        chat.handle(binding(&ai), 2, Full, user(MOVE, moved()), now())
            .await
            .unwrap();
        assert!(chat.question(2).is_none());
        host.choices.lock().unwrap().push_back(true);
        let result = chat
            .handle(
                binding(&ai),
                3,
                ConfirmEach,
                user("刚调整时间的那一项，请撤掉。", first),
                now(),
            )
            .await
            .unwrap();
        assert_eq!(result.item_id, Some(id));
        assert_eq!(result.status, Status::Applied);
        assert_eq!(*host.writes.lock().unwrap(), [id, id, id]);
        assert!(host.items.lock().unwrap().is_empty());
        assert_eq!(host.prompts.lock().unwrap().len(), 1);
        assert_eq!(
            chat.handle(binding(&ai), 3, Full, user(CANCEL, cancel()), now())
                .await,
            Err(ToolError::NotPending)
        );
        assert_eq!(http.requests().len(), 3);
    }
}

#[tokio::test]
async fn answer_scope_only_to_move_then_cancel_the_same_two_receipts_and_keep_each_exchange() {
    for reverse in [false, true] {
        let replies = |action: Value| {
            let current = batch(action);
            let other = continuation(current.clone());
            if reverse {
                (other, current)
            } else {
                (current, other)
            }
        };
        let (shift, verified_shift) = replies(moved());
        let (remove, verified_remove) = replies(cancel());
        let (root, host, http, _, ai) = chat(&[
            unresolved(moved()),
            verified_shift,
            unresolved(cancel()),
            verified_remove,
        ]);
        let db = History::open(&root, binding(&ai).alias).unwrap();
        let id = db.create("service-a", "办理").unwrap();
        let chat = AgendaChat::with_destination(
            binding(&ai),
            host.clone(),
            AgendaDestination::Opened {
                history: &db,
                id: &id,
            },
        )
        .unwrap();
        let [a, b] = pair(&chat, &host).await;
        host.choices.lock().unwrap().extend([true; 4]);
        for (n, text, plan) in [
            (1, "将新排的复习推后一小时", batch(moved())),
            (2, "两个时段都算在内", shift),
            (3, "删掉刚改过的那一条", unresolved(cancel())),
            (4, "是整组的两项", remove),
        ] {
            let result = chat
                .handle(binding(&ai), n, ConfirmEach, user(text, plan), now())
                .await;
            let reply = if n % 2 == 1 {
                assert_eq!(result, Err(ToolError::Clarify));
                assert!(chat.receipt(n).unwrap().is_none());
                chat.question(n).unwrap().to_owned()
            } else {
                let result = result.unwrap();
                assert_eq!(result.status, Status::Applied);
                assert_eq!(
                    result
                        .message
                        .matches(if n == 2 { "已修改" } else { "已删除" })
                        .count(),
                    2
                );
                result.message
            };
            let step = usize::try_from(n).unwrap();
            let messages = db.messages(&id).unwrap();
            assert_eq!(messages.len(), step * 2);
            assert_eq!(
                messages[messages.len() - 2..],
                [
                    VisibleMessage::User(text.into()),
                    VisibleMessage::Assistant(reply)
                ]
            );
            assert_eq!(host.prompts.lock().unwrap().len(), step / 2 * 2);
            if n == 2 {
                for item in [a, b] {
                    assert_eq!(
                        host.items.lock().unwrap()[&item]
                            .content
                            .start
                            .unwrap()
                            .recurrence_id(),
                        "2026-12-12T16:00:00+08:00"
                    );
                }
            }
        }
        assert!(host.items.lock().unwrap().is_empty());
        assert_eq!(*host.writes.lock().unwrap(), [a, b, a, b, a, b]);
        assert_eq!(http.requests().len(), 4);
    }
}

#[tokio::test]
async fn current_labels_cannot_change_the_pending_instruction_or_authorize_other_fields() {
    for (field, value) in [
        ("minutes", json!(90)),
        ("new_location", json!("操场")),
        ("new_title", json!("操场")),
        ("recent", json!(false)),
        ("operation", json!("cancel")),
    ] {
        let mut attempted = batch(moved());
        attempted[field] = value;
        if field == "operation" {
            attempted = batch(cancel());
        }
        let (_root, host, _, chat, ai) = chat(&[unresolved(moved()), attempted.clone()]);
        pair(&chat, &host).await;
        assert_eq!(
            chat.handle(
                binding(&ai),
                1,
                Full,
                user("把之前安排的复习晚一小时", batch(moved())),
                now()
            )
            .await,
            Err(ToolError::Clarify)
        );
        assert!(chat.question(1).is_some());
        let result = chat
            .handle(binding(&ai), 2, Full, user("整批，操场", attempted), now())
            .await;
        assert!(result.is_err(), "{field}");
        assert_eq!(host.writes.lock().unwrap().len(), 2);
    }
}

#[tokio::test]
async fn a_scope_cannot_supply_a_missing_action_or_resurrect_a_spent_receipt() {
    let bare = whole(cancel(), "整批");
    let none = json!({"operation":"none"});
    for (draft, review) in [
        (continuation(bare.clone()), bare.clone()),
        (bare.clone(), bare.clone()),
        (bare.clone(), none.clone()),
        (none, continuation(bare.clone())),
        (continuation(batch(cancel())), batch(cancel())),
    ] {
        let (_root, host, _, chat, ai) = chat(&[review, cancel()]);
        pair(&chat, &host).await;
        assert!(
            chat.handle(binding(&ai), 1, Full, user("整批", draft), now())
                .await
                .is_err()
        );
        assert!(
            chat.handle(
                binding(&ai),
                2,
                Full,
                user(CANCEL, continuation(cancel())),
                now()
            )
            .await
            .is_err()
        );
        assert_eq!(host.writes.lock().unwrap().len(), 2);
    }
}

#[tokio::test]
async fn proposal_and_review_must_still_match_the_real_action_target_and_offset() {
    for verified in [
        json!({"operation":"none"}),
        cancel(),
        json!({"operation":"move","recent":true,"minutes":30}),
        json!({"operation":"move","recent":true,"minutes":60,"title":"其他"}),
        json!({"operation":"move","recent":true,"minutes":60,"source":"previous_notice"}),
    ] {
        let (_root, host, _, chat, ai) = chat(&[proposal(), verified]);
        chat.handle(binding(&ai), 1, Full, user(CREATE, proposal()), now())
            .await
            .unwrap();
        assert!(
            chat.handle(
                binding(&ai),
                2,
                Full,
                user("把刚加好的那条延后一小时", continuation(moved())),
                now()
            )
            .await
            .is_err()
        );
        assert_eq!(host.writes.lock().unwrap().len(), 1);
    }
}

#[tokio::test]
async fn positional_answer_keeps_pending_location_requires_permission_and_uses_one_receipt() {
    let shift = json!({"operation":"move","recent":true,"new_location":"阅览室"});
    let mut second = shift.clone();
    second["selection"] = json!({"range":"position","number":2,"evidence":"第二项"});
    let (_root, host, _, chat, ai) =
        chat(&[unresolved(shift.clone()), continuation(second.clone())]);
    let [a, b] = pair(&chat, &host).await;
    assert_eq!(
        chat.handle(
            binding(&ai),
            1,
            Full,
            user("把之前安排的复习换到阅览室", batch(shift)),
            now()
        )
        .await,
        Err(ToolError::Clarify)
    );
    host.choices.lock().unwrap().push_back(false);
    let reply = chat
        .handle(
            binding(&ai),
            2,
            ConfirmEach,
            user("仅第二项", second),
            now(),
        )
        .await
        .unwrap();
    assert_eq!(reply.status, Status::Declined);
    assert_eq!(host.prompts.lock().unwrap().len(), 1);
    assert_eq!(*host.writes.lock().unwrap(), [a, b]);
    assert!(host.items.lock().unwrap()[&b].content.location.is_none());
}

#[tokio::test]
async fn an_uncertain_scope_can_be_clarified_despite_mixed_labels_on_the_initial_request() {
    let remove = whole(cancel(), "两个时段");
    let (_root, host, _, chat, ai) = chat(&[unresolved(moved()), batch(moved()), remove.clone()]);
    let [a, b] = pair(&chat, &host).await;
    assert_eq!(
        chat.handle(
            binding(&ai),
            1,
            Full,
            user("之前排的学习晚一小时", continuation(batch(moved()))),
            now(),
        )
        .await,
        Err(ToolError::Clarify)
    );
    assert!(chat.question(1).is_some());
    assert_eq!(*host.writes.lock().unwrap(), [a, b]);
    chat.handle(binding(&ai), 2, Full, user("全部", batch(moved())), now())
        .await
        .unwrap();
    chat.handle(
        binding(&ai),
        3,
        Full,
        user("撤销刚才调整的两个时段", continuation(remove)),
        now(),
    )
    .await
    .unwrap();
    assert_eq!(*host.writes.lock().unwrap(), [a, b, a, b, a, b]);
}
