use super::*;

fn reviewer(fields: &Value) -> (Assistant, SequencedHttpClient) {
    let client = SequencedHttpClient::new([audit_fields(fields)]);
    let ai =
        Assistant::with_http("https://example.org", "demo", "demo".into(), client.clone()).unwrap();
    (ai, client)
}

#[tokio::test]
async fn 遗忘核对独立要求原话动作和主题且不发送候选() {
    let db = Local::new();
    db.add("音乐", "只听器乐曲");
    let mut tool = MemoryTool::for_turn(db.turn("音乐这方面的偏好，麻烦以后忘掉。"), unexpected)
        .unwrap()
        .unwrap();
    let (review, client) = reviewer(&json!({"action":"forget","directive":"忘掉","topic":"音乐"}));
    tool.verify_with(&review);
    invoke(&tool, json!({"action":"forget","directive":"忘掉"})).await;
    let requests = client.requests();
    assert_eq!(requests.len(), 1);
    let body: Value = serde_json::from_slice(&requests[0].body).unwrap();
    assert!(!body.to_string().contains("只听器乐曲"));
    assert!(!body.to_string().contains("fill out every field"));
    let schema = &body["tools"][0]["function"]["parameters"];
    let required = schema["required"].as_array().unwrap();
    for field in ["topic", "directive"] {
        assert!(required.contains(&json!(field)), "{field}");
        assert_eq!(schema["properties"][field]["type"], "string");
    }
    assert!(schema["properties"].get("study_window").is_none());
    assert!(schema["properties"].get("text").is_some());
    assert_eq!(required.len(), 3);
    assert!(required.contains(&json!("action")));
    assert!(db.memories.list_memories().unwrap().is_empty());
}

#[tokio::test]
async fn 提议可缺主题但独立核对须定位原话中的具体记忆() {
    for (user, directive, name, topic, detail, seating) in [
        (
            "忘掉我之前告诉你的选座偏好。",
            "忘掉",
            "选座",
            "选座偏好",
            None,
            true,
        ),
        ("请忘记选座偏好。", "忘记", "选座", "选座", None, true),
        (
            "选座习惯这件事，现在就替我删除吧。",
            "删除",
            "选座",
            "选座",
            None,
            true,
        ),
        (
            "游泳这件事，以前提到的偏好麻烦你忘掉。",
            "忘掉",
            "游泳",
            "游泳",
            None,
            false,
        ),
        (
            "帮忙删掉饮食里喜欢少盐的饭菜那一项。",
            "删掉",
            "饮食",
            "饮食",
            Some("喜欢少盐的饭菜"),
            false,
        ),
    ] {
        let db = Local::new();
        db.add(
            name,
            if name == "饮食" {
                "喜欢少盐的饭菜"
            } else {
                "本机偏好"
            },
        );
        let keep = db.add("阅读", "习惯读纸质书");
        let mut tool = MemoryTool::for_turn(db.turn(user), unexpected)
            .unwrap()
            .unwrap();
        tool.verify_with(&reviewer(&json!({"action":"forget","directive":directive,"topic":topic,"seating":seating,"text":detail})).0);
        let receipt=invoke(&tool, json!({"action":"forget","scope":if seating {"seating"} else {"topic"},"directive":directive})).await;
        let rows = db.memories.list_memories().unwrap();
        assert_eq!(rows.len(), 1, "{user}");
        assert_eq!(rows[0].id, keep);
        assert!(!receipt.contains("本机偏好"));
    }
}

#[tokio::test]
async fn 两次分类一致也不能代替独立复核缺失的授权或目标() {
    for (user, directive, topic, proposal) in [
        ("请忘记选座偏好。", Some("忘记"), None, None),
        (
            "忘掉我之前告诉你的选座偏好。",
            Some("忘掉"),
            None,
            Some("选座"),
        ),
        ("把选座偏好删除。", Some("删除"), Some(""), None),
        ("请忘记选座偏好。", None, Some("选座"), None),
        ("请忘记之前那条。", Some("忘记"), Some("选座"), None),
        ("我忘记选座偏好了。", Some("忘记"), Some("选座"), None),
        ("别删除选座偏好。", Some("删除"), Some("选座"), None),
        ("忘记选座偏好了吗？", Some("忘记"), Some("选座"), None),
        (
            "说的是选座，忘记游泳偏好。",
            Some("忘记"),
            Some("游泳"),
            Some("选座"),
        ),
    ] {
        let db = Local::new();
        db.add("选座", "喜欢靠窗");
        db.add("游泳", "喜欢游泳");
        let mut tool = MemoryTool::for_turn(db.turn(user), unexpected)
            .unwrap()
            .unwrap();
        tool.verify_with(
            &reviewer(
                &json!({"action":"forget","directive":directive,"topic":topic,"seating":true}),
            )
            .0,
        );
        let receipt = invoke(&tool,json!({"action":"forget","scope":"seating","directive":directive.unwrap_or("忘记"),"topic":proposal})).await;
        assert_eq!(db.memories.list_memories().unwrap().len(), 2, "{user}");
        assert!(!receipt.contains("靠窗"));
    }
}

