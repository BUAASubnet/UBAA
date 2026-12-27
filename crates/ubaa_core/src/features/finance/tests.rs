use super::parser;
use crate::domain::FinanceReimbursementStatus;
use crate::facade::testing::FnTransport;
use serde_json::json;
#[test]
fn finance_金额零值小数与缺失分别保留() {
    assert_eq!(parser::cents(&json!(0)).unwrap(), Some(0));
    assert_eq!(parser::cents(&json!(12.34)).unwrap(), Some(1234));
    assert_eq!(parser::cents(&json!(-0.05)).unwrap(), Some(-5));
    assert_eq!(parser::cents(&json!(null)).unwrap(), None);
    assert!(parser::cents(&json!(0.001)).is_err());
    let number = |s| serde_json::from_str(s).unwrap();
    assert_eq!(
        parser::cents(&number("-92233720368547758.07")).unwrap(),
        Some(-i64::MAX)
    );
    for (raw, reason) in [
        ("-92233720368547758.08", "amount_out_of_range"),
        ("1.000", "amount_format_invalid"),
        ("1e2", "amount_format_invalid"),
    ] {
        assert_eq!(
            parser::cents(&number(raw))
                .unwrap_err()
                .diagnostic()
                .reason
                .as_deref(),
            Some(reason)
        );
    }
}
#[test]
fn finance_分页结构与空结果可区分() {
    assert_eq!(parser::page(&json!({"mx":[],"total":0})).unwrap().1, 0);
    assert!(parser::page(&json!({})).is_err());
    assert!(parser::page(&json!({"mx":[],"total":"0"})).is_err());
    assert!(parser::page(&json!({"mx":null,"total":0})).is_err());
    assert_eq!(parser::page(&json!({"data":[],"count":0})).unwrap().1, 0);
}
#[test]
fn finance_报销款以首行总数和空列表区分完整范围() {
    assert_eq!(
        parser::private_reimbursement_page(&json!({
            "bxkdsList":[{"pznm":"1","tableCount":3},{"pznm":"2","tableCount":3}],
            "bxkdsSum":{"tableCount":0}
        }))
        .unwrap()
        .1,
        3
    );
    assert_eq!(
        parser::private_reimbursement_page(&json!({
            "bxkdsList":[],
            "bxkdsSum":{"tableCount":99}
        }))
        .unwrap()
        .1,
        0
    );
    assert!(
        parser::private_reimbursement_page(&json!({
            "bxkdsList":[{"pznm":"1","tableCount":3},{"pznm":"2","tableCount":4}]
        }))
        .is_err()
    );
    assert!(
        parser::private_reimbursement_page(&json!({
            "bxkdsList":[{"pznm":"1"}]
        }))
        .is_err()
    );
    assert!(
        parser::private_reimbursement_page(&json!({
            "bxkdsList":[{"pznm":"1","tableCount":"3"}]
        }))
        .is_err()
    );
}
#[test]
fn finance_报销款投影可见字段并排除账号人员和附件() {
    let entry = parser::private_reimbursement(&json!({
        "lybh":"01",
        "pznm":"SYNTH-PZNM",
        "flbh":"2",
        "fflsh":null,
        "rn":"1",
        "rq":"2026-10-20",
        "tm":"14:22:09",
        "pzbh":"0113932",
        "bz":"合成报销摘要",
        "je":169.00,
        "dfdw":"合成单位",
        "dfzh":"不得投影账号",
        "dfyh":"合成银行",
        "status":"6",
        "statustext":"成功",
        "error":"不得投影通道回执",
        "cn":"不得投影出纳",
        "picid":"不得投影附件",
        "yth_zfpz_picid":"不得投影支付凭证",
        "yth_dzd_picid":"不得投影对账单",
        "bxr":"合成报销人",
        "bfbank":"不得投影本方银行",
        "dfarea":"合成地区"
    }))
    .unwrap();
    assert_eq!(entry.id, "01:SYNTH-PZNM:2:");
    assert_eq!(entry.voucher_date.as_deref(), Some("2026-10-20"));
    assert_eq!(entry.voucher_number.as_deref(), Some("0113932"));
    assert_eq!(entry.entry_number, "2");
    assert_eq!(entry.summary.as_deref(), Some("合成报销摘要"));
    assert_eq!(entry.balance_cents, Some(16900));
    assert_eq!(entry.counterparty.as_deref(), Some("合成单位"));
    assert_eq!(entry.counterparty_bank.as_deref(), Some("合成银行"));
    assert_eq!(entry.status, FinanceReimbursementStatus::Success);
    assert_eq!(entry.status_text.as_deref(), Some("成功"));
    let exported = serde_json::to_string(&entry).unwrap();
    for private in [
        "不得投影账号",
        "不得投影附件",
        "不得投影支付凭证",
        "不得投影对账单",
        "不得投影出纳",
        "不得投影通道回执",
        "不得投影本方银行",
        "合成报销人",
        "合成地区",
        "14:22:09",
    ] {
        assert!(!exported.contains(private));
    }
}
#[test]
fn finance_报销款同凭证多分录与同批次碰撞主键稳定消歧() {
    let rows = vec![
        parser::private_reimbursement_row(&json!({
            "lybh":"01","pznm":"PZ-SAME","flbh":"1","fflsh":null,"rn":"1",
            "rq":"2025-05-10","tm":"10:00:00","pzbh":"000100","bz":"分录一","je":100.00,"status":"6","statustext":"成功"
        }))
        .unwrap(),
        parser::private_reimbursement_row(&json!({
            "lybh":"01","pznm":"PZ-SAME","flbh":"2","fflsh":null,"rn":"2",
            "rq":"2025-05-10","tm":"10:00:00","pzbh":"000100","bz":"分录二","je":200.00,"status":"6","statustext":"成功"
        }))
        .unwrap(),
        parser::private_reimbursement_row(&json!({
            "lybh":"01","pznm":"PZ-BATCH","flbh":"1","fflsh":"BATCH-9","rn":"3",
            "rq":"2024-09-01","tm":"09:00:00","pzbh":"000200","bz":"同批次高额","je":300.00,"status":"6","statustext":"成功"
        }))
        .unwrap(),
        parser::private_reimbursement_row(&json!({
            "lybh":"01","pznm":"PZ-BATCH","flbh":"1","fflsh":"BATCH-9","rn":"4",
            "rq":"2024-09-01","tm":"09:00:00","pzbh":"000200","bz":"同批次低额","je":50.00,"status":"6","statustext":"成功"
        }))
        .unwrap(),
    ];
    let finalized = parser::finalize_private_reimbursements(rows);
    assert_eq!(finalized[0].id, "01:PZ-SAME:1:");
    assert_eq!(finalized[1].id, "01:PZ-SAME:2:");
    assert_eq!(finalized[2].id, "01:PZ-BATCH:1:BATCH-9#2");
    assert_eq!(finalized[3].id, "01:PZ-BATCH:1:BATCH-9#1");

    // 即使上游在同四段键碰撞组内返回顺序调换，两条记录各自的消歧 ID 仍保持恒定
    let swapped = parser::finalize_private_reimbursements(vec![
        parser::private_reimbursement_row(&json!({
            "lybh":"01","pznm":"PZ-BATCH","flbh":"1","fflsh":"BATCH-9","rn":"1",
            "rq":"2024-09-01","tm":"09:00:00","pzbh":"000200","bz":"同批次低额","je":50.00,"status":"6","statustext":"成功"
        }))
        .unwrap(),
        parser::private_reimbursement_row(&json!({
            "lybh":"01","pznm":"PZ-BATCH","flbh":"1","fflsh":"BATCH-9","rn":"2",
            "rq":"2024-09-01","tm":"09:00:00","pzbh":"000200","bz":"同批次高额","je":300.00,"status":"6","statustext":"成功"
        }))
        .unwrap(),
    ]);
    assert_eq!(swapped[0].id, "01:PZ-BATCH:1:BATCH-9#1");
    assert_eq!(swapped[1].id, "01:PZ-BATCH:1:BATCH-9#2");
}

