use super::common::{Cli, login::LoginTransport};
use serde_json::json;
use std::sync::{
    Arc,
    atomic::{AtomicUsize, Ordering::SeqCst},
};
use ubaa_core::facade::{
    self as core,
    testing::{HttpMethod, HttpRequest, HttpResponse, HttpTransport},
};

#[derive(Clone, Default)]
struct Assignment(Arc<AtomicUsize>);
#[async_trait::async_trait]
impl HttpTransport for Assignment {
    async fn execute(&self, req: HttpRequest) -> core::Result<HttpResponse> {
        let Some(path) = req.url.strip_prefix("https://spoc.buaa.edu.cn/") else {
            return LoginTransport::default().execute(req).await;
        };
        let body = match path {
            "spocnewht/cas" => {
                let mut r = HttpResponse::new(302, req.url, vec![]);
                r.headers.insert(
                    "Location".into(),
                    vec!["https://spoc.buaa.edu.cn/spocnew/cas?token=fixture".into()],
                );
                return Ok(r);
            }
            "spocnewht/sys/casLogin" => json!({"code":200,"content":{"jsdm":"01"}}),
            "spocnewht/inco/ht/queryOne" => json!({"code":200,"content":{"mrxq":"term"}}),
            "spocnewht/jxkj/queryKclb?kcmc=&xnxq=term" => {
                json!({"code":200,"content":[{"kcid":"course","kcmc":"合成课","jw_kcdm":"FIX0000001"}]})
            }
            "spocnewht/inco/ht/queryListByPage" => {
                json!({"code":200,"content":{"list":[{"zyid":"work","zymc":"练习","sskcid":"course"}]}})
            }
            "spocnewht/kczy/queryKczyInfoByid?id=work" => {
                json!({
                    "code": 200,
                    "content": {
                        "id": "work",
                        "zymc": "练习",
                        "sskcid": "course",
                        "bhtjlx": "5",
                        "zylx": "1",
                        "xzwjlx": ".pdf",
                        "zyfjid": "fixture-attachment"
                    }
                })
            }
            "inco-filesystem/fileManagerSystem/queryFileById?wjid=fixture-attachment" => {
                json!({"wjysmc":"练习.zip","wjhzm":"zip","fileSize":"1MB"})
            }
            "spocnewht/kczy/queryXsSubmitKczyInfo?kczyid=work" => {
                if self.0.load(SeqCst) == 0 {
                    json!({"code":200,"content":null})
                } else {
                    json!({"code":200,"content":{"tjzt":"1","scwjid":"file","tjsj":"2026-01-02 10:00:00"}})
                }
            }
            p if p.starts_with("inco-filesystem/fileManagerSystem/uploadFile?") => {
                json!({"mc":true,"data":{"id":"file"}})
            }
            "spocnewht/kczy/submitKcz2" => {
                assert_eq!(req.method, HttpMethod::Post);
                self.0.fetch_add(1, SeqCst);
                json!({"code":200,"msg":"操作成功"})
            }
            _ => panic!("未登记的作业路径 {}", path.split('?').next().unwrap()),
        };
        Ok(HttpResponse::new(
            200,
            req.url,
            body.to_string().into_bytes(),
        ))
    }
}
#[tokio::test]
async fn 作业详情交付附件和提交目标并单发后核对() {
    let transport = Assignment::default();
    let cli = Cli::new(transport.clone()).await;
    let result = cli
        .run(&["spoc", "assignment", "show", "--id", "work"], 0)
        .await;
    let detail = &result["data"];
    assert_eq!(detail["attachment"]["file_id"], "fixture-attachment");
    assert_eq!(detail["attachment"]["file_name"], "练习.zip");
    let action = &detail["submit_action"];
    assert_eq!(action["course_id"], "course");
    let file = cli.ctx.root().join("work.pdf");
    std::fs::write(&file, b"abc").unwrap();
    let receipt = cli
        .run(
            &[
                "spoc",
                "assignment",
                "submit",
                "--assignment-id",
                action["assignment_id"].as_str().unwrap(),
                "--file-path",
                file.to_str().unwrap(),
            ],
            0,
        )
        .await;
    assert_eq!(receipt["data"]["file_id"], "file");
    assert_eq!(transport.0.load(SeqCst), 1);
}
