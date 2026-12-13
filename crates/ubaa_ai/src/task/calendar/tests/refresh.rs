//! 仅使用现有只读脱敏协议。未列出的请求直接失败，不回退到网络。
use super::*;
use chrono::{Datelike, Days, Utc};
use serde_json::json;
use std::sync::{Arc, Mutex};
use ubaa_core::facade::{
    ErrorCode, ErrorKind, UbaaError,
    testing::{sso_fixture_response, sso_fixture_ticket},
};
use ubaa_test_support::{auth_fixture, readonly_fixture};

#[derive(Clone, Default)]
struct School {
    calls: Arc<Mutex<Vec<&'static str>>>,
    exam_error: Option<ErrorCode>,
}
impl GatewayProbe for School {
    fn probe(&self, _: std::time::Duration) -> NetworkState {
        panic!("直连客户端不应发起路线探测")
    }
}
impl HttpTransport for School {
    fn execute<'a, 'b>(
        &'a self,
        request: HttpRequest,
    ) -> BoxFuture<'b, ubaa_test_support::Result<HttpResponse>>
    where
        'a: 'b,
        Self: 'b,
    {
        Box::pin(async move {
            if let Some(response) = sso_fixture_ticket(&request) {
                return Ok(response);
            }
            let url = url::Url::parse(&request.url).unwrap();
            let path = url.path();
            let date = Utc::now().date_naive() + Days::new(46);
            let mut calls = self.calls.lock().unwrap();
            let body = if path.ends_with("/serviceValidate") {
                auth_fixture("userinfo-success.json").unwrap().to_owned()
            } else if path.ends_with("/personal/frontend/data/info") {
                r#"{"e":0,"d":{"info":{"identity":"本科生","depart":"示例学院"}}}"#.into()
            } else if path.ends_with("/currentUser.do") {
                r#"{"code":"0","datas":{"userId":"synthetic-user"}}"#.into()
            } else if path.ends_with("/schoolCalendars.do") {
                calls.push("考试学期");
                readonly_fixture("schedule-terms.json").unwrap().into()
            } else if path.ends_with("/exams.do") {
                calls.push("考试");
                assert!(url.query_pairs().any(|(k, v)| k == "termCode" && v == TERM));
                if let Some(code) = self.exam_error {
                    return Err(UbaaError::new(code, ErrorKind::Upstream, false, "合成失败"));
                }
                json!({"code":"0","datas":[{"courseName":"代数","examDate":date,"startTime":"10:00","endTime":"11:00"}]}).to_string()
            } else if path.ends_with("/getTermWeeks.do") {
                calls.push("教学周");
                json!({"code":"0","datas":[{"startDate":date,"endDate":date,"term":TERM,"curWeek":false,"serialNumber":3,"name":"示例周"}]}).to_string()
            } else if path.ends_with("/getMyScheduleDetail.do") {
                calls.push("周课表");
                assert!(String::from_utf8_lossy(&request.body).contains("week=3"));
                let mut item: serde_json::Value =
                    serde_json::from_str(readonly_fixture("schedule-week.json").unwrap()).unwrap();
                item["datas"]["arrangedList"][0]["dayOfWeek"] =
                    date.weekday().number_from_monday().into();
                item.to_string()
            } else if path.ends_with("/sso/manageLogin") {
                let mut response = sso_fixture_response(200, request.url, Vec::new());
                response.headers.insert(
                    "Set-Cookie".into(),
                    vec!["sso_buaa_zhjs_token=synthetic; Path=/".into()],
                );
                return Ok(response);
            } else if path.ends_with("/api/login") {
                r#"{"code":200,"data":{"token":{"access_token":"synthetic"}}}"#.into()
            } else if path.ends_with("/api/orders/mine") {
                let page = url
                    .query_pairs()
                    .find(|(name, _)| name == "page")
                    .unwrap()
                    .1
                    .parse::<i32>()
                    .unwrap();
                calls.push(match page {
                    0 => "订单首页",
                    1 => "订单次页",
                    _ => panic!("未声明的页"),
                });
                let start = 14 + page;
                json!({"code":200,"data":{"totalElements":2,"totalPages":2,"size":20,"number":page,"content":[{"id":page+7,"orderStatus":1,"checkStatus":1,"reservationStartDate":format!("{date} {start}:00:00"),"reservationEndDate":format!("{date} 16:00:00")} ]}}).to_string()
            } else {
                panic!("未覆盖的请求")
            };
            Ok(sso_fixture_response(200, request.url, body.into_bytes()))
        })
    }
}
const ONLINE: CalendarOptions = CalendarOptions {
    refresh: true,
    exclude_order_id: None,
};

