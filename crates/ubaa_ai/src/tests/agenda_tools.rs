use super::now;
use crate::agenda_tools::{
    AgendaHost, AgendaSession, AgendaTool, Change, Instruction, Permission, Status, Step,
    ToolError, WriteFailure,
};
use futures_util::{future::BoxFuture, poll};
use rig_core::tool::{Tool, ToolContext};
use serde_json::json;
use std::{
    collections::{HashMap, VecDeque},
    fs,
    sync::{
        Arc, Mutex,
        atomic::{AtomicBool, Ordering},
    },
};
use ubaa_core::facade::{AgendaContent, AgendaItem, AgendaKind, AgendaTime, SharedAccountGuard};
use ubaa_test_support::{TestTempDir, test_temp_dir};
use uuid::Uuid;

fn event(title: &str) -> AgendaContent {
    AgendaContent {
        title: title.into(),
        kind: AgendaKind::Event,
        start: Some(now()),
        end: Some(AgendaTime::new(
            "2026-12-12T16:00:00+08:00".parse().unwrap(),
        )),
        due: None,
        location: None,
        notes: None,
        color: None,
        all_day: false,
        course_key: None,
        course_name: None,
    }
}
fn task() -> AgendaContent {
    AgendaContent {
        kind: AgendaKind::Task,
        due: Some(now()),
        start: None,
        end: None,
        ..event("交报告")
    }
}

