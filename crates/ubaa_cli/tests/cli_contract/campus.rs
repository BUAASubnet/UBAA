use super::common::{Cli, login::LoginTransport};
use serde_json::{Value, json};
use std::sync::{
    Arc,
    atomic::{AtomicUsize, Ordering::SeqCst},
};
use ubaa_core::facade::{
    self as core,
    testing::{HttpRequest, HttpResponse, HttpTransport, sso_fixture_ticket},
};

#[derive(Clone)]
pub(super) struct School<F>(pub F);
#[async_trait::async_trait]
impl<F> HttpTransport for School<F>
where
    F: Fn(&str, &HttpRequest) -> core::Result<HttpResponse> + Send + Sync,
{
    async fn execute(&self, r: HttpRequest) -> core::Result<HttpResponse> {
        if let Some(ticket) = sso_fixture_ticket(&r) {
            return Ok(ticket);
        }
        if r.url.contains("/serviceValidate?") {
            return LoginTransport::default().execute(r).await;
        }
        let path = r
            .url
            .split('?')
            .next()
            .unwrap()
            .splitn(4, '/')
            .nth(3)
            .unwrap_or("");
        (self.0)(path, &r)
    }
}
pub(super) fn reply(req: &HttpRequest, value: &Value) -> HttpResponse {
    HttpResponse::new(200, &req.url, value.to_string().into_bytes())
}
pub(super) fn redirect(req: &HttpRequest, location: &str) -> HttpResponse {
    let mut r = HttpResponse::new(302, &req.url, vec![]);
    r.headers.insert("Location".into(), vec![location.into()]);
    r
}
#[tokio::test]
async fn 博雅选退课与签到签退分别单发() {
    let calls = Arc::new(AtomicUsize::new(0));
    let sent = calls.clone();
    let transport = School(move |path: &str, r: &HttpRequest| {
        let stage = sent.load(SeqCst);
        let data = match path {
            "sscv/queryCourseById" if stage == 1 => {
                json!({"id":42,"courseName":"合成课程","courseStartDate":"2999-01-01 00:00:00","selected":true})
            }
            "sscv/queryCourseById" => {
                json!({
                    "id": 42,
                    "courseName": "合成课程",
                    "courseStartDate": "2999-01-01 00:00:00",
                    "courseSelectStartDate": "2000-01-01 00:00:00",
                    "courseSelectEndDate": "2999-01-01 00:00:00",
                    "courseCurrentCount": 1,
                    "courseMaxCount": 10,
                    "selected": false
                })
            }
            "sscv/cas/login" => {
                return Ok(HttpResponse::new(
                    302,
                    "https://bykc.buaa.edu.cn/cas-login?token=fixture-ticket",
                    vec![],
                ));
            }
            "sscv/getAllConfig" => {
                json!({
                    "semester": [{
                        "semesterStartDate": "2000-01-01 00:00:00",
                        "semesterEndDate": "2999-12-31 23:59:59"
                    }]
                })
            }
            "sscv/queryChosenCourse" => {
                let config = json!({
                    "signStartDate": "2000-01-01 00:00:00",
                    "signEndDate": "2999-12-31 23:59:59",
                    "signOutStartDate": "2000-01-01 00:00:00",
                    "signOutEndDate": "2999-12-31 23:59:59",
                    "signPointList": [{"lat": 39.9, "lng": 116.3, "radius": 100.0}]
                });
                json!({"courseList":[{"id":9,"checkin":0,"pass":0,"courseInfo":{"id":42,"courseName":"合成课程","courseSignConfig":config.to_string()}}]})
            }
            "sscv/choseCourse" | "sscv/delChosenCourse" | "sscv/signCourseByUser" => {
                assert_eq!(
                    path,
                    [
                        "sscv/choseCourse",
                        "sscv/delChosenCourse",
                        "sscv/signCourseByUser",
                        "sscv/signCourseByUser"
                    ][stage]
                );
                sent.fetch_add(1, SeqCst);
                json!({"message":"ok"})
            }
            _ => panic!("未登记的博雅路径 {path}"),
        };
        Ok(reply(r, &json!({"status":"0","data":data})))
    });
    let cli = Cli::new(transport).await;
    for (index, action) in ["select", "deselect", "sign-in", "sign-out"]
        .iter()
        .enumerate()
    {
        let result = cli.run(&["bykc", action, "--course-id", "42"], 0).await;
        assert!(result["data"]["message"].is_string());
        assert_eq!(calls.load(SeqCst), index + 1);
    }
}
#[tokio::test]
async fn 续借使用查询所得次数且只提交目标图书() {
    let posts = Arc::new(AtomicUsize::new(0));
    let writes = posts.clone();
    let transport = School(move |path: &str, r: &HttpRequest| {
        let data = match path {
            "meta-local/opac/users/loans" => {
                json!({
                    "currentPage": 1,
                    "pageSize": 20,
                    "total": 1,
                    "totalPage": 1,
                    "items": [{
                        "loanId": "loan-1",
                        "title": "合成书目",
                        "author": "合成作者",
                        "item": {"barCode": "bar-1"},
                        "location": "合成馆藏地",
                        "loanDate": "2026-11-01 09:30:00",
                        "dueDate": "2026-12-01 23:59:00",
                        "renewTimes": 1,
                        "loanStatus": "normal",
                        "loanType": "normal"
                    }]
                })
            }
            "meta-local/opac/users/loan_max_renew_times" => {
                json!({"items":[{"barCode":"bar-1","maxRenewTimes":3}]})
            }
            "meta-local/opac/users/batch_renew" => {
                assert_eq!(
                    serde_json::from_slice::<Value>(&r.body).unwrap(),
                    json!({"loanIds":["loan-1"],"source":1})
                );
                writes.fetch_add(1, SeqCst);
                Value::Null
            }
            _ => panic!("未登记的借阅路径 {path}"),
        };
        let mut res = reply(r, &json!({"code":0,"msg":null,"data":data}));
        if path.ends_with("/loans") {
            res.headers.insert(
                "Set-Cookie".into(),
                vec!["meta-opac.session=fixture-loan; Path=/meta-local; Secure; HttpOnly".into()],
            );
        }
        Ok(res)
    });
    let cli = Cli::new(transport).await;
    let loans = cli.run(&["library", "loans", "--route", "direct"], 0).await;
    assert_eq!(loans["data"]["total"], 1);
    assert!(loans.get("meta").is_none());
    let result = cli
        .run(
            &[
                "library",
                "renew",
                "--loan-id",
                "loan-1",
                "--expected-route",
                "direct",
            ],
            0,
        )
        .await;
    assert_eq!(result["data"]["success"], true);
    assert_eq!(posts.load(SeqCst), 1);
}
#[tokio::test]
async fn 阳光打卡只上传并引用一次照片() {
    let calls = Arc::new(AtomicUsize::new(0));
    let writes = calls.clone();
    let cli = Cli::new(School(move |path: &str, r: &HttpRequest| {
        let result = match path {
            "uc/api/oauth/index" => {
                return Ok(HttpResponse::new(
                    200,
                    "https://ygdk.buaa.edu.cn/#/home?code=code-safe",
                    vec![],
                ));
            }
            "api/Front/Clockin/User/campusAppLogin" => json!({"uid":7,"token":"tok"}),
            "api/Front/Clockin/Classify/getList" => {
                json!({"list":[{"classify_id":1,"name":"阳光体育"}]})
            }
            "api/Front/Clockin/Item/getList" => json!({"list":[{"item_id":2,"name":"跑步"}]}),
            "api/Front/Clockin/Clockin/getCount" => {
                json!({"term_good_count_show":1,"week_count":1,"month_count":1,"day_count":1})
            }
            "api/Front/Clockin/Term/get" => json!({"term_id":9,"name":"合成学期"}),
            "api/Front/Upload/File/post" => {
                assert_eq!(writes.fetch_add(1, SeqCst), 0);
                json!({"file_name":"uploaded.jpg"})
            }
            "api/Front/Clockin/Clockin/clockin" => {
                assert_eq!(writes.fetch_add(1, SeqCst), 1);
                assert!(String::from_utf8_lossy(&r.body).contains("uploaded.jpg"));
                json!({"record_id":8})
            }
            _ => panic!("未登记的打卡路径 {path}"),
        };
        Ok(reply(r, &json!({"code":1,"result":result})))
    }))
    .await;
    let file = cli.ctx.root().join("p.jpg");
    std::fs::write(&file, b"JPEG").unwrap();
    let result = cli
        .run(
            &[
                "ygdk",
                "submit",
                "--classify-id",
                "1",
                "--item-id",
                "2",
                "--start-time",
                "2026-04-01 08:00",
                "--end-time",
                "2026-04-01 09:00",
                "--photo-path",
                file.to_str().unwrap(),
            ],
            0,
        )
        .await;
    assert_eq!(result["data"]["recordId"], 8);
    assert_eq!(calls.load(SeqCst), 2);
}
#[tokio::test]
async fn 关注诉求回读状态且相同目标不重复切换() {
    let posts = Arc::new(AtomicUsize::new(0));
    let writes = posts.clone();
    let transport = School(move |path: &str, r: &HttpRequest| {
        match path {
            "login" => {
                return Ok(redirect(
                    r,
                    "http://i.buaa.edu.cn/api/authLogin?ticket=fixture-ticket",
                ));
            }
            "api/authLogin" => {
                return Ok(redirect(
                    r,
                    "https://i.buaa.edu.cn/web/#/login?type=0&token=fixture-token",
                ));
            }
            "api/appeal_follow/42" => {
                writes.fetch_add(1, SeqCst);
            }
            "api/appeal/42" => {}
            _ => panic!("未登记的诉求路径 {path}"),
        }
        Ok(reply(
            r,
            &json!({"code":20000,"success":true,"data":{"id":42,"content":"测试诉求","is_follow":writes.load(SeqCst),"is_praise":0}}),
        ))
    });
    let cli = Cli::new(transport).await;
    for _ in 0..2 {
        let value = cli
            .run(
                &[
                    "ihome",
                    "react",
                    "--id",
                    "42",
                    "--reaction",
                    "follow",
                    "--enabled",
                ],
                0,
            )
            .await;
        assert_eq!(value["data"]["is_followed"], true);
    }
    assert_eq!(posts.load(SeqCst), 1);
}
#[tokio::test]
async fn 报修从入口页面读取校区目录() {
    let cli = Cli::new(School(|path: &str, r: &HttpRequest| match path {
        "Buaa/BuaaIndex.aspx" => Ok(HttpResponse::new(
            200,
            "https://repair.buaa.edu.cn/Buaa/BuaaIndex.aspx?source=autologin&pn=fixture-pn",
            b"<a href='/Buaa/FwList.aspx?source=autologin&pn=fixture-pn'>entry</a>".to_vec(),
        )),
        "Ajax/UserRequestService.ashx" => Ok(reply(
            r,
            &json!({"Status":true,"obj":[{"ID":"1","Name":"合成校区"}]}),
        )),
        _ => panic!("未登记的报修路径 {path}"),
    }))
    .await;
    let result = cli.run(&["repair", "campuses"], 0).await;
    assert_eq!(result["data"][0]["name"], "合成校区");
}
#[tokio::test]
async fn 云打印文档页数合计与响应丢失时的单次请求() {
    for exit in [0, 5, 7] {
        let queries = Arc::new(AtomicUsize::new(0));
        let observed = queries.clone();
        let transport = School(move |path: &str, r: &HttpRequest| {
            let result = match path {
                "client/new/cprintPc/cprint.html" => Value::Null,
                "api/client/Auth/Check" => json!({"szLogonName":"TEST-0001"}),
                "api/client/PrintJob/Get" => {
                    observed.fetch_add(1, SeqCst);
                    if exit == 7 {
                        let guard = core::AccountFence::new(1);
                        guard.revoke();
                        return Err(guard.check().unwrap_err());
                    }
                    if exit == 5 {
                        return Err(core::UbaaError::outcome_unknown("合成响应丢失"));
                    }
                    json!([{"dwJobId":8,"szJobName":"讲义","dwCreateDate":20_260_401,"dwCreateTime":120_000,"dwCopies":2,"szPaperDetail":"[{\"dwBWPages\":3,\"dwColorPages\":1}]"}])
                }
                _ => panic!("未登记的云打印路径 {path}"),
            };
            Ok(reply(r, &json!({"code":0,"result":result})))
        });
        let cli = Cli::new(transport).await;
        let result = cli.run(&["cloud-print", "documents"], exit).await;
        assert_eq!(queries.load(SeqCst), 1);
        if exit == 0 {
            assert_eq!(result["data"][0]["pages"], 4);
        } else {
            assert_eq!(result["error"]["retryable"], false);
            assert_eq!(result["error"]["outcomeUnknown"], exit == 5);
        }
    }
}
#[tokio::test]
async fn 扫码签到拒绝无效码且缺少原生凭据时不发送() {
    let cli = Cli::new(LoginTransport::default()).await;
    cli.run(&["signin", "scan", "--qr-content", "bad"], 2).await;
    let image = concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../../fixtures/signin/scan-qr.png"
    );
    let decoded = cli
        .run(&["signin", "decode-qr", "--image-path", image], 0)
        .await;
    assert_eq!(decoded["data"]["course_id"], "class-fixture");
    let result = cli.run(&["signin", "scan", "--image-path", image], 3).await;
    assert_eq!(result["error"]["code"], "auth_required");
    assert_eq!(result["error"]["retryable"], false);
}