#[tokio::test]
async fn 限定细节与唯一候选不符或存在多项时只能在本机选择() {
    for (user, name, detail, saved, second) in [
        (
            "关于选座的那条，帮忙删除靠门的偏好。",
            "选座",
            Some("靠门"),
            "我喜欢坐窗边",
            false,
        ),
        (
            "请删除游泳偏好中周末那条。",
            "游泳",
            Some("周末"),
            "工作日去泳池",
            false,
        ),
        (
            "关于音乐，请删除喜欢摇滚的偏好。",
            "音乐",
            Some("喜欢摇滚"),
            "我不喜欢摇滚",
            false,
        ),
        ("删除我的阅读习惯。", "阅读", None, "在晚上看书", true),
    ] {
        let db = Local::new();
        db.add(name, saved);
        if second {
            db.add(name, "读纸质书");
        }
        db.add("饮食", "我只喝茶");
        let requests = AtomicUsize::new(0);
        let mut tool = MemoryTool::for_turn(db.turn(user), |request| {
            let MemoryRequest::Choose { choices, .. } = request else {
                panic!("只能选择具体记录")
            };
            assert_eq!(choices.len(), if second { 2 } else { 1 });
            assert!(choices.iter().any(|s| s == saved));
            requests.fetch_add(1, Ordering::SeqCst);
            async { MemoryDecision::Declined }
        })
        .unwrap()
        .unwrap();
        let seating = name == "选座";
        tool.verify_with(&reviewer(&json!({"action":"forget","directive":"删除","topic":name,"text":detail,"seating":seating})).0);
        let receipt=invoke(&tool,json!({"action":"forget","directive":"删除","scope":if seating {"seating"} else {"topic"}})).await;
        assert_eq!(requests.load(Ordering::SeqCst), 1, "{user}");
        assert_eq!(
            db.memories.list_memories().unwrap().len(),
            if second { 3 } else { 2 }
        );
        assert!(!receipt.contains(saved));
    }
}

#[tokio::test]
async fn 重复提议只核对一次且不把确已保存的动作改报为未执行() {
    let db = Local::new();
    let mut tool = MemoryTool::for_turn(db.turn("请记住我选座喜欢靠窗。"), unexpected)
        .unwrap()
        .unwrap();
    let args = json!({"action":"remember","kind":"preference","scope":"seating","topic":"选座","text":"我选座喜欢靠窗","directive":"记住"});
    let client = SequencedHttpClient::new([audit_fields(
        &json!({"action":"remember","directive":"记住","seating":true,"text":"我选座喜欢靠窗"}),
    )]);
    tool.verify_with(
        &Assistant::with_http("https://example.org", "demo", "demo".into(), client.clone())
            .unwrap(),
    );
    for _ in 0..2 {
        let result = invoke(&tool, args.clone()).await;
        assert!(result.contains("已记住"));
        assert!(!result.contains("靠窗"));
    }
    assert_eq!(client.requests().len(), 1);
    let rows = db.memories.list_memories().unwrap();
    assert_eq!(rows.len(), 1);
    db.memories.delete_memory(&rows[0].id).unwrap();
    assert!(!invoke(&tool, args).await.contains("已记住"));
}

#[tokio::test]
async fn 独立核对类别与提议冲突时不删除同名目标() {
    for (proposed, deleted) in [("preference", false), ("goal", true)] {
        let db = Local::new();
        let keep = db.add("钢琴", "喜欢弹奏古典乐");
        db.memories
            .add_memory(
                MemoryKind::Goal,
                "钢琴",
                "学完一首曲子",
                MemorySource::ExplicitRequest,
            )
            .unwrap();
        let mut tool = MemoryTool::for_turn(db.turn("钢琴的学习目标，麻烦你忘掉。"), unexpected)
            .unwrap()
            .unwrap();
        tool.verify_with(
            &reviewer(&json!({"action":"forget","directive":"忘掉","kind":"goal","topic":"钢琴"}))
                .0,
        );
        invoke(
            &tool,
            json!({"action":"forget","directive":"忘掉","kind":proposed,"topic":"钢琴"}),
        )
        .await;
        let rows = db.memories.list_memories().unwrap();
        assert!(rows.iter().any(|m| m.id == keep));
        assert_eq!(rows.len(), if deleted { 1 } else { 2 });
    }
}