#[derive(Default)]
struct Mock {
    items: Mutex<HashMap<Uuid, AgendaItem>>,
    choices: Mutex<VecDeque<bool>>,
    prompts: Mutex<Vec<String>>,
    writes: Mutex<Vec<Uuid>>,
    unknown: AtomicBool,
    campus: AtomicBool,
    overlays: Mutex<Vec<bool>>,
    drop_mark: AtomicBool,
    closed: AtomicBool,
}
impl AgendaHost for Mock {
    fn course<'a>(&'a self, c: &'a crate::agenda_tools::Course) -> BoxFuture<'a, Option<String>> {
        Box::pin(async move {
            (c.name == "数学" && c.teacher.as_deref() == Some("张老师"))
                .then(|| "private-course-key".into())
        })
    }
    fn find_assignment<'a>(
        &'a self,
        task: &'a crate::agenda_tools::Completion,
    ) -> BoxFuture<'a, bool> {
        Box::pin(async move {
            self.campus.load(Ordering::SeqCst)
                && matches!(task,crate::agenda_tools::Completion::Assignment{origin:crate::agenda_tools::TaskOrigin::Spoc,title,..} if title=="实验一")
        })
    }
    fn apply_overlay<'a>(
        &'a self,
        task: &'a crate::agenda_tools::Completion,
    ) -> BoxFuture<'a, Result<(), WriteFailure>> {
        Box::pin(async move {
            let crate::agenda_tools::Completion::Assignment { done, .. } = task else {
                panic!()
            };
            self.overlays.lock().unwrap().push(*done);
            if self.unknown.load(Ordering::SeqCst) {
                Err(WriteFailure::Unknown)
            } else {
                Ok(())
            }
        })
    }
    fn is_current(&self) -> bool {
        !self.closed.load(Ordering::SeqCst)
    }
    fn get(&self, id: Uuid) -> BoxFuture<'_, Option<AgendaItem>> {
        Box::pin(async move { self.items.lock().unwrap().get(&id).cloned() })
    }
    fn find_course_task(
        &self,
        course: &crate::agenda_tools::Course,
        title: &str,
    ) -> BoxFuture<'_, Vec<Uuid>> {
        let ids = self
            .items
            .lock()
            .unwrap()
            .values()
            .filter(|item| {
                item.content.title == title
                    && item.content.course_name.as_ref() == Some(&course.name)
                    && item.content.course_key.as_deref() == Some("private-course-key")
                    && item.content.anchor().is_none()
            })
            .map(|item| item.id)
            .collect();
        Box::pin(async move { ids })
    }
    fn find_local(&self, date: chrono::NaiveDate, title: &str) -> BoxFuture<'_, Vec<Uuid>> {
        let ids = self
            .items
            .lock()
            .unwrap()
            .values()
            .filter(|item| {
                item.content.title == title
                    && item
                        .content
                        .anchor()
                        .is_some_and(|t| t.datetime.date_naive() == date)
            })
            .map(|item| item.id)
            .collect();
        Box::pin(async move { ids })
    }
    fn confirm<'a>(&'a self, change: &'a Change) -> BoxFuture<'a, bool> {
        Box::pin(async move {
            let title = match change {
                Change::Create(content) | Change::Edit(_, content) => &content.title,
                Change::Completion(mark) => match mark.as_ref() {
                    crate::agenda_tools::Completion::Local { content, .. } => &content.title,
                    crate::agenda_tools::Completion::Assignment { title, .. } => title,
                },
                Change::Delete(target) => &target.item().content.title,
                Change::Series(_) => panic!("不应办理系列"),
            };
            self.prompts.lock().unwrap().push(title.clone());
            tokio::task::yield_now().await;
            self.choices.lock().unwrap().pop_front().unwrap()
        })
    }
    fn apply<'a>(&'a self, change: &'a Change) -> BoxFuture<'a, Result<Uuid, WriteFailure>> {
        Box::pin(async move {
            let id = {
                let mut items = self.items.lock().unwrap();
                match change {
                    Change::Create(content) => {
                        let item = AgendaItem::new(content.clone(), now());
                        let id = item.id;
                        items.insert(id, item);
                        id
                    }
                    Change::Edit(target, content) => {
                        let id = target.item().id;
                        items.get_mut(&id).unwrap().content = content.clone();
                        id
                    }
                    Change::Series(_) => panic!("不应办理系列"),
                    Change::Completion(mark) => {
                        let crate::agenda_tools::Completion::Local {
                            target, at, done, ..
                        } = mark.as_ref()
                        else {
                            panic!()
                        };
                        let id = target.item().id;
                        if !self.drop_mark.load(Ordering::SeqCst) {
                            items.get_mut(&id).unwrap().completions.insert(
                                at.map_or_else(|| "undated".to_owned(), AgendaTime::recurrence_id),
                                done.then(now),
                            );
                        }
                        id
                    }
                    Change::Delete(target) => {
                        let id = target.item().id;
                        items.remove(&id).unwrap();
                        id
                    }
                }
            };
            self.writes.lock().unwrap().push(id);
            tokio::task::yield_now().await;
            if self.unknown.load(Ordering::SeqCst) {
                Err(WriteFailure::Unknown)
            } else {
                Ok(id)
            }
        })
    }
}
fn fixture() -> (TestTempDir, Arc<Mock>, AgendaSession) {
    let root = test_temp_dir("ubaa_ai_actions").unwrap();
    for (file, value) in [
        ("materials.lock", ""),
        ("transaction.v1", "UBAA1:C"),
        ("account-generation.v1", "UBAA1:1"),
    ] {
        fs::write(root.join(file), value).unwrap();
    }
    let host = Arc::new(Mock::default());
    let session = AgendaSession::new(SharedAccountGuard::new(&root, 1).unwrap(), host.clone());
    (root, host, session)
}
fn plan(session: &AgendaSession, permission: Permission, changes: Vec<Change>) -> AgendaTool {
    session
        .turn(permission, Instruction::Explicit(changes))
        .unwrap()
}
async fn run(tool: &AgendaTool, n: usize) -> Result<Status, ToolError> {
    tool.call(&mut ToolContext::new(), tool.steps()[n].clone())
        .await
        .map(|r| r.status)
}

