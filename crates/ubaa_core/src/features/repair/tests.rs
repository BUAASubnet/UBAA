use super::parser;
use crate::domain::{RepairKind, RepairPhotoUpload};
use crate::features::repair::image::normalize_upload_photos;
use crate::ports::{HttpMethod, HttpRequest};
use crate::runtime::ClientRuntime;
use crate::session::EncryptedFileSessionStore;
use image::ImageEncoder as _;
use std::sync::{Arc, Mutex};

fn client_runtime(
    transport: impl crate::ports::HttpTransport + 'static,
) -> (ubaa_test_support::TestTempDir, ClientRuntime) {
    let dir = ubaa_test_support::test_temp_dir("repair-fixture").unwrap();
    let store = EncryptedFileSessionStore::fixture(&dir).unwrap();
    let version = store.versioned_routes().unwrap();
    let slot = crate::session::RouteSessionSnapshot {
        cookies: vec![],
        authenticated_at: 1000,
        last_activity: 1001,
    };
    store
        .replace_routes(
            version.revision,
            Some(&crate::session::RouteSessions::new(Some(slot), None)),
        )
        .unwrap();
    let runtime =
        ClientRuntime::new(crate::domain::ConnectionMode::Direct, transport, store).unwrap();
    (dir, runtime)
}

fn html(body: &str) -> Vec<u8> {
    body.as_bytes().to_vec()
}

fn response(_request: &HttpRequest, path: &str, body: Vec<u8>) -> crate::ports::HttpResponse {
    let base = "https://repair.buaa.edu.cn";
    crate::ports::HttpResponse::new(
        200,
        format!("{base}{path}?source=autologin&pn=fixture-pn"),
        body,
    )
}

fn entry_request() -> impl Fn(&HttpRequest) -> bool {
    |request| {
        request
            .url
            .starts_with("https://repair.buaa.edu.cn/Buaa/BuaaIndex.aspx")
    }
}

const REPAIR_QUERY: &str = "<form><input type='hidden' name='__VIEWSTATE' value='fixture'>
    <input name='inpBeginDate'><input name='inpEndDate'>
    <input name='ctl00$content$btnQuery' type='submit' value='查询'>
    <input name='download' type='submit' value='下载'></form>";
const EMPTY_REPAIR: &str = "<div id='content_pnl_errorArea'>
    <span id='content_lblError'>没有您的服务申请记录</span></div>
    <div id='content_divList'><input type='submit' value='下载'></div>";
const WAITING: &str = r#"<div class='list_table'>
    <li class='subject'><div class='setWaitingColor'> 待受理&gt;</div></li>
    <li class='label'>服务内容</li><li>合成报修</li>
    <a onclick="GoViewProcess('fixture-id','fixture-bill')">详情</a>
    <div class='files'><a onclick="DownloadImage('fixture-photo')"><span class='file-name'>照片</span></a></div>
    </div>"#;
const FINISHED: &str = r#"<div class='list_table'>
    <li class='subject'><div class='setFinishedColor'>已完成&gt;</div></li>
    <li class='label'>服务内容</li><li>旧记录</li>
    <a onclick="GoViewProcess('old-id','old-bill')">详情</a></div>
    <ul class='comment-areat'><li><a onclick="GoComment('old-bill','client')">查看评价</a></li></ul>"#;

#[tokio::test]
async fn 报修查询带日期和查询按钮且空提示在列表外() {
    let transport = crate::facade::testing::FnTransport(move |request: HttpRequest| {
        if entry_request()(&request) {
            return Ok(response(
                &request,
                "/Buaa/BuaaIndex.aspx",
                html("<a href='/Buaa/FwList.aspx?source=autologin&pn=fixture-pn'>入口</a>"),
            ));
        }
        if request.url.contains("/Buaa/FwList.aspx") {
            if request.method == HttpMethod::Get {
                return Ok(response(&request, "/Buaa/FwList.aspx", html(REPAIR_QUERY)));
            }
            let pairs = url::form_urlencoded::parse(&request.body)
                .collect::<std::collections::BTreeMap<_, _>>();
            assert_eq!(pairs["__VIEWSTATE"], "fixture");
            assert_eq!(pairs["inpBeginDate"], "2026-01");
            assert_eq!(pairs["inpEndDate"], "2026-12");
            assert_eq!(pairs["ctl00$content$btnQuery"], "查询");
            assert!(!pairs.contains_key("download"));
            return Ok(response(&request, "/Buaa/FwList.aspx", html(EMPTY_REPAIR)));
        }
        panic!("意外路径: {}", request.url);
    });
    let (_dir, mut runtime) = client_runtime(transport);
    let page = super::read::list(
        &mut runtime,
        crate::domain::RepairListQuery {
            kind: RepairKind::Repair,
            start: "2026-01".into(),
            end: "2026-12".into(),
        },
    )
    .await
    .unwrap();
    assert_eq!(page.items, []);
}