#[test]
fn finance_报销交易状态缺失冲突或未知时不推断成功() {
    use FinanceReimbursementStatus::{Failed, Success, Unknown};
    for (code, text, expected) in [
        (Some("6"), None, Success),
        (None, Some("失败"), Failed),
        (None, None, Unknown),
        (Some("other"), Some("待确认"), Unknown),
        (Some("5"), Some("成功"), Unknown),
        (Some("6"), Some("失败"), Unknown),
    ] {
        let entry = parser::private_reimbursement(&json!({
            "lybh":"01", "pznm":"PZ", "flbh":"1", "rn":"1",
            "status":code, "statustext":text, "je":null
        }))
        .unwrap();
        assert_eq!(entry.status, expected);
        assert_eq!(entry.balance_cents, None);
    }
}
#[test]
fn finance_部门和项目字段保留并排除银行证件() {
    let entry = parser::income(&json!({
        "lsh":"synthetic-income",
        "bmmc":" 示例学院 ",
        "bmbh":"SYNTH-DEPT-CODE",
        "xmbh":"\tSYNTH-PROJECT-01 ",
        "xmmc":" 合成项目名称\n",
        "ffxmmc":"合成发放项目",
        "bmhb":"SYNTH-DEPT-CODE/示例学院",
        "xmhb":"SYNTH-PROJECT-01/合成项目名称",
        "sfzh":"synthetic-id-card",
        "yhzh":"synthetic-masked-account",
        "yhzh_":"synthetic-account"
    }))
    .unwrap();
    assert_eq!(entry.department.as_deref(), Some("示例学院"));
    assert_eq!(entry.project_code.as_deref(), Some("SYNTH-PROJECT-01"));
    assert_eq!(entry.project_name.as_deref(), Some("合成项目名称"));
    let exported = serde_json::to_string(&entry).unwrap();
    for private in [
        "synthetic-id-card",
        "synthetic-masked-account",
        "synthetic-account",
    ] {
        assert!(!exported.contains(private));
    }
}
#[test]
fn finance_部门和项目字段可缺失() {
    for display in [
        Some(json!(123)),
        Some(json!({"example": "合成对象"})),
        Some(json!("")),
        Some(json!(" \t\n")),
        Some(json!(null)),
        None,
    ] {
        let mut row = json!({"lsh":"synthetic-income","je":12.34});
        if let Some(display) = display {
            for key in ["bmmc", "xmbh", "xmmc"] {
                row[key] = display.clone();
            }
        }
        let entry = parser::income(&row).unwrap();
        assert_eq!(entry.department, None);
        assert_eq!(entry.project_code, None);
        assert_eq!(entry.project_name, None);
        assert_eq!(entry.amount_cents, Some(1234));
    }
}
#[test]
fn finance_旧缓存缺部门和项目字段仍可读取() {
    let old: crate::domain::FinanceIncome = serde_json::from_value(json!({
        "id":"synthetic-income",
        "project":"旧发放项目",
        "description":"旧摘要",
        "amountCents":100,
        "taxCents":0,
        "paidCents":100,
        "taxRate":null,
        "recordedDate":"2026-01-01",
        "year":"2026",
        "month":"01"
    }))
    .unwrap();
    assert_eq!(old.project.as_deref(), Some("旧发放项目"));
    assert_eq!(old.department, None);
    assert_eq!(old.project_code, None);
    assert_eq!(old.project_name, None);
}