#[tokio::test]
async fn full_permission_never_promotes_other_text_or_model_supplied_authority() {
    let (_root, host, session) = fixture();
    for input in [
        Instruction::NotRequested,
        Instruction::Ambiguous,
        Instruction::Explicit(vec![]),
    ] {
        assert!(session.turn(Permission::Full, input).is_err());
    }
    let mut invalid = event("不合法");
    invalid.end = invalid.start;
    assert!(
        session
            .turn(
                Permission::Full,
                Instruction::Explicit(vec![Change::Create(invalid)])
            )
            .is_err()
    );
    let tool = plan(&session, Permission::Full, vec![Change::Create(task())]);
    let token = tool.steps()[0].step.clone();
    for extra in [
        json!({"approved":true}),
        json!({"id":Uuid::new_v4()}),
        json!({"content":"改成其他任务"}),
    ] {
        let mut args = extra;
        args["step"] = json!(token);
        assert!(serde_json::from_value::<Step>(args).is_err());
    }
    assert!(!tool.parameters().to_string().contains("交报告"));
    assert!(tool.parameters().to_string().contains(&token));
    assert!(
        tool.call(
            &mut ToolContext::new(),
            Step {
                step: "任意编号".into()
            }
        )
        .await
        .is_err()
    );
    assert!(host.writes.lock().unwrap().is_empty());
    let result = tool
        .call(&mut ToolContext::new(), tool.steps()[0].clone())
        .await
        .unwrap();
    let real_id = host.writes.lock().unwrap()[0];
    assert_eq!(result.item_id, Some(real_id));
    assert!(
        !serde_json::to_string(&result)
            .unwrap()
            .contains(&real_id.to_string())
    );
    assert!(host.prompts.lock().unwrap().is_empty());
}

#[tokio::test]
async fn review_plan_confirms_one_at_a_time_and_keeps_the_completed_part() {
    let (_root, host, session) = fixture();
    host.choices.lock().unwrap().extend([true, false]);
    let tool = plan(
        &session,
        Permission::ConfirmEach,
        vec![
            Change::Create(event("复习一")),
            Change::Create(event("复习二")),
        ],
    );
    assert!(run(&tool, 1).await.is_err());
    let mut first = std::pin::pin!(run(&tool, 0));
    assert!(poll!(&mut first).is_pending());
    assert!(run(&tool, 0).await.is_err());
    assert!(run(&tool, 1).await.is_err());
    assert_eq!(first.await, Ok(Status::Applied));
    assert_eq!(run(&tool, 1).await, Ok(Status::Declined));
    assert!(run(&tool, 1).await.is_err());
    assert_eq!(*host.prompts.lock().unwrap(), ["复习一", "复习二"]);
    assert_eq!(host.writes.lock().unwrap().len(), 1);
    assert_eq!(tool.results().unwrap()[0].status, Status::Applied);
    assert!(matches!(tool.just_created().await, Err(ToolError::Clarify)));
}

#[tokio::test]
async fn duplicate_contents_and_unknown_receipt_never_replay() {
    let (_root, host, session) = fixture();
    let same = Change::Create(task());
    let tool = plan(
        &session,
        Permission::Full,
        vec![same.clone(), same, Change::Create(event("后续"))],
    );
    assert_eq!(tool.steps().len(), 2);
    host.unknown.store(true, Ordering::SeqCst);
    assert_eq!(run(&tool, 0).await, Ok(Status::Unknown));
    assert!(run(&tool, 0).await.is_err());
    assert!(run(&tool, 1).await.is_err());
    assert_eq!(host.writes.lock().unwrap().len(), 1);
    assert!(tool.results().unwrap()[0].item_id.is_none());
    assert!(tool.just_created().await.is_err());
}

