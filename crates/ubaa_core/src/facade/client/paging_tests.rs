//! 共享分页样本经公开入口验证输入与送到传输层的页号。
use super::*;
use crate::domain::IhomeQuery;
use crate::error::ErrorCode;
use crate::facade::testing::TestProbe;
use crate::features::bykc::{PAGING_TEST_KEY, decrypt_response};
use crate::internal::route_state::{BykcCredential, LibBookCredential, YgdkCredential};
use crate::ports::{HttpRequest, HttpResponse};

use serde_json::{Value, json};
use std::sync::Mutex;

const BYKC_KEY: [u8; 16] = *b"synthetic-page01";

#[derive(Clone, Default)]
struct PagingTransport(Arc<Mutex<Vec<(i32, i32)>>>);

#[async_trait::async_trait]
impl HttpTransport for PagingTransport {
    async fn execute(&self, request: HttpRequest) -> Result<HttpResponse> {
        let url = url::Url::parse(&request.url).unwrap();
        let record = |page, size| {
            self.0.lock().unwrap().push((page, size));
            (page, size)
        };
        let query = |key| {
            url.query_pairs()
                .find(|(name, _)| name == key)
                .unwrap()
                .1
                .parse()
                .unwrap()
        };
        let json_pair = |body: &[u8], page, size| {
            let value: Value = serde_json::from_slice(body).unwrap();
            let number =
                |key| i32::try_from(value.get(key).and_then(Value::as_i64).unwrap()).unwrap();
            record(number(page), number(size))
        };
        let data = match url.path() {
            "/api/Front/Clockin/Classify/getList" => {
                json!({"code":1,"result":{"list":[{"classify_id":1,"name":"合成分类"}]}})
            }
            "/api/Front/Clockin/Item/getList" => {
                json!({"code":1,"result":{"list":[{"item_id":2,"name":"合成项目"}]}})
            }
            "/api/Front/Clockin/Clockin/getCount" | "/api/Front/Clockin/Term/get" => {
                json!({"code":1,"result":{}})
            }
            "/api/Front/Clockin/Clockin/getList" => {
                let form = |key| {
                    url::form_urlencoded::parse(&request.body)
                        .find(|(name, _)| name == key)
                        .unwrap()
                        .1
                        .parse::<i32>()
                        .unwrap()
                };
                let (page, limit) = record(query("page"), query("limit"));
                assert_eq!((form("page"), form("limit")), (page, limit));
                json!({"code":1,"result":{"total":0,"list":[]}})
            }
            "/api/appeal" => {
                let (page, _) = record(query("page"), query("limit"));
                json!({"code":20000,"success":true,"data":{"current_page":page,"last_page":2,"total":0,"data":[]}})
            }
            "/v4/member/seat" => {
                let (page, limit) = json_pair(&request.body, "page", "limit");
                json!({"code":1,"data":{"data":[],"current_page":page,"per_page":limit}})
            }
            "/sscv/queryStudentSemesterCourseByPage" => {
                let body = decrypt_response(std::str::from_utf8(&request.body).unwrap(), &BYKC_KEY)
                    .unwrap();
                let (page, size) = json_pair(body.as_bytes(), "pageNumber", "pageSize");
                json!({"status":"0","data":{"number":page - 1,"size":size,"totalPages":2,"content":[]}})
            }
            "/venue-zhjs-server/api/orders/mine" => {
                let (page, size) = record(query("page"), query("size"));
                json!({"code":200,"data":{"number":page,"size":size,"totalPages":2,"content":[]}})
            }
            path => panic!("分页夹具未定义请求 {path}"),
        };
        Ok(HttpResponse::new(
            200,
            request.url,
            data.to_string().into_bytes(),
        ))
    }
}

#[tokio::test]
async fn 五项共享分页样本验证_core_校验与实际发送() {
    let root = ubaa_test_support::test_temp_dir("ubaa_core_business_paging").unwrap();
    let store = FileSessionStore::new(root.path()).unwrap();
    store
        .compare_exchange_dual(
            store.load_dual_versioned().unwrap().revision,
            Some(&crate::session::DualSessionSnapshot::new(
                Some(crate::session::RouteSessionSnapshot {
                    cookies: vec![],
                    authenticated_at: 1000,
                    last_activity: 1001,
                }),
                None,
            )),
        )
        .unwrap();
    let transport = PagingTransport::default();
    let client = UbaaClient::build_with_probe(
        transport.clone(),
        transport.clone(),
        store,
        CachingGatewayProbe::with_default_ttl(Box::new(TestProbe::Never) as Box<dyn GatewayProbe>),
        (crate::facade::RawDiagnostics::default(), None, None),
    )
    .unwrap();

    let state = client
        .state_for(ConnectionMode::Direct)
        .feature_state
        .clone();
    let token = || "synthetic".to_owned();
    state.ihome.store(state.ihome.snapshot().0, token());
    assert!(
        state
            .bykc
            .store_credential(state.bykc.generation(), BykcCredential { token: token() })
    );
    assert!(state.libbook.store_credential(
        state.libbook.generation(),
        LibBookCredential { token: token() }
    ));
    assert!(
        state
            .cgyy
            .store_credential(state.cgyy.generation(), token())
    );
    assert!(state.ygdk.store_credential(
        state.ygdk.generation(),
        YgdkCredential {
            uid: 7,
            token: token(),
        }
    ));

    let fixture: Value = serde_json::from_str(include_str!(concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../../fixtures/business_contracts/boundaries.json"
    )))
    .unwrap();
    for row in fixture["paging"].as_array().unwrap() {
        let name = row[0].as_str().unwrap();
        let size = i32::try_from(row[3].as_i64().unwrap()).unwrap();
        for sample in row[4].as_array().unwrap() {
            let page = i32::try_from(sample[0].as_i64().unwrap()).unwrap();
            let result = match name {
                "bykc" => PAGING_TEST_KEY
                    .scope(BYKC_KEY, client.bykc_course_catalog(page, size, true))
                    .await
                    .map(|_| ()),
                "cgyy" => client.cgyy_orders(page, size).await.map(|_| ()),
                "ihome" => client
                    .ihome_page(IhomeQuery {
                        page,
                        limit: size,
                        ..IhomeQuery::default()
                    })
                    .await
                    .map(|_| ()),
                "libbook" => client.libbook_bookings(page, size).await.map(|_| ()),
                "ygdk" => client.ygdk_records(page, size, None).await.map(|_| ()),
                _ => panic!("未登记分页功能 {name}"),
            };
            let requests = std::mem::take(&mut *transport.0.lock().unwrap());
            if sample[1].is_null() {
                assert_eq!(
                    result.unwrap_err().error.code,
                    ErrorCode::InvalidInput,
                    "{name} {page}"
                );
                assert!(requests.is_empty(), "{name} {page}");
            } else {
                assert!(result.is_ok(), "{name} {page}: {result:?}");
                assert_eq!(requests, [(page, size)], "{name} {page}");
            }
        }
    }
}
