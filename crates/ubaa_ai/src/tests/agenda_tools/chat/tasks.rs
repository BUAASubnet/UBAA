use super::*;

const ADD: &str = "请给张老师的数学课创建待办交报告，明天16点截止";
fn course() -> Value {
    json!({"operation":"create","kind":"task","title":"交报告","due":"2026-12-13 16:00", "course":{"name":"数学","teacher":"张老师"},"directive":"创建待办","reading":{"force":"command","limits":[]}})
}
fn mark(restore: bool) -> Value {
    json!({"operation":if restore {"restore"} else {"complete"}, "origin":"local", "recent":true, "directive":if restore {"恢复未完成"} else {"标为完成"},"reading":{"force":"command","limits":[]}})
}
#[tokio::test]
async fn course_key_stays_local_and_completion_restores_the_verified_task() {
    let (_root, host, http, chat, ai) = chat(&[course(), mark(false), mark(true)]);
    host.choices.lock().unwrap().push_back(true);
    let mut id = None;
    for (number, text, plan, permission) in [
        (1, ADD, course(), Full),
        (2, "把刚才的待办标为完成", mark(false), ConfirmEach),
        (3, "刚才那条恢复未完成", mark(true), Full),
    ] {
        let report = chat
            .handle(binding(&ai), number, permission, user(text, plan), now())
            .await
            .unwrap();
        assert_eq!(report.status, Status::Applied);
        let key = *id.get_or_insert(report.item_id.unwrap());
        assert_eq!(report.item_id, Some(key));
        let items = host.items.lock().unwrap();
        let item = &items[&key];
        assert_eq!(
            item.content.course_key.as_deref(),
            Some("private-course-key")
        );
        assert_eq!(item.content.course_name.as_deref(), Some("数学"));
        assert_eq!(item.completions.values().any(Option::is_some), number == 2);
        assert!(!report.message.contains("private-course-key"));
    }
    assert_eq!(host.prompts.lock().unwrap().len(), 1);
    for request in http.requests() {
        assert!(!String::from_utf8_lossy(&request.body).contains("private-course-key"));
    }
}
#[tokio::test]
async fn missing_action_or_unverified_course_never_creates_an_unlinked_task() {
    for (field, value) in [
        ("teacher", json!("李老师")),
        ("teacher", Value::Null),
        ("name", json!("物理")),
    ] {
        let mut item = course();
        item["course"][field] = value;
        let (_root, host, _, chat, ai) = chat(&[item.clone()]);
        assert!(
            chat.handle(binding(&ai), 1, Full, user(ADD, item), now())
                .await
                .is_err()
        );
        assert!(host.writes.lock().unwrap().is_empty());
    }
    let mut item = course();
    item["directive"] = Value::Null;
    let (_root, host, _, chat, ai) = chat(&[course()]);
    assert!(
        chat.handle(binding(&ai), 1, Full, user(ADD, item), now())
            .await
            .is_err()
    );
    assert!(host.writes.lock().unwrap().is_empty());
}

fn assignment() -> Value {
    json!({"operation":"complete","origin":"spoc","title":"实验一","directive":"标为完成","reading":{"force":"command","limits":[]}})
}
#[tokio::test]
async fn assignment_changes_only_a_local_overlay_after_the_exact_review_once() {
    let text = "请把 SPOC 作业实验一标为完成";
    for (granted, accept, unknown) in [
        (false, true, false),
        (true, false, false),
        (true, true, false),
        (true, true, true),
    ] {
        let (_root, host, http, chat, ai) = chat(&[assignment()]);
        host.campus.store(granted, Ordering::SeqCst);
        host.unknown.store(unknown, Ordering::SeqCst);
        host.choices.lock().unwrap().push_back(accept);
        let outcome = chat
            .handle(
                binding(&ai),
                1,
                ConfirmEach,
                user(text, assignment()),
                now(),
            )
            .await;
        if granted {
            let report = outcome.unwrap();
            assert_eq!(report.item_id, None);
            assert_eq!(
                report.status,
                if !accept {
                    Status::Declined
                } else if unknown {
                    Status::Unknown
                } else {
                    Status::Applied
                }
            );
            if accept && !unknown {
                assert!(
                    report
                        .message
                        .contains("只改 UBAA 完成标记，不提交或撤回学校作业")
                );
            }
        } else {
            assert_eq!(outcome, Err(ToolError::Clarify));
        }
        assert_eq!(
            chat.handle(binding(&ai), 1, Full, user(text, assignment()), now())
                .await,
            Err(ToolError::NotPending)
        );
        assert_eq!(
            host.overlays.lock().unwrap().len(),
            usize::from(granted && accept)
        );
        assert!(host.writes.lock().unwrap().is_empty());
        assert_eq!(http.requests().len(), 1);
    }
}
#[tokio::test]
async fn full_access_cannot_infer_a_completion_from_a_submission_or_change_the_source() {
    for (text, key, value) in [
        ("请提交 SPOC 实验一", "directive", json!("提交")),
        ("别将实验一标为完成", "origin", json!("spoc")),
        ("将实验一标为完成", "origin", json!("local")),
        ("将实验一标为完成", "reading", Value::Null),
        ("将实验一标为完成", "origin", Value::Null),
    ] {
        let mut draft = assignment();
        draft[key] = value;
        let (_root, host, _, chat, ai) = chat(&[assignment()]);
        host.campus.store(true, Ordering::SeqCst);
        assert!(
            chat.handle(binding(&ai), 1, Full, user(text, draft), now())
                .await
                .is_err()
        );
        assert!(host.overlays.lock().unwrap().is_empty());
        assert!(host.writes.lock().unwrap().is_empty());
    }
}

