//! 云打印文档、扫描件与按请求顺序返回的批量写入结果。
use super::{Empty, OpError, OpRegistry, OpSuccess, OperationContext};
use base64::{Engine, engine::general_purpose::STANDARD};
use schemars::JsonSchema;
use serde::{Deserialize, Serialize};
use std::{path::PathBuf, sync::Arc};
use ubaa_core::facade::{
    self as core,
    cloud_print::{PrintFile, PrintOptions},
};

type Context = Arc<OperationContext>;
type Output<T> = Result<OpSuccess<T>, OpError>;

pub fn register(r: &mut OpRegistry) {
    define_op!(r;
        cloud_print.documents, ["cloud-print", "documents"], "列出云打印文档，用文档 ID 预览或删除", SchoolReadNoRetry, false, None, documents;
        cloud_print.scans, ["cloud-print", "scans"], "列出扫描件，用扫描件 ID 下载、合并或删除", SchoolReadNoRetry, false, None, scans;
        cloud_print.preview, ["cloud-print", "preview"], "预览指定页，保存到文件或返回Base64", SchoolReadNoRetry, false, None, preview, writes_local;
        cloud_print.scan.download, ["cloud-print", "scan", "download"], "下载单份扫描件到绝对路径", SchoolReadNoRetry, false, None, download, writes_local;
        cloud_print.scan.export_pdf, ["cloud-print", "scan", "export-pdf"], "按顺序合并多份扫描件到指定的PDF绝对路径", SchoolReadNoRetry, false, None, export_pdf, writes_local;
        cloud_print.upload, ["cloud-print", "upload"], "上传云打印文件，依次核对每项结果，避免重复上传成功项", SchoolWrite, false, None, upload;
        cloud_print.delete, ["cloud-print", "delete"], "删除所选打印文档或扫描件，按输入顺序核对各项结果", SchoolWrite, true, None, delete;
        cloud_print.stations, ["cloud-print", "stations"], "查询打印站状态和能力", SchoolReadNoRetry, false, None, stations;
        cloud_print.records, ["cloud-print", "records"], "分页查询打印、复印或扫描记录", SchoolReadNoRetry, false, None, records;
    );
}

#[derive(Serialize, JsonSchema)]
struct Document {
    id: String,
    name: String,
    date: String,
    time: String,
    bytes: Option<i64>,
    pages: Option<u32>,
    copies: Option<u32>,
    expired: bool,
}
async fn list(ctx: Context, scans: bool) -> Output<Vec<Document>> {
    let result = ctx
        .run_routed_read(
            |client| async move { Box::pin(client.cloud_print_documents(scans)).await },
        )
        .await?;
    let data = result
        .data
        .into_iter()
        .map(|d| Document {
            id: d.id,
            name: d.name,
            date: d.date,
            time: d.time,
            bytes: d.bytes,
            pages: d.pages,
            copies: d.copies,
            expired: d.expired,
        })
        .collect();
    Ok(OpSuccess {
        data,
        route_meta: result.route_meta,
        partial_error: result.partial_error,
    })
}
async fn documents(ctx: Context, _: Empty) -> Output<Vec<Document>> {
    list(ctx, false).await
}
async fn scans(ctx: Context, _: Empty) -> Output<Vec<Document>> {
    list(ctx, true).await
}

