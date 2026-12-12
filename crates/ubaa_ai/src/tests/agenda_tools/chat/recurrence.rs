use super::*;
use crate::agenda_tools::{AgendaHost, Change, WriteFailure};
use chrono::{NaiveDate, Timelike};
use futures_util::future::BoxFuture;
use std::sync::atomic::{AtomicBool, AtomicUsize};
use ubaa_core::facade::AgendaStore;
use uuid::Uuid;

pub(super) const WEEK: &str = "从12月13日开始每周日16到17点在教室开会，重复4次，加入日程";
pub(super) fn weekly() -> Value {
    let mut p = proposal();
    p["repeat"] = json!({"frequency":"weekly","count":4,"evidence":"每周日"});
    p
}

#[tokio::test]
async fn creates_one_series_and_edits_actual_occurrences_without_replay() {
    let move_one = json!({"operation":"move","title":"开会","date":"2026-12-20","minutes":60,"scope":"this","scope_evidence":"只改这次"});
    let remove = json!({"operation":"cancel","title":"开会","date":"2026-12-20","scope":"this","scope_evidence":"只取消这次"});
    let split = json!({"operation":"move","title":"开会","date":"2026-12-27","minutes":30,"scope":"this_and_future","scope_evidence":"这次及以后"});
    let all = json!({"operation":"cancel","title":"开会","date":"2027-01-03","scope":"all","scope_evidence":"整个系列"});
    let (_root, h, c, a) = setup(&[
        weekly(),
        move_one.clone(),
        remove.clone(),
        split.clone(),
        all.clone(),
    ]);
    let r = c
        .handle(binding(&a), 1, ConfirmEach, user(WEEK, weekly()), now())
        .await
        .unwrap();
    let first = r.item_id.unwrap();
    assert_eq!(r.status, Status::Applied);
    assert!(r.message.contains("每周"));
    assert_eq!(h.times(), [0, 0, 0, 0]);
    let change = "12月20日的开会推迟1小时，只改这次";
    c.handle(binding(&a), 2, Full, user(change, move_one.clone()), now())
        .await
        .unwrap();
    assert_eq!(h.times(), [0, 60, 0, 0]);
    assert_eq!(
        c.handle(binding(&a), 2, Full, user(change, move_one), now())
            .await,
        Err(ToolError::NotPending)
    );
    c.handle(
        binding(&a),
        3,
        ConfirmEach,
        user("12月20日的开会只取消这次", remove),
        now(),
    )
    .await
    .unwrap();
    assert_eq!(h.times(), [0, 0, 0]);
    let r = c
        .handle(
            binding(&a),
            4,
            Full,
            user("12月27日开会这次及以后都推迟半小时", split),
            now(),
        )
        .await
        .unwrap();
    assert_eq!(r.status, Status::Applied);
    assert_ne!(r.item_id.unwrap(), first);
    assert_eq!(h.times(), [0, 30, 30]);
    c.handle(
        binding(&a),
        5,
        ConfirmEach,
        user("取消1月3日开会的整个系列", all),
        now(),
    )
    .await
    .unwrap();
    assert_eq!(h.times(), [0]);
    assert_eq!(h.writes.load(Ordering::SeqCst), 5);
}

#[tokio::test]
async fn series_without_scope_asks_even_with_full_access() {
    let cancel = json!({"operation":"cancel","title":"开会","date":"2026-12-20"});
    let (_root, h, c, a) = setup(&[weekly(), cancel.clone()]);
    c.handle(binding(&a), 1, Full, user(WEEK, weekly()), now())
        .await
        .unwrap();
    assert_eq!(
        c.handle(
            binding(&a),
            2,
            Full,
            user("取消12月20日的开会", cancel),
            now()
        )
        .await,
        Err(ToolError::Clarify)
    );
    assert!(c.question(2).unwrap().contains("以后"));
    assert_eq!(h.times(), [0, 0, 0, 0]);
}