#[tokio::test]
async fn 在线核实考试系统的学期并在断网后区分缓存() {
    let mock = School::default();
    let mut f = Fixture::new(mock.clone());
    f.context.term = "另一个课表学期".into();
    let online = f.read(CalendarKind::Exams, ONLINE).await;
    assert_eq!(
        online.reply.status,
        Coverage::Complete,
        "{:?}",
        online.sources
    );
    assert_eq!(online.sources[0].origin, CalendarOrigin::Online);
    assert_eq!(online.reply.rows.len(), 1);
    let cached = f
        .read(CalendarKind::Exams, CalendarOptions::default())
        .await;
    assert_eq!(cached.reply, online.reply);
    assert_eq!(cached.sources[0].origin, CalendarOrigin::Cache);
    assert_eq!(*mock.calls.lock().unwrap(), ["考试学期", "考试"]);
}

#[tokio::test]
async fn 在线复查核实四个来源并只排除本单() {
    let mock = School::default();
    let f = Fixture::new(mock.clone());
    let free = f
        .read(
            CalendarKind::Free,
            CalendarOptions {
                exclude_order_id: Some(7),
                ..ONLINE
            },
        )
        .await;
    assert_eq!(free.reply.status, Coverage::Complete, "{:?}", free.sources);
    assert!(
        free.sources
            .iter()
            .all(|s| if s.source == Source::Personal {
                s.origin == CalendarOrigin::Local
            } else {
                s.origin == CalendarOrigin::Online && s.route == Some(ConnectionMode::Direct)
            })
    );
    assert!(free.reply.rows.iter().any(|row| matches!(row, Row::Calendar {start:Some(a), end:Some(b), ..} if *a == f.date.and_hms_opt(11,0,0).unwrap() && *b == f.date.and_hms_opt(15,0,0).unwrap())));
    let calls = mock.calls.lock().unwrap();
    assert_eq!(calls.len(), 6);
    for read in [
        "考试学期",
        "考试",
        "教学周",
        "周课表",
        "订单首页",
        "订单次页",
    ] {
        assert!(calls.contains(&read));
    }
}

#[tokio::test]
async fn 刷新失败或上游不支持时不把新鲜旧缓存标为在线或确实为空() {
    for (code, status) in [
        (ErrorCode::Unsupported, Coverage::Unsupported),
        (ErrorCode::AuthenticationRequired, Coverage::Failed),
        (ErrorCode::UpstreamUnavailable, Coverage::Failed),
    ] {
        let f = Fixture::new(School {
            exam_error: Some(code),
            ..School::default()
        });
        f.save(
            CacheQuery::Exams { term: TERM.into() },
            CachePayload::Exams(ExamArrangement::default()),
        );
        let data = f.read(CalendarKind::Exams, ONLINE).await;
        assert_eq!(data.reply.status, status);
        let authenticate = code == ErrorCode::AuthenticationRequired;
        assert_eq!(data.sources[0].authentication_required, authenticate);
        assert_eq!(
            data.sources[0].origin,
            if authenticate {
                CalendarOrigin::Missing
            } else {
                CalendarOrigin::Cache
            }
        );
        assert_eq!(data.reply.rows, []);
    }
}
