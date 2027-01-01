use super::{
    Arc, ConnectionMode, EncryptedFileSessionStore, HttpRequest, HttpResponse, HttpTransport,
    Mutex, Scenario, fixture, transport,
};
use crate::facade::testing::{PanicTransport, TEST_HANG_TIMEOUT, TestProbe};
use crate::facade::{AccountKey, CacheLimits, CachePayload, CacheQuery, OfflineCache, UbaaClient};
use futures_util::FutureExt as _;
use std::pin::Pin;
use tokio::sync::oneshot;

const INCOME: &str = "/api-zhcx/getStudentSRCX";
const REIMBURSEMENT: &str = "/api-zhcx/bxkxx/getBxkdsList";

struct PausedTransport {
    state: Arc<Mutex<Scenario>>,
    next: Mutex<Option<(&'static str, oneshot::Receiver<()>)>>,
}

impl PausedTransport {
    // 夹具同步生成响应，只暂停指定请求的交付。
    fn pause_at(&self, path: &'static str, read: Pin<&mut impl Future>) -> oneshot::Sender<()> {
        let (release, wait) = oneshot::channel();
        *self.next.lock().unwrap() = Some((path, wait));
        assert!(read.now_or_never().is_none());
        assert!(self.next.lock().unwrap().is_none(), "未发出 {path} 请求");
        release
    }
}

#[async_trait::async_trait]
impl HttpTransport for Arc<PausedTransport> {
    async fn execute(&self, request: HttpRequest) -> crate::error::Result<HttpResponse> {
        let paused = self
            .next
            .lock()
            .unwrap()
            .take_if(|(path, _)| request.url.ends_with(*path));
        let response = transport(self.state.clone()).execute(request).await?;
        if let Some((_, wait)) = paused {
            wait.await.unwrap();
        }
        Ok(response)
    }
}

fn setup() -> (
    UbaaClient,
    Arc<PausedTransport>,
    ubaa_test_support::TestTempDir,
) {
    let (_, state, root) = fixture(ConnectionMode::Direct, Scenario::default());
    let http = Arc::new(PausedTransport {
        state,
        next: Mutex::default(),
    });
    let client = UbaaClient::with_routing(
        http.clone(),
        PanicTransport,
        EncryptedFileSessionStore::fixture(&root).unwrap(),
        Some(ConnectionMode::Direct),
        TestProbe::Never,
    )
    .unwrap();
    (client, http, root)
}

#[tokio::test]
async fn finance_学生收入与报销款并发读取单飞登录一次() {
    let (client, http, _root) = setup();
    let mut income = Box::pin(client.finance_incomes());
    let release = http.pause_at(INCOME, income.as_mut());
    let private = tokio::time::timeout(TEST_HANG_TIMEOUT, client.finance_private_reimbursements())
        .await
        .expect("收入分页不应阻塞报销查询")
        .unwrap();
    release.send(()).unwrap();
    assert_eq!(income.await.unwrap().data.total, 2);
    assert_eq!(private.data.total, 2);
    assert_eq!(http.state.lock().unwrap().logins, 1);
}

#[tokio::test]
async fn finance_并发401只重建一次财务登录且不触发主会话校验() {
    let (client, http, _root) = setup();
    http.state.lock().unwrap().unauthorized = 2;
    let mut private = Box::pin(client.finance_private_reimbursements());
    let release_private = http.pause_at(REIMBURSEMENT, private.as_mut());
    let mut income = Box::pin(client.finance_incomes());
    let release_login = http.pause_at("/api-zhcx/login", income.as_mut());

    // 让报销的旧 401 在收入重新登录期间返回。
    release_private.send(()).unwrap();
    assert!(private.as_mut().now_or_never().is_none());
    release_login.send(()).unwrap();
    let (income, private) =
        tokio::time::timeout(TEST_HANG_TIMEOUT, async { tokio::join!(income, private) })
            .await
            .unwrap();
    assert_eq!(income.unwrap().data.total, 2);
    assert_eq!(private.unwrap().data.total, 2);
    let state = http.state.lock().unwrap();
    assert_eq!(state.logins, 2);
    assert!(
        !state
            .requests
            .iter()
            .any(|r| r.url.contains("/serviceValidate"))
    );
}

#[tokio::test]
async fn finance_迟到的401不淘汰另一查询刚取得的凭据() {
    let (client, http, _root) = setup();
    http.state.lock().unwrap().unauthorized = 1;
    let mut income = Box::pin(client.finance_incomes());
    let release_income = http.pause_at(INCOME, income.as_mut());

    http.state.lock().unwrap().response = Some((REIMBURSEMENT, 200, r#"{"code":401}"#));
    let mut private = Box::pin(client.finance_private_reimbursements());
    let release_private = http.pause_at(REIMBURSEMENT, private.as_mut());
    http.state.lock().unwrap().response = None;
    release_private.send(()).unwrap();
    assert_eq!(private.await.unwrap().data.total, 2);
    release_income.send(()).unwrap();
    assert_eq!(income.await.unwrap().data.total, 2);
    assert_eq!(http.state.lock().unwrap().logins, 2);
}

#[tokio::test]
async fn finance_同类查询依次完成且缓存保留后一次结果() {
    let (client, http, root) = setup();
    let cache = OfflineCache::open(
        &root,
        "0123456789abcdef0123456789abcdef",
        "synthetic",
        &AccountKey::from_bytes([7; 32]),
        CacheLimits::default(),
    )
    .unwrap();
    cache.activate().unwrap();
    client.bind_offline_cache(&cache).unwrap();
    for (path, query, empty) in [
        (
            INCOME,
            CacheQuery::FinanceIncomes,
            r#"{"code":200,"data":{"mx":[],"total":0}}"#,
        ),
        (
            REIMBURSEMENT,
            CacheQuery::FinancePrivateReimbursements,
            r#"{"code":200,"data":{"bxkdsList":[]}}"#,
        ),
    ] {
        let read = || async {
            match query {
                CacheQuery::FinanceIncomes => {
                    CachePayload::FinanceIncomes(client.finance_incomes().await.unwrap().data)
                }
                CacheQuery::FinancePrivateReimbursements => {
                    CachePayload::FinancePrivateReimbursements(
                        client.finance_private_reimbursements().await.unwrap().data,
                    )
                }
                _ => unreachable!(),
            }
        };
        http.state.lock().unwrap().response = Some((path, 200, empty));
        let mut first = Box::pin(read());
        let release = http.pause_at(path, first.as_mut());
        http.state.lock().unwrap().response = None;
        let mut second = Box::pin(read());
        assert!(second.as_mut().now_or_never().is_none(), "同类查询提前完成");
        release.send(()).unwrap();
        let previous = first.await;
        let latest = second.await;
        assert_ne!(previous, latest);
        assert_eq!(
            client.read_cached_query(query).unwrap().unwrap().payload,
            latest
        );
    }
}