pub(super) struct Local {
    store: AgendaStore,
    agree: AtomicBool,
    duplicate_on_confirm: AtomicBool,
    writes: AtomicUsize,
}
fn date(s: &str) -> NaiveDate {
    s.parse().unwrap()
}
impl Local {
    pub(super) fn times(&self) -> Vec<i32> {
        self.store
            .query(date("2026-12-12"), date("2027-02-10"))
            .unwrap()
            .iter()
            .map(|row| {
                let t = row.content.start.unwrap().datetime;
                (t.hour().cast_signed() - 16) * 60 + t.minute().cast_signed()
            })
            .collect()
    }
}
pub(super) fn setup(responses: &[Value]) -> (TestTempDir, Arc<Local>, AgendaChat, Assistant) {
    let (root, _, _) = fixture();
    let (_, a) = assistant(&root, responses);
    let store = AgendaStore::open(&root, binding(&a).alias).unwrap();
    store.activate().unwrap();
    let h = Arc::new(Local {
        store,
        agree: AtomicBool::new(true),
        duplicate_on_confirm: AtomicBool::new(false),
        writes: AtomicUsize::new(0),
    });
    let c = AgendaChat::new(binding(&a), h.clone()).unwrap();
    (root, h, c, a)
}
impl AgendaHost for Local {
    fn is_current(&self) -> bool {
        true
    }
    fn get(&self, id: Uuid) -> BoxFuture<'_, Option<AgendaItem>> {
        Box::pin(async move { self.store.get(id).unwrap() })
    }
    fn find_local(&self, day: NaiveDate, title: &str) -> BoxFuture<'_, Vec<Uuid>> {
        let ids = self
            .store
            .query(day, day.succ_opt().unwrap())
            .unwrap()
            .into_iter()
            .filter(|e| e.content.title == title)
            .map(|e| e.item_id)
            .collect();
        Box::pin(async move { ids })
    }
    fn confirm<'a>(&'a self, change: &'a Change) -> BoxFuture<'a, bool> {
        Box::pin(async move {
            if self.duplicate_on_confirm.swap(false, Ordering::SeqCst)
                && let Change::Series(s) = change
            {
                let mut row = s.original().unwrap().clone();
                row.id = Uuid::new_v4();
                self.store.create(row).unwrap();
            }
            self.agree.load(Ordering::SeqCst)
        })
    }
    fn apply<'a>(&'a self, change: &'a Change) -> BoxFuture<'a, Result<Uuid, WriteFailure>> {
        Box::pin(async move {
            self.writes.fetch_add(1, Ordering::SeqCst);
            let Change::Series(series) = change else {
                panic!("不能把系列降为单次")
            };
            let id = match (series.original(), series.after.as_ref()) {
                (None, Some(c)) => {
                    let mut item = AgendaItem::new(c.clone(), now());
                    item.rrule = Some(series.rule.clone());
                    item.exdates = series.skips.iter().copied().collect();
                    let id = item.id;
                    self.store.create(item).unwrap();
                    id
                }
                (Some(item), Some(c)) => self
                    .store
                    .edit(
                        item.id,
                        series.scope,
                        series.at,
                        c.clone(),
                        Some(series.rule.clone()),
                        now(),
                    )
                    .unwrap()
                    .unwrap_or(item.id),
                (Some(item), None) => {
                    self.store
                        .delete(item.id, series.scope, series.at, now())
                        .unwrap();
                    item.id
                }
                _ => panic!("缺少系列"),
            };
            Ok(id)
        })
    }
}

#[tokio::test]
async fn daily_weekdays_custom_and_teaching_weeks_use_calendar_rules() {
    for (text, repeat, days) in [
        (
            "每天到16日，跳过15日",
            json!({"evidence":"每天","frequency":"daily","until":"2026-12-16","skips":["2026-12-15"]}),
            vec![14, 16],
        ),
        (
            "工作日共6次",
            json!({"evidence":"工作日","frequency":"weekdays","count":6}),
            vec![14, 15, 16, 17, 18, 21],
        ),
        (
            "每两周一和三，共4次",
            json!({"evidence":"每两周一和三","frequency":"weekly","weekdays":[1,3],"interval":2,"count":4}),
            vec![14, 16, 28, 30],
        ),
        (
            "从12月14日那周开始第1至3教学周的单周周一",
            json!({"evidence":"第1至3教学周的单周周一","frequency":"teaching","teaching":{"monday":"2026-12-14","first":1,"last":3,"pattern":"odd"}}),
            vec![14, 28],
        ),
    ] {
        let plan = json!({"operation":"create","kind":"task","title":"阅读","due":"2026-12-14 20:00","repeat":repeat});
        let (_root, h, c, a) = setup(std::slice::from_ref(&plan));
        let question = format!("12月14日开始加阅读待办，20点截止，{text}");
        let report = c
            .handle(binding(&a), 1, Full, user(&question, plan), now())
            .await
            .unwrap();
        assert_eq!(report.status, Status::Applied);
        let rows = h
            .store
            .query(date("2026-12-01"), date("2027-01-31"))
            .unwrap();
        assert_eq!(
            rows.iter()
                .map(|r| chrono::Datelike::day(&r.content.due.unwrap().datetime))
                .collect::<Vec<_>>(),
            days
        );
        assert!(rows.iter().all(|r| Some(r.item_id) == report.item_id));
        assert_eq!(h.store.unsynced_count().unwrap(), 1);
    }
}