use crate::domain::ConnectionMode;
use crate::ports::{HttpRequest, HttpResponse, HttpTransport};
use crate::runtime::ClientRuntime;
use crate::session::FileSessionStore;
use std::sync::{Arc, Mutex};

#[derive(Clone, Copy)]
enum PageFault {
    EmptySecond,
    Duplicate,
    RnSkipped,
}

#[derive(Default)]
struct Scenario {
    requests: Vec<HttpRequest>,
    income_fault: Option<PageFault>,
    reimbursement_fault: Option<PageFault>,
    reimbursement_total_101: bool,
    unauthorized: usize,
    logins: usize,
    redirect: Option<(&'static str, &'static str)>,
    response: Option<(&'static str, u16, &'static str)>,
}
impl Scenario {
    fn income_page(&mut self, request: &HttpRequest, response: &mut HttpResponse) {
        assert_eq!(
            request.headers.get("Authorization").unwrap(),
            "Bearer fixture-token"
        );
        let query: serde_json::Value = serde_json::from_slice(&request.body).unwrap();
        assert_eq!(query["userId"], "SYNTHETIC");
        assert_eq!(query["limit"], 100);
        if self.unauthorized > 0 {
            self.unauthorized -= 1;
            response.status = 401;
            return;
        }
        let page = query["currentPage"].as_u64().unwrap();
        let rows = if page == 2 && matches!(self.income_fault, Some(PageFault::EmptySecond)) {
            json!([])
        } else {
            let duplicate = matches!(self.income_fault, Some(PageFault::Duplicate));
            json!([{"lsh":if duplicate {"1".into()}else{page.to_string()},"je":100,"sfje":0,"yhzh":"不得投影"}])
        };
        response.body = json!({"code":200,"data":{"mx":rows,"total":2}})
            .to_string()
            .into_bytes();
    }

    fn private_reimbursement_page(&mut self, request: &HttpRequest, response: &mut HttpResponse) {
        assert_eq!(
            request.headers.get("Authorization").unwrap(),
            "Bearer fixture-token"
        );
        assert_eq!(
            request.headers.get("Content-Type").unwrap(),
            "application/json"
        );
        let query: serde_json::Value = serde_json::from_slice(&request.body).unwrap();
        assert_eq!(query["pageId"], "X122102");
        assert_eq!(query["moduleId"], "1");
        assert_eq!(query["groupId"], "1");
        assert_eq!(query["startDate"], "");
        assert_eq!(query["endDate"], "");
        assert_eq!(query["symbol"], ">=");
        assert_eq!(query["je"], 0);
        assert_eq!(query["jyzt"], "");
        assert_eq!(query["jyztmc"], "");
        assert_eq!(query["lkdw"], "");
        assert_eq!(query["limit"], 100);
        if self.unauthorized > 0 {
            self.unauthorized -= 1;
            response.status = 401;
            return;
        }
        let page = query["currentPage"].as_u64().unwrap();
        let rows = if self.reimbursement_total_101 {
            let range = if page == 1 { 1..=100 } else { 101..=101 };
            serde_json::Value::Array(
                range
                    .map(|idx| {
                        // 模拟同凭证拆两条分录（idx 1 与 2 共享 pznm）及跨年记录
                        let pznm = if idx <= 2 {
                            "SHARED-PZNM".to_owned()
                        } else {
                            format!("PZ-{idx}")
                        };
                        let flbh = if idx == 2 { "2" } else { "1" };
                        let year = if idx == 101 { "2019" } else { "2026" };
                        json!({
                            "lybh": "01",
                            "pznm": pznm,
                            "flbh": flbh,
                            "fflsh": null,
                            "rn": idx.to_string(),
                            "rq": format!("{year}-10-20"),
                            "tm": "10:00:00",
                            "pzbh": "0113932",
                            "bz": "合成报销摘要",
                            "je": 169.00,
                            "dfdw": "合成单位",
                            "dfzh": "不得投影账号",
                            "dfyh": if idx % 2 == 0 { serde_json::Value::Null } else { json!("合成银行") },
                            "status": if idx == 101 { "5" } else { "6" },
                            "statustext": if idx == 101 { "失败" } else { "成功" },
                            "cn": "不得投影出纳",
                            "picid": "不得投影附件",
                            "tableCount": 101
                        })
                    })
                    .collect(),
            )
        } else if page == 2 && matches!(self.reimbursement_fault, Some(PageFault::EmptySecond)) {
            json!([])
        } else {
            let rn = match (page, self.reimbursement_fault) {
                (2, Some(PageFault::Duplicate)) => "1".to_owned(),
                (2, Some(PageFault::RnSkipped)) => "3".to_owned(),
                _ => page.to_string(),
            };
            // 第 1、2 页故意共享同一个 pznm、通过不同 flbh 区分同凭证多笔分录
            json!([{
                "lybh": "01",
                "pznm": "SHARED-VOUCHER",
                "flbh": page.to_string(),
                "fflsh": null,
                "rn": rn,
                "rq": if page == 1 { "2026-10-20" } else { "2024-03-15" },
                "tm": "12:00:00",
                "pzbh": "0113932",
                "bz": "合成报销摘要",
                "je": 169.00,
                "dfdw": "合成单位",
                "dfzh": "不得投影账号",
                "dfyh": "合成银行",
                "status": "6",
                "statustext": "成功",
                "cn": "不得投影出纳",
                "picid": "不得投影附件",
                "tableCount": 2
            }])
        };
        response.body = json!({
            "code":200,
            "data":{
                "bxkdsList":rows,
                "bxkdsSum":{"tableCount":0,"je":0}
            }
        })
        .to_string()
        .into_bytes();
    }
}