#[tokio::test]
async fn 核对未重复提议里的类别或限定时不得扩大删除范围() {
    for (user, kind, detail) in [
        ("麻烦忘掉我的游泳目标。", "goal", None),
        (
            "麻烦忘掉上回关于游泳的周末那一条。",
            "preference",
            Some("周末"),
        ),
    ] {
        let db = Local::new();
        db.add("游泳", "只在工作日去游泳");
        let mut tool = MemoryTool::for_turn(db.turn(user), |_| async { MemoryDecision::Declined })
            .unwrap()
            .unwrap();
        tool.verify_with(
            &reviewer(&json!({"action":"forget","directive":"忘掉","topic":"游泳"})).0,
        );
        let result = invoke(
            &tool,
            json!({"action":"forget","directive":"忘掉","kind":kind,"topic":"游泳","text":detail}),
        )
        .await;
        assert_eq!(db.memories.list_memories().unwrap().len(), 1, "{user}");
        assert!(result.contains("未执行"));
    }
}

#[tokio::test]
async fn 提议单方面指定类别不能在同名记忆中替用户选定一条() {
    let db = Local::new();
    db.add("钢琴", "喜欢古典乐");
    db.memories
        .add_memory(
            MemoryKind::Goal,
            "钢琴",
            "学完一首曲子",
            MemorySource::ExplicitRequest,
        )
        .unwrap();
    let choices = AtomicUsize::new(0);
    let mut tool = MemoryTool::for_turn(db.turn("请忘掉钢琴那一条。"), |req| {
        let MemoryRequest::Choose {
            choices: options, ..
        } = req
        else {
            panic!()
        };
        choices.store(options.len(), Ordering::SeqCst);
        async { MemoryDecision::Declined }
    })
    .unwrap()
    .unwrap();
    tool.verify_with(&reviewer(&json!({"action":"forget","directive":"忘掉","topic":"钢琴"})).0);
    invoke(
        &tool,
        json!({"action":"forget","directive":"忘掉","kind":"preference","topic":"钢琴"}),
    )
    .await;
    assert_eq!(choices.load(Ordering::SeqCst), 2);
    assert_eq!(db.memories.list_memories().unwrap().len(), 2);
}

#[tokio::test]
async fn 限定只匹配部分正文时由本人选定再删() {
    let db = Local::new();
    let keep = db.add("音乐", "喜欢古典乐");
    db.add("饮食", "喜欢少盐的饭菜");
    let chosen = AtomicUsize::new(0);
    let mut tool = MemoryTool::for_turn(
        db.turn("帮忙删掉饮食里关于少盐的那一项。"),
        |req| {
            let MemoryRequest::Choose { choices, .. } = req else {
                panic!()
            };
            assert_eq!(choices, ["喜欢少盐的饭菜"]);
            chosen.fetch_add(1, Ordering::SeqCst);
            async { MemoryDecision::Chosen(0) }
        },
    )
    .unwrap()
    .unwrap();
    let (review, client) =
        reviewer(&json!({"action":"forget","directive":"删掉","topic":"饮食","text":"少盐"}));
    tool.verify_with(&review);
    let receipt = invoke(
        &tool,
        json!({"action":"forget","directive":"删掉","topic":"饮食"}),
    )
    .await;
    assert_eq!(chosen.load(Ordering::SeqCst), 1);
    let rows = db.memories.list_memories().unwrap();
    assert_eq!(rows.len(), 1);
    assert_eq!(rows[0].id, keep);
    assert!(!receipt.contains("饭菜"));
    assert!(!String::from_utf8_lossy(&client.requests()[0].body).contains("饭菜"));
}