#[tokio::test]
async fn just_created_uses_the_real_target_and_cannot_cross_accounts_or_turns() {
    let (_root, host, session) = fixture();
    let create = plan(&session, Permission::Full, vec![Change::Create(task())]);
    assert_eq!(run(&create, 0).await, Ok(Status::Applied));
    let target = create.just_created().await.unwrap();
    let id = target.item().id;
    let (_other, other_host, other) = fixture();
    other_host
        .items
        .lock()
        .unwrap()
        .insert(id, target.item().clone());
    assert!(matches!(
        other.turn(
            Permission::Full,
            Instruction::Explicit(vec![Change::Delete(target.clone())])
        ),
        Err(ToolError::Clarify)
    ));
    let mut edited = task();
    edited.title = "改交报告".into();
    let edit = plan(
        &session,
        Permission::Full,
        vec![Change::Edit(target, edited)],
    );
    assert!(
        edit.call(&mut ToolContext::new(), create.steps()[0].clone())
            .await
            .is_err()
    );
    assert_eq!(run(&edit, 0).await, Ok(Status::Applied));
    assert!(matches!(
        create.just_created().await,
        Err(ToolError::Clarify)
    ));
    let updated = session.target(id).await.unwrap();
    assert_eq!(updated.item().content.title, "改交报告");
    let delete = plan(&session, Permission::Full, vec![Change::Delete(updated)]);
    assert_eq!(run(&delete, 0).await, Ok(Status::Applied));
    assert_eq!(*host.writes.lock().unwrap(), [id, id, id]);
    assert!(create.just_created().await.is_err());
}

#[tokio::test]
async fn stale_recurring_or_deleted_targets_cannot_be_applied() {
    let (_root, host, session) = fixture();
    let mut item = AgendaItem::new(event("讨论"), now());
    let id = item.id;
    host.items.lock().unwrap().insert(id, item.clone());
    let target = session.target(id).await.unwrap();
    let tool = plan(&session, Permission::Full, vec![Change::Delete(target)]);
    item.content.title = "另一端刚修改".into();
    host.items.lock().unwrap().insert(id, item.clone());
    assert_eq!(run(&tool, 0).await, Err(ToolError::Clarify));
    let feedback = tool.map_error(ToolError::Clarify);
    assert_eq!(
        feedback.model_feedback(),
        Some(ToolError::Clarify.to_string().as_str())
    );
    item.rrule = Some("FREQ=DAILY".into());
    host.items.lock().unwrap().insert(id, item.clone());
    assert!(session.target(id).await.is_err());
    item.rrule = None;
    item.deleted_at = Some(now());
    host.items.lock().unwrap().insert(id, item);
    assert!(session.target(id).await.is_err());
    assert!(host.writes.lock().unwrap().is_empty());
}

#[tokio::test]
async fn cancelled_or_superseded_confirmations_do_not_write() {
    for replace in [false, true] {
        let (_root, host, session) = fixture();
        host.choices.lock().unwrap().push_back(true);
        let tool = plan(
            &session,
            Permission::ConfirmEach,
            vec![Change::Create(task())],
        );
        let mut request = std::pin::pin!(run(&tool, 0));
        assert!(poll!(&mut request).is_pending());
        if replace {
            assert!(
                session
                    .turn(Permission::Full, Instruction::NotRequested)
                    .is_err()
            );
        } else {
            tool.cancel();
        }
        assert_eq!(request.await, Err(ToolError::Cancelled));
        assert!(host.writes.lock().unwrap().is_empty());
    }
}

#[tokio::test]
async fn late_host_success_is_not_published_after_revocation() {
    for revoke in 0..3 {
        let (root, host, session) = fixture();
        let tool = plan(
            &session,
            Permission::Full,
            vec![Change::Create(event("本机事项"))],
        );
        let mut request = std::pin::pin!(run(&tool, 0));
        assert!(poll!(&mut request).is_pending());
        assert_eq!(host.writes.lock().unwrap().len(), 1);
        match revoke {
            0 => tool.cancel(),
            1 => host.closed.store(true, Ordering::SeqCst),
            _ => {
                let lock = fs::OpenOptions::new()
                    .read(true)
                    .write(true)
                    .open(root.join("materials.lock"))
                    .unwrap();
                lock.try_lock().unwrap();
                fs::write(root.join("account-generation.v1"), "UBAA1:2").unwrap();
            }
        }
        assert_eq!(request.await, Err(ToolError::Cancelled));
        if revoke == 0 {
            assert_eq!(tool.results().unwrap(), []);
        } else {
            assert_eq!(tool.results(), Err(ToolError::Cancelled));
        }
        assert!(run(&tool, 0).await.is_err());
        assert_eq!(host.writes.lock().unwrap().len(), 1);
    }
}