fn transport(shared: Arc<Mutex<Scenario>>) -> impl HttpTransport + Clone {
    FnTransport(move |r: HttpRequest| {
        #[cfg(feature = "test-support")]
        if let Some(ticket) = crate::facade::testing::sso_fixture_ticket(&r) {
            return Ok(ticket);
        }
        let direct = crate::connection::from_webvpn_url(&r.url)?;
        let u = url::Url::parse(&direct).unwrap();
        let mut s = shared.lock().unwrap();
        s.requests.push(r.clone());
        let mut response = HttpResponse {
            status: 200,
            headers: std::collections::BTreeMap::default(),
            body: vec![],
            final_url: r.url.clone(),
        };
        if let Some((path, status, body)) = s.response
            && u.path() == path
        {
            response.status = status;
            response.body = body.as_bytes().to_vec();
            return Ok(response);
        }
        if let Some((path, location)) = s.redirect
            && u.path() == path
        {
            response.status = 302;
            response
                .headers
                .insert("Location".into(), vec![location.into()]);
            return Ok(response);
        }
        let location = match u.path() {
            "/serviceValidate" => {
                response.body =
                    br#"{"user":"synthetic","attributes":{"employeeNumber":["synthetic"]}}"#
                        .to_vec();
                None
            }
            "/login" => {
                assert_eq!(
                    u.query_pairs().find(|(k, _)| k == "service").unwrap().1,
                    "http://icw.buaa.edu.cn/checkbuaa.aspx"
                );
                Some("http://icw.buaa.edu.cn/checkbuaa.aspx?ticket=synthetic")
            }
            "/checkbuaa.aspx" => Some("/Newindex.aspx"),
            "/Newindex.aspx" => None,
            "/jump.aspx" => Some(
                "https://chaxun.icw.buaa.edu.cn/gxzhcxzhb/login?Userid=SYNTHETIC&Cypt=fixture&Stamp=1",
            ),
            "/api-zhcx/login" => {
                s.logins += 1;
                assert_eq!(
                    String::from_utf8(r.body.clone()).unwrap(),
                    "username=SYNTHETIC&password=fixture&yzm=yzm&stamp=1"
                );
                response.body = json!({"code":200,"data":{"token":"fixture-token"}})
                    .to_string()
                    .into_bytes();
                None
            }
            "/api-zhcx/getStudentSRCX" => {
                s.income_page(&r, &mut response);
                None
            }
            "/api-zhcx/bxkxx/getBxkdsList" => {
                s.private_reimbursement_page(&r, &mut response);
                None
            }
            _ => panic!("未知请求路径"),
        };
        if let Some(l) = location {
            response.status = 302;
            response.headers.insert(
                "Location".into(),
                vec![
                    if r.url.starts_with("https://d.buaa.edu.cn/") && l == "/Newindex.aspx" {
                        crate::connection::to_webvpn_url("https://icw.buaa.edu.cn/Newindex.aspx")
                            .unwrap()
                            .trim_start_matches("https://d.buaa.edu.cn")
                            .to_owned()
                    } else {
                        l.into()
                    },
                ],
            );
        }
        Ok(response)
    })
}
fn fixture(
    mode: ConnectionMode,
    scenario: Scenario,
) -> (
    ClientRuntime,
    Arc<Mutex<Scenario>>,
    ubaa_test_support::TestTempDir,
) {
    let root = ubaa_test_support::test_temp_dir("ubaa_core_features_finance").unwrap();
    let store = FileSessionStore::new(&root).unwrap();
    let version = store.load_dual_versioned().unwrap();
    store
        .compare_exchange_dual(
            version.revision,
            Some(&{
                let slot = crate::session::RouteSessionSnapshot {
                    cookies: vec![],
                    authenticated_at: 1000,
                    last_activity: 1001,
                };
                match mode {
                    ConnectionMode::Direct => {
                        crate::session::DualSessionSnapshot::new(Some(slot), None)
                    }
                    ConnectionMode::WebVpn => {
                        crate::session::DualSessionSnapshot::new(None, Some(slot))
                    }
                }
            }),
        )
        .unwrap();
    let state = Arc::new(Mutex::new(scenario));
    (
        ClientRuntime::new(mode, transport(state.clone()), store).unwrap(),
        state,
        root,
    )
}
#[tokio::test]
async fn finance_双路线分页与失效重建保持请求合同() {
    for mode in [ConnectionMode::Direct, ConnectionMode::WebVpn] {
        let (mut runtime, state, _root) = fixture(
            mode,
            Scenario {
                unauthorized: 1,
                ..Default::default()
            },
        );
        let result = super::incomes(&mut runtime).await.unwrap();
        assert_eq!(result.total, 2);
        assert_eq!(result.entries[0].paid_cents, Some(0));
        assert!(!serde_json::to_string(&result).unwrap().contains("不得投影"));
        let s = state.lock().unwrap();
        assert_eq!(s.logins, 2);
        if mode == ConnectionMode::WebVpn {
            assert!(
                s.requests
                    .iter()
                    .all(|r| r.url.starts_with("https://d.buaa.edu.cn/"))
            );
        }
        assert!(s.requests.iter().all(|r| r.url.starts_with("https://")));
    }
}
#[tokio::test]
async fn finance_报销款双路线全历史分页与认证恢复保持请求合同() {
    for mode in [ConnectionMode::Direct, ConnectionMode::WebVpn] {
        let (mut runtime, state, _root) = fixture(
            mode,
            Scenario {
                unauthorized: 1,
                reimbursement_total_101: true,
                ..Default::default()
            },
        );
        let result = super::private_reimbursements(&mut runtime).await.unwrap();
        assert_eq!(result.total, 101);
        assert_eq!(result.entries.len(), 101);
        assert_eq!(result.entries[0].id, "01:SHARED-PZNM:1:");
        assert_eq!(result.entries[1].id, "01:SHARED-PZNM:2:");
        assert_eq!(result.entries[0].balance_cents, Some(16900));
        assert_eq!(
            result.entries[100].voucher_date.as_deref(),
            Some("2019-10-20")
        );
        assert_eq!(
            result.entries[100].status,
            FinanceReimbursementStatus::Failed
        );
        assert_eq!(result.entries[100].status_text.as_deref(), Some("失败"));
        let exported = serde_json::to_string(&result).unwrap();
        assert!(!exported.contains("不得投影账号"));
        assert!(!exported.contains("不得投影附件"));
        assert!(!exported.contains("不得投影出纳"));
        let s = state.lock().unwrap();
        assert_eq!(s.logins, 2);
        if mode == ConnectionMode::WebVpn {
            assert!(
                s.requests
                    .iter()
                    .all(|r| r.url.starts_with("https://d.buaa.edu.cn/"))
            );
        }
        assert!(s.requests.iter().all(|r| r.url.starts_with("https://")));
    }
}
#[tokio::test]
async fn finance_报销款缺页行号越序和认证失败不发布结果() {
    for scenario in [
        Scenario {
            reimbursement_fault: Some(PageFault::EmptySecond),
            ..Default::default()
        },
        Scenario {
            reimbursement_fault: Some(PageFault::Duplicate),
            ..Default::default()
        },
        Scenario {
            reimbursement_fault: Some(PageFault::RnSkipped),
            ..Default::default()
        },
        Scenario {
            unauthorized: 2,
            ..Default::default()
        },
    ] {
        let (mut runtime, _, _root) = fixture(ConnectionMode::Direct, scenario);
        assert!(super::private_reimbursements(&mut runtime).await.is_err());
    }
}
#[tokio::test]
async fn finance_webvpn_网关要求登录时返回认证失效且不跟随跳转() {
    for path in ["/jump.aspx", "/api-zhcx/login", "/api-zhcx/getStudentSRCX"] {
        let (mut runtime, state, _root) = fixture(
            ConnectionMode::WebVpn,
            Scenario {
                redirect: Some((path, "https://d.buaa.edu.cn/login")),
                ..Default::default()
            },
        );
        let error = super::incomes(&mut runtime).await.unwrap_err();
        assert_eq!(error.code, crate::error::ErrorCode::AuthenticationRequired);
        assert!(error.is_main_session_invalidated());
        let state = state.lock().unwrap();
        assert_eq!(
            state
                .requests
                .iter()
                .filter(|r| url::Url::parse(&r.url).unwrap().path().ends_with(path))
                .count(),
            1,
            "网关要求登录时应交由主会话恢复"
        );
        assert!(
            state
                .requests
                .iter()
                .all(|request| { url::Url::parse(&request.url).unwrap().path() != "/login" })
        );
    }
}