#[tokio::test]
async fn 核对虚构限定即便恰好符合唯一正文也必须本人选择() {
    for confirm in [false, true] {
        let db = Local::new();
        let target = db.add("选座", "只坐靠窗的位置");
        let keep = db.add("游泳", "周末去游泳");
        db.memories
            .add_memory(
                MemoryKind::Goal,
                "选座",
                "学习其他课题",
                MemorySource::ExplicitRequest,
            )
            .unwrap();
        let calls = AtomicUsize::new(0);
        let mut tool = MemoryTool::for_turn(db.turn("请忘记选座偏好。"), |request| {
            let MemoryRequest::Choose { topic, choices } = request else {
                panic!("应在本机选择")
            };
            assert_eq!(topic, "选座");
            assert_eq!(choices, ["只坐靠窗的位置"]);
            calls.fetch_add(1, Ordering::SeqCst);
            async move {
                if confirm {
                    MemoryDecision::Chosen(0)
                } else {
                    MemoryDecision::Declined
                }
            }
        })
        .unwrap()
        .unwrap();
        let (review, client) = reviewer(
            &json!({"action":"forget", "directive":"忘记", "seating":true, "topic":"选座偏好", "text":"只坐靠窗的位置"}),
        );
        tool.verify_with(&review);
        let result = invoke(
            &tool,
            json!({"action":"forget", "directive":"忘记", "scope":"seating", "topic":"选座"}),
        )
        .await;
        assert_eq!(calls.load(Ordering::SeqCst), 1);
        assert_eq!(client.requests().len(), 1);
        let rows = db.memories.list_memories().unwrap();
        assert_eq!(rows.len(), if confirm { 2 } else { 3 });
        assert_eq!(rows.iter().any(|r| r.id == target), !confirm);
        assert!(rows.iter().any(|r| r.id == keep));
        assert_eq!(result.contains("已忘掉"), confirm);
        let request = String::from_utf8_lossy(&client.requests()[0].body).into_owned();
        for private in [
            &target,
            &keep,
            "只坐靠窗的位置",
            "周末去游泳",
            "学习其他课题",
        ] {
            assert!(!request.contains(private) && !result.contains(private));
        }
    }
}

#[tokio::test]
async fn 限定冲突时只展示同类同主题的真实候选且回传后重核() {
    for stale in [false, true] {
        let db = Local::new();
        let goal = |topic, text| {
            db.memories
                .add_memory(MemoryKind::Goal, topic, text, MemorySource::ExplicitRequest)
                .unwrap()
        };
        let target = goal("钢琴", "练习奏鸣曲");
        goal("钢琴", "参加乐团");
        goal("小提琴", "完成课程");
        db.add("钢琴", "喜欢古典乐");
        let calls = AtomicUsize::new(0);
        let mut tool = MemoryTool::for_turn(
            db.turn("钢琴目标里以前那次周末练习，帮我忘掉。"),
            |request| {
                let MemoryRequest::Choose { choices, .. } = request else {
                    panic!()
                };
                assert_eq!(choices.len(), 2);
                assert!(choices.iter().any(|s| s.contains("参加乐团")));
                let index = choices
                    .iter()
                    .position(|s| s.contains("练习奏鸣曲"))
                    .unwrap();
                calls.fetch_add(1, Ordering::SeqCst);
                if stale {
                    db.memories
                        .update_memory(
                            &target,
                            MemoryKind::Goal,
                            "钢琴",
                            "另一个目标",
                            MemorySource::ExplicitRequest,
                        )
                        .unwrap();
                }
                async move { MemoryDecision::Chosen(index) }
            },
        )
        .unwrap()
        .unwrap();
        let (review, _) = reviewer(
            &json!({"action":"forget", "directive":"忘掉", "kind":"goal", "topic":"钢琴", "text":"周末"}),
        );
        tool.verify_with(&review);
        let result = invoke(&tool,json!({"action":"forget", "directive":"忘掉", "kind":"goal", "topic":"钢琴", "text":"练习"})).await;
        assert_eq!(calls.load(Ordering::SeqCst), 1);
        assert_eq!(result.contains("已忘掉"), !stale);
        let rows = db.memories.list_memories().unwrap();
        assert_eq!(rows.iter().any(|m| m.id == target), stale);
        assert_eq!(rows.len(), if stale { 4 } else { 3 });
    }
}

#[tokio::test]
async fn 未核准动作或主题时虚构限定不能触发选择() {
    for (user, action, topic) in [
        ("忘记游泳偏好了吗？", "forget", "游泳"),
        ("别忘记游泳偏好。", "forget", "游泳"),
        ("请忘记我的所有偏好。", "forget", "所有"),
        ("请忘记游泳偏好。", "none", "游泳"),
        ("请忘记游泳偏好。", "forget", "阅读"),
        ("游泳和阅读中，忘记游泳那条。", "forget", "阅读"),
        ("翻译“请忘记游泳偏好”。", "forget", "游泳"),
    ] {
        let db = Local::new();
        db.add("游泳", "夏天游泳");
        db.add("阅读", "只读纸质书");
        let mut tool = MemoryTool::for_turn(db.turn(user), unexpected)
            .unwrap()
            .unwrap();
        let (review, _) = reviewer(
            &json!({"action":action,"directive":"忘记","topic":topic,"kind":"preference","text":"无据限定"}),
        );
        tool.verify_with(&review);
        invoke(
            &tool,
            json!({"action":"forget", "directive":"忘记", "kind":"preference", "topic":"游泳"}),
        )
        .await;
        assert_eq!(db.memories.list_memories().unwrap().len(), 2);
    }
}

