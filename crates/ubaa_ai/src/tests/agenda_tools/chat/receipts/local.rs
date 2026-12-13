use super::*;

fn lacks_target(mut plan: Value) -> Value {
    plan["missing"] = json!("target");
    plan
}

#[tokio::test]
async fn only_the_current_verified_receipt_supplies_a_missing_target() {
    for swapped in [false, true] {
        let pair = |plan: Value| {
            let incomplete = lacks_target(plan.clone());
            if swapped {
                (incomplete, plan)
            } else {
                (plan, incomplete)
            }
        };
        let (shift, check_shift) = pair(moved());
        let (remove, check_remove) = pair(cancel());
        let (_root, host, http, chat, ai) = chat(&[
            proposal(),
            check_shift,
            check_remove,
            lacks_target(cancel()),
        ]);
        let id = chat
            .handle(binding(&ai), 1, Full, user(CREATE, proposal()), now())
            .await
            .unwrap()
            .item_id
            .unwrap();
        host.choices.lock().unwrap().extend([true, true]);
        for (number, text, p) in [(2, MOVE, shift), (3, CANCEL, remove)] {
            let result = chat
                .handle(binding(&ai), number, ConfirmEach, user(text, p), now())
                .await
                .unwrap();
            assert_eq!(result.item_id, Some(id));
            assert_eq!(result.status, Status::Applied);
        }
        assert!(host.items.lock().unwrap().is_empty());
        assert!(
            chat.handle(binding(&ai), 4, Full, user(CANCEL, cancel()), now())
                .await
                .is_err()
        );
        assert_eq!(http.requests().len(), 4);
        assert_eq!(host.prompts.lock().unwrap().len(), 2);
        assert_eq!(*host.writes.lock().unwrap(), [id, id, id]);
    }
}

#[tokio::test]
async fn missing_target_never_erases_a_limit_or_restores_a_stale_receipt() {
    for (field, value) in [
        ("title", json!("其他")),
        ("recent", json!(false)),
        ("date", json!("2026-12-14")),
        ("directive", Value::Null),
        ("reading", json!({"force":"negated","limits":[]})),
        ("selection", json!({"range":"whole","evidence":"两项"})),
        ("stale", Value::Null),
    ] {
        let mut check = lacks_target(cancel());
        if field != "stale" {
            check[field] = value;
        }
        let (_root, host, _, chat, ai) = chat(&[proposal(), check]);
        let id = chat
            .handle(binding(&ai), 1, Full, user(CREATE, proposal()), now())
            .await
            .unwrap()
            .item_id
            .unwrap();
        if field == "stale" {
            host.items
                .lock()
                .unwrap()
                .get_mut(&id)
                .unwrap()
                .content
                .title = "其他".to_owned();
        }
        let text = match field {
            "selection" => "取消刚才两项",
            "title" => "取消刚才的其他",
            _ => CANCEL,
        };
        assert!(
            chat.handle(binding(&ai), 2, Full, user(text, cancel()), now())
                .await
                .is_err(),
            "{field}"
        );
        assert_eq!(*host.writes.lock().unwrap(), [id]);
    }
}

#[tokio::test]
async fn a_short_action_and_its_whole_clause_can_identify_the_same_single_edit() {
    let shift = "把刚才安排的复习时间推迟一小时。";
    let remove = "取消刚才创建的日程。";
    let mut create = proposal();
    create["title"] = json!("复习");
    let (_root, host, _, chat, ai) = chat(&[create.clone(), verb(review_move(), shift), cancel()]);
    let id = chat
        .handle(
            binding(&ai),
            1,
            Full,
            user("明天 16-17 在教室复习，加入日程", create),
            now(),
        )
        .await
        .unwrap()
        .item_id
        .unwrap();
    for (n, prompt, plan) in [(2, shift, moved()), (3, remove, verb(cancel(), remove))] {
        let report = chat
            .handle(binding(&ai), n, Full, user(prompt, plan), now())
            .await
            .unwrap();
        assert_eq!(report.item_id, Some(id));
    }
    assert_eq!(*host.writes.lock().unwrap(), [id, id, id]);
}