#[tokio::test]
async fn finance_非网关登录跳转和直连跳转仍是协议错误() {
    for (mode, location) in [
        (ConnectionMode::WebVpn, "https://other.example/login"),
        (ConnectionMode::WebVpn, "https://d.buaa.edu.cn:8443/login"),
        (ConnectionMode::Direct, "https://d.buaa.edu.cn/login"),
    ] {
        let (mut runtime, _, _root) = fixture(
            mode,
            Scenario {
                redirect: Some(("/api-zhcx/getStudentSRCX", location)),
                ..Default::default()
            },
        );
        let error = super::incomes(&mut runtime).await.unwrap_err();
        assert_eq!(error.code, crate::error::ErrorCode::UpstreamChanged);
    }
}

#[test]
fn finance_意外重定向主机返回限流或服务错误仍报地址异常() {
    let (runtime, _, _root) = fixture(ConnectionMode::Direct, Scenario::default());
    let generation = runtime.feature_state().finance.generation();
    for status in [408, 429, 503] {
        let response = HttpResponse::new(status, "https://unexpected.example/outage", Vec::new());
        let error = super::auth::check_response(
            &runtime,
            &response,
            "https://chaxun.icw.buaa.edu.cn/api-zhcx/getStudentSRCX",
            generation,
        )
        .unwrap_err();
        assert_eq!(error.code, crate::error::ErrorCode::UpstreamChanged);
        assert!(!error.retryable);
        assert_eq!(
            error.diagnostic().reason.as_deref(),
            Some("final_url_unexpected")
        );
    }
}

