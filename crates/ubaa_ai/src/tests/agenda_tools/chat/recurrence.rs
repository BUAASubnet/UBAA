use super::*;
use crate::agenda_tools::{AgendaHost, Change, WriteFailure};
use chrono::{NaiveDate, Timelike};
use futures_util::future::BoxFuture;
use std::sync::atomic::{AtomicBool, AtomicUsize};
use ubaa_core::facade::AgendaStore;
use uuid::Uuid;
pub(super) fn weekly() -> Value {
    let mut p = proposal();
    p["repeat"] = json!({"frequency":"weekly","count":4});
    p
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
pub(super) fn setup() -> (TestTempDir, Arc<Local>, AgendaChat) {
    let (root, _, _) = fixture();
    let a = assistant(&root);
    let store = AgendaStore::open(&root, binding(&a).alias).unwrap();
    store.activate().unwrap();
    let h = Arc::new(Local {
        store,
        agree: AtomicBool::new(true),
        duplicate_on_confirm: AtomicBool::new(false),
        writes: AtomicUsize::new(0),
    });
    let c = AgendaChat::new(binding(&a), h.clone()).unwrap();
    (root, h, c)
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
async fn 系列按原发生时间修改和取消并核对作用范围() {
    let (_root, h, c) = setup();
    let saved = c.apply_edit(1, edit(weekly())).await.unwrap();
    assert_eq!(saved.status, Status::Applied);
    assert!(saved.message.contains("每周"));
    assert_eq!(h.times(), [0, 0, 0, 0]);
    let mut movement = json!({"operation":"move","title":"开会","date":"2026-12-20","minutes":60});
    assert!(c.apply_edit(2, edit(movement.clone())).await.is_err());
    movement["scope"] = json!("this");
    c.apply_edit(3, edit(movement.clone())).await.unwrap();
    assert_eq!(h.times(), [0, 60, 0, 0]);
    assert!(c.apply_edit(3, edit(movement)).await.is_err());
    c.apply_edit(
        4,
        edit(json!({"operation":"cancel","title":"开会","date":"2026-12-20","scope":"this"})),
    )
    .await
    .unwrap();
    assert_eq!(h.times(), [0, 0, 0]);
    c.apply_edit(5,edit(json!({"operation":"move","title":"开会","date":"2026-12-27","minutes":30,"scope":"this_and_future"}))).await.unwrap();
    assert_eq!(h.times(), [0, 30, 30]);
    c.apply_edit(
        6,
        edit(json!({"operation":"cancel","title":"开会","date":"2027-01-03","scope":"all"})),
    )
    .await
    .unwrap();
    assert_eq!(h.times(), [0]);
}
#[tokio::test]
async fn 取消确认和确认时新增同名系列均不提交() {
    let (_root, h, c) = setup();
    h.agree.store(false, Ordering::SeqCst);
    assert_eq!(
        c.apply_edit(1, edit(weekly())).await.unwrap().status,
        Status::Declined
    );
    h.agree.store(true, Ordering::SeqCst);
    c.apply_edit(2, edit(weekly())).await.unwrap();
    h.duplicate_on_confirm.store(true, Ordering::SeqCst);
    assert!(
        c.apply_edit(
            3,
            edit(json!({"operation":"cancel","title":"开会","date":"2026-12-20","scope":"all"}))
        )
        .await
        .is_err()
    );
    assert_eq!(h.writes.load(Ordering::SeqCst), 1);
}

#[tokio::test]
async fn daily_weekdays_custom_and_teaching_weeks_use_calendar_rules() {
    for (text, repeat, days) in [
        (
            "每天到16日，跳过15日",
            json!({"frequency":"daily","until":"2026-12-16","skips":["2026-12-15"]}),
            vec![14, 16],
        ),
        (
            "工作日共6次",
            json!({"frequency":"weekdays","count":6}),
            vec![14, 15, 16, 17, 18, 21],
        ),
        (
            "每两周一和三，共4次",
            json!({"frequency":"weekly","weekdays":[1,3],"interval":2,"count":4}),
            vec![14, 16, 28, 30],
        ),
        (
            "从12月14日那周开始第1至3教学周的单周周一",
            json!({"frequency":"teaching","teaching":{"monday":"2026-12-14","first":1,"last":3,"pattern":"odd"}}),
            vec![14, 28],
        ),
    ] {
        let plan = json!({"operation":"create","kind":"task","title":"阅读","due":"2026-12-14 20:00","repeat":repeat});
        let (_root, h, c) = setup();
        let report = c.apply_edit(1, edit(plan)).await.unwrap();
        assert_eq!(report.status, Status::Applied, "{text}");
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
