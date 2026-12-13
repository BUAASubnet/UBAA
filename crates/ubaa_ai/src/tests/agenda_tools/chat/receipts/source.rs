use super::*;
use crate::{History, VisibleMessage, agenda_tools::AgendaDestination};

fn unresolved(mut plan: Value) -> Value {
    plan["missing"] = json!("selection");
    plan
}

#[tokio::test]
async fn a_new_action_on_a_verified_receipt_does_not_require_a_pending_question() {
    for reverse in [false, true] {
        let (mut first, mut second) =
            (continuation(verb(cancel(), "撤掉")), verb(cancel(), "撤掉"));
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
        let replies = |action: Value, phrase: &str| {
            let current = answer_scope(batch(whole(action, phrase)));
            let other = continuation(current.clone());
            if reverse {
                (other, current)
            } else {
                (current, other)
            }
        };
        let (shift, verified_shift) = replies(moved(), "两个时段");
        let (remove, verified_remove) = replies(cancel(), "整组");
        let (root, host, http, _, ai) = chat(&[
            unresolved(verb(moved(), "推后")),
            verified_shift,
            unresolved(verb(cancel(), "删掉")),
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
            (1, "将新排的复习推后一小时", batch(verb(moved(), "推后"))),
            (2, "两个时段都算在内", shift),
            (3, "删掉刚改过的那一条", unresolved(verb(cancel(), "删掉"))),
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
        let mut attempted = answer_scope(batch(whole(moved(), "整批")));
        attempted[field] = value;
        if field == "operation" {
            attempted = answer_scope(batch(whole(cancel(), "整批")));
        }
        let (_root, host, _, chat, ai) =
            chat(&[unresolved(verb(moved(), "晚一小时")), attempted.clone()]);
        pair(&chat, &host).await;
        assert_eq!(
            chat.handle(
                binding(&ai),
                1,
                Full,
                user("把之前安排的复习晚一小时", batch(verb(moved(), "晚一小时"))),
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
    let shift = json!({"operation":"move","recent":true,"reading":{"force":"command","limits":[]},"directive":"换到","new_location":"阅览室"});
    let mut second = answer_scope(shift.clone());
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
    let remove = whole(verb(cancel(), "撤销"), "两个时段");
    let (_root, host, _, chat, ai) = chat(&[
        unresolved(verb(moved(), "晚一小时")),
        answer_scope(whole(moved(), "全部")),
        remove.clone(),
    ]);
    let [a, b] = pair(&chat, &host).await;
    assert_eq!(
        chat.handle(
            binding(&ai),
            1,
            Full,
            user(
                "之前排的学习晚一小时",
                continuation(batch(verb(moved(), "晚一小时")))
            ),
            now(),
        )
        .await,
        Err(ToolError::Clarify)
    );
    assert!(chat.question(1).is_some());
    assert_eq!(*host.writes.lock().unwrap(), [a, b]);
    chat.handle(
        binding(&ai),
        2,
        Full,
        user("全部", answer_scope(whole(moved(), "全部"))),
        now(),
    )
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

#[tokio::test]
async fn a_bare_ordinal_with_particles_is_not_a_new_order() {
    for (text, action) in [
        ("就第二项", None),
        ("就第二项", Some("就")),
        ("就第二项", Some("就第二项")),
        ("我说的是第二项。", Some("我说的是")),
        ("只要第二项", Some("第二项")),
        ("别取消第二项", Some("取消")),
        ("第二项", Some("第二项")),
        ("是第二项吗？", Some("是")),
    ] {
        let mut item = cancel();
        item["directive"] = json!(action);
        item["selection"] = json!({"range":"position","number":2,"evidence":"第二项"});
        let (_root, host, _, chat, ai) = chat(&[item.clone()]);
        pair(&chat, &host).await;
        let outcome = chat
            .handle(binding(&ai), 1, Full, user(text, item), now())
            .await;
        assert!(outcome.is_err(), "{text}");
        assert_eq!(host.writes.lock().unwrap().len(), 2);
        assert!(chat.question(1).is_none());
    }
}

#[tokio::test]
async fn fresh_position_requires_both_actions_but_pending_accepts_scope_alone() {
    for (first, second, ok) in [
        (None, Some("撤掉"), false),
        (Some("撤掉"), None, false),
        (Some("撤掉"), Some("请撤掉"), true),
    ] {
        let mut draft = cancel();
        draft["selection"] = json!({"range":"position","number":2,"evidence":"第二项"});
        let mut check = draft.clone();
        draft["directive"] = json!(first);
        check["directive"] = json!(second);
        let (_root, host, _, chat, ai) = chat(&[check]);
        let [a, b] = pair(&chat, &host).await;
        let result = chat
            .handle(binding(&ai), 1, Full, user("请撤掉第二项", draft), now())
            .await;
        assert_eq!(result.is_ok(), ok);
        assert!(host.items.lock().unwrap().contains_key(&a));
        assert_eq!(host.items.lock().unwrap().contains_key(&b), !ok);
    }
    let mut reply = answer_scope(cancel());
    reply["directive"] = json!(null);
    reply["selection"] = json!({"range":"position","number":2,"evidence":"第二项"});
    let (_root, host, _, chat, ai) = chat(&[unresolved(cancel()), reply.clone()]);
    let [a, b] = pair(&chat, &host).await;
    assert_eq!(
        chat.handle(
            binding(&ai),
            1,
            Full,
            user("取消刚才的其中一项", unresolved(cancel())),
            now()
        )
        .await,
        Err(ToolError::Clarify)
    );
    let result = chat
        .handle(
            binding(&ai),
            2,
            Full,
            user("就第二项", reply.clone()),
            now(),
        )
        .await
        .unwrap();
    assert_eq!(result.item_id, Some(b));
    assert!(
        chat.handle(binding(&ai), 2, Full, user("就第二项", reply), now())
            .await
            .is_err()
    );
    assert_eq!(*host.writes.lock().unwrap(), [a, b, b]);
}

#[tokio::test]
async fn polite_request_to_shift_is_not_an_inquiry_or_a_negated_instruction() {
    for (text, ok) in [
        ("能帮我把刚才的日程往后推一小时吗？", true),
        ("刚才的日程能往后推一小时吗？", false),
        ("能帮我看看刚才的日程能往后推一小时吗？", false),
        ("请别帮我把刚才的日程往后推一小时", false),
        ("能帮我把刚才的日程往后推一小时吗？先别动。", false),
    ] {
        let mut plan = verb(moved(), "往后推");
        if text.starts_with("能帮我把") {
            plan["reading"]["force"] = json!("request");
        }
        let (_root, host, _, chat, ai) = chat(&[proposal(), verb(plan.clone(), "往后推一小时")]);
        let id = chat
            .handle(binding(&ai), 1, Full, user(CREATE, proposal()), now())
            .await
            .unwrap()
            .item_id
            .unwrap();
        let result = chat
            .handle(binding(&ai), 2, Full, user(text, plan), now())
            .await;
        assert_eq!(result.is_ok(), ok, "{text}");
        let writes = host.writes.lock().unwrap();
        assert_eq!(writes.len(), 1 + usize::from(ok));
        assert!(writes.iter().all(|v| v == &id));
    }
}

#[tokio::test]
async fn a_batch_flag_cannot_replace_two_current_scope_excerpts() {
    for (text, draft, check) in [
        ("取消刚才的日程", batch(cancel()), batch(cancel())),
        (
            "取消刚才的整批日程",
            whole(cancel(), "整批"),
            batch(cancel()),
        ),
        (
            "取消刚才的整批日程",
            batch(cancel()),
            whole(cancel(), "整批"),
        ),
        (
            "取消刚才的日程",
            whole(cancel(), "日程"),
            whole(cancel(), "日程"),
        ),
        (
            "取消刚才的三项",
            whole(cancel(), "三项"),
            whole(cancel(), "三项"),
        ),
    ] {
        let (_root, host, _, chat, ai) = chat(&[check]);
        pair(&chat, &host).await;
        assert_eq!(
            chat.handle(binding(&ai), 1, Full, user(text, draft), now())
                .await,
            Err(ToolError::Clarify),
            "{text}"
        );
        assert!(chat.question(1).is_some());
        assert_eq!(host.writes.lock().unwrap().len(), 2);
    }
}

#[tokio::test]
async fn a_pending_deletion_needs_a_personal_answer_not_a_quote_or_an_assumption() {
    for (text, choice) in [
        ("“全部”", batch(cancel())),
        ("> 全部", whole(cancel(), "全部")),
        ("十二项", whole(cancel(), "二项")),
        ("两个小时", whole(cancel(), "两个")),
        ("上次的全部时间", whole(cancel(), "全部")),
        ("“全部”", whole(cancel(), "全部")),
        ("他写的是“全部”", whole(cancel(), "他写的是“全部”")),
        ("不是全部", whole(cancel(), "全部")),
        ("就第二项", batch(cancel())),
        ("只讨论范围", whole(cancel(), "范围")),
        ("全部？", whole(cancel(), "全部")),
    ] {
        let choice = answer_scope(choice);
        let (_root, host, _, chat, ai) = chat(&[unresolved(cancel()), choice.clone()]);
        pair(&chat, &host).await;
        assert_eq!(
            chat.handle(
                binding(&ai),
                1,
                Full,
                user("取消刚才的其中一项", unresolved(cancel())),
                now()
            )
            .await,
            Err(ToolError::Clarify)
        );
        assert!(chat.question(1).is_some());
        assert!(
            chat.handle(binding(&ai), 2, Full, user(text, choice), now())
                .await
                .is_err(),
            "{text}"
        );
        assert_eq!(host.writes.lock().unwrap().len(), 2);
        assert!(host.prompts.lock().unwrap().is_empty());
    }
}

#[tokio::test]
async fn bare_extent_is_not_a_new_action_even_if_both_calls_use_it_as_a_verb() {
    for text in ["整批", "全部", "两项"] {
        let request = verb(cancel(), text);
        let (_root, host, _, chat, ai) = chat(&[proposal(), request.clone()]);
        chat.handle(binding(&ai), 1, Full, user(CREATE, proposal()), now())
            .await
            .unwrap();
        assert!(
            chat.handle(binding(&ai), 2, Full, user(text, request), now())
                .await
                .is_err()
        );
        assert_eq!(host.writes.lock().unwrap().len(), 1);
    }
}

#[tokio::test]
async fn preserving_the_rest_is_not_a_veto_on_the_selected_receipt() {
    let mut plan = cancel();
    plan["reading"]["limits"] = json!([{"parameter":"position","evidence":"其他别动"}]);
    plan["selection"] = json!({"range":"position","number":2,"evidence":"第二项"});
    let (_root, host, _, chat, ai) = chat(std::slice::from_ref(&plan));
    let [a, b] = pair(&chat, &host).await;
    let report = chat
        .handle(
            binding(&ai),
            1,
            Full,
            user("只取消第二项，其他别动", plan),
            now(),
        )
        .await
        .unwrap();
    assert_eq!(report.item_id, Some(b));
    assert_eq!(*host.writes.lock().unwrap(), [a, b, b]);
}

#[tokio::test]
async fn dual_universal_extent_is_not_restricted_to_particular_phrases() {
    let plan = whole(cancel(), "全都");
    let (_root, host, _, chat, ai) = chat(std::slice::from_ref(&plan));
    let [a, b] = pair(&chat, &host).await;
    chat.handle(binding(&ai), 1, Full, user("全都取消", plan), now())
        .await
        .unwrap();
    assert_eq!(*host.writes.lock().unwrap(), [a, b, a, b]);
}
