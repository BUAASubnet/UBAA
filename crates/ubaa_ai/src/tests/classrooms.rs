use crate::classrooms::{Answer, Campus, ClassroomTool, Continuity, QueryError, StudyRequest};
use futures_util::{future::BoxFuture, poll};
use rig_core::tool::{Tool, ToolContext};
use serde_json::{Value, json};
use std::sync::{Arc, Mutex};
use ubaa_core::facade::{AgendaTime, NetworkState, SharedAccountGuard, UbaaClient};
use ubaa_test_support::{
    DualSessionSnapshot, FileSessionStore, GatewayProbe, HttpRequest, HttpResponse, HttpTransport,
    RouteConfig, RouteSessionSnapshot, TestTempDir, test_temp_dir,
};

pub(super) fn afternoon() -> StudyRequest {
    serde_json::from_value(
        json!({"day":{"next_week":3},"start_minute":840,"end_minute":1095,"min_minutes":120}),
    )
    .unwrap()
}

#[derive(Clone)]
pub(super) struct Fixture {
    requests: Arc<Mutex<Vec<String>>>,
    response: Value,
}
impl GatewayProbe for Fixture {
    fn probe(&self, _: std::time::Duration) -> NetworkState {
        NetworkState::Campus
    }
}
impl HttpTransport for Fixture {
    fn execute<'a, 'b>(
        &'a self,
        request: HttpRequest,
    ) -> BoxFuture<'b, ubaa_test_support::Result<HttpResponse>>
    where
        'a: 'b,
        Self: 'b,
    {
        Box::pin(async move {
            self.requests.lock().unwrap().push(request.url.clone());
            let body = if request.url.contains("search1") {
                tokio::task::yield_now().await;
                self.response.to_string()
            } else {
                String::new()
            };
            Ok(HttpResponse::new(200, request.url, body.into_bytes()))
        })
    }
}
pub(super) fn fixture(
    campus: Option<Campus>,
    code: i32,
    sections: &[&str],
) -> (TestTempDir, Fixture, ClassroomTool) {
    let root = test_temp_dir("ubaa_ai_rooms").unwrap();
    for (file, value) in [
        ("materials.lock", ""),
        ("transaction.v1", "UBAA1:C"),
        ("account-generation.v1", "UBAA1:1"),
    ] {
        std::fs::write(root.join(file), value).unwrap();
    }
    let rooms = sections.iter().enumerate().map(|(i,s)| {
        json!({"id":"内部编号","floorid":"内部楼层","name":format!("教室{i}"),"kxsds":s})
    }).collect::<Vec<_>>();
    let transport = Fixture {
        requests: Arc::default(),
        response: json!({"e":code,"m":"不应回显","d":{"list":{"教学楼":rooms}}}),
    };
    let store = FileSessionStore::new(&root).unwrap();
    let timestamp = chrono::Utc::now().timestamp();
    let session = RouteSessionSnapshot {
        cookies: Vec::new(),
        authenticated_at: timestamp,
        last_activity: timestamp,
    };
    store
        .save_dual(&DualSessionSnapshot::new(Some(session), None))
        .unwrap();
    let client = UbaaClient::with_routing(
        transport.clone(),
        transport.clone(),
        store,
        RouteConfig::parse("[route]\ndefault = \"direct\"\n").unwrap(),
        transport.clone(),
    )
    .unwrap();
    client.bind_shared_account(Some(SharedAccountGuard::new(&root, 1).unwrap()));
    // 北京已是周一，不能用 UTC 的周日推算下周三。
    let now = AgendaTime::new("2026-12-13T16:30:00Z".parse().unwrap());
    let tool = ClassroomTool::new(Arc::new(client), campus, now).unwrap();
    (root, transport, tool)
}

#[tokio::test]
async fn next_wednesday_only_matching_sections_and_no_promise_across_breaks() {
    let (_root, mock, tool) = fixture(
        Some(Campus::Shahe),
        0,
        &[
            "5, 8,6,7,7,11",
            "6,8,9",
            "6,7,7",
            "06,7,8",
            "16,7,8",
            "1,2,3",
        ],
    );
    let result = tool
        .call(&mut ToolContext::new(), afternoon())
        .await
        .unwrap();
    let serialized = serde_json::to_string(&result).unwrap();
    for value in ["内部编号", "内部楼层", "不应回显", "教室1"] {
        assert!(!serialized.contains(value));
    }
    let Answer::Rooms {
        date,
        campus,
        rooms,
        continuity,
        ..
    } = result
    else {
        panic!("没有返回候选")
    };
    assert_eq!(date, "2026-12-23");
    assert_eq!(campus, Campus::Shahe);
    assert_eq!(continuity, Continuity::BreaksUnknown);
    assert_eq!(rooms.len(), 1);
    assert_eq!(rooms[0].building, "教学楼");
    assert_eq!(rooms[0].name, "教室0");
    assert_eq!(
        rooms[0]
            .sections
            .iter()
            .map(|s| s.number)
            .collect::<Vec<_>>(),
        [6, 7, 8]
    );
    assert_eq!(rooms[0].sections[0].start, "14:00");
    assert_eq!(rooms[0].sections[2].end, "16:35");
    let requests = mock.requests.lock().unwrap();
    assert_eq!(requests.len(), 2);
    assert!(requests[1].ends_with("search1?xqid=2&floorid=&date=2026-12-23"));
    assert!(tool.annotations().read_only());
    assert!(tool.parameters()["properties"].get("campus").is_none());
}