const fn one() -> u32 {
    1
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct Preview {
    /// 取 `cloud_print_documents` 中的文档 ID。
    id: String,
    /// 预览页码，从 1 开始。
    #[serde(default = "one")]
    page: u32,
    /// 保存预览到本机，已有文件会被覆盖。
    output_path: Option<PathBuf>,
}
#[derive(Serialize, JsonSchema)]
struct PreviewResult {
    bytes: usize,
    #[serde(skip_serializing_if = "Option::is_none")]
    base64: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    output_path: Option<PathBuf>,
}
async fn preview(ctx: Context, input: Preview) -> Output<PreviewResult> {
    let id = &input.id;
    let result = ctx
        .run_routed_read(|client| async move {
            Box::pin(client.cloud_print_preview(id, input.page)).await
        })
        .await?;
    let base64 = if let Some(path) = &input.output_path {
        std::fs::write(path, &result.data).map_err(|_| OpError::invalid("无法保存打印预览"))?;
        None
    } else {
        Some(STANDARD.encode(&result.data))
    };
    Ok(OpSuccess {
        data: PreviewResult {
            bytes: result.data.len(),
            base64,
            output_path: input.output_path,
        },
        route_meta: result.route_meta,
        partial_error: result.partial_error,
    })
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct Download {
    /// 取 `cloud_print_scans` 中的扫描件 ID。
    id: String,
    /// 本机目标文件绝对路径。
    output_path: PathBuf,
}
async fn download(ctx: Context, input: Download) -> Output<()> {
    let input = &input;
    ctx.run_routed_read(|client| async move {
        Box::pin(client.cloud_print_scan_to_file(&input.id, &input.output_path)).await
    })
    .await
}
#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct Export {
    /// 按合并顺序传入扫描件 ID。
    ids: Vec<String>,
    /// 本机目标 PDF 绝对路径。
    output_path: PathBuf,
}
async fn export_pdf(ctx: Context, input: Export) -> Output<()> {
    let input = &input;
    ctx.run_routed_read(|client| async move {
        Box::pin(client.cloud_print_scan_pdf_to_file(input.ids.clone(), &input.output_path)).await
    })
    .await
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct File {
    /// 本机打印文件路径，单个文件不超过 32 MiB。
    path: PathBuf,
    /// 上传文件名，默认沿用原名。
    name: Option<String>,
}
#[derive(Default, Deserialize, Serialize, JsonSchema)]
#[serde(rename_all = "snake_case", deny_unknown_fields)]
enum Paper {
    #[default]
    Original,
    A4,
    A3,
}
#[derive(Default, Deserialize, Serialize, JsonSchema)]
#[serde(rename_all = "snake_case", deny_unknown_fields)]
enum Duplex {
    #[default]
    Single,
    LongEdge,
    ShortEdge,
}
#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct Upload {
    /// 按提交顺序列出本机文件。
    files: Vec<File>,
    /// 彩色打印，默认黑白。
    #[serde(default)]
    color: bool,
    /// 纸张规格，默认原尺寸。
    #[serde(default)]
    paper: Paper,
    /// 单面、长边或短边翻转。
    #[serde(default)]
    duplex: Duplex,
    /// 打印份数。
    #[serde(default = "one")]
    copies: u32,
    /// 起始页，与 `to_page` 同传或同省。
    from_page: Option<u32>,
    /// 结束页，省略页码范围则打印全文。
    to_page: Option<u32>,
}
impl Upload {
    fn options(&self) -> Result<PrintOptions, OpError> {
        let pages = match (self.from_page, self.to_page) {
            (None, None) => None,
            (Some(from), Some(to)) => Some((from, to)),
            _ => return Err(OpError::invalid("请填写完整的打印页码范围")),
        };
        Ok(PrintOptions {
            color: self.color,
            paper: match self.paper {
                Paper::Original => -1,
                Paper::A4 => 9,
                Paper::A3 => 8,
            },
            duplex: match self.duplex {
                Duplex::Single => 1,
                Duplex::LongEdge => 2,
                Duplex::ShortEdge => 3,
            },
            copies: self.copies,
            pages,
        })
    }
}
#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct Delete {
    /// `true` 删除扫描件，`false` 删除打印文档。
    scans: bool,
    /// 从对应列表取 ID，不混用两类文件。
    ids: Vec<String>,
}

#[derive(Serialize, JsonSchema)]
struct BatchItemOutcome {
    index: usize,
    /// 上传时为文件名，删除时为文档编号。
    target: String,
    ok: bool,
    error: Option<OpError>,
}
fn outcomes(
    targets: Vec<String>,
    result: OpSuccess<Vec<core::Result<()>>>,
) -> OpSuccess<Vec<BatchItemOutcome>> {
    let partial_error = result
        .data
        .iter()
        .filter_map(|v| v.as_ref().err())
        .max_by_key(|e| e.code == core::ErrorCode::OutcomeUnknown)
        .cloned()
        .map(|e| OpError::from(e).no_retry());
    let data = targets
        .into_iter()
        .zip(result.data)
        .enumerate()
        .map(|(index, (target, item))| BatchItemOutcome {
            index,
            target,
            ok: item.is_ok(),
            error: item.err().map(|e| OpError::from(e).no_retry()),
        })
        .collect();
    OpSuccess {
        data,
        partial_error,
        route_meta: result.route_meta,
    }
}
async fn upload(ctx: Context, input: Upload) -> Output<Vec<BatchItemOutcome>> {
    let options = input.options()?;
    let mut files = Vec::new();
    for File { path, name } in input.files {
        let name = name
            .or_else(|| path.file_name()?.to_str().map(str::to_owned))
            .ok_or_else(|| OpError::invalid("无法取得打印文件名"))?;
        files.push(PrintFile { path, name });
    }
    let targets = files.iter().map(|f| f.name.clone()).collect();
    let result = ctx
        .run_routed_write(|client| async move {
            Box::pin(client.cloud_print_upload(files, options)).await
        })
        .await?;
    Ok(outcomes(targets, result))
}
async fn delete(ctx: Context, input: Delete) -> Output<Vec<BatchItemOutcome>> {
    let targets = input.ids.clone();
    let result = ctx
        .run_routed_write(|client| async move {
            Box::pin(client.cloud_print_delete(input.scans, input.ids)).await
        })
        .await?;
    Ok(outcomes(targets, result))
}