#[test]
fn 仅明确的同类提示可判空且查询不能使用创建按钮() {
    let empty = "<div id='content_pnl_errorArea'><span id='content_lblError'>没有您的投诉建议信息！</span></div>";
    let page = parser::parse_list(empty, RepairKind::Request).unwrap();
    assert_eq!(page.items, []);
    assert!(parser::parse_list(empty, RepairKind::Repair).is_err());
    assert!(parser::parse_list("<div id='content_divList'></div>", RepairKind::Repair).is_err());
    let mixed = format!("{empty}<div id='content_divList'><div class='list_table'></div></div>");
    assert!(parser::parse_list(&mixed, RepairKind::Request).is_err());
    let query = crate::domain::RepairListQuery {
        kind: RepairKind::Request,
        start: "2026-01-01".into(),
        end: "2026-12-26".into(),
    };
    assert!(parser::parse_list_form("<form><input name='dtStart'><input name='dtEnd'><input name='ctl00$content$btnSubmit' type='submit' value='提交'></form>", &query, true).is_err());
}

#[tokio::test]
async fn 当月无报修记录时只创建一次并回读新增工单() {
    let writes = Arc::new(Mutex::new(0));
    let seen = Arc::clone(&writes);
    let transport = crate::facade::testing::FnTransport(move |request: HttpRequest| {
        let mut writes = seen.lock().unwrap();
        let path = url::Url::parse(&request.url).unwrap();
        let body = match (path.path(), request.method) {
            ("/Buaa/BuaaIndex.aspx", HttpMethod::Get) => return Ok(response(
                &request, path.path(), html("<a href='/Buaa/FwList.aspx?source=autologin&pn=fixture-pn'>入口</a>"),
            )),
            ("/Buaa/fwsq.aspx", HttpMethod::Get) => "<form>
                <input type='hidden' name='__VIEWSTATE' value='fixture'>
                <input type='hidden' id='hidlbl_houseId' name='ctl00$content$sevHeader$hidlbl_houseId'>
                <input name='inpDate'><input id='ddlorderTime' type='time'>
                <input type='hidden' name='ctl00$content$ddlTime'>
                <input name='ctl00$content$CampusName'><input name='ctl00$content$BuildID'>
                <input name='ctl00$content$inpPhone'><input name='ctl00$content$inpUnit'>
                <input name='ctl00$content$DetailAddress'><textarea name='ctl00$content$txtContent'></textarea>
                <input type='hidden' name='ctl00$content$hidWeiXinServerIds'>
                <input type='submit' name='ctl00$content$btnSubmit' value='提交'></form>",
            ("/Ajax/UserRequestService.ashx", HttpMethod::Post) => r#"{"Status":true,"obj":[{"ID":"1","Name":"合成目录"}]}"#,
            ("/Buaa/FwList.aspx", HttpMethod::Get) => REPAIR_QUERY,
            ("/Buaa/FwList.aspx", HttpMethod::Post) if *writes == 0 => EMPTY_REPAIR,
            ("/Buaa/fwsq.aspx", HttpMethod::Post) => {
                *writes += 1;
                ""
            }
            ("/Buaa/FwList.aspx", HttpMethod::Post) => &format!("<div id='content_divList'>{WAITING}</div>"),
            _ => panic!("意外请求"),
        };
        Ok(crate::ports::HttpResponse::new(
            200,
            request.url,
            html(body),
        ))
    });
    let (_dir, mut runtime) = client_runtime(transport);
    let input = crate::domain::RepairCreateInput {
        kind: RepairKind::Repair,
        campus_id: "1".into(),
        community_id: "1".into(),
        building_id: "1".into(),
        room: "合成房间".into(),
        phone: "00000000".into(),
        content: "合成报修".into(),
        appointment_date: None,
        appointment_time: None,
        unit: None,
        request_type: None,
        option_value: None,
        photos: vec![],
    };
    let created = super::write::create(&mut runtime, input).await.unwrap();
    assert_eq!(created.record.bill_no, "fixture-bill");
    assert_eq!(created.record.status, "待受理");
    assert_eq!(*writes.lock().unwrap(), 1);
}