#[tokio::test]
async fn a_declined_series_does_not_write_and_untrusted_input_has_no_raw_rule_or_id() {
    let (_root, h, c, a) = setup(&[weekly()]);
    h.agree.store(false, Ordering::SeqCst);
    let report = c
        .handle(binding(&a), 1, ConfirmEach, user(WEEK, weekly()), now())
        .await
        .unwrap();
    assert_eq!(report.status, Status::Declined);
    assert_eq!(h.times(), Vec::<i32>::new());
    for k in ["rrule", "id", "recurrence_id"] {
        let mut bad = weekly();
        bad[k] = json!("FREQ=DAILY");
        assert!(serde_json::from_value::<crate::agenda_tools::Proposal>(bad).is_err());
        let mut bad = weekly();
        bad["repeat"][k] = json!("FREQ=DAILY");
        assert!(serde_json::from_value::<crate::agenda_tools::Proposal>(bad).is_err());
    }
}

#[tokio::test]
async fn omission_and_forged_scope_cannot_silently_change_a_series() {
    let (_root, h, c, a) = setup(&[proposal()]);
    assert!(
        c.handle(binding(&a), 1, Full, user(WEEK, proposal()), now())
            .await
            .is_err()
    );
    assert_eq!(h.times(), Vec::<i32>::new());
    for (text, proof) in [
        ("取消12月20日的开会", "取消"),
        ("取消12月20日的开会，只改这次", "只改这次"),
        ("取消12月20日的开会，备注是「全部」", "全部"),
    ] {
        let abort = json!({"operation":"cancel","title":"开会","date":"2026-12-20","scope":"all","scope_evidence":proof});
        let (_root, h, c, a) = setup(&[weekly(), abort.clone()]);
        c.handle(binding(&a), 1, Full, user(WEEK, weekly()), now())
            .await
            .unwrap();
        assert!(
            c.handle(binding(&a), 2, Full, user(text, abort), now())
                .await
                .is_err()
        );
        assert_eq!(h.times(), [0, 0, 0, 0]);
    }
}

#[tokio::test]
async fn clarify_then_move_all_from_a_later_occurrence_and_cancel_future() {
    let move_all = json!({"operation":"move","title":"开会","date":"2026-12-20","minutes":60});
    let mut clarified = move_all.clone();
    clarified["source"] = json!("continuation");
    clarified["scope"] = json!("all");
    clarified["scope_evidence"] = json!("整个系列");
    let cancel = json!({"operation":"cancel","title":"开会","date":"2026-12-27","scope":"this_and_future","scope_evidence":"这次和以后"});
    let (_root, h, c, a) = setup(&[
        weekly(),
        move_all.clone(),
        clarified.clone(),
        cancel.clone(),
    ]);
    c.handle(binding(&a), 1, Full, user(WEEK, weekly()), now())
        .await
        .unwrap();
    assert_eq!(
        c.handle(
            binding(&a),
            2,
            Full,
            user("推迟12月20日的开会一小时", move_all),
            now()
        )
        .await,
        Err(ToolError::Clarify)
    );
    c.handle(binding(&a), 3, Full, user("改整个系列", clarified), now())
        .await
        .unwrap();
    assert_eq!(h.times(), [60, 60, 60, 60]);
    c.handle(
        binding(&a),
        4,
        Full,
        user("取消12月27日开会这次和以后", cancel),
        now(),
    )
    .await
    .unwrap();
    assert_eq!(h.times(), [60, 60]);
}