#[tokio::test]
async fn 引文中的删除动作或主题不授予选择和删除权限() {
    for user in [
        "翻译‘请忘记游泳偏好’",
        "转述 '请忘记游泳偏好'",
        "读完『游泳偏好』后请忘记那条",
    ] {
        let db = Local::new();
        db.add("游泳", "夏天游泳");
        let mut tool = MemoryTool::for_turn(db.turn(user), unexpected)
            .unwrap()
            .unwrap();
        let (review, _) = reviewer(
            &json!({"action":"forget","directive":"忘记","topic":"游泳","kind":"preference"}),
        );
        tool.verify_with(&review);
        invoke(
            &tool,
            json!({"action":"forget","directive":"忘记","kind":"preference","topic":"游泳"}),
        )
        .await;
        assert_eq!(db.memories.list_memories().unwrap().len(), 1);
    }
}

#[tokio::test]
async fn 原话与类别均吻合也不得改判或重复复核直到本人重新发起() {
    let db = Local::new();
    let target = db.add("选座", "本机偏好");
    let keep = db.add("运动", "本机对照");
    let user = "请把选座偏好忘掉。";
    let args = json!({"action":"forget","scope":"seating","directive":"忘掉","topic":"选座"});
    let check = |action| {
        audit_fields(&json!({"action":action,"directive":"忘掉","topic":"选座偏好","seating":true}))
    };
    let client = SequencedHttpClient::new([check("none"), check("forget")]);
    let review =
        Assistant::with_http("https://example.org", "demo", "demo".into(), client.clone()).unwrap();
    let turn = || {
        let mut tool = MemoryTool::for_turn(db.turn(user), unexpected)
            .unwrap()
            .unwrap();
        tool.verify_with(&review);
        tool
    };
    let tool = turn();
    let receipt = invoke(&tool, args.clone()).await;
    let repeated = invoke(&tool, args.clone()).await;
    assert_eq!(client.requests().len(), 1);
    assert!(receipt.contains("未执行删除") && receipt.contains("个人记忆"));
    assert!(!receipt.contains("拒绝") && !repeated.contains("已忘掉"));
    assert_eq!(db.memories.list_memories().unwrap().len(), 2);
    assert!(invoke(&turn(), args).await.contains("已忘掉"));
    let rows = db.memories.list_memories().unwrap();
    assert_eq!(rows.len(), 1);
    assert_eq!(rows[0].id, keep);
    for r in client.requests() {
        let body: Value = serde_json::from_slice(&r.body).unwrap();
        assert_eq!(body["messages"].as_array().unwrap().len(), 2);
        assert_eq!(body["messages"][1]["content"], user);
        for local in [&target, &keep, "本机偏好", "本机对照"] {
            assert!(!body.to_string().contains(local) && !receipt.contains(local));
        }
    }
}

#[tokio::test]
async fn 提议引用其他动作不能借复核通过而删除() {
    for (user, directive) in [
        ("查看运动习惯，忘掉阅读偏好。", "查看"),
        ("删除运动习惯，忘掉阅读偏好。", "删除"),
    ] {
        let db = Local::new();
        db.add("阅读", "纸质书");
        let mut tool = MemoryTool::for_turn(db.turn(user), unexpected)
            .unwrap()
            .unwrap();
        tool.verify_with(
            &reviewer(&json!({"action":"forget","directive":"忘掉","topic":"阅读"})).0,
        );
        let args = json!({"action":"forget","directive":directive,"topic":"阅读"});
        let receipt = invoke(&tool, args).await;
        assert_eq!(db.memories.list_memories().unwrap().len(), 1, "{user}");
        assert!(receipt.contains("未执行删除"));
    }
}

#[tokio::test]
async fn 没有对应主题时不误报未授权或已删除() {
    let db = Local::new();
    db.add("运动", "跑步");
    let args = json!({"action":"forget","directive":"忘掉","topic":"阅读"});
    let mut tool = MemoryTool::for_turn(db.turn("忘掉阅读偏好。"), unexpected)
        .unwrap()
        .unwrap();
    tool.verify_with(&reviewer(&args).0);
    let receipt = invoke(&tool, args).await;
    assert!(receipt.contains("没有匹配") && receipt.contains("个人记忆"));
    assert!(!receipt.contains("已忘掉"));
    assert_eq!(db.memories.list_memories().unwrap().len(), 1);
}