#[tokio::test]
async fn dropping_dispatched_work_blocks_replay_through_another_handle() {
    let (_root, host, session) = fixture();
    let tool = plan(
        &session,
        Permission::Full,
        vec![
            Change::Create(event("第一项")),
            Change::Create(event("第二项")),
        ],
    );
    let other = tool.clone();
    assert_eq!(run(&tool, 0).await, Ok(Status::Applied));
    {
        let mut work = std::pin::pin!(run(&tool, 1));
        assert!(poll!(&mut work).is_pending());
    }
    assert_eq!(run(&other, 1).await, Err(ToolError::NotPending));
    other.cancel();
    let done = tool.results().unwrap();
    assert_eq!(done.len(), 1);
    let ids = host.writes.lock().unwrap();
    assert_eq!(ids.len(), 2);
    assert_eq!(done[0].item_id, Some(ids[0]));
}

mod chat;

#[tokio::test]
async fn only_latest_unique_creation_is_implicit_but_older_items_remain_selectable() {
    let (_root, host, session) = fixture();
    let first = plan(
        &session,
        Permission::Full,
        vec![Change::Create(event("旧项"))],
    );
    assert_eq!(run(&first, 0).await, Ok(Status::Applied));
    let first_id = first.just_created().await.unwrap().item().id;
    let second = plan(
        &session,
        Permission::Full,
        vec![Change::Create(event("新项"))],
    );
    assert_eq!(run(&second, 0).await, Ok(Status::Applied));
    assert!(matches!(
        first.just_created().await,
        Err(ToolError::Clarify)
    ));
    assert_eq!(
        second.just_created().await.unwrap().item().content.title,
        "新项"
    );
    let selected = session.target(first_id).await.unwrap();
    let remove = plan(&session, Permission::Full, vec![Change::Delete(selected)]);
    assert_eq!(run(&remove, 0).await, Ok(Status::Applied));
    assert_eq!(host.items.lock().unwrap().len(), 1);
    assert!(matches!(
        second.just_created().await,
        Err(ToolError::Clarify)
    ));
}

#[tokio::test]
async fn pre_resolved_implicit_reference_cannot_bypass_a_new_creation() {
    let (_root, host, session) = fixture();
    let first = plan(&session, Permission::Full, vec![Change::Create(task())]);
    run(&first, 0).await.unwrap();
    let old = first.just_created().await.unwrap();
    let second = plan(
        &session,
        Permission::Full,
        vec![Change::Create(event("新事项"))],
    );
    run(&second, 0).await.unwrap();
    assert!(matches!(
        session.turn(
            Permission::Full,
            Instruction::Explicit(vec![Change::Delete(old)])
        ),
        Err(ToolError::Clarify)
    ));
    assert_eq!(host.writes.lock().unwrap().len(), 2);
}

#[tokio::test]
async fn 批次中途拒绝保留已办回执且不能重放() {
    let (_root, host, session) = fixture();
    host.choices.lock().unwrap().extend([true, false]);
    let batch = plan(
        &session,
        Permission::ConfirmEach,
        vec![
            Change::Create(event("一")),
            Change::Create(event("二")),
            Change::Create(event("三")),
        ],
    );
    let result = batch.execute_selected().await.unwrap();
    assert_eq!(result.status, Status::Partial);
    assert!(result.message.contains("已创建日程「一」"));
    assert!(result.message.contains("已拒绝创建日程「二」"));
    assert_eq!(host.writes.lock().unwrap().len(), 1);
    assert!(batch.execute_selected().await.is_err());
    assert_eq!(host.writes.lock().unwrap().len(), 1);
}