#[tokio::test]
async fn a_course_question_only_accepts_a_grounded_narrowing_of_the_real_order() {
    for change_due in [false, true] {
        let mut ambiguous = course();
        ambiguous["course"]["teacher"] = Value::Null;
        let mut narrower = course();
        narrower["source"] = json!("continuation");
        narrower["directive"] = Value::Null;
        narrower["reading"]["force"] = json!("selection");
        if change_due {
            narrower["due"] = json!("2026-12-13 20:00");
        }
        let (_root, host, _, chat, ai) = chat(&[ambiguous.clone(), narrower.clone()]);
        let first = chat
            .handle(
                binding(&ai),
                1,
                Full,
                user("请给数学课创建待办交报告，明天16点截止", ambiguous),
                now(),
            )
            .await;
        assert_eq!(first, Err(ToolError::Clarify));
        assert!(chat.question(1).unwrap().contains("课程"));
        let second = chat
            .handle(binding(&ai), 2, Full, user("张老师的。", narrower), now())
            .await;
        assert_eq!(second.is_ok(), !change_due);
        assert_eq!(host.writes.lock().unwrap().len(), usize::from(!change_due));
    }
}

#[tokio::test]
async fn a_title_is_not_an_instruction_to_mark_a_school_assignment() {
    let mut item = assignment();
    item["directive"] = json!("实验一");
    let (_root, host, _, chat, ai) = chat(&[item.clone()]);
    host.campus.store(true, Ordering::SeqCst);
    assert_eq!(
        chat.handle(binding(&ai), 1, Full, user("实验一", item), now())
            .await,
        Err(ToolError::Clarify)
    );
    assert!(host.overlays.lock().unwrap().is_empty());
}

#[tokio::test]
async fn a_missing_mark_readback_is_unknown_and_cannot_be_replayed_or_referenced() {
    let (_root, host, _, chat, ai) = chat(&[course(), mark(false), mark(true)]);
    chat.handle(binding(&ai), 1, Full, user(ADD, course()), now())
        .await
        .unwrap();
    host.drop_mark.store(true, Ordering::SeqCst);
    let next = || user("把刚才的待办标为完成", mark(false));
    let result = chat
        .handle(binding(&ai), 2, Full, next(), now())
        .await
        .unwrap();
    assert_eq!(result.status, Status::Unknown);
    assert_eq!(result.item_id, None);
    assert_eq!(
        chat.handle(binding(&ai), 2, Full, next(), now()).await,
        Err(ToolError::NotPending)
    );
    assert_eq!(
        chat.handle(
            binding(&ai),
            3,
            Full,
            user("刚才那条恢复未完成", mark(true)),
            now()
        )
        .await,
        Err(ToolError::Clarify)
    );
    assert_eq!(host.writes.lock().unwrap().len(), 2);
}

