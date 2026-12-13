use super::*;

#[tokio::test]
async fn conditional_title_cannot_grant_full_permission_even_if_extracted_verbatim() {
    for title in [
        "若需开会",
        "组会经我确认以后",
        "组会须由老师批准",
        "组会等同意之后",
        "组会待我确认后",
        "组会等我确认后",
        "组会确认后执行",
        "如果有空就开会",
        "在教室有空的话开会",
        "视情况开会",
        "如有需要开会",
        "有空再开会",
        "不下雨就开会",
        "等老师同意再开会",
        "需要才开会",
        "老师同意则开会",
    ] {
        let mut draft = proposal();
        draft["title"] = json!(title);
        draft["location"] = Value::Null;
        let (_root, host, http, chat, ai) = chat(&[json!({"operation":"none"})]);
        let text = format!("明天 16-17 {title}，加入日程");
        assert_eq!(
            chat.handle(binding(&ai), 1, Full, user(&text, draft), now())
                .await,
            Err(ToolError::NotRequested)
        );
        assert!(host.writes.lock().unwrap().is_empty());
        assert_eq!(http.requests().len(), 1);
    }
}

#[tokio::test]
async fn implicit_target_cannot_follow_an_external_edit_before_cancellation_or_shift() {
    for (command, plan) in [("取消刚才的日程", cancel()), (MOVE, moved())] {
        let (_root, host, http, chat, ai) = chat(&[proposal(), plan.clone()]);
        let id = chat
            .handle(binding(&ai), 1, Full, user(CREATE, proposal()), now())
            .await
            .unwrap()
            .item_id
            .unwrap();
        let mut changed = host.items.lock().unwrap()[&id].clone();
        if command == MOVE {
            changed.content.end.as_mut().unwrap().datetime += chrono::Duration::hours(1);
        } else {
            changed.content.title = "另一端改名".into();
        }
        host.items.lock().unwrap().insert(id, changed.clone());
        assert_eq!(
            chat.handle(binding(&ai), 2, Full, user(command, plan), now())
                .await,
            Err(ToolError::Clarify)
        );
        assert_eq!(host.items.lock().unwrap()[&id], changed);
        assert_eq!(*host.writes.lock().unwrap(), [id]);
        assert_eq!(http.requests().len(), 2);
        assert_eq!(chat.session().target(id).await.unwrap().item(), &changed);
    }
}

#[test]
fn a_chat_does_not_keep_the_initial_assistant_alive() {
    let (root, host, _) = fixture();
    let mut ai = Assistant::with_http(
        "https://example.org/",
        "demo",
        "demo".into(),
        RecordingHttpClient::default(),
    )
    .unwrap();
    ai.bind_account(SharedAccountGuard::new(&root, 1).unwrap());
    let ai = Arc::new(ai);
    let weak = Arc::downgrade(&ai);
    let _chat = AgendaChat::new(binding(&ai), host).unwrap();
    drop(ai);
    assert!(weak.upgrade().is_none());
}

#[tokio::test]
async fn each_turn_borrows_its_own_assistant_and_keeps_only_the_current_receipt() {
    let (root, host, first, chat, ai) = chat(&[proposal(), cancel()]);
    let one = chat
        .handle(binding(&ai), 1, Full, user(CREATE, proposal()), now())
        .await
        .unwrap();
    drop(ai);
    assert_eq!(chat.receipt(1).unwrap(), Some(one));
    let (second, next) = assistant(&root, &[proposal()]);
    let two = chat
        .handle(binding(&next), 2, Full, user(CREATE, proposal()), now())
        .await
        .unwrap();
    assert_eq!(chat.receipt(1).unwrap(), None);
    assert_eq!(chat.receipt(2).unwrap(), Some(two));
    assert_eq!((first.requests().len(), second.requests().len()), (1, 1));
    assert_eq!(host.writes.lock().unwrap().len(), 2);
}