#[tokio::test]
async fn range_answer_supplies_only_the_choice_not_the_previous_shift() {
    let mut answer = answer_scope(whole(moved(), "整批"));
    answer.as_object_mut().unwrap().remove("minutes");
    let mut unsure = moved();
    unsure["missing"] = json!("selection");
    unsure["selection"] = Value::Null;
    let mut remove = cancel();
    remove["missing"] = json!("selection");
    remove["selection"] = Value::Null;
    let all = answer_scope(whole(cancel(), "整批"));
    let (_root, host, _, chat, ai) = chat(&[unsure, answer.clone(), remove, all.clone()]);
    let [a, b] = pair(&chat, &host).await;
    host.choices.lock().unwrap().extend([true; 4]);
    for (n, text, draft) in [
        (
            1,
            "刚才安排的复习推迟一小时",
            batch(whole(moved(), "刚才安排的复习")),
        ),
        (2, "我指的是整批。", answer),
        (
            3,
            "取消刚才创建的日程。",
            batch(whole(
                verb(cancel(), "取消刚才创建的日程"),
                "刚才创建的日程",
            )),
        ),
        (4, "我指的是整批。", all),
    ] {
        let result = chat
            .handle(binding(&ai), n, ConfirmEach, user(text, draft), now())
            .await;
        if n % 2 == 1 {
            assert_eq!(result, Err(ToolError::Clarify));
            assert!(chat.question(n).is_some_and(|q| q.contains("整批")), "{n}");
        } else {
            assert_eq!(result.unwrap().status, Status::Applied);
        }
        assert_eq!(
            host.prompts.lock().unwrap().len(),
            usize::try_from(n - n % 2).unwrap()
        );
        if n == 2 {
            for item in host.items.lock().unwrap().values() {
                assert_eq!(
                    item.content.start.unwrap().datetime - now().datetime,
                    chrono::Duration::hours(1)
                );
            }
        }
    }
    assert_eq!(*host.writes.lock().unwrap(), [a, b, a, b, a, b]);
}

#[tokio::test]
async fn a_receipt_name_or_kind_is_not_an_action_even_with_a_longer_second_excerpt() {
    for (text, noun) in [("刚才那条日程", "日程"), ("刚排的开会", "开会")] {
        let (_root, host, _, chat, ai) = chat(&[proposal(), verb(cancel(), noun)]);
        let id = chat
            .handle(binding(&ai), 1, Full, user(CREATE, proposal()), now())
            .await
            .unwrap()
            .item_id
            .unwrap();
        assert!(
            chat.handle(
                binding(&ai),
                2,
                Full,
                user(text, verb(cancel(), text)),
                now()
            )
            .await
            .is_err()
        );
        assert_eq!(*host.writes.lock().unwrap(), [id]);
    }
}

#[tokio::test]
async fn pending_edits_stay_local_and_do_not_need_to_be_echoed_in_the_scope_answer() {
    let mut edit = verb(moved(), "改到");
    edit.as_object_mut().unwrap().remove("minutes");
    edit["new_location"] = json!("合成阅览室");
    let mut answer = answer_scope(whole(moved(), "整批"));
    answer.as_object_mut().unwrap().remove("minutes");
    let (_root, host, http, chat, ai) = chat(&[edit.clone(), answer.clone()]);
    let [a, b] = pair(&chat, &host).await;
    assert_eq!(
        chat.handle(
            binding(&ai),
            1,
            Full,
            user("把刚才的安排改到合成阅览室", edit),
            now()
        )
        .await,
        Err(ToolError::Clarify)
    );
    assert!(chat.question(1).is_some());
    assert!(!chat.context().unwrap().contains("合成阅览室"));
    let result = chat
        .handle(binding(&ai), 2, Full, user("是整批", answer), now())
        .await
        .unwrap();
    assert_eq!(result.status, Status::Applied);
    assert_eq!(*host.writes.lock().unwrap(), [a, b, a, b]);
    assert!(
        host.items
            .lock()
            .unwrap()
            .values()
            .all(|i| i.content.location.as_deref() == Some("合成阅览室"))
    );
    assert!(!String::from_utf8_lossy(&http.requests()[1].body).contains("合成阅览室"));
}