#[tokio::test]
async fn finance_缺页重复及连续认证失败均不返回完整结果() {
    for scenario in [
        Scenario {
            income_fault: Some(PageFault::EmptySecond),
            ..Default::default()
        },
        Scenario {
            income_fault: Some(PageFault::Duplicate),
            ..Default::default()
        },
        Scenario {
            unauthorized: 2,
            ..Default::default()
        },
    ] {
        let (mut runtime, _, _root) = fixture(ConnectionMode::Direct, scenario);
        assert!(super::incomes(&mut runtime).await.is_err());
    }
}
#[cfg(feature = "test-support")]
#[tokio::test]
async fn finance_二次收入401淘汰财务令牌并保留主会话() {
    let (_, state, root) = fixture(
        ConnectionMode::Direct,
        Scenario {
            unauthorized: 2,
            ..Default::default()
        },
    );
    let store = FileSessionStore::new(&root).unwrap();
    let client = crate::facade::UbaaClient::with_routing(
        transport(state.clone()),
        transport(state.clone()),
        store.clone(),
        Some(crate::facade::ConnectionMode::Direct),
        crate::connection::SystemGatewayProbe,
    )
    .unwrap();
    let error = client.finance_incomes().await.unwrap_err();
    assert_eq!(
        error.error.code,
        crate::error::ErrorCode::AuthenticationRequired
    );
    assert!(store.load_dual().unwrap().unwrap().direct().is_some());
    assert!(client.finance_incomes().await.is_ok());
    assert_eq!(
        state
            .lock()
            .unwrap()
            .requests
            .iter()
            .filter(|request| url::Url::parse(&request.url).unwrap().path() == "/api-zhcx/login")
            .count(),
        3
    );
}

#[test]
fn finance_登录跳转拒绝外站且失效后不可回写() {
    assert!(
        super::auth::target("https://example.org/checkbuaa.aspx", ConnectionMode::Direct).is_err()
    );
    let state = crate::internal::route_state::CredentialState::default();
    let generation = state.generation();
    state.clear();
    assert!(!state.store_credential(
        generation,
        crate::internal::route_state::FinanceCredential {
            generation,
            user: "synthetic".into(),
            token: crate::domain::SecretValue::new("secret")
        }
    ));
}

#[tokio::test]
async fn finance_诊断区分门户票据登录和收入响应失败() {
    for (path, status, body, step, reason) in [
        ("/jump.aspx", 408, "", "response", "http_request_timeout"),
        (
            "/api-zhcx/getStudentSRCX",
            429,
            "",
            "response",
            "http_rate_limited",
        ),
        (
            "/jump.aspx",
            200,
            "private-ticket",
            "query_jump",
            "jump_status_invalid",
        ),
        (
            "/api-zhcx/login",
            503,
            "private-login",
            "response",
            "http_server_error",
        ),
        (
            "/api-zhcx/login",
            200,
            r#"{"code":200,"data":{"token":null,"name":"private-login"}}"#,
            "query_login",
            "token_null",
        ),
        (
            "/api-zhcx/getStudentSRCX",
            503,
            "private-http",
            "response",
            "http_server_error",
        ),
        (
            "/api-zhcx/getStudentSRCX",
            200,
            "<html>统一身份认证 private-login</html>",
            "income_page",
            "json_invalid",
        ),
        (
            "/api-zhcx/getStudentSRCX",
            200,
            r#"{"code":500,"data":"private-business"}"#,
            "income_page",
            "business_rejected",
        ),
        (
            "/api-zhcx/getStudentSRCX",
            200,
            r#"{"code":200,"data":[]}"#,
            "income_page",
            "data_type_invalid",
        ),
    ] {
        for mode in [ConnectionMode::Direct, ConnectionMode::WebVpn] {
            let (mut runtime, _, _root) = fixture(
                mode,
                Scenario {
                    response: Some((path, status, body)),
                    ..Default::default()
                },
            );
            let error = super::incomes(&mut runtime).await.unwrap_err();
            let diagnostic = error.diagnostic();
            if matches!(status, 408 | 429 | 503) {
                assert_eq!(error.code, crate::error::ErrorCode::UpstreamUnavailable);
                assert!(error.retryable);
            }
            assert_eq!(diagnostic.reason.as_deref(), Some(reason));
            assert_eq!(diagnostic.status, Some(status));
            assert!(
                diagnostic
                    .stage
                    .as_deref()
                    .is_some_and(|stage| stage.starts_with(step))
            );
            assert_eq!(diagnostic.response_bytes, Some(body.len() as u64));
            let exported = diagnostic.to_json().unwrap();
            assert!(!exported.contains("private-"));
            assert!(!exported.contains("fixture-token"));
            assert!(!exported.contains("SYNTHETIC"));
        }
    }
}

