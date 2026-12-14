use super::*;

#[tokio::test]
async fn renewed_ref_inherits_once_only_detail_permission() {
    let record = RefRecord::new(
        RefKind::Object("样本".into()),
        "可长期保存的对象".into(),
        OpaqueLocal::Object(json!({})),
    );
    let (session, http) = session([
        response(&[call("host")]),
        response(&[]),
        response(&[json!({"action":"detail","target_ref":record.ref_id})]),
        response(&[]),
    ]);
    let registry = Example::default().registry();
    automatic(&session, move |need| {
        if matches!(need, AgentNeed::Permission(_)) {
            return AgentReply::Permission(PermissionDecision::AllowAlways);
        }
        let mut result = ToolProjection::new(ToolOutput::ok(json!({"ref":record.ref_id}))).unwrap();
        result.local_refs.push(record.clone());
        AgentReply::Read(Ok(result))
    })
    .run("读取", &registry)
    .await
    .unwrap();
    automatic(&session, |need| {
        assert!(matches!(
            need,
            AgentNeed::Permission(DataCategory::Detail(_))
        ));
        AgentReply::Permission(PermissionDecision::AllowOnce)
    })
    .run("查看详情", &registry)
    .await
    .unwrap();
    assert!(request(&http, 3).to_string().contains("外部资料"));
    assert_eq!(session.snapshot().len(), 1);
}

#[tokio::test]
async fn concurrent_reads_isolate_denials_and_errors() {
    let (session, http) = session([
        response(&[
            call("parallel"),
            call("private"),
            call("fail"),
            call("draft"),
        ]),
        response(&[]),
    ]);
    let example = Example::default();
    let turn = automatic(&session, |_| {
        AgentReply::Permission(PermissionDecision::Deny)
    });
    turn.run("读取", &example.registry()).await.unwrap();
    let wire = request(&http, 1);
    let outputs: Vec<Value> = wire["messages"]
        .as_array()
        .unwrap()
        .iter()
        .filter(|message| message["role"] == "tool")
        .map(|message| serde_json::from_str(message["content"].as_str().unwrap()).unwrap())
        .collect();
    assert_eq!(
        outputs
            .iter()
            .map(|item| &item["status"])
            .collect::<Vec<_>>(),
        ["ok", "denied", "error", "ok"]
    );
    assert_ne!(outputs[0]["data"]["ref"], outputs[3]["data"]["ref"]);
    let clues = session.snapshot();
    assert_eq!(clues.len(), 2);
    assert_eq!(clues[0].canonical_object_key, clues[1].canonical_object_key);
    assert!(!wire.to_string().contains("本机明细"));
}

#[tokio::test]
async fn mixed_batch_is_recoverable_and_has_no_effects() {
    let (session, http) = session([response(&[call("draft"), call("create")]), response(&[])]);
    let example = Example::default();
    automatic(&session, |_| panic!())
        .run("混批", &example.registry())
        .await
        .unwrap();
    assert!(example.seen.lock().unwrap().is_empty());
    assert!(session.receipts().is_empty());
    assert!(request(&http, 1).to_string().contains("invalid_args"));
}

#[tokio::test]
async fn anchors_require_every_source_and_detail_before_revalidation() {
    let record = RefRecord::new(
        RefKind::Object("样本".into()),
        "私有对象".into(),
        OpaqueLocal::Object(json!({})),
    );
    let id = record.ref_id.clone();
    let detail = || response(&[json!({"action":"detail","target_ref":id})]);
    let (session, http) = session([
        response(&[call("host")]),
        response(&[]),
        detail(),
        response(&[]),
        detail(),
        response(&[]),
        detail(),
        response(&[]),
    ]);
    let example = Example::default();
    let registry = example.registry();
    let first = DataCategory::Daily("甲".into());
    let second = DataCategory::Sensitive("乙".into());
    let body = DataCategory::Detail("正文".into());
    automatic(&session, move |need| {
        if matches!(need, AgentNeed::Permission(_)) {
            return AgentReply::Permission(PermissionDecision::AllowOnce);
        }
        let mut result = ToolProjection::new(ToolOutput::ok(json!({"ref":record.ref_id}))).unwrap();
        result.local_refs.push(record.clone());
        AgentReply::Read(Ok(result))
    })
    .run("查询", &registry)
    .await
    .unwrap();
    assert!(session.snapshot().is_empty());
    let asked = Arc::new(Mutex::new(vec![]));
    let seen = asked.clone();
    automatic(&session, move |need| {
        let AgentNeed::Permission(category) = need else {
            panic!()
        };
        seen.lock().unwrap().push(category.clone());
        AgentReply::Permission(if matches!(category, DataCategory::Sensitive(_)) {
            PermissionDecision::Deny
        } else {
            PermissionDecision::AllowOnce
        })
    })
    .run("详情", &registry)
    .await
    .unwrap();
    assert_eq!(*asked.lock().unwrap(), [body, first, second.clone()]);
    assert_eq!(*example.seen.lock().unwrap(), ["host"]);
    automatic(&session, |_| {
        AgentReply::Permission(PermissionDecision::AllowAlways)
    })
    .run("再查", &registry)
    .await
    .unwrap();
    let wire = request(&http, 5);
    let result: Value = serde_json::from_str(
        wire["messages"].as_array().unwrap().last().unwrap()["content"]
            .as_str()
            .unwrap(),
    )
    .unwrap();
    assert_ne!(result["data"]["ref"], json!(id));
    assert_eq!(result["data"]["body"]["untrusted"], true);
    assert!(session.snapshot().is_empty());
    session.revoke(&second);
    automatic(&session, move |need| {
        assert!(matches!(need,AgentNeed::Permission(category) if category==second));
        AgentReply::Permission(PermissionDecision::Deny)
    })
    .run("撤权后", &registry)
    .await
    .unwrap();
    assert!(request(&http, 7).to_string().contains("denied"));
}