#[tokio::test]
async fn selection_question_retains_the_explicit_target_from_either_side() {
    for second in [false, true] {
        let mut named = cancel();
        named["title"] = json!("复习 · 甲");
        let mut unresolved = cancel();
        unresolved["selection"] = Value::Null;
        unresolved["missing"] = json!("selection");
        let mut reply = answer_scope(cancel());
        let evidence = if second { "第二项" } else { "第一项" };
        reply["selection"] =
            json!({"range":"position","number": if second {2} else {1},"evidence":evidence});
        if second {
            std::mem::swap(&mut named, &mut unresolved);
        }
        let (_root, host, _, chat, ai) = chat(&[unresolved, reply.clone()]);
        let [a, b] = pair(&chat, &host).await;
        let result = chat
            .handle(
                binding(&ai),
                1,
                Full,
                user("取消刚排的复习 · 甲", named),
                now(),
            )
            .await;
        assert_eq!(result, Err(ToolError::Clarify));
        assert!(chat.question(1).is_some_and(|q| q.contains("整批")));
        assert!(!chat.context().unwrap().contains("复习 · 甲"));
        let result = chat
            .handle(binding(&ai), 2, Full, user(evidence, reply), now())
            .await;
        assert_eq!(result.is_ok(), !second);
        let items = host.items.lock().unwrap();
        assert_eq!(items.contains_key(&a), second);
        assert!(items.contains_key(&b));
    }
}

#[tokio::test]
async fn a_unique_receipt_cannot_replace_an_explicit_number_of_items() {
    for (text, mode, plan) in [
        ("取消刚才两项", Full, cancel()),
        ("取消刚才 2 条日程", ConfirmEach, cancel()),
        ("取消刚才十一个日程", Full, cancel()),
        ("把刚才两件事取消", ConfirmEach, cancel()),
        ("把刚才两个都取消", Full, whole(cancel(), "都")),
        ("把刚才两个都取消", Full, cancel()),
        ("刚才的 2 个取消吧", ConfirmEach, cancel()),
    ] {
        let draft = lacks_target(plan);
        let (_root, host, _, chat, ai) = chat(&[proposal(), draft.clone()]);
        let id = chat
            .handle(binding(&ai), 1, Full, user(CREATE, proposal()), now())
            .await
            .unwrap()
            .item_id
            .unwrap();
        let result = chat
            .handle(binding(&ai), 2, mode, user(text, draft), now())
            .await;
        assert_eq!(result, Err(ToolError::Clarify), "{text}");
        assert!(host.prompts.lock().unwrap().is_empty());
        assert_eq!(*host.writes.lock().unwrap(), [id]);
        assert!(host.items.lock().unwrap().contains_key(&id));
    }
}

#[tokio::test]
async fn duration_is_not_a_receipt_count() {
    for (text, minutes) in [
        ("把刚才的日程延后两小时", 120),
        ("把刚才一项延后两个小时", 120),
        ("刚才那条延后两个半小时", 150),
        ("把刚才一项延后 2 个 小时", 120),
        ("把刚才那条延后 20 分钟", 20),
    ] {
        let mut draft = lacks_target(verb(moved(), "延后"));
        draft["minutes"] = json!(minutes);
        let (_root, host, _, chat, ai) = chat(&[proposal(), draft.clone()]);
        let id = chat
            .handle(binding(&ai), 1, Full, user(CREATE, proposal()), now())
            .await
            .unwrap()
            .item_id
            .unwrap();
        let start = || {
            host.items.lock().unwrap()[&id]
                .content
                .start
                .unwrap()
                .datetime
        };
        let before = start();
        let result = chat
            .handle(binding(&ai), 2, Full, user(text, draft), now())
            .await
            .unwrap();
        assert_eq!(result.item_id, Some(id));
        assert_eq!(start() - before, chrono::Duration::minutes(minutes));
        assert_eq!(*host.writes.lock().unwrap(), [id, id]);
    }
}

fn on_date(mut plan: Value, date: &str) -> Value {
    plan["date"] = json!(date);
    plan
}

