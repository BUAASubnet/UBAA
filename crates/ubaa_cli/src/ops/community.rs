//! iHome 诉求与随手拍报修、咨询及评价。
use super::{Empty, OpError, OpRegistry, OpSuccess, OperationContext};
use base64::{Engine, engine::general_purpose::STANDARD};
use schemars::JsonSchema;
use serde::{Deserialize, Serialize};
use std::{path::Path, sync::Arc};
use tokio::{
    fs::File,
    io::{AsyncReadExt, AsyncWriteExt},
};
use ubaa_core::facade::{
    ConnectionMode, IhomeAppeal, IhomeConfig, IhomeFilter, IhomeNotice, IhomePage, IhomeQuery,
    IhomeReaction, IhomeScope, RecoveryTarget, RepairAppointmentForm, RepairCreateInput,
    RepairCreated, RepairDetail, RepairImage, RepairKind, RepairListQuery, RepairOption,
    RepairPage, RepairPhotoUpload, RepairRequestForm, RepairReviewInput, RepairReviewTarget,
    RepairReviewView, RepairScores, Routed,
};

type Context = Arc<OperationContext>;
type Output<T> = Result<OpSuccess<T>, OpError>;

pub fn register(r: &mut OpRegistry) {
    define_op!(r;
        ihome.list, ["ihome", "list"], "按范围、分类和关键词查询 iHome 诉求", SchoolRead, false, Some(RecoveryTarget::Ihome), ihome_list;
        ihome.detail, ["ihome", "detail"], "读取 iHome 诉求详情和回复", SchoolRead, false, Some(RecoveryTarget::Ihome), ihome_detail;
        ihome.config, ["ihome", "config"], "查询 iHome 诉求分类和附议设置", SchoolRead, false, Some(RecoveryTarget::Ihome), config;
        ihome.notices, ["ihome", "notices"], "列出 iHome 公告", SchoolRead, false, Some(RecoveryTarget::Ihome), notices;
        ihome.notice, ["ihome", "notice"], "读取 iHome 公告详情", SchoolRead, false, Some(RecoveryTarget::Ihome), notice;
        ihome.react, ["ihome", "react"], "关注或附议 iHome 诉求，先查当前状态及配置", SchoolWrite, true, None, react;
        repair.list, ["repair", "list"], "按月份查询报修或按日期查询咨询及诉求", SchoolRead, false, Some(RecoveryTarget::Repair), repair_list;
        repair.detail, ["repair", "detail"], "读取报修或咨询诉求的详情和进度", SchoolRead, false, Some(RecoveryTarget::Repair), repair_detail;
        repair.photo, ["repair", "photo"], "将单据照片保存到新文件或返回 Base64", SchoolReadNoRetry, false, None, photo, writes_local;
        repair.campuses, ["repair", "campuses"], "列出随手拍校区，按校区、社区、楼栋逐级查位置", SchoolRead, false, Some(RecoveryTarget::Repair), campuses;
        repair.communities, ["repair", "communities"], "列出校区内的社区", SchoolRead, false, Some(RecoveryTarget::Repair), communities;
        repair.buildings, ["repair", "buildings"], "列出社区内的楼栋", SchoolRead, false, Some(RecoveryTarget::Repair), buildings;
        repair.form, ["repair", "form"], "读取报修预约日期范围或咨询诉求选项", SchoolRead, false, Some(RecoveryTarget::Repair), form;
        repair.create, ["repair", "create"], "按位置和表单提交报修或咨询诉求，可附照片", SchoolWrite, true, None, create;
        repair.review.show, ["repair", "review", "show"], "查看报修或咨询诉求的评价", SchoolRead, false, Some(RecoveryTarget::Repair), review;
        repair.review.submit, ["repair", "review", "submit"], "对选中单据提交评价，先查 review_show 核对状态", SchoolWrite, true, None, submit;
    );
}

// Core 的 iHome 查询枚举没有派生 JsonSchema，反序列化仍由 Core 负责。
#[derive(JsonSchema)]
#[serde(rename_all = "snake_case")]
#[allow(dead_code)]
enum Scope {
    Public,
    Mine,
    Followed,
    Appraised,
}
#[derive(JsonSchema)]
#[serde(rename_all = "snake_case")]
#[allow(dead_code)]
enum Filter {
    All,
    Newest,
    Oldest,
    Replied,
    Unreplied,
    ReplyTime,
}
#[derive(JsonSchema)]
#[serde(rename_all = "snake_case")]
#[allow(dead_code)]
enum Reaction {
    Follow,
    Support,
}