#[test]
fn finance_诊断区分字段和金额的具体条件() {
    for (value, reason) in [
        (
            json!({"lsh":"private-id","je":"private-money"}),
            "je_type_invalid",
        ),
        (json!({"lsh":"private-id","se":0.001}), "se_format_invalid"),
        (
            json!({"lsh":"private-id","sfje":"private-money"}),
            "sfje_type_invalid",
        ),
        (
            json!({"lsh":"private-id","ffxmmc":false}),
            "ffxmmc_type_invalid",
        ),
        (json!({"je":1}), "lsh_missing"),
        (json!({"lsh":null,"je":1}), "lsh_null"),
        (json!({"lsh":"","je":1}), "lsh_empty"),
    ] {
        let error = parser::income(&value).unwrap_err();
        let diagnostic = error.diagnostic();
        assert_eq!(diagnostic.stage.as_deref(), Some("income_fields"));
        assert_eq!(diagnostic.reason.as_deref(), Some(reason));
        let exported = diagnostic.to_json().unwrap();
        assert!(!exported.contains("private-"));
        assert!(
            diagnostic
                .source
                .starts_with("crates/ubaa_core/src/features/finance/parser.rs:")
        );
    }
}

#[tokio::test]
async fn finance_诊断区分分页缺页与重复记录() {
    for (scenario, reason) in [
        (
            Scenario {
                income_fault: Some(PageFault::EmptySecond),
                ..Default::default()
            },
            "page_incomplete",
        ),
        (
            Scenario {
                income_fault: Some(PageFault::Duplicate),
                ..Default::default()
            },
            "record_duplicate",
        ),
    ] {
        let (mut runtime, _, _root) = fixture(ConnectionMode::Direct, scenario);
        let error = super::incomes(&mut runtime).await.unwrap_err();
        assert_eq!(
            error.diagnostic().stage.as_deref(),
            Some("income_pagination")
        );
        assert_eq!(error.diagnostic().reason.as_deref(), Some(reason));
        assert!(
            error
                .diagnostic()
                .source
                .starts_with("crates/ubaa_core/src/features/finance/mod.rs:")
        );
        assert!(error.diagnostic().to_json().is_some());
    }
}

#[test]
fn finance_加密快照跨路线复用且失败保留旧值() {
    use crate::cache::{
        CacheKey, CacheLimits, CachePayload, CacheQuery, CacheScope, OfflineRepository,
    };
    let root = ubaa_test_support::test_temp_dir("ubaa_core_features_finance").unwrap();
    let mut repo = OfflineRepository::open(
        &root,
        "0123456789abcdef0123456789abcdef",
        CacheKey::new([3; 32]),
        CacheLimits::default(),
    )
    .unwrap();
    let scope = CacheScope {
        route: ConnectionMode::Direct,
        query: CacheQuery::FinanceIncomes,
    };
    let fence = repo.begin_fence().unwrap();
    let data = crate::domain::FinanceIncomes {
        entries: vec![
            parser::income(&json!({"lsh":"synthetic-finance-id","je":12.34,"sfje":0})).unwrap(),
        ],
        total: 1,
    };
    let payload = CachePayload::FinanceIncomes(data);
    let _ = repo
        .commit_with_fence(
            &fence,
            &scope,
            payload.clone(),
            crate::cache::CacheObservation {
                source_at: 100,
                attempted_at: 100,
            },
            crate::cache::CacheWriteMode::ReplaceComplete,
        )
        .unwrap();
    let cross = CacheScope {
        route: ConnectionMode::WebVpn,
        ..scope.clone()
    };
    assert_eq!(repo.read(&cross, 101).unwrap().unwrap().payload, payload);
    let stale = repo.begin_fence().unwrap();
    let _ = repo
        .commit_with_fence(
            &stale,
            &scope,
            CachePayload::FinanceIncomes(crate::domain::FinanceIncomes {
                entries: Vec::new(),
                total: 0,
            }),
            crate::cache::CacheObservation {
                source_at: 103,
                attempted_at: 103,
            },
            crate::cache::CacheWriteMode::PreservePreviousIfIncomplete,
        )
        .unwrap();
    assert_eq!(repo.read(&cross, 104).unwrap().unwrap().payload, payload);
    for entry in std::fs::read_dir(&root).unwrap() {
        let path = entry.unwrap().path();
        if path.is_file() {
            assert!(
                !String::from_utf8_lossy(&std::fs::read(path).unwrap())
                    .contains("synthetic-finance-id")
            );
        }
    }
}