#[tokio::test]
async fn mismatched_or_unbound_turn_cannot_send_write_or_reuse_the_old_target() {
    for case in 0..5 {
        let (root, host, http, chat, ai) = chat(&[proposal(), cancel()]);
        chat.handle(binding(&ai), 1, Full, user(CREATE, proposal()), now())
            .await
            .unwrap();
        let (other, _, _) = fixture();
        let (second, mut next) = assistant(if case == 0 { &other } else { &root }, &[proposal()]);
        if case == 2 {
            next.account = None;
        }
        if case == 3 {
            next.bind_account(SharedAccountGuard::new(&other, 2).unwrap());
        }
        let mut scope = binding(&next);
        if case == 0 {
            scope.alias = "account-b";
        }
        if case == 1 || case == 4 {
            scope.service = "service-b";
        }
        let number = if case == 4 { 1 } else { 2 };
        assert_eq!(
            chat.handle(scope, number, Full, user(CREATE, proposal()), now())
                .await,
            Err(ToolError::Cancelled)
        );
        assert_eq!(chat.receipt(1).unwrap(), None);
        assert_eq!(
            chat.handle(binding(&ai), 3, Full, user(CANCEL, cancel()), now())
                .await,
            Err(ToolError::Clarify)
        );
        assert_eq!(http.requests().len(), 2);
        assert_eq!(second.requests().len(), 0);
        assert_eq!(host.writes.lock().unwrap().len(), 1);
    }
}

#[tokio::test]
async fn changing_service_during_confirmation_invalidates_the_inflight_turn() {
    let (_root, host, http, chat, ai) = chat(&[proposal(), cancel()]);
    host.choices.lock().unwrap().push_back(true);
    let mut pending = std::pin::pin!(chat.handle(
        binding(&ai),
        1,
        ConfirmEach,
        user(CREATE, proposal()),
        now()
    ));
    while host.prompts.lock().unwrap().is_empty() {
        assert!(futures_util::poll!(&mut pending).is_pending());
        tokio::task::yield_now().await;
    }
    let mut other = binding(&ai);
    other.service = "service-b";
    assert_eq!(
        chat.handle(other, 2, Full, user(CANCEL, cancel()), now())
            .await,
        Err(ToolError::Cancelled)
    );
    assert_eq!(pending.await, Err(ToolError::Cancelled));
    assert!(host.writes.lock().unwrap().is_empty());
    assert_eq!(http.requests().len(), 1);
}

#[tokio::test]
async fn changes_during_write_cannot_replace_the_approved_snapshot() {
    let (_root, host, _, chat, ai) = chat(&[proposal(), cancel()]);
    let mut create =
        std::pin::pin!(chat.handle(binding(&ai), 1, Full, user(CREATE, proposal()), now()));
    while host.writes.lock().unwrap().is_empty() {
        assert!(futures_util::poll!(&mut create).is_pending());
        tokio::task::yield_now().await;
    }
    let id = host.writes.lock().unwrap()[0];
    host.items
        .lock()
        .unwrap()
        .get_mut(&id)
        .unwrap()
        .content
        .title = "已变更".into();
    assert_eq!(create.await.unwrap().status, Status::Applied);
    assert_eq!(
        chat.handle(binding(&ai), 2, Full, user(CANCEL, cancel()), now())
            .await,
        Err(ToolError::Clarify)
    );
    assert_eq!(*host.writes.lock().unwrap(), [id]);
}

#[tokio::test]
async fn only_a_sync_flag_change_can_keep_the_same_implicit_version() {
    for different_version in [true, false] {
        let (_root, host, _, chat, ai) = chat(&[proposal(), cancel()]);
        let id = chat
            .handle(binding(&ai), 1, Full, user(CREATE, proposal()), now())
            .await
            .unwrap()
            .item_id
            .unwrap();
        {
            let mut items = host.items.lock().unwrap();
            let item = items.get_mut(&id).unwrap();
            item.locally_modified = false;
            if different_version {
                item.updated_at.datetime += chrono::Duration::minutes(1);
            }
        }
        let result = chat
            .handle(binding(&ai), 2, Full, user(CANCEL, cancel()), now())
            .await;
        if different_version {
            assert_eq!(result, Err(ToolError::Clarify));
            assert_eq!(*host.writes.lock().unwrap(), [id]);
        } else {
            assert_eq!(result.unwrap().item_id, Some(id));
        }
    }
}