#[tokio::test]
async fn repeated_notice_is_never_saved_as_a_single_event_or_auto_approved() {
    let mut draft = weekly();
    draft.as_object_mut().unwrap().remove("operation");
    draft.as_object_mut().unwrap().remove("missing");
    let (_root, h, c, a) = setup(&[draft.clone(), draft]);
    h.agree.store(false, Ordering::SeqCst);
    assert_eq!(
        c.handle(binding(&a), 1, Full, ChatInput::Notice(WEEK), now())
            .await
            .unwrap()
            .status,
        Status::Declined
    );
    assert_eq!(h.times(), Vec::<i32>::new());
    h.agree.store(true, Ordering::SeqCst);
    c.handle(binding(&a), 2, Full, ChatInput::Notice(WEEK), now())
        .await
        .unwrap();
    assert_eq!(h.times(), [0, 0, 0, 0]);
}

#[tokio::test]
async fn only_change_location_on_selected_occurrence_and_keep_its_original_identity() {
    let change = json!({"operation":"move","title":"开会","date":"2026-12-20","scope":"this","scope_evidence":"仅此次","new_location":"图书馆"});
    let (_root, h, c, a) = setup(&[weekly(), change.clone()]);
    let first = c
        .handle(binding(&a), 1, Full, user(WEEK, weekly()), now())
        .await
        .unwrap();
    let report = c
        .handle(
            binding(&a),
            2,
            Full,
            user("12月20日开会仅此次改到图书馆", change),
            now(),
        )
        .await
        .unwrap();
    assert_eq!(report.item_id, first.item_id);
    let rows = h
        .store
        .query(date("2026-12-13"), date("2027-01-04"))
        .unwrap();
    assert_eq!(rows[1].content.location.as_deref(), Some("图书馆"));
    assert_eq!(rows[1].recurrence_id, "2026-12-20T16:00:00+08:00");
    assert_eq!(rows[2].content.location.as_deref(), Some("教室"));
}

#[tokio::test]
async fn named_scope_follow_up_never_rebinds_to_a_replacement_series() {
    let plan = json!({"operation":"cancel","title":"开会","date":"2026-12-20"});
    let next = json!({"operation":"cancel","title":"开会","date":"2026-12-20","source":"continuation","scope":"all","scope_evidence":"整个系列"});
    let (_root, h, c, a) = setup(&[weekly(), plan.clone(), next.clone()]);
    let first = c
        .handle(binding(&a), 1, Full, user(WEEK, weekly()), now())
        .await
        .unwrap()
        .item_id
        .unwrap();
    assert_eq!(
        c.handle(
            binding(&a),
            2,
            Full,
            user("取消12月20日的开会", plan),
            now()
        )
        .await,
        Err(ToolError::Clarify)
    );
    let mut replacement = h.store.get(first).unwrap().unwrap();
    h.store
        .delete(first, ubaa_core::facade::AgendaEditScope::All, None, now())
        .unwrap();
    replacement.id = Uuid::new_v4();
    h.store.create(replacement).unwrap();
    assert!(
        c.handle(binding(&a), 3, Full, user("整个系列", next), now())
            .await
            .is_err()
    );
    assert_eq!(h.times(), [0, 0, 0, 0]);
}

#[tokio::test]
async fn two_checks_must_not_disagree_about_scope_or_allow_quoted_deletion() {
    let narrow = json!({"operation":"cancel","recent":true,"date":"2026-12-13","scope":"this","scope_evidence":"只取消这次"});
    let wide = json!({"operation":"cancel","recent":true,"date":"2026-12-13","scope":"all","scope_evidence":"整个系列"});
    let (_root, h, c, a) = setup(&[weekly(), wide]);
    c.handle(binding(&a), 1, Full, user(WEEK, weekly()), now())
        .await
        .unwrap();
    assert!(
        c.handle(
            binding(&a),
            2,
            Full,
            user("12月13日只取消这次，不要取消整个系列", narrow),
            now()
        )
        .await
        .is_err()
    );
    assert_eq!(h.times(), [0, 0, 0, 0]);
}

#[tokio::test]
async fn full_permission_requires_evidence_for_repeating_the_task() {
    let mut invalid = weekly();
    invalid["repeat"]["evidence"] = json!("开会");
    let (_root, h, c, a) = setup(std::slice::from_ref(&invalid));
    assert!(
        c.handle(binding(&a), 1, Full, user(CREATE, invalid), now())
            .await
            .is_err()
    );
    assert_eq!(h.writes.load(Ordering::SeqCst), 0);
}

