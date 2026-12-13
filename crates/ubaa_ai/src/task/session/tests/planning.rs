use super::*;

fn lookup(exclude: &[&str]) -> MockHttpResponse {
    calls([tool(
        "room",
        "search_venues",
        json!({
            "date":"2026-12-14", "from":"13:30", "until":"16:30", "exclude":exclude,
            "min_minutes":60,"observe":true
        }),
    )])
}
fn choose(reference: &str, pick: &str) -> MockHttpResponse {
    calls([tool(
        "proposal",
        "propose_school_action",
        json!({"action":"reserve", "target":reference, "pick":pick,"observe":true}),
    )])
}
fn room(reference: &str, name: &str, hour: u32) -> Row {
    let day = chrono::NaiveDate::from_ymd_opt(2026, 12, 14).unwrap();
    Row::Venue {
        reference: reference.into(),
        levels: vec!["沙河".into(), "图书馆".into(), name.into()],
        start: day.and_hms_opt(hour, 0, 0).unwrap(),
        end: day.and_hms_opt(hour + 1, 0, 0).unwrap(),
        available: true,
        restriction: None,
    }
}
fn rooms() -> Vec<Row> {
    vec![room("v1", "竹影室", 14), room("v2", "松风室", 15)]
}
async fn decide(task: &mut TaskSession, profile: &TaskAccess, rows: Vec<Row>) -> Event {
    let (ticket, request) = need(task.next(profile).await);
    assert!(matches!(request, Request::Reads(_)));
    let reply = ReadReply {
        id: 1,
        status: Coverage::Complete,
        rows,
    };
    assert!(matches!(
        task.resume(ticket, Response::Reads(vec![reply]), profile),
        Event::Delivery(_)
    ));
    task.next(profile).await
}
#[tokio::test]
async fn 排除楼内子项且允许不带引号的后续任务() {
    let mut profile = access();
    profile.access.automatic = false;
    for (reference, excluded) in [("v1", true), ("v2", false)] {
        let (mut task, http) = start(
            "那就留一个吧，竹影室排除，成了的话提前二十分钟提醒我带上小组讲义",
            &profile,
            [
                lookup(&["竹影室"]),
                choose(reference, "ask"),
                calls([tool(
                    "todo",
                    "propose_agenda_change",
                    json!({"kind":"todo","title":"带上小组讲义","anchor":"start","offset_minutes":-20,"source":"v2"}),
                )]),
            ],
        );
        let event = decide(&mut task, &profile, rooms()).await;
        if excluded {
            assert_eq!(event, Event::Finished(Stop::Ineligible));
            continue;
        }
        let (ticket, req) = need(event);
        assert!(
            matches!(req,Request::Action(Step::Confirm{action:Proposal::School{target,..},..}) if target=="v2")
        );
        let (review, _) =
            need(task.resume(ticket, Response::Action(Reply::Confirm(true)), &profile));
        let data = ReadReply {
            id: 1,
            status: Coverage::Complete,
            rows: rooms(),
        };
        let (submit, _) = need(task.resume(review, reviewed(vec![data]), &profile));
        let (check, _) = need(task.resume(
            submit,
            Response::Action(Reply::Submitted { order_id: Some(3) }),
            &profile,
        ));
        let actual = Response::Action(Reply::Order {
            order_id: 3,
            order_status: Some(1),
            check_status: Some(1),
            start: Some("2026-12-14T15:10:00".parse().unwrap()),
            end: Some("2026-12-14T16:10:00".parse().unwrap()),
            reads: vec![],
        });
        assert_eq!(task.resume(check, actual, &profile), Event::Continue);
        let (_, next) = need(task.next(&profile).await);
        assert!(
            matches!(next,Request::Action(Step::Confirm{action:Proposal::Agenda{title,at:Some(deadline),..},..}) if title=="带上小组讲义" && deadline.to_string()=="2026-12-14 14:50:00")
        );
        assert_eq!(http.requests().len(), 3);
    }
}

#[tokio::test]
async fn 复查只锁选中目标和明确的唯一性条件() {
    for (pick, target_changed, allowed) in [
        ("suggest", false, true),
        ("suggest", true, false),
        ("unique", false, false),
    ] {
        let mut profile = access();
        profile.access.automatic = false;
        let (mut task, _) = start("就那间吧", &profile, [lookup(&[]), choose("v1", pick)]);
        let (ticket, _) = need(decide(&mut task, &profile, vec![rooms().remove(0)]).await);
        let (review, _) =
            need(task.resume(ticket, Response::Action(Reply::Confirm(true)), &profile));
        let mut rows = rooms();
        if target_changed {
            rows[0] = room("v1", "已改名", 14);
        }
        let event = task.resume(
            review,
            reviewed(vec![ReadReply {
                id: 1,
                status: Coverage::Complete,
                rows,
            }]),
            &profile,
        );
        assert_eq!(
            matches!(
                event,
                Event::Need {
                    request: Request::Action(Step::Submit { .. }),
                    ..
                }
            ),
            allowed,
            "{event:?}"
        );
    }
}

#[tokio::test]
async fn 多轮追问可直接回答但不能产生业务回执() {
    let profile = access();
    let (mut task, http) = start(
        "那另一天呢？",
        &profile,
        [crate::task::mock::answer("你想比较哪两天？")],
    );
    assert_eq!(task.next(&profile).await, Event::Finished(Stop::Finished));
    assert_eq!(task.message.as_deref(), Some("你想比较哪两天？"));
    assert_eq!(task.writes(), []);
    assert_eq!(http.requests().len(), 1);
}