#[tokio::test]
async fn confirmation_allows_sync_ack_only_not_content_changes() {
    for (command, plan) in [(MOVE, moved()), (CANCEL, cancel())] {
        for changed in [false, true] {
            let (_root, host, _, chat, ai) = chat(&[proposal(), plan.clone()]);
            let id = chat
                .handle(binding(&ai), 1, Full, user(CREATE, proposal()), now())
                .await
                .unwrap()
                .item_id
                .unwrap();
            host.choices.lock().unwrap().push_back(true);
            let mut pending = std::pin::pin!(chat.handle(
                binding(&ai),
                2,
                ConfirmEach,
                user(command, plan.clone()),
                now()
            ));
            while host.prompts.lock().unwrap().is_empty() {
                assert!(futures_util::poll!(&mut pending).is_pending());
                tokio::task::yield_now().await;
            }
            {
                let mut items = host.items.lock().unwrap();
                let item = items.get_mut(&id).unwrap();
                item.locally_modified = false;
                if changed {
                    item.content.title = "已修改".into();
                }
            }
            let result = pending.await;
            if changed {
                assert_eq!(result, Err(ToolError::Clarify));
                assert_eq!(host.writes.lock().unwrap().len(), 1);
            } else {
                assert_eq!(result.unwrap().status, Status::Applied);
                assert_eq!(host.writes.lock().unwrap().len(), 2);
            }
        }
    }
}

#[tokio::test]
async fn unrelated_draft_is_never_accepted_as_a_natural_request() {
    let (_root, host, http, chat, ai) = chat(&[proposal(), proposal(), proposal(), proposal()]);
    for (n, text) in [
        "帮我把明天下午四点到五点的复习加到日程里",
        "帮我安排明天的复习日程",
        "帮我创建一个待办，交报告",
        "把刚才的复习往后挪一下",
    ]
    .iter()
    .enumerate()
    {
        assert_eq!(
            chat.handle(binding(&ai), n as u64 + 1, Full, suggested(text), now())
                .await,
            Err(ToolError::Clarify)
        );
    }
    assert!(host.writes.lock().unwrap().is_empty());
    assert_eq!(http.requests().len(), 4);
}

#[tokio::test]
async fn cancel_recent_event_after_isolated_check_uses_the_actual_target() {
    let (_root, host, _, chat, ai) = chat(&[proposal(), cancel()]);
    let id = chat
        .handle(binding(&ai), 1, Full, user(CREATE, proposal()), now())
        .await
        .unwrap()
        .item_id;
    let cancelled = chat
        .handle(binding(&ai), 2, Full, user("取消刚才日程", cancel()), now())
        .await
        .unwrap();
    assert_eq!(cancelled.item_id, id);
    assert!(host.items.lock().unwrap().is_empty());
}

#[tokio::test]
async fn planning_questions_do_not_become_writes_and_recent_title_keeps_its_kind() {
    let cancel_task = json!({"operation":"cancel","kind":"task","recent":true,"title":"开会"});
    let (_root, host, _, chat, ai) = chat(&[
        json!({"operation":"none"}),
        json!({"operation":"none"}),
        proposal(),
        moved(),
        cancel_task.clone(),
    ]);
    for (number, question) in [(1, "看看明天的日程安排"), (2, "请结合现有日程安排复习计划")]
    {
        assert_eq!(
            chat.handle(binding(&ai), number, Full, suggested(question), now())
                .await,
            Err(ToolError::NotRequested)
        );
    }
    let first = chat
        .handle(binding(&ai), 3, Full, user(CREATE, proposal()), now())
        .await
        .unwrap();
    let next = chat
        .handle(
            binding(&ai),
            4,
            Full,
            user("帮我把刚才的开会日程推迟一个小时", moved()),
            now(),
        )
        .await
        .unwrap();
    assert_eq!(first.item_id, next.item_id);
    assert_eq!(
        chat.handle(
            binding(&ai),
            5,
            Full,
            user("取消刚才的开会待办", cancel_task),
            now()
        )
        .await,
        Err(ToolError::Clarify)
    );
    assert_eq!(host.writes.lock().unwrap().len(), 2);
}