#[derive(Serialize, JsonSchema)]
struct Station {
    name: String,
    group: Option<String>,
    state: String,
    papers: Vec<String>,
    capabilities: Vec<String>,
}
async fn stations(ctx: Context, _: Empty) -> Output<Vec<Station>> {
    let result = ctx
        .run_routed_read(|client| async move { Box::pin(client.cloud_print_stations()).await })
        .await?;
    let data = result
        .data
        .into_iter()
        .map(|s| Station {
            name: s.name,
            group: s.group,
            state: s.state,
            papers: s.papers,
            capabilities: s.capabilities,
        })
        .collect();
    Ok(OpSuccess {
        data,
        route_meta: result.route_meta,
        partial_error: result.partial_error,
    })
}
#[derive(Clone, Copy, Deserialize, JsonSchema)]
#[serde(rename_all = "lowercase", deny_unknown_fields)]
enum Kind {
    Print,
    Copy,
    Scan,
}
#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct Records {
    /// 起始日期，格式为 YYYYMMDD。
    begin: String,
    /// 结束日期，格式为 YYYYMMDD。
    end: String,
    /// 按打印、复印或扫描筛选。
    kind: Kind,
    /// 记录页码，从 1 开始。
    #[serde(default = "one")]
    page: u32,
}
#[derive(Serialize, JsonSchema)]
struct Record {
    date: String,
    time: String,
    pages: u32,
    paper: Option<String>,
    free_cents: i64,
    card_cents: i64,
    other_cents: i64,
}
#[derive(Serialize, JsonSchema)]
struct RecordPage {
    items: Vec<Record>,
    total_pages: u32,
}
async fn records(ctx: Context, input: Records) -> Output<RecordPage> {
    let kind = match input.kind {
        Kind::Print => 1,
        Kind::Copy => 2,
        Kind::Scan => 4,
    };
    let input = &input;
    let result = ctx
        .run_routed_read(|client| async move {
            Box::pin(client.cloud_print_records(&input.begin, &input.end, kind, input.page)).await
        })
        .await?;
    let items = result
        .data
        .items
        .into_iter()
        .map(|r| Record {
            date: r.date,
            time: r.time,
            pages: r.pages,
            paper: r.paper,
            free_cents: r.free_cents,
            card_cents: r.card_cents,
            other_cents: r.other_cents,
        })
        .collect();
    Ok(OpSuccess {
        data: RecordPage {
            items,
            total_pages: result.data.total_pages,
        },
        route_meta: result.route_meta,
        partial_error: result.partial_error,
    })
}

#[test]
fn 混合结果保留输入位置并优先报告结果未知() {
    let result = outcomes(
        vec!["a".into(), "b".into(), "c".into()],
        OpSuccess::new(vec![
            Err(core::UbaaError::invalid_input("文件无效")),
            Ok(()),
            Err(core::UbaaError::outcome_unknown("请只读核对")),
        ]),
    );
    assert!(result.partial_error.unwrap().outcome_unknown);
    assert!(result.data[1].ok);
    assert_eq!(result.data[2].target, "c");
    assert!(!result.data[2].error.as_ref().unwrap().retryable);
}

#[test]
fn 打印上传接受可选文件名并拒绝未知文件字段() {
    use serde_json::json;
    let spec = super::find_by_id("cloud_print.upload").unwrap();
    let schema = jsonschema::validator_for(&(spec.input_schema)()).unwrap();
    assert!(
        schema.is_valid(&json!({"files":[{"path":"a.pdf"}],"duplex":"long_edge","paper":"a4"}))
    );
    assert!(!schema.is_valid(&json!({"files":[{"path":"a.pdf","copies":2}]})));
}