#[tokio::test]
async fn a_moved_occurrence_can_only_be_deleted_by_its_current_date() {
    let shift = json!({"operation":"move","title":"开会","date":"2026-12-20","start":"2026-12-21 09:00","scope":"this","scope_evidence":"仅此次"});
    let old = json!({"operation":"cancel","title":"开会","date":"2026-12-20","scope":"this","scope_evidence":"仅此次"});
    let current = json!({"operation":"cancel","title":"开会","date":"2026-12-21","scope":"this","scope_evidence":"仅此次"});
    let (_root, h, c, a) = setup(&[weekly(), shift.clone(), old.clone(), current.clone()]);
    let first = c
        .handle(binding(&a), 1, Full, user(WEEK, weekly()), now())
        .await
        .unwrap()
        .item_id
        .unwrap();
    c.handle(
        binding(&a),
        2,
        Full,
        user("12月20日的开会仅此次改到21日9点", shift),
        now(),
    )
    .await
    .unwrap();
    assert_eq!(
        c.handle(
            binding(&a),
            3,
            Full,
            user("12月20日的开会仅此次取消", old),
            now()
        )
        .await,
        Err(ToolError::Clarify)
    );
    c.handle(
        binding(&a),
        4,
        Full,
        user("12月21日的开会仅此次取消", current),
        now(),
    )
    .await
    .unwrap();
    let result = h.store.get(first).unwrap().unwrap();
    assert!(result.overrides.is_empty());
    assert_eq!(
        result.exdates.first().unwrap().recurrence_id(),
        "2026-12-20T16:00:00+08:00"
    );
    assert_eq!(h.times(), [0, 0, 0]);
}

#[tokio::test]
async fn full_permission_cannot_guess_daily_when_both_scopes_are_absent() {
    let mut plan = weekly();
    plan["repeat"] = Value::Null;
    plan["missing"] = json!("scope");
    let (_root, h, c, a) = setup(std::slice::from_ref(&plan));
    assert_eq!(
        c.handle(binding(&a), 1, Full, user(WEEK, plan), now())
            .await,
        Err(ToolError::Clarify)
    );
    assert_eq!(h.writes.load(Ordering::SeqCst), 0);
}

#[tokio::test]
async fn new_duplicate_while_confirming_a_named_series_blocks_the_write() {
    let abort = json!({"operation":"cancel","title":"开会","date":"2026-12-20","scope":"all","scope_evidence":"整个系列"});
    let (_root, h, c, a) = setup(&[weekly(), abort.clone()]);
    c.handle(binding(&a), 1, Full, user(WEEK, weekly()), now())
        .await
        .unwrap();
    h.duplicate_on_confirm.store(true, Ordering::SeqCst);
    assert_eq!(
        c.handle(
            binding(&a),
            2,
            ConfirmEach,
            user("取消12月20日开会的整个系列", abort),
            now()
        )
        .await,
        Err(ToolError::Clarify)
    );
    assert_eq!(h.writes.load(Ordering::SeqCst), 1);
    assert_eq!(h.times().len(), 8);
}

#[tokio::test]
async fn different_quotes_of_the_same_instruction_agree_but_scope_and_count_must_match() {
    let mut proposal = weekly();
    proposal["repeat"]["evidence"] = json!("每周日16到17点");
    let cancel = json!({"operation":"cancel","title":"开会","date":"2026-12-20","scope":"this","scope_evidence":"只取消这次"});
    let mut verified = cancel.clone();
    verified["scope_evidence"] = json!("这次");
    let mut extended = weekly();
    extended["repeat"]["count"] = json!(10);
    let (_root, h, c, a) = setup(&[weekly(), verified, extended]);
    c.handle(binding(&a), 1, Full, user(WEEK, proposal), now())
        .await
        .unwrap();
    c.handle(
        binding(&a),
        2,
        Full,
        user("12月20日的开会只取消这次", cancel),
        now(),
    )
    .await
    .unwrap();
    assert_eq!(
        c.handle(binding(&a), 3, Full, user(WEEK, weekly()), now())
            .await,
        Err(ToolError::Clarify)
    );
    assert_eq!(h.times(), [0, 0, 0]);
}