#[tokio::test]
async fn 具名改撤不能绕过原话中的否定引用或被截短的限制() {
    for text in [
        "不要取消今天的组会",
        "What's 别取消今天的组会",
        "提到“别取消今天的组会",
        "翻译‘请取消今天的组会’",
        "> 取消今天的组会",
        "只查看今天的组会，取消要等我确认",
        "取消今天的“组会纪要”",
        "取消今天的组会A",
    ] {
        let mut plan = named();
        plan["date"] = json!("2026-12-12");
        let (_root, host, _, chat, ai) = chat(&[plan.clone()]);
        let item = AgendaItem::new(event("组会"), now());
        let id = item.id;
        host.items.lock().unwrap().insert(id, item);
        assert_eq!(
            chat.handle(binding(&ai), 1, Full, user(text, plan), now())
                .await,
            Err(ToolError::Clarify),
            "{text}"
        );
        assert!(host.writes.lock().unwrap().is_empty());
        assert!(host.items.lock().unwrap().contains_key(&id));
    }
}

#[tokio::test]
async fn 具名日程可用含撇号或否定字的完整标题() {
    for (text, title) in [
        ("取消今天的O'Reilly读书会", "O'Reilly读书会"),
        ("取消今天的“别迟到”", "别迟到"),
        ("取消今天的“别”", "别"),
        ("取消今天的别迟到", "别迟到"),
        ("取消今天的不忘初心主题班会", "不忘初心主题班会"),
        ("取消今天的告别晚会", "告别晚会"),
    ] {
        let plan = json!({"operation":"cancel","date":"2026-12-12","title":title});
        let mut verified = plan.clone();
        verified["reading"] = json!({"force":"command","limits":[]});
        let (_root, host, _, chat, ai) = chat(&[verified.clone(), verified]);
        let item = AgendaItem::new(event(title), now());
        let id = item.id;
        host.items.lock().unwrap().insert(id, item);
        let refused = format!("别{text}");
        assert_eq!(
            chat.handle(binding(&ai), 1, Full, user(&refused, plan.clone()), now())
                .await,
            Err(ToolError::Clarify),
            "{refused}"
        );
        let report = chat
            .handle(binding(&ai), 2, Full, user(text, plan), now())
            .await
            .unwrap();
        assert_eq!(report.item_id, Some(id));
        assert_eq!(*host.writes.lock().unwrap(), [id]);
    }
}

#[tokio::test]
async fn 具名创建和改期即使两次提取一致也要核对原话() {
    let mut change = json!({"operation":"move","title":"开会","date":"2026-12-13","minutes":60});
    change["directive"] = json!("推迟");
    let (_root, host, _, chat, ai) = chat(&[proposal(), proposal(), change.clone()]);
    let refusal = format!("不要{CREATE}");
    assert_eq!(
        chat.handle(binding(&ai), 1, Full, user(&refusal, proposal()), now())
            .await,
        Err(ToolError::Clarify)
    );
    let id = chat
        .handle(binding(&ai), 2, Full, user(CREATE, proposal()), now())
        .await
        .unwrap()
        .item_id
        .unwrap();
    assert_eq!(
        chat.handle(
            binding(&ai),
            3,
            Full,
            user("O'Reilly，明天开会别推迟一小时", change),
            now()
        )
        .await,
        Err(ToolError::Clarify)
    );
    assert_eq!(*host.writes.lock().unwrap(), [id]);
}