#[tokio::test]
async fn a_mark_confirmation_is_cancelled_when_the_original_account_is_closed() {
    let (_root, host, _, chat, ai) = chat(&[course(), mark(false)]);
    chat.handle(binding(&ai), 1, Full, user(ADD, course()), now())
        .await
        .unwrap();
    host.choices.lock().unwrap().push_back(true);
    let run = chat.handle(
        binding(&ai),
        2,
        ConfirmEach,
        user("把刚才的待办标为完成", mark(false)),
        now(),
    );
    tokio::pin!(run);
    loop {
        assert!(futures_util::poll!(&mut run).is_pending());
        if !host.prompts.lock().unwrap().is_empty() {
            break;
        }
        tokio::task::yield_now().await;
    }
    host.closed.store(true, Ordering::SeqCst);
    assert_eq!(run.await, Err(ToolError::Cancelled));
    assert_eq!(host.writes.lock().unwrap().len(), 1);
}

#[tokio::test]
async fn an_undated_course_task_uses_the_real_undated_occurrence() {
    let mut item = course();
    item["due"] = Value::Null;
    let (_root, host, _, chat, ai) = chat(&[item.clone(), mark(false)]);
    let created = chat
        .handle(
            binding(&ai),
            1,
            Full,
            user("给张老师的数学课创建待办交报告", item),
            now(),
        )
        .await
        .unwrap();
    let done = chat
        .handle(
            binding(&ai),
            2,
            Full,
            user("刚才的待办标为完成", mark(false)),
            now(),
        )
        .await
        .unwrap();
    assert_eq!(done.item_id, created.item_id);
    let items = host.items.lock().unwrap();
    let task = &items[&created.item_id.unwrap()];
    assert!(task.content.due.is_none());
    assert!(task.completions["undated"].is_some());
}

#[tokio::test]
async fn book_marks_delimit_a_course_not_an_instruction() {
    for (text, applied) in [
        ("给张老师的《数学》创建待办交报告，明天16点截止", true),
        (
            "同学说：“给张老师的《数学》创建待办交报告，明天16点截止”",
            false,
        ),
        ("给张老师的《数学》不要创建待办交报告，明天16点截止", false),
    ] {
        let (_root, host, _, chat, ai) = chat(&[course()]);
        let result = chat
            .handle(binding(&ai), 1, Full, user(text, course()), now())
            .await;
        assert_eq!(
            result.is_ok_and(|r| r.status == Status::Applied),
            applied,
            "{text}"
        );
        assert_eq!(host.items.lock().unwrap().len(), usize::from(applied));
    }
}

#[tokio::test]
async fn new_chat_marks_only_a_unique_undated_course_task() {
    let mut create = course();
    create["due"] = Value::Null;
    let mut finish = mark(false);
    finish["recent"] = json!(false);
    finish["title"] = create["title"].clone();
    finish["course"] = create["course"].clone();
    let mut restore = finish.clone();
    restore["operation"] = json!("restore");
    restore["directive"] = json!("恢复未完成");
    let (_root, host, http, chat, ai) = chat(&[
        create.clone(),
        finish.clone(),
        restore.clone(),
        finish.clone(),
    ]);
    let id = chat
        .handle(
            binding(&ai),
            1,
            Full,
            user("给张老师的数学课创建待办交报告", create),
            now(),
        )
        .await
        .unwrap()
        .item_id
        .unwrap();
    let copy = |key: &str| {
        let mut items = host.items.lock().unwrap();
        let mut same = items[&id].clone();
        same.id = uuid::Uuid::new_v4();
        same.content.course_key = Some(key.into());
        items.insert(same.id, same);
    };
    copy("other-key");
    let text = "把张老师的数学课待办交报告标为完成";
    for (prompt, plan, done) in [
        (text, finish.clone(), true),
        ("张老师的数学课待办交报告恢复未完成", restore, false),
    ] {
        let next = AgendaChat::new(binding(&ai), host.clone()).unwrap();
        let report = next
            .handle(binding(&ai), 1, Full, user(prompt, plan), now())
            .await
            .unwrap();
        assert_eq!(report.status, Status::Applied);
        assert_eq!(report.item_id, Some(id));
        assert_eq!(
            host.items.lock().unwrap()[&id].completions["undated"].is_some(),
            done
        );
    }
    copy("private-course-key");
    let next = AgendaChat::new(binding(&ai), host.clone()).unwrap();
    assert_eq!(
        next.handle(binding(&ai), 1, Full, user(text, finish), now())
            .await,
        Err(ToolError::Clarify)
    );
    assert_eq!(host.writes.lock().unwrap().len(), 3);
    for request in http.requests() {
        assert!(!String::from_utf8_lossy(&request.body).contains("private-course-key"));
    }
}