#[test]
fn finance_诊断区分包络字段金额和分页失败() {
    let malformed = parser::envelope(b"<html>private</html>", "income_response").unwrap_err();
    assert_eq!(
        malformed.diagnostic().reason.as_deref(),
        Some("json_invalid")
    );
    assert_eq!(
        malformed.diagnostic().response_kind.as_deref(),
        Some("html")
    );
    let code = parser::envelope(br#"{"code":503,"data":null}"#, "income_response").unwrap_err();
    assert_eq!(code.diagnostic().upstream_code, Some(503));
    assert_eq!(
        code.diagnostic().reason.as_deref(),
        Some("business_rejected")
    );
    let rows = parser::page(&json!({"mx":null,"total":0})).unwrap_err();
    let total = parser::page(&json!({"mx":[],"total":"PRIVATE"})).unwrap_err();
    assert_ne!(rows.diagnostic().reason, total.diagnostic().reason);
    assert_ne!(rows.diagnostic().source, total.diagnostic().source);
    let amount = parser::income(&json!({"lsh":"PRIVATE","je":"PRIVATE"})).unwrap_err();
    let tax = parser::income(&json!({"lsh":"PRIVATE","se":"PRIVATE"})).unwrap_err();
    assert_ne!(amount.diagnostic().reason, tax.diagnostic().reason);
    for error in [malformed, code, rows, total, amount, tax] {
        let text = error.diagnostic().to_json().unwrap();
        assert!(!text.contains("PRIVATE"));
        assert!(!text.contains("private"));
    }
}

#[cfg(feature = "test-support")]
#[tokio::test]
async fn 财务在线结果只承认本次加密仓储发布回执() {
    use crate::facade::{
        CacheError, CacheKey, CacheLimits, CachePublication, CacheQuery, OfflineCache, UbaaClient,
    };
    for (limits, expected) in [
        (None, Ok(None)),
        (
            Some(CacheLimits::default()),
            Ok(Some(CachePublication::Stored)),
        ),
        (
            Some(CacheLimits {
                soft_bytes: 1,
                hard_bytes: 1,
            }),
            Err(CacheError::Capacity),
        ),
    ] {
        let (_, state, root) = fixture(ConnectionMode::Direct, Scenario::default());
        let client = UbaaClient::with_routing(
            transport(state.clone()),
            transport(state),
            FileSessionStore::new(&root).unwrap(),
            Some(crate::facade::ConnectionMode::Direct),
            crate::connection::SystemGatewayProbe,
        )
        .unwrap();
        if let Some(limits) = limits {
            let cache = OfflineCache::open(
                &root,
                "0123456789abcdef0123456789abcdef",
                "synthetic",
                CacheKey::new([9; 32]),
                limits,
            )
            .unwrap();
            cache.activate().unwrap();
            client.bind_offline_cache(&cache).unwrap();
        }
        let read = client.finance_incomes_with_publication().await.unwrap();
        assert_eq!(read.data.incomes.total, 2);
        assert_eq!(read.data.publication, expected);
        let read = client
            .finance_private_reimbursements_with_publication()
            .await
            .unwrap();
        assert_eq!(read.data.reimbursements.total, 2);
        assert_eq!(read.data.publication, expected);
        if limits.is_some() {
            for query in [
                CacheQuery::FinanceIncomes,
                CacheQuery::FinancePrivateReimbursements,
            ] {
                assert_eq!(
                    client.read_cached_query(query).unwrap().is_some(),
                    expected == Ok(Some(CachePublication::Stored))
                );
            }
        }
    }
}

#[cfg(feature = "test-support")]
#[tokio::test]
async fn finance_报销款加密缓存独立落盘且跨路线复用() {
    use crate::facade::{
        CacheKey, CacheLimits, CachePayload, CacheQuery, OfflineCache, UbaaClient,
    };
    let (_, state, root) = fixture(ConnectionMode::Direct, Scenario::default());
    let client = UbaaClient::with_routing(
        transport(state.clone()),
        transport(state),
        FileSessionStore::new(&root).unwrap(),
        Some(crate::facade::ConnectionMode::Direct),
        crate::connection::SystemGatewayProbe,
    )
    .unwrap();
    let cache = OfflineCache::open(
        &root,
        "0123456789abcdef0123456789abcdef",
        "synthetic",
        CacheKey::new([7; 32]),
        CacheLimits::default(),
    )
    .unwrap();
    cache.activate().unwrap();
    client.bind_offline_cache(&cache).unwrap();

    let result = client.finance_private_reimbursements().await.unwrap();
    assert_eq!(result.data.total, 2);
    assert_eq!(result.data.entries.len(), 2);

    let cached = client
        .read_cached_query(CacheQuery::FinancePrivateReimbursements)
        .unwrap()
        .expect("报销款快照应已落盘");
    match cached.payload {
        CachePayload::FinancePrivateReimbursements(data) => {
            assert_eq!(data, result.data);
        }
        other => panic!("缓存负载类型错误: {other:?}"),
    }
    assert!(
        client
            .read_cached_query(CacheQuery::FinanceIncomes)
            .unwrap()
            .is_none(),
        "报销款缓存不应写入学生收入缓存键"
    );
}

#[cfg(feature = "test-support")]
mod concurrency;