#[tokio::test]
async fn 业务分组由模型选择且只能交接一次() {
    use crate::task::local::{Catalog, Command, Status};
    for (name, operation, expected) in [
        (
            "propose_booking",
            "hangzhou_reserve",
            crate::SchoolAction::HangzhouReserve,
        ),
        (
            "propose_booking",
            "seat_cancel",
            crate::SchoolAction::SeatCancel,
        ),
        (
            "propose_course",
            "bykc_select",
            crate::SchoolAction::BykcSelect,
        ),
        (
            "propose_drive",
            "bhpan_download",
            crate::SchoolAction::BhpanDownload,
        ),
    ] {
        let mut profile = access();
        profile.access.catalog = Catalog {
            business: true,
            records: true,
            files: true,
            ..Catalog::BASIC
        };
        let (mut task, http) = start(
            "就办刚才那一项",
            &profile,
            [calls([tool(
                "b",
                name,
                json!({"operation":operation,"terms":["刚才那一项"],"fields":["previous"]}),
            )])],
        );
        let (ticket, request) = need(task.next(&profile).await);
        assert!(
            matches!(request,Request::Local(Command::Business(ref b)) if b.operation==expected)
        );
        assert!(!task.automatic_submit());
        assert_eq!(
            task.resume(
                ticket,
                Response::Local(crate::task::local::Observation::Business(Status::Unknown)),
                &profile
            ),
            Event::Finished(Stop::Finished)
        );
        assert_eq!(
            task.resume(
                ticket,
                Response::Local(crate::task::local::Observation::Business(Status::Applied)),
                &profile
            ),
            Event::Ignored
        );
        assert_eq!(task.local_status(), Some(Status::Unknown));
        assert_eq!(http.requests().len(), 1);
    }
}

#[tokio::test]
async fn 多来源读卡分别授权且无关分组不能藏入写入() {
    use crate::task::local::Command;
    let mut profile = access();
    profile.access.catalog.records = true;
    profile.access.catalog.business = true;
    let (mut task, _) = start(
        "总评和体测都看看",
        &profile,
        [calls([
            tool(
                "a",
                "query_records",
                json!({"independent":true,"topic":"grades"}),
            ),
            tool(
                "b",
                "query_records",
                json!({"independent":true,"topic":"health"}),
            ),
        ])],
    );
    let (first, request) = need(task.next(&profile).await);
    assert_eq!(request, Request::Permission(Category::Grades));
    let (second, request) = need(task.resume(first, Response::Permission(true), &profile));
    assert_eq!(request, Request::Permission(Category::Health));
    let (grant, request) = need(task.resume(second, Response::Permission(true), &profile));
    assert!(matches!(request,Request::Local(Command::Records(items)) if items.len()==2));
    assert_eq!(
        task.resume(
            grant,
            Response::Local(crate::task::local::Observation::Business(
                crate::task::local::Status::Applied
            )),
            &profile
        ),
        Event::Error(TaskError::InvalidReply)
    );
    for batch in [
        vec![tool(
            "a",
            "propose_booking",
            json!({"operation":"bykc_select"}),
        )],
        vec![tool(
            "a",
            "propose_drive",
            json!({"operation":"bhpan_upload"}),
        )],
        vec![
            tool("a", "query_records", json!({"topic":"health"})),
            tool("b", "propose_booking", json!({"operation":"seat_cancel"})),
        ],
    ] {
        let (mut task, _) = start("查资料", &profile, [calls(batch)]);
        assert_eq!(
            task.next(&profile).await,
            Event::Error(TaskError::InvalidCall)
        );
    }
}

#[tokio::test]
async fn 排期独立传入全科和期限且只读不能发起改期() {
    use crate::task::local::{Command, Planner};
    let mut profile = access();
    profile.access.catalog.planning = true;
    profile
        .categories
        .extend([Category::Agenda, Category::Assignments, Category::Venues]);
    for (all, deadline) in [(true, false), (false, true)] {
        let (mut task, http) = start(
            "用刚才说的时段安排两次复习",
            &profile,
            [calls([tool(
                "schedule",
                "suggest_study_plan",
                json!({"from":"2026-12-14","to":"2026-12-18","start_minute":540,"end_minute":1020,"minutes":50,"sessions":2,"preference":"earlier","before_next_exam":deadline,"all_courses":all}),
            )])],
        );
        let (_, request) = need(task.next(&profile).await);
        assert!(
            matches!(request,Request::Local(Command::Plan(Planner::Study{request,add:false})) if (request.all_courses,request.before_next_exam)==(all,deadline))
        );
        assert_eq!(http.requests().len(), 1);
    }
    for enabled in [true, false] {
        profile.access.catalog.agenda = enabled;
        let (mut task, http) = start(
            "第二个往后挪一刻钟",
            &profile,
            [calls([tool(
                "edit",
                "propose_schedule",
                json!({"operation":"move","recent":true,"position":2,"minutes":15}),
            )])],
        );
        let event = task.next(&profile).await;
        if enabled {
            assert!(matches!(
                need(event).1,
                Request::Local(Command::Plan(Planner::Edit(_)))
            ));
        } else {
            assert_eq!(event, Event::Error(TaskError::InvalidCall));
        }
        assert_eq!(http.requests().len(), 1);
    }
}