fn default_page() -> i32 {
    IhomeQuery::default().page
}
fn default_limit() -> i32 {
    IhomeQuery::default().limit
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct List {
    /// 诉求广场、我的诉求、我的关注或我的评价。
    #[serde(default)]
    #[schemars(with = "Scope")]
    scope: IhomeScope,
    /// 页码从 1 开始，按 `last_page` 翻页。
    #[serde(default = "default_page")]
    page: i32,
    /// 每页 1 至 100 条。
    #[serde(default = "default_limit")]
    limit: i32,
    /// 仅筛选公开诉求，最多 200 个字符。
    #[serde(default)]
    keyword: String,
    /// 仅公开和我的诉求可筛选，`oldest` 限公开，`reply_time` 限我的。
    #[serde(default)]
    #[schemars(with = "Filter")]
    filter: IhomeFilter,
    /// 仅公开诉求，取 `ihome_config` 的 `categories[].id`。
    category_id: Option<i64>,
}

async fn ihome_list(ctx: Context, input: List) -> Output<IhomePage> {
    let query = IhomeQuery {
        scope: input.scope,
        page: input.page,
        limit: input.limit,
        keyword: input.keyword,
        filter: input.filter,
        category_id: input.category_id,
    };
    ctx.run_routed_read(|client| {
        let query = query.clone();
        async move { Box::pin(client.ihome_page(query)).await }
    })
    .await
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct Detail {
    /// 取 `ihome_list` 的 `entries[].appeal.id`。
    id: i64,
    /// 从我的诉求进入时设为 `true`。
    #[serde(default)]
    mine: bool,
}
async fn ihome_detail(ctx: Context, input: Detail) -> Output<IhomeAppeal> {
    ctx.run_routed_read(|client| async move {
        Box::pin(client.ihome_detail(input.id, input.mine)).await
    })
    .await
}

async fn config(ctx: Context, _: Empty) -> Output<IhomeConfig> {
    ctx.run_routed_read(|client| async move { Box::pin(client.ihome_config()).await })
        .await
}
async fn notices(ctx: Context, _: Empty) -> Output<Vec<IhomeNotice>> {
    ctx.run_routed_read(|client| async move { Box::pin(client.ihome_notices()).await })
        .await
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct Notice {
    /// 取 `ihome_notices` 的公告 ID。
    id: i64,
}
async fn notice(ctx: Context, input: Notice) -> Output<IhomeNotice> {
    ctx.run_routed_read(|client| async move { Box::pin(client.ihome_notice(input.id)).await })
        .await
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct React {
    /// 取 `ihome_list` 的 `entries[].appeal.id`。
    id: i64,
    /// 选择关注或附议。
    #[schemars(with = "Reaction")]
    reaction: IhomeReaction,
    /// `true` 添加，`false` 取消。
    enabled: bool,
    /// 沿用诉求详情的实际路线。
    route: Option<ConnectionMode>,
}
async fn react(ctx: Context, input: React) -> Output<IhomeAppeal> {
    ctx.run_routed_write(|client| async move {
        let route = match input.route {
            Some(route) => route,
            None => {
                Box::pin(client.ihome_detail(input.id, false))
                    .await?
                    .resolution
                    .mode
            }
        };
        Box::pin(client.ihome_set_reaction(input.id, input.reaction, input.enabled, route)).await
    })
    .await
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct Query {
    /// 报修或咨询及诉求，后续沿用同一类型。
    kind: RepairKind,
    /// 报修用 yyyy-MM，咨询及诉求用 yyyy-MM-dd。
    start: String,
    /// 报修用 yyyy-MM，咨询及诉求用 yyyy-MM-dd。
    end: String,
}
impl From<Query> for RepairListQuery {
    fn from(q: Query) -> Self {
        Self {
            kind: q.kind,
            start: q.start,
            end: q.end,
        }
    }
}
async fn repair_list(ctx: Context, input: Query) -> Output<RepairPage> {
    let query = RepairListQuery::from(input);
    ctx.run_routed_read(|client| {
        let query = query.clone();
        async move { Box::pin(client.repair_list(query)).await }
    })
    .await
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct RepairDetailInput {
    /// 沿用 `repair_list` 的类型和起止范围。
    query: Query,
    /// 取所选单据的 `billId`。
    bill_id: String,
    /// 取同一单据的 `billNo`。
    bill_no: String,
}
async fn repair_detail(ctx: Context, input: RepairDetailInput) -> Output<RepairDetail> {
    let query = RepairListQuery::from(input.query);
    ctx.run_routed_read(|client| {
        let query = query.clone();
        let id = input.bill_id.clone();
        let no = input.bill_no.clone();
        async move { Box::pin(client.repair_detail(query, id, no)).await }
    })
    .await
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct Photo {
    /// 沿用 `repair_list` 的类型和起止范围。
    query: Query,
    /// 取所选单据的 `billId`。
    bill_id: String,
    /// 取同一单据的 `billNo`。
    bill_no: String,
    /// 取该单据 `photos[].fileId`。
    file_id: String,
    /// 本机新文件路径，省略则返回 Base64。
    output_path: Option<String>,
}
#[derive(Serialize, JsonSchema)]
struct PhotoOutput {
    content_type: Option<String>,
    bytes: usize,
    #[serde(skip_serializing_if = "Option::is_none")]
    path: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    base64: Option<String>,
}

async fn export_photo(image: RepairImage, path: Option<String>) -> Result<PhotoOutput, OpError> {
    let base64 = if let Some(path) = &path {
        let mut file = File::create_new(path)
            .await
            .map_err(|_| OpError::invalid("无法新建照片文件"))?;
        let result = async {
            file.write_all(&image.bytes).await?;
            file.flush().await
        }
        .await;
        if result.is_err() {
            drop(file);
            let _ = tokio::fs::remove_file(path).await;
            return Err(OpError::internal("照片保存失败"));
        }
        None
    } else {
        Some(STANDARD.encode(&image.bytes))
    };
    Ok(PhotoOutput {
        content_type: image.content_type,
        bytes: image.bytes.len(),
        path,
        base64,
    })
}

async fn photo(ctx: Context, input: Photo) -> Output<PhotoOutput> {
    let bound = ctx.bind_online(crate::session::Binding::Read).await?;
    let image = Box::pin(bound.client.repair_photo(
        input.query.into(),
        input.bill_id,
        input.bill_no,
        input.file_id,
    ))
    .await?;
    Ok(Routed {
        data: export_photo(image.data, input.output_path).await?,
        resolution: image.resolution,
    }
    .into())
}

async fn campuses(ctx: Context, _: Empty) -> Output<Vec<RepairOption>> {
    ctx.run_routed_read(|client| async move { Box::pin(client.repair_campuses()).await })
        .await
}
#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct Campus {
    /// 取 `repair_campuses` 中的校区 `id`。
    org_id: String,
}
async fn communities(ctx: Context, input: Campus) -> Output<Vec<RepairOption>> {
    ctx.run_routed_read(|client| {
        let org = input.org_id.clone();
        async move { Box::pin(client.repair_communities(org)).await }
    })
    .await
}
#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct Community {
    /// 取 `repair_campuses` 中的校区 `id`。
    org_id: String,
    /// 取该校区 `repair_communities` 中的 `id`。
    community_id: String,
}
async fn buildings(ctx: Context, input: Community) -> Output<Vec<RepairOption>> {
    ctx.run_routed_read(|client| {
        let org = input.org_id.clone();
        let community = input.community_id.clone();
        async move { Box::pin(client.repair_buildings(org, community)).await }
    })
    .await
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct FormInput {
    /// 报修或咨询及诉求，后续沿用同一类型。
    kind: RepairKind,
}
#[derive(Serialize, JsonSchema)]
#[serde(tag = "kind", content = "form", rename_all = "snake_case")]
enum Form {
    Repair(RepairAppointmentForm),
    Request(RepairRequestForm),
}
async fn form(ctx: Context, input: FormInput) -> Output<Form> {
    ctx.run_routed_read(|client| async move {
        match input.kind {
            RepairKind::Repair => {
                let result = Box::pin(client.repair_repair_form()).await?;
                Ok(Routed {
                    data: Form::Repair(result.data),
                    resolution: result.resolution,
                })
            }
            RepairKind::Request => {
                let result = Box::pin(client.repair_request_form()).await?;
                Ok(Routed {
                    data: Form::Request(result.data),
                    resolution: result.resolution,
                })
            }
        }
    })
    .await
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct Create {
    /// 报修或咨询及诉求，后续沿用同一类型。
    kind: RepairKind,
    /// 取 `repair_campuses` 的 `id`。
    campus_id: String,
    /// 取该校区的社区 `id`。
    community_id: String,
    /// 取该社区 `repair_buildings` 的 `id`。
    building_id: String,
    /// 具体房间或位置。
    room: String,
    /// 咨询及诉求必填，取表单 `requestTypes` 中的 `id`。
    request_type: Option<String>,
    /// 咨询及诉求按表单选择，1 投诉，2 建议。
    option_value: Option<u32>,
    /// 仅报修，取表单日期范围内的 YYYY-MM-DD。
    appointment_date: Option<String>,
    /// 仅报修，HH:mm，与预约日期成对填写。
    appointment_time: Option<String>,
    /// 联系人电话。
    phone: String,
    /// 报修时可填所在单位。
    unit: Option<String>,
    /// 问题描述或诉求内容。
    content: String,
    /// JPEG 或 PNG，最多 9 张，每张不超过 10 MiB，合计不超过 24 MiB。
    #[serde(default)]
    photo_paths: Vec<String>,
    /// 沿用位置或表单查询的实际路线。
    route: Option<ConnectionMode>,
}

async fn load_photos(paths: &[String]) -> Result<Vec<RepairPhotoUpload>, OpError> {
    if paths.len() > RepairPhotoUpload::MAX_PHOTOS {
        return Err(OpError::invalid("照片数量超出限制"));
    }
    let mut remaining = RepairPhotoUpload::MAX_TOTAL_BYTES;
    let mut photos = Vec::with_capacity(paths.len());
    for path in paths {
        let path = Path::new(path);
        let file_name = path
            .file_name()
            .and_then(|v| v.to_str())
            .filter(|name| RepairPhotoUpload::is_valid_file_name(name))
            .ok_or_else(|| OpError::invalid("照片文件名无效"))?;
        let extension = path.extension().unwrap_or_default().to_ascii_lowercase();
        let mime_type = match extension.to_str() {
            Some("jpg" | "jpeg") => "image/jpeg",
            Some("png") => "image/png",
            _ => return Err(OpError::invalid("照片仅支持 JPEG 或 PNG")),
        };
        let limit = remaining.min(RepairPhotoUpload::MAX_BYTES);
        let mut bytes = Vec::new();
        File::open(path)
            .await
            .map_err(|_| OpError::invalid("无法打开照片"))?
            .take(limit as u64 + 1)
            .read_to_end(&mut bytes)
            .await
            .map_err(|_| OpError::invalid("无法读取照片"))?;
        if bytes.is_empty() || bytes.len() > limit {
            return Err(OpError::invalid(
                "照片为空、单张超过 10 MiB 或总计超过 24 MiB",
            ));
        }
        remaining -= bytes.len();
        photos.push(RepairPhotoUpload {
            bytes,
            file_name: file_name.into(),
            mime_type: mime_type.into(),
        });
    }
    Ok(photos)
}

async fn create(ctx: Context, input: Create) -> Output<RepairCreated> {
    let request = RepairCreateInput {
        kind: input.kind,
        campus_id: input.campus_id,
        community_id: input.community_id,
        building_id: input.building_id,
        room: input.room,
        request_type: input.request_type,
        option_value: input.option_value,
        appointment_date: input.appointment_date,
        appointment_time: input.appointment_time,
        phone: input.phone,
        unit: input.unit,
        content: input.content,
        photos: load_photos(&input.photo_paths).await?,
    };
    ctx.run_routed_write(|client| async move {
        let route = match input.route {
            Some(route) => route,
            None => Box::pin(client.repair_campuses()).await?.resolution.mode,
        };
        Box::pin(client.repair_create(request, route)).await
    })
    .await
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields, rename_all = "camelCase")]
struct ReviewTarget {
    /// 被评价的单据类型。
    kind: RepairKind,
    /// 评价目标的单据号。
    #[serde(alias = "bill_no")]
    bill_no: String,
    /// 同一评价目标的客户代码。
    #[serde(alias = "client_code")]
    client_code: String,
}
impl From<ReviewTarget> for RepairReviewTarget {
    fn from(t: ReviewTarget) -> Self {
        Self {
            kind: t.kind,
            bill_no: t.bill_no,
            client_code: t.client_code,
        }
    }
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct Review {
    /// 沿用 `repair_list` 的类型和起止范围。
    query: Query,
    /// 取单据的 `reviewTarget`，保留完整对象。
    target: ReviewTarget,
}
async fn review(ctx: Context, input: Review) -> Output<RepairReviewView> {
    let query = RepairListQuery::from(input.query);
    let target = RepairReviewTarget::from(input.target);
    ctx.run_routed_read(|client| {
        let query = query.clone();
        let target = target.clone();
        async move { Box::pin(client.repair_review(query, target)).await }
    })
    .await
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct Scores {
    /// 服务态度。
    attitude: u32,
    /// 处理效率。
    efficiency: u32,
    /// 服务质量。
    quality: u32,
}
#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct Submit {
    /// 沿用 `repair_list` 的类型和起止范围。
    query: Query,
    /// 取单据的 `reviewTarget`，保留完整对象。
    target: ReviewTarget,
    /// 态度、效率、质量各 1 到 5 星。
    scores: Scores,
    /// 评价正文。
    content: String,
    /// 沿用评价查询的实际路线。
    route: Option<ConnectionMode>,
}
async fn submit(ctx: Context, input: Submit) -> Output<RepairReviewView> {
    let query = RepairListQuery::from(input.query);
    let request = RepairReviewInput {
        target: input.target.into(),
        content: input.content,
        scores: RepairScores {
            attitude: input.scores.attitude,
            efficiency: input.scores.efficiency,
            quality: input.scores.quality,
        },
    };
    request.scores.validate()?;
    ctx.run_routed_write(|client| async move {
        let route = match input.route {
            Some(route) => route,
            None => {
                Box::pin(client.repair_review(query.clone(), request.target.clone()))
                    .await?
                    .resolution
                    .mode
            }
        };
        Box::pin(client.repair_review_submit(query, request, route)).await
    })
    .await
}

#[cfg(test)]
mod tests {
    use super::{export_photo, load_photos};
    use crate::ops::{OpKind, find_by_id};
    use serde_json::json;
    use ubaa_core::facade::{RecoveryTarget, RepairImage, RepairPhotoUpload};

    #[tokio::test]
    async fn 照片可内联或保存为新文件且上传只使用文件名() {
        let dir = ubaa_test_support::test_temp_dir("ops_repair_photo").unwrap();
        let path = dir.join("照片.JpG").to_str().unwrap().to_owned();
        let image = RepairImage {
            bytes: vec![0xff, 0xd8, 0xff],
            content_type: Some("image/jpeg".into()),
        };
        let inline = export_photo(image.clone(), None).await.unwrap();
        assert_eq!(inline.base64.as_deref(), Some("/9j/"));
        assert_eq!(inline.bytes, 3);
        assert_eq!(inline.content_type, image.content_type);
        let saved = export_photo(image.clone(), Some(path.clone()))
            .await
            .unwrap();
        assert!(saved.base64.is_none());
        assert!(
            export_photo(RepairImage::default(), Some(path.clone()))
                .await
                .is_err()
        );
        let photos = load_photos(std::slice::from_ref(&path)).await.unwrap();
        assert_eq!(photos[0].bytes, image.bytes);
        assert_eq!(photos[0].file_name, "照片.JpG");
        assert_eq!(photos[0].mime_type, "image/jpeg");
        assert!(
            load_photos(&vec![path; RepairPhotoUpload::MAX_PHOTOS + 1])
                .await
                .is_err()
        );
    }

    #[test]
    fn 互动和提交不重试且照片跳过读取恢复() {
        for id in ["ihome.react", "repair.create", "repair.review.submit"] {
            let op = find_by_id(id).unwrap();
            assert_eq!(op.kind, OpKind::SchoolWrite);
            assert!(op.destructive && op.recovery_target.is_none());
        }
        let op = find_by_id("repair.photo").unwrap();
        assert_eq!(op.kind, OpKind::SchoolReadNoRetry);
        assert!(op.recovery_target.is_none());
        assert_eq!(
            find_by_id("repair.review.show").unwrap().recovery_target,
            Some(RecoveryTarget::Repair)
        );
        let schema = (find_by_id("ihome.react").unwrap().input_schema)();
        let validator = jsonschema::validator_for(&schema).unwrap();
        let mut args = json!({"id":1, "reaction":"follow", "enabled":false});
        assert!(validator.is_valid(&args));
        args["reaction"] = json!("like");
        assert!(!validator.is_valid(&args));
    }
}