#[tokio::test]
async fn neither_missing_campus_nor_bad_input_reads_school_data() {
    let (_root, mock, tool) = fixture(None, 0, &[]);
    assert!(matches!(
        tool.search(afternoon()).await,
        Ok(Answer::NeedCampus)
    ));
    assert!(mock.requests.lock().unwrap().is_empty());
    let (_root, mock, tool) = fixture(Some(Campus::Xueyuanlu), 0, &[]);
    let mut query = afternoon();
    query.end_minute = query.start_minute;
    assert_eq!(tool.search(query).await, Err(QueryError::InvalidRequest));
    assert!(mock.requests.lock().unwrap().is_empty());
}

#[tokio::test]
async fn clips_to_the_requested_window_and_rejects_nonzero_business_code() {
    let (_root, mock, tool) = fixture(Some(Campus::Hangzhou), 0, &["6,7,8,9,10", "7", "17"]);
    let query = serde_json::from_value(
        json!({"day":{"date":"2026-12-16"},"start_minute":900,"end_minute":930,"min_minutes":30}),
    )
    .unwrap();
    let Answer::Rooms {
        rooms, continuity, ..
    } = tool.search(query).await.unwrap()
    else {
        panic!("没有返回匹配")
    };
    assert_eq!(continuity, Continuity::WithinSection);
    assert_eq!(rooms.len(), 2);
    assert_eq!(rooms[0].sections.len(), 1);
    assert_eq!(rooms[0].sections[0].start, "15:00");
    assert_eq!(rooms[0].sections[0].end, "15:30");
    assert!(mock.requests.lock().unwrap()[1].contains("xqid=3&floorid=&date=2026-12-16"));
    let (_root, _, tool) = fixture(Some(Campus::Shahe), 1, &["6,7,8"]);
    assert_eq!(tool.search(afternoon()).await, Err(QueryError::Unavailable));
}

#[tokio::test]
async fn in_flight_cancellation_and_account_revocation_suppress_results_and_new_reads() {
    for change_account in [false, true] {
        let (root, mock, tool) = fixture(Some(Campus::Xueyuanlu), 0, &["6,7,8"]);
        let mut search = std::pin::pin!(tool.search(afternoon()));
        while mock.requests.lock().unwrap().len() < 2 {
            assert!(poll!(&mut search).is_pending());
            tokio::task::yield_now().await;
        }
        if change_account {
            std::fs::write(root.join("account-generation.v1"), "UBAA1:2").unwrap();
        } else {
            tool.cancel();
        }
        assert_eq!(search.await, Err(QueryError::Cancelled));
        assert_eq!(tool.search(afternoon()).await, Err(QueryError::Cancelled));
        assert_eq!(mock.requests.lock().unwrap().len(), 2);
    }
}

#[tokio::test]
async fn never_credits_breaks_or_invents_hours_for_unmapped_sections() {
    let (_root, mock, tool) = fixture(
        Some(Campus::Xueyuanlu),
        0,
        &["6,7", "6,8", "6-10", "15", ""],
    );
    let mut request = afternoon();
    // 14:00–15:35 跨度为 95 分钟，但第 6、7 节合计只有 90 分钟。
    request.min_minutes = 95;
    let result = tool.search(request).await.unwrap();
    assert!(
        matches!(result, Answer::Rooms {continuity:Continuity::NoMatch, partial:true,rooms,..} if rooms.is_empty())
    );
    assert!(mock.requests.lock().unwrap()[1].contains("xqid=1&floorid=&date=2026-12-23"));
}

#[tokio::test]
async fn result_is_bounded_and_the_model_cannot_override_campus() {
    let (_root, _, tool) = fixture(Some(Campus::Shahe), 0, &["6,7,8"; 7]);
    let mut args = serde_json::to_value(afternoon()).unwrap();
    args["campus"] = json!("杭州");
    assert!(serde_json::from_value::<StudyRequest>(args).is_err());
    let result = tool.search(afternoon()).await.unwrap();
    assert!(matches!(result, Answer::Rooms {more:true, partial:false,rooms,..} if rooms.len()==5));
}

#[tokio::test]
async fn meal_breaks_split_candidates_even_when_section_numbers_are_adjacent() {
    let (_root, _, tool) = fixture(Some(Campus::Shahe), 0, &["4,5,6", "9,10,11", "5,6,7,8"]);
    let result = tool
        .search(StudyRequest {
            start_minute: 480,
            end_minute: 1320,
            ..afternoon()
        })
        .await
        .unwrap();
    let Answer::Rooms {
        rooms, continuity, ..
    } = result
    else {
        panic!()
    };
    assert_eq!(continuity, Continuity::BreaksUnknown);
    assert_eq!(rooms.len(), 1);
    assert_eq!(
        rooms[0]
            .sections
            .iter()
            .map(|s| s.number)
            .collect::<Vec<_>>(),
        [6, 7, 8]
    );
}

#[tokio::test]
async fn classroom_minutes_exclude_breaks_and_clip_the_last_section() {
    let (_root, _, tool) = fixture(Some(Campus::Shahe), 0, &["6,7", "6,7,8"]);
    for (end_minute, min_minutes, count) in [
        (935, 90, 2),
        (935, 95, 0),
        (960, 100, 1),
        (960, 120, 0),
        (980, 120, 1),
    ] {
        let result = tool
            .search(StudyRequest {
                end_minute,
                min_minutes,
                ..afternoon()
            })
            .await
            .unwrap();
        let Answer::Rooms {
            rooms, continuity, ..
        } = result
        else {
            panic!()
        };
        assert_eq!(rooms.len(), count);
        assert_eq!(
            continuity,
            if count == 0 {
                Continuity::NoMatch
            } else {
                Continuity::BreaksUnknown
            }
        );
    }
}