#[tokio::test]
async fn two_complete_requests_can_edit_and_cancel_the_same_single_receipt() {
    for (shift, remove) in [
        ("把刚创建的日程推迟一小时。", "取消刚才创建的日程。"),
        ("请把刚加的会往后挪一个小时", "请把刚才那项删掉！"),
        ("请顺延一小时", "把刚加的日程取消"),
        ("请把刚才开会推迟一小时", "请删除上个日程"),
    ] {
        let change = verb(moved(), shift);
        let delete = verb(cancel(), remove);
        let (_root, host, http, chat, ai) = chat(&[
            proposal(),
            change.clone(),
            on_date(delete.clone(), "2026-12-13"),
        ]);
        let id = chat
            .handle(binding(&ai), 1, Full, user(CREATE, proposal()), now())
            .await
            .unwrap()
            .item_id
            .unwrap();
        host.choices.lock().unwrap().extend([true, true]);
        for (n, prompt, plan) in [(2, shift, change), (3, remove, delete)] {
            let report = chat
                .handle(binding(&ai), n, ConfirmEach, user(prompt, plan), now())
                .await
                .unwrap();
            assert_eq!(report.item_id, Some(id));
            assert_eq!(report.status, Status::Applied);
            if n == 2 {
                assert_eq!(
                    host.items.lock().unwrap()[&id]
                        .content
                        .start
                        .unwrap()
                        .datetime,
                    "2026-12-13T17:00:00+08:00"
                        .parse::<chrono::DateTime<chrono::FixedOffset>>()
                        .unwrap()
                );
            }
        }
        assert!(host.items.lock().unwrap().is_empty());
        assert_eq!(*host.writes.lock().unwrap(), [id, id, id]);
        assert_eq!(host.prompts.lock().unwrap().len(), 2);
        assert_eq!(http.requests().len(), 3);
    }
}

#[tokio::test]
async fn a_full_reference_is_not_an_action_or_a_user_request() {
    for (text, action) in [
        ("刚才创建的日程。", cancel()),
        ("上次那一条", cancel()),
        ("还是刚才那条", cancel()),
        ("刚才那项复习", cancel()),
        ("我指的是刚才那个一小时的会", moved()),
        ("我指刚才那一个", cancel()),
        ("刚才的开会", cancel()),
        ("第一条", cancel()),
        ("就第一项", cancel()),
        ("刚才推迟过的那条", cancel()),
        ("刚才删掉的那条", cancel()),
        ("刚取消的日程", cancel()),
        ("上次的删除", cancel()),
        ("刚才撤销的那一项", cancel()),
        ("刚才往后挪了一小时的会", moved()),
        ("刚才那条一小时", moved()),
        ("刚才的日程，一小时", moved()),
        ("整批", cancel()),
        ("别取消刚才那条", cancel()),
        ("不要删除刚才的日程", cancel()),
        ("他问“取消刚才那条”", cancel()),
        ("「取消刚才创建的日程」", cancel()),
    ] {
        let plan = verb(action, text);
        let (_root, host, _, chat, ai) = chat(&[proposal(), plan.clone()]);
        let id = chat
            .handle(binding(&ai), 1, Full, user(CREATE, proposal()), now())
            .await
            .unwrap()
            .item_id
            .unwrap();
        assert!(
            chat.handle(binding(&ai), 2, Full, user(text, plan), now())
                .await
                .is_err(),
            "{text}"
        );
        assert!(host.items.lock().unwrap().contains_key(&id));
        assert_eq!(*host.writes.lock().unwrap(), [id]);
    }
}

#[tokio::test]
async fn the_original_date_is_only_a_filter_never_a_new_time_or_a_target_lookup() {
    let valid = on_date(cancel(), "2026-12-13");
    let wrong = on_date(cancel(), "2026-12-14");
    let mut no_time = on_date(verb(moved(), "改期"), "2026-12-13");
    no_time.as_object_mut().unwrap().remove("minutes");
    for (text, first, second, ok) in [
        (CANCEL, valid.clone(), cancel(), true),
        (
            "取消刚才 2026年12月14号 的那一条",
            cancel(),
            cancel(),
            false,
        ),
        (CANCEL, cancel(), valid.clone(), true),
        (
            "取消刚才 2026-12-13 的那项",
            valid.clone(),
            valid.clone(),
            true,
        ),
        (CANCEL, wrong.clone(), valid.clone(), false),
        (CANCEL, wrong.clone(), wrong, false),
        ("取消刚才 2026-12-14 的那项", valid.clone(), cancel(), false),
        ("取消刚才12月14日的日程", cancel(), cancel(), false),
        ("刚才的日程改期", no_time.clone(), no_time, false),
    ] {
        let (_root, host, _, chat, ai) = chat(&[proposal(), second]);
        let id = chat
            .handle(binding(&ai), 1, Full, user(CREATE, proposal()), now())
            .await
            .unwrap()
            .item_id
            .unwrap();
        let result = chat
            .handle(binding(&ai), 2, Full, user(text, first), now())
            .await;
        assert_eq!(result.is_ok(), ok, "{text}");
        assert_eq!(host.items.lock().unwrap().contains_key(&id), !ok);
        assert_eq!(host.writes.lock().unwrap().len(), if ok { 2 } else { 1 });
    }
}