fn mixed_records(calls: Arc<std::sync::atomic::AtomicUsize>) -> impl crate::ports::HttpTransport {
    crate::facade::testing::FnTransport(move |request: HttpRequest| {
        let url = url::Url::parse(&request.url).unwrap();
        if url.path() == "/Buaa/FwList.aspx" {
            calls.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
        }
        let pairs = url
            .query_pairs()
            .collect::<std::collections::BTreeMap<_, _>>();
        let body = match (url.path(), request.method) {
            ("/Buaa/BuaaIndex.aspx", HttpMethod::Get) => {
                return Ok(response(&request, url.path(), vec![]));
            }
            ("/Buaa/FwList.aspx", HttpMethod::Get) => html(REPAIR_QUERY),
            ("/Buaa/FwList.aspx", HttpMethod::Post) => html(&format!(
                "<div id='content_divList'>{WAITING}{FINISHED}</div>"
            )),
            ("/Ajax/UserRequestService.ashx", HttpMethod::Get)
                if pairs["BillId"] == "fixture-id" =>
            {
                html(r#"{"Status":false,"Message":"暂无服务处理进度"}"#)
            }
            ("/Ajax/UserRequestService.ashx", HttpMethod::Get) => {
                html(r#"{"Status":true,"obj":null}"#)
            }
            ("/Buaa/ProcessInfo.aspx", HttpMethod::Get) => {
                assert_eq!(pairs["BillId"], "old-id");
                assert_eq!(pairs["BillNo"], "old-bill");
                html("<div class='list_table'><li class='label'>内容</li><li>旧记录</li></div>
                      <div class='files'><a onclick=\"DownloadImage('detail-photo')\">照片</a></div>
                      <ul class='process-list'><li><div class='row-title'>已完成<br>合成时间</div></li></ul>")
            }
            ("/Buaa/ImageDownload.aspx", HttpMethod::Get) => {
                assert!(matches!(
                    pairs["fId"].as_ref(),
                    "fixture-photo" | "detail-photo"
                ));
                html("<img id='content_Image1' src='DownloadPhoto/fixture.jpg'>")
            }
            ("/Buaa/DownloadPhoto/fixture.jpg", HttpMethod::Get) => {
                assert!(url.query().is_none());
                let mut bytes = Vec::new();
                image::codecs::png::PngEncoder::new(&mut bytes)
                    .write_image(&[12, 34, 56], 1, 1, image::ExtendedColorType::Rgb8)
                    .unwrap();
                bytes
            }
            _ => panic!("意外请求"),
        };
        Ok(crate::ports::HttpResponse::new(200, request.url, body))
    })
}

#[tokio::test]
async fn 详情和照片复用同一查询的目标且清理后重新验证() {
    let lists = Arc::new(std::sync::atomic::AtomicUsize::new(0));
    let (_dir, mut runtime) = client_runtime(mixed_records(lists.clone()));
    let query = crate::domain::RepairListQuery {
        kind: RepairKind::Repair,
        start: "2026-01".into(),
        end: "2026-12".into(),
    };
    let page = super::read::list(&mut runtime, query.clone())
        .await
        .unwrap();
    let [pending, finished] = page.items.as_slice() else {
        panic!("两条记录都应保留")
    };
    assert_eq!(pending.review_target, None);
    assert_eq!(finished.review_label.as_deref(), Some("查看评价"));
    let detail = super::read::detail(
        &mut runtime,
        query.clone(),
        pending.bill_id.clone(),
        pending.bill_no.clone(),
    )
    .await
    .unwrap();
    assert_eq!(detail.progress, []);
    assert_eq!(detail.photos[0].file_id, "fixture-photo");
    let detail = super::read::detail(
        &mut runtime,
        query.clone(),
        finished.bill_id.clone(),
        finished.bill_no.clone(),
    )
    .await
    .unwrap();
    assert_eq!(detail.progress[0].stage, "已完成");
    for (record, file) in [(pending, &pending.photos[0]), (finished, &detail.photos[0])] {
        let photo = super::read::photo(
            &mut runtime,
            query.clone(),
            record.bill_id.clone(),
            record.bill_no.clone(),
            file.file_id.clone(),
        )
        .await
        .unwrap();
        assert_eq!(photo.content_type.as_deref(), Some("image/png"));
    }
    assert_eq!(lists.load(std::sync::atomic::Ordering::Relaxed), 2);

    runtime.feature_state().clear();
    super::read::detail(
        &mut runtime,
        query,
        pending.bill_id.clone(),
        pending.bill_no.clone(),
    )
    .await
    .unwrap();
    assert_eq!(lists.load(std::sync::atomic::Ordering::Relaxed), 4);
}

#[test]
fn 图片中转仅接受同源照片目录且未知错误不是空进度() {
    let page = url::Url::parse("https://repair.buaa.edu.cn/Buaa/ImageDownload.aspx").unwrap();
    for src in [
        "https://example.org/Buaa/DownloadPhoto/a.jpg",
        "DownloadPhoto/../a.jpg",
        "DownloadPhoto/nested/a.jpg",
        "DownloadPhoto/a.jpg?extra=1",
    ] {
        assert!(
            parser::photo_url(&format!("<img id='content_Image1' src='{src}'>"), &page).is_err()
        );
    }
    assert!(parser::has_progress(br#"{"Status":false,"Message":"unknown"}"#).is_err());
}

#[tokio::test]
async fn 诉求非空列表展示字段并保留评价目标() {
    let transport = crate::facade::testing::FnTransport(move |request: HttpRequest| {
        if entry_request()(&request) {
            return Ok(response(
                &request,
                "/Buaa/BuaaIndex.aspx",
                html("<a href='/Buaa/tsList.aspx?source=autologin&pn=fixture-pn'>入口</a>"),
            ));
        }
        if request.url.contains("/Buaa/tsList.aspx")
            && request.method == crate::ports::HttpMethod::Get
        {
            return Ok(response(
                &request,
                "/Buaa/tsList.aspx",
                html(
                    "<form><input type='hidden' name='__VIEWSTATE' value='fixture'>
                      <input name='dtStart'><input name='dtEnd'>
                      <input name='ctl00$content$btnSubmit' type='submit' value='查询'></form>",
                ),
            ));
        }
        if request.url.contains("/Buaa/tsList.aspx") {
            let pairs = url::form_urlencoded::parse(&request.body)
                .collect::<std::collections::BTreeMap<_, _>>();
            assert_eq!(pairs["dtStart"], "2026-11-26");
            assert_eq!(pairs["dtEnd"], "2026-12-26");
            assert_eq!(pairs["ctl00$content$btnSubmit"], "查询");
            return Ok(response(
                &request,
                "/Buaa/tsList.aspx",
                html(
                    "<form><input type='hidden' name='__VIEWSTATE' value='fixture'></form>\
                     <div id='content_divList'>\
                       <div class='list_table'>\
                         <li class='subject'><div class='setFinishedColor'>已处理</div></li>\
                         <ul class='top'><li class='label'>类别</li><li>建议</li></ul>\
                         <ul class='bottom'><li class='label'>提交时间</li><li>2026-12-01</li></ul>\
                         <table class='list-table-detail'><tr><td class='title'>内容</td><td class='detail'>合成内容</td></tr></table>\
                       </div>\
                       <ul class='comment-areat'><li><a onclick=\"GoComment('20261201.T000001','client-1')\">待评价</a></li></ul>\
                     </div>",
                ),
            ));
        }
        panic!("意外路径: {}", request.url);
    });
    let (_dir, mut runtime) = client_runtime(transport);
    let page = super::read::list(
        &mut runtime,
        crate::domain::RepairListQuery {
            kind: RepairKind::Request,
            start: "2026-11-26".into(),
            end: "2026-12-26".into(),
        },
    )
    .await
    .unwrap();
    assert_eq!(page.items.len(), 1);
    assert_eq!(page.items[0].status, "已处理");
    assert_eq!(page.items[0].fields[0].label, "类别");
    assert_eq!(page.items[0].fields.last().unwrap().value, "合成内容");
    assert_eq!(page.items[0].bill_no, "20261201.T000001");
    assert_eq!(
        page.items[0]
            .review_target
            .as_ref()
            .map(|target| target.client_code.as_str()),
        Some("client-1")
    );
}

#[test]
fn 诉求范围错误页不解释为空列表() {
    let Err(error) = parser::parse_list(
        "<form id='form1'>\
           <div id='content_pnl_Bills' class='listArea'>\
             <div id='content_pnl_errorArea' class='errorArea'>\
               <span id='content_lblError' class='error'>一次最多可查询12个月的历史记录，请重新选择日期！</span>\
             </div>\
           </div>\
         </form>",
        RepairKind::Request,
    ) else {
        panic!("范围错误页应返回错误");
    };
    assert_eq!(error.code, crate::error::ErrorCode::InvalidInput);
    assert_eq!(error.message, "咨询及诉求查询范围不能超过 12 个月");
}

#[test]
fn 无type的input不能当作提交按钮() {
    let form = parser::parse_form_page(
        "<form>\
         <input type='hidden' name='__VIEWSTATE' value='state'>\
         <input name='ctl00$content$btnSubmit' value='普通文本框'>\
         <span class='report option-report'>投诉</span>\
         <input name='inpDate'>\
         <input id='ddlorderTime' type='time'>\
         <input type='hidden' name='ctl00$content$ddlTime'>\
         <input id='hidlbl_houseId' type='hidden' name='ctl00$content$sevHeader$hidlbl_houseId' value='house'>\
         </form>",
    )
    .unwrap();
    assert_eq!(form.submit, parser::SubmitValue::Missing);
}

#[tokio::test]
async fn 诉求详情和照片在core直接拒绝() {
    let transport = crate::facade::testing::FnTransport(|request: HttpRequest| {
        panic!("不应发送网络请求: {}", request.url);
    });
    let (_dir, mut runtime) = client_runtime(transport);
    let query = crate::domain::RepairListQuery {
        kind: RepairKind::Request,
        start: "2026-11-26".into(),
        end: "2026-12-26".into(),
    };
    let error = super::read::detail(
        &mut runtime,
        query.clone(),
        "client-1".into(),
        "20261201.T000001".into(),
    )
    .await
    .unwrap_err();
    assert_eq!(error.code, crate::error::ErrorCode::InvalidInput);

    let error = super::read::photo(
        &mut runtime,
        query,
        "client-1".into(),
        "20261201.T000001".into(),
        "file-1".into(),
    )
    .await
    .unwrap_err();
    assert_eq!(error.code, crate::error::ErrorCode::InvalidInput);
}

#[test]
fn 报修预约日期范围和原生时间控件来自页面() {
    let form = parser::parse_appointment_form(
        "<form>\
         <input name='inpDate' readonly>\
         <input id='ddlorderTime' type='time'>\
         <input type='hidden' name='ctl00$content$ddlTime'>\
         <script>var mindate = '2026-12-26';</script>\
         </form>",
    )
    .unwrap();
    assert_eq!(form.min_date, "2026-12-26");
    assert_eq!(form.max_date, "2026-12-29");
}

#[test]
fn 诉求类型来自ajax目录并与表单select匹配() {
    let types = vec![
        crate::domain::RepairOption {
            id: "1".into(),
            name: "投诉".into(),
        },
        crate::domain::RepairOption {
            id: "2".into(),
            name: "建议".into(),
        },
    ];
    let form = parser::parse_request_form(
        "<form><select id='ProtestType' name='ctl00$content$ProtestType'></select>\
         <span class='report option-report'>投诉</span>\
         <span class='suggest option-suggest'>建议</span></form>",
        types,
    )
    .unwrap();
    assert_eq!(form.choices.len(), 2);
    assert_eq!(form.request_types[0].id, "1");
    assert_eq!(form.request_types[1].name, "建议");
}

#[test]
fn 无房间页面的隐藏房屋值保持不变且不覆盖() {
    let page = parser::parse_form_page(
        "<form>\
         <input id='hidlbl_houseId' type='hidden' name='ctl00$content$ddlHouse$hidlbl_houseId' value='server-empty'>\
         <input type='hidden' name='__VIEWSTATE' value='state'>\
         <input name='ctl00$content$CampusName' type='hidden'>\
         <input name='ctl00$content$BuildID' type='hidden'>\
         <input name='ctl00$content$HidProtestTypeNumber' type='hidden'>\
         <input name='ctl00$content$HidOptionValue' type='hidden'>\
         <input name='ctl00$content$inpPhone' type='text'>\
         <input name='ctl00$content$inpUnit' type='text'>\
         <input name='ctl00$content$DetailAddress' type='text'>\
         <textarea name='ctl00$content$txtContent'></textarea>\
         <input name='ctl00$content$hidWeiXinServerIds' type='hidden'>\
         <input name='ctl00$content$btnSubmit' type='submit' value='提交'>\
         </form>",
    )
    .unwrap();
    assert!(matches!(
        page.house,
        parser::HouseControl::Hidden(ref name)
            if name == "ctl00$content$ddlHouse$hidlbl_houseId"
    ));
    let hidden = page
        .hidden
        .iter()
        .find(|(key, _)| key == "ctl00$content$ddlHouse$hidlbl_houseId")
        .unwrap();
    assert_eq!(hidden.1, "server-empty");
}

#[test]
fn 类别选择只读取目标表单且缺失时拒绝() {
    let form = parser::parse_form_page(
        "<form id='first'>\
         <input type='hidden' name='__VIEWSTATE' value='first'>\
         <span class='report option-report'>投诉</span>\
         <span class='suggest option-suggest'>建议</span>\
         </form>\
         <form id='second'>\
         <input type='hidden' name='__VIEWSTATE' value='second'>\
         <span class='report option-report'>另一投诉</span>\
         </form>",
    )
    .unwrap();
    assert_eq!(form.choices.len(), 2);
    assert_eq!(form.choices[0].label, "投诉");
    assert_eq!(form.choices[1].label, "建议");

    let form = parser::parse_form_page(
        "<form>\
         <input type='hidden' name='__VIEWSTATE' value='first'>\
         </form>",
    )
    .unwrap();
    assert_eq!(form.choices, []);
}

#[test]
fn 上传照片输出jpeg_data_uri() {
    let mut bytes = Vec::new();
    image::codecs::png::PngEncoder::new(&mut bytes)
        .write_image(&[12, 34, 56], 1, 1, image::ExtendedColorType::Rgb8)
        .unwrap();
    let encoded = normalize_upload_photos(&[RepairPhotoUpload {
        bytes,
        file_name: "fixture.png".into(),
        mime_type: "image/png".into(),
    }])
    .unwrap();
    assert!(encoded.starts_with("data:image/jpeg;base64,"));
}

#[tokio::test]
async fn 照片下载返回200登录表单时请求主会话恢复() {
    let transport = crate::facade::testing::FnTransport(|request: HttpRequest| {
        let url = url::Url::parse(&request.url).unwrap();
        let body = match (url.path(), request.method) {
            ("/Buaa/BuaaIndex.aspx", HttpMethod::Get) => {
                return Ok(response(&request, url.path(), vec![]));
            }
            ("/Buaa/FwList.aspx", HttpMethod::Get) => html(REPAIR_QUERY),
            ("/Buaa/FwList.aspx", HttpMethod::Post) => {
                html(&format!("<div id='content_divList'>{WAITING}</div>"))
            }
            ("/Buaa/ImageDownload.aspx", HttpMethod::Get) => {
                html("<img id='content_Image1' src='DownloadPhoto/fixture.jpg'>")
            }
            ("/Buaa/DownloadPhoto/fixture.jpg", HttpMethod::Get) => {
                html("<form><input name='execution' value='fixture'></form>")
            }
            _ => panic!("意外请求"),
        };
        Ok(crate::ports::HttpResponse::new(200, request.url, body))
    });
    let (_dir, mut runtime) = client_runtime(transport);
    let query = crate::domain::RepairListQuery {
        kind: RepairKind::Repair,
        start: "2026-01".into(),
        end: "2026-12".into(),
    };
    let error = super::read::photo(
        &mut runtime,
        query,
        "fixture-id".into(),
        "fixture-bill".into(),
        "fixture-photo".into(),
    )
    .await
    .unwrap_err();
    assert!(error.permits_primary_reauth());
}

#[tokio::test]
async fn 默认区间已有明确列表时跳过回发() {
    let transport = crate::facade::testing::FnTransport(|request: HttpRequest| {
        assert_eq!(request.method, HttpMethod::Get);
        let form = REPAIR_QUERY
            .replace("inpBeginDate'", "inpBeginDate' value='2026-01'")
            .replace("inpEndDate'", "inpEndDate' value='2026-12'");
        Ok(response(
            &request,
            "/Buaa/FwList.aspx",
            html(&format!("{form}{EMPTY_REPAIR}")),
        ))
    });
    let (_dir, mut runtime) = client_runtime(transport);
    let query = crate::domain::RepairListQuery {
        kind: RepairKind::Repair,
        start: "2026-01".into(),
        end: "2026-12".into(),
    };
    let page = super::read::fetch_list_with_pn(&mut runtime, &query, "fixture-pn")
        .await
        .unwrap();
    assert_eq!(page.items, []);
}

#[tokio::test]
async fn 热会话只请求一次入口() {
    use crate::domain::ConnectionMode;
    for mode in [ConnectionMode::Direct, ConnectionMode::WebVpn] {
        let transport = crate::facade::testing::FnTransport(move |request: HttpRequest| {
            assert!(url::Url::parse(&request.url).unwrap().query().is_none());
            let location = match mode {
                ConnectionMode::Direct => "/Buaa/BuaaIndex.aspx?pn=fixture".to_owned(),
                ConnectionMode::WebVpn => crate::connection::to_webvpn_url(
                    "https://repair.buaa.edu.cn/Buaa/BuaaIndex.aspx?pn=fixture",
                )
                .unwrap(),
            };
            let mut reply = crate::ports::HttpResponse::new(302, request.url, vec![]);
            reply.headers.insert("Location".into(), vec![location]);
            Ok(reply)
        });
        let dir = ubaa_test_support::test_temp_dir("repair-entry").unwrap();
        let store = EncryptedFileSessionStore::fixture(&dir).unwrap();
        let slot = crate::session::RouteSessionSnapshot {
            cookies: vec![],
            authenticated_at: 1000,
            last_activity: 1001,
        };
        store
            .save_routes(&crate::session::RouteSessions::new(
                Some(slot.clone()),
                Some(slot),
            ))
            .unwrap();
        let mut runtime = ClientRuntime::new(mode, transport, store).unwrap();
        assert_eq!(
            super::http::fresh_entry(&mut runtime).await.unwrap(),
            "fixture"
        );
    }
}

#[tokio::test]
async fn 入口含票据时仍跟随并识别登录页() {
    let transport = crate::facade::testing::FnTransport(|request: HttpRequest| {
        if entry_request()(&request) && !request.url.contains('?') {
            let mut reply = crate::ports::HttpResponse::new(302, request.url, vec![]);
            reply.headers.insert(
                "Location".into(),
                vec!["/Buaa/BuaaIndex.aspx?pn=fixture&ticket=fixture".into()],
            );
            return Ok(reply);
        }
        Ok(crate::ports::HttpResponse::new(
            200,
            request.url,
            html("请先进行客户认证！"),
        ))
    });
    let (_dir, mut runtime) = client_runtime(transport);
    assert!(
        super::http::fresh_entry(&mut runtime)
            .await
            .unwrap_err()
            .is_business_authentication()
    );
}
