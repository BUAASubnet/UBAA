use super::*;
use std::sync::Arc;

#[tokio::test]
async fn 引用和否定不能从原话截出删除授权() {
    for user in [
        "请翻译 'What's 删除阅读偏好'",
        "请翻译‘O’Reilly 删除阅读偏好’",
        "莫删除阅读偏好",
        "请别删除阅读中“我不喜欢小说”那条",
        "不要删除阅读偏好",
        "请翻译“删除阅读偏好",
        "> 删除阅读偏好",
    ] {
        let db = Local::new();
        db.add("阅读", "我不喜欢小说");
        let args = json!({"action":"forget","directive":"删除","topic":"阅读"});
        let mut tool = MemoryTool::for_turn(db.turn(user), unexpected)
            .unwrap()
            .unwrap();
        tool.verify_with(&verifier(&args));
        let receipt = invoke(&tool, args).await;
        assert!(receipt.contains("未执行删除"), "{user}");
        assert_eq!(db.memories.list_memories().unwrap().len(), 1, "{user}");
    }
}

#[tokio::test]
async fn 本机正文中的否定和引号只允许经本人选择后删除() {
    for (user, text) in [
        ("请删除阅读里我不喜欢小说那条", "我不喜欢小说"),
        ("请删除阅读里别推荐小说那条", "别推荐小说"),
        ("请删除阅读中“我不喜欢小说”那条", "我不喜欢小说"),
        ("“我不喜欢阅读小说”这条记忆请删除", "我不喜欢阅读小说"),
        ("请删除阅读里我喜欢《海边》那条", "我喜欢《海边》"),
        ("请删除“我不喜欢睡前阅读”这条记忆", "我不喜欢睡前阅读"),
    ] {
        for confirm in [false, true] {
            let db = Local::new();
            let target = db.add("阅读", text);
            let id = db.history.create("service", "本地验证").unwrap();
            let args = json!({"action":"forget","directive":"删除","topic":"阅读","text":text});
            let client = SequencedHttpClient::new([
                MockHttpResponse::success_typed(tool_sse(&args), "text/event-stream"),
                audit_fields(&args),
                MockHttpResponse::success_typed(answer_sse(), "text/event-stream"),
            ]);
            let mut ai = Assistant::with_http(
                "https://example.invalid",
                "demo",
                "demo".into(),
                client.clone(),
            )
            .unwrap();
            ai.bind_account(db.account.clone());
            let calls = Arc::new(AtomicUsize::new(0));
            let seen = calls.clone();
            ai.with_memory(db.turn(user), move |request| {
                let MemoryRequest::Choose { choices, .. } = request else {
                    panic!("只能确认删除")
                };
                assert_eq!(choices, [text]);
                seen.fetch_add(1, Ordering::SeqCst);
                async move {
                    if confirm {
                        MemoryDecision::Chosen(0)
                    } else {
                        MemoryDecision::Declined
                    }
                }
            })
            .stream_with_history(&db.history, "service", &id, user, |_| true)
            .await
            .unwrap();
            assert_eq!(calls.load(Ordering::SeqCst), 1, "{user}");
            assert_eq!(db.memories.list_memories().unwrap().is_empty(), confirm);
            for request in client.requests() {
                assert!(!String::from_utf8_lossy(&request.body).contains(&target));
            }
        }
    }
}

#[tokio::test]
async fn 两次分类一致也不能代替原话中的类别() {
    for (topic, kind) in [("钢琴", "preference"), ("目标管理", "goal")] {
        let db = Local::new();
        let keep = db.add(topic, "每周练习");
        db.memories
            .add_memory(
                MemoryKind::Goal,
                topic,
                "每周练习",
                MemorySource::ExplicitRequest,
            )
            .unwrap();
        let calls = AtomicUsize::new(0);
        let mut tool =
            MemoryTool::for_turn(db.turn(&format!("请忘掉{topic}那条")), |request| {
                let MemoryRequest::Choose { choices, .. } = request else {
                    panic!()
                };
                assert_eq!(choices.len(), 2);
                assert!(choices.iter().any(|c| c.contains("偏好")));
                let index = choices.iter().position(|c| c.contains("目标")).unwrap();
                calls.fetch_add(1, Ordering::SeqCst);
                async move { MemoryDecision::Chosen(index) }
            })
            .unwrap()
            .unwrap();
        let args = json!({"action":"forget","directive":"忘掉","topic":topic,"kind":kind});
        let client = SequencedHttpClient::new([audit_fields(&args)]);
        tool.verify_with(
            &Assistant::with_http(
                "https://example.invalid",
                "demo",
                "demo".into(),
                client.clone(),
            )
            .unwrap(),
        );
        let result = invoke(&tool, args).await;
        assert_eq!(calls.load(Ordering::SeqCst), 1);
        assert!(!result.contains("每周练习"));
        assert!(!String::from_utf8_lossy(&client.requests()[0].body).contains("每周练习"));
        let rows = db.memories.list_memories().unwrap();
        assert_eq!(rows.len(), 1);
        assert_eq!(rows[0].id, keep);
    }
}

#[tokio::test]
async fn 提议与核对都截短原始限制时不得自动删除() {
    for (user, detail) in [
        ("删除阅读里周末晚上看书那条", Some("晚上看书")),
        ("只删除阅读中晚上看书的纸质书那条", Some("晚上看书")),
        ("只删除阅读里周末那条", None),
        ("删除阅读偏好中周末那条", None),
    ] {
        let db = Local::new();
        db.add("阅读", "晚上看书");
        let args = json!({"action":"forget","directive":"删除","topic":"阅读","text":detail});
        let mut tool = MemoryTool::for_turn(db.turn(user), |_| async { MemoryDecision::Declined })
            .unwrap()
            .unwrap();
        tool.verify_with(&verifier(&args));
        let result = invoke(&tool, args).await;
        assert!(result.contains("未执行删除"), "{user}");
        assert_eq!(db.memories.list_memories().unwrap().len(), 1);
    }
}
