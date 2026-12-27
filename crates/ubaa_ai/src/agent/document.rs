use super::protocol::{ErrorCode, ToolError, UntrustedContent};
use serde::Deserialize;
use serde_json::{Value, json};
use std::{fs, path::Path};

pub(crate) const MAX_FILE: usize = 50 * 1024 * 1024;
const MAX_TEXT: usize = 5 * 1024 * 1024;
const MAX_CHARS: usize = 12_000;

#[derive(Default, Deserialize)]
#[serde(deny_unknown_fields)]
pub(crate) struct Selection {
    pub target_ref: Option<super::protocol::RefId>,
    pub page_start: Option<u32>,
    pub page_end: Option<u32>,
    pub offset: Option<usize>,
    pub limit: Option<usize>,
    pub query: Option<String>,
    #[serde(default)]
    pub overview: bool,
}

pub(crate) struct ParsedDocument {
    format: String,
    pages: Vec<String>,
    notices: Vec<String>,
}

fn unsupported(message: &str) -> ToolError {
    ToolError::new(ErrorCode::Unsupported, message)
}

pub(crate) struct DocumentExtractor;
impl DocumentExtractor {
    pub fn parse(path: &Path, name: &str) -> Result<ParsedDocument, ToolError> {
        use std::io::Read;
        let mut file = fs::File::open(path).map_err(|_| ToolError::unavailable())?;
        let len = file.metadata().map_err(|_| ToolError::unavailable())?.len();
        if len > MAX_FILE as u64 {
            return Err(unsupported("文件超过 50 MiB"));
        }
        let mut header = [0; 5];
        let n = file
            .read(&mut header)
            .map_err(|_| ToolError::unavailable())?;
        let format = Path::new(name)
            .extension()
            .and_then(|s| s.to_str())
            .unwrap_or_default()
            .to_ascii_lowercase();
        if &header[..n] == b"%PDF-" || format == "pdf" {
            return Self::pdf(path);
        }
        if matches!(
            format.as_str(),
            "docx" | "pptx" | "xlsx" | "doc" | "ppt" | "xls"
        ) {
            return Self::office(path, format);
        }
        if len > MAX_TEXT as u64 {
            return Err(unsupported("文本文件超过 5 MiB"));
        }
        let bytes = fs::read(path).map_err(|_| ToolError::unavailable())?;
        let text = std::str::from_utf8(&bytes)
            .map(std::borrow::Cow::Borrowed)
            .ok()
            .or_else(|| {
                encoding_rs::GBK.decode_without_bom_handling_and_without_replacement(&bytes)
            })
            .filter(|s| !s.chars().any(|c| c.is_control() && !c.is_whitespace()))
            .ok_or_else(|| unsupported("无法读取二进制文件正文"))?;
        Ok(ParsedDocument {
            format: "text".into(),
            pages: vec![text.into_owned()],
            notices: vec![],
        })
    }
    fn pdf(path: &Path) -> Result<ParsedDocument, ToolError> {
        let mut doc =
            lopdf::Document::load(path).map_err(|_| unsupported("无法解析该 PDF 文件"))?;
        let mut notices = vec![];
        let mut pages = vec![];
        let ids = doc.get_pages();
        if ids.len() > 200 {
            notices.push("仅提取前 200 页".into());
        }
        let mut remaining = 16 * 1024 * 1024;
        // 页面可共享字体和内容流。原地解压后复用，每个流只计入一次预算。
        let mut seen = std::collections::HashSet::new();
        'pages: for (number, id) in ids.into_iter().take(200) {
            let mut streams = doc.get_page_contents(id);
            if let Ok(fonts) = doc.get_page_fonts(id) {
                streams.extend(
                    fonts
                        .values()
                        .filter_map(|font| font.get(b"ToUnicode").ok()?.as_reference().ok()),
                );
            }
            for stream_id in streams {
                if !seen.insert(stream_id) {
                    continue;
                }
                let Ok(stream) = doc
                    .get_object_mut(stream_id)
                    .and_then(lopdf::Object::as_stream_mut)
                else {
                    continue;
                };
                if stream.is_compressed()
                    && let Err(error) = stream.decompress_with_limit(remaining)
                {
                    if matches!(
                        error,
                        lopdf::Error::Decompress(
                            lopdf::DecompressError::MemoryLimitExceeded { .. }
                        )
                    ) {
                        notices.push(format!("第 {number} 页超过文档解压上限，已停止提取"));
                        break 'pages;
                    }
                    seen.remove(&stream_id);
                    notices.push(format!("第 {number} 页内容流无法解压，已跳过"));
                    pages.push(String::new());
                    continue 'pages;
                }
                if stream.content.len() > remaining {
                    notices.push(format!("第 {number} 页超过文档解压上限，已停止提取"));
                    break 'pages;
                }
                remaining -= stream.content.len();
            }
            let text = doc
                .extract_text_with_limit(&[number], remaining)
                .unwrap_or_default();
            if text.trim().chars().count() < 10 {
                notices.push(format!(
                    "第 {number} 页文字稀少，可能为扫描图片或未嵌入文字"
                ));
            }
            pages.push(text.trim().to_owned());
        }
        if pages.is_empty() {
            notices.push("没有可读取的页面".into());
        }
        Ok(ParsedDocument {
            format: "pdf".into(),
            pages,
            notices,
        })
    }
    fn office(path: &Path, format: String) -> Result<ParsedDocument, ToolError> {
        use office_oxide::{ir::DocumentIR, options::ParseOptions};
        let mut options = ParseOptions::default();
        options.limits.part_bytes = 16 << 20;
        options.limits.package_bytes = 64 << 20;
        options.limits.package_entries = 2000;
        options.limits.inflate_ratio = 100;
        options.limits.text_chars = 500_000;
        options.limits.memory_bytes = 96 << 20;
        let detected = office_oxide::DocumentFormat::from_extension(&format)
            .ok_or_else(|| unsupported("Office 文件类型无效"))?;
        let doc = if office_oxide::DocumentFormat::from_path(path) == Some(detected) {
            office_oxide::Document::open_with(path, &options)
        } else {
            let file = fs::File::open(path).map_err(|_| ToolError::unavailable())?;
            office_oxide::Document::from_reader_with(file, detected, &options)
        }
        .map_err(|_| unsupported("无法解析 Office 文件或文件超过解析限制"))?;
        let ir = doc.to_ir();
        let mut notices = vec![];
        if doc
            .damage()
            .iter()
            .any(office_oxide::options::Damage::is_loss)
        {
            notices.push("文档部分内容损坏或已截断".into());
        }
        let pages = ir
            .sections
            .into_iter()
            .map(|section| {
                DocumentIR {
                    metadata: ir.metadata.clone(),
                    sections: vec![section],
                }
                .to_markdown()
            })
            .collect();
        Ok(ParsedDocument {
            format,
            pages,
            notices,
        })
    }
}

impl ParsedDocument {
    pub fn select(&self, name: &str, s: &Selection) -> Result<Value, ToolError> {
        let count = self.pages.len();
        let total =
            self.pages.iter().map(|p| p.chars().count()).sum::<usize>() + count.saturating_sub(1);
        let mut data = json!({"name":name,"format":self.format,"total_pages":count,"total_chars":total,"notices":self.notices});
        if s.overview || count == 0 {
            return Ok(data);
        }
        let start = s.page_start.unwrap_or(1) as usize;
        let end = s
            .page_end
            .map_or(start.saturating_add(4), |v| v as usize)
            .min(count);
        let offset = s.offset.unwrap_or_default();
        let limit = s.limit.unwrap_or(MAX_CHARS).min(MAX_CHARS);
        if start == 0 || start > end || limit == 0 {
            return Err(ToolError::new(ErrorCode::InvalidArgs, "页码或字符范围无效"));
        }
        if let Some(query) = &s.query {
            let needle = query.trim().to_lowercase();
            if needle.is_empty() {
                return Err(ToolError::new(ErrorCode::InvalidArgs, "搜索词不能为空"));
            }
            let mut matches = vec![];
            let mut left = limit;
            for (i, page) in self
                .pages
                .iter()
                .enumerate()
                .take(if s.page_end.is_some() { end } else { count })
                .skip(start - 1)
            {
                let lower = page.to_lowercase();
                if let Some(pos) = lower.find(&needle) {
                    if left == 0 || matches.len() == 50 {
                        data["next_page"] = json!(i + 1);
                        break;
                    }
                    let at = lower[..pos].chars().count();
                    let text: String = page
                        .chars()
                        .skip(at.saturating_sub(60.min(left / 3)))
                        .take(200.min(left))
                        .collect();
                    left -= text.chars().count();
                    matches.push(json!({"page":i+1,"snippet":UntrustedContent::new(text)}));
                }
            }
            data["matches"] = json!(matches);
        } else {
            let mut chars = self.pages[start - 1..end]
                .iter()
                .enumerate()
                .flat_map(|(i, p)| (i > 0).then_some('\n').into_iter().chain(p.chars()))
                .skip(offset);
            let text: String = chars.by_ref().take(limit).collect();
            if text.is_empty() && offset > 0 {
                return Err(ToolError::new(ErrorCode::InvalidArgs, "字符偏移超出范围"));
            }
            data["body"] = json!(UntrustedContent::new(text));
            data["page_start"] = json!(start);
            data["page_end"] = json!(end);
            if chars.next().is_some() {
                data["next_offset"] = json!(offset + limit);
            } else if end < count {
                data["next_page"] = json!(end + 1);
            }
        }
        Ok(data)
    }
}

#[test]
fn 分页按字符续读且搜索标出页码() {
    let doc = ParsedDocument {
        format: "pptx".into(),
        pages: vec!["中文ABC".into(), "abc".into()],
        notices: vec![],
    };
    let mut selection = Selection {
        limit: Some(2),
        ..Selection::default()
    };
    let first = doc.select("示例", &selection).unwrap();
    assert_eq!(first["body"]["text"], "中文");
    assert_eq!(first["next_offset"], 2);
    selection.query = Some("abc".into());
    selection.limit = None;
    let result = doc.select("示例", &selection).unwrap();
    assert_eq!(result["matches"][1]["page"], 2);
    assert_eq!(result["matches"][0]["snippet"]["untrusted"], true);
}

#[test]
fn 中文文本按字节限制并支持国标编码() {
    let dir = ubaa_test_support::test_temp_dir("agent_text").unwrap();
    let path = dir.join("报告.txt");
    fs::write(&path, encoding_rs::GBK.encode("编码示例").0).unwrap();
    let doc = DocumentExtractor::parse(&path, "报告.txt").unwrap();
    assert_eq!(doc.pages, ["编码示例"]);
    fs::File::create(&path)
        .unwrap()
        .set_len(MAX_TEXT as u64 + 1)
        .unwrap();
    assert!(DocumentExtractor::parse(&path, "报告.txt").is_err());
}

#[test]
fn 扫描页保留页码并提示文字稀少() {
    use lopdf::{Document, Stream, dictionary};
    let dir = ubaa_test_support::test_temp_dir("agent_pdf").unwrap();
    let path = dir.join("扫描.pdf");
    let mut pdf = Document::with_version("1.5");
    let parent = pdf.new_object_id();
    let stream = pdf.add_object(Stream::new(dictionary! {}, b"q Q".repeat(80)));
    let page = pdf.add_object(dictionary! {"Type"=>"Page","Parent"=>parent,"Contents"=>stream});
    pdf.objects.insert(
        parent,
        dictionary! {"Type"=>"Pages","Kids"=>vec![page.into()],"Count"=>1}.into(),
    );
    let root = pdf.add_object(dictionary! {"Type"=>"Catalog","Pages"=>parent});
    pdf.trailer.set("Root", root);
    pdf.compress();
    pdf.save(&path).unwrap();
    let doc = DocumentExtractor::parse(&path, "扫描.pdf").unwrap();
    assert_eq!(doc.pages.len(), 1);
    assert!(doc.notices[0].contains("第 1 页"));
}

#[test]
fn 无法解压的页面保留页码并继续读取后续页面() {
    use lopdf::{Document, Stream, dictionary};
    let root = ubaa_test_support::test_temp_dir("agent_pdf").unwrap();
    let path = root.join("pages.pdf");
    let mut doc = Document::new();
    let pages = doc.new_object_id();
    let font = doc.add_object(dictionary! {
        "Type" => "Font", "Subtype" => "Type1", "BaseFont" => "Helvetica",
    });
    let resources = doc.add_object(dictionary! {"Font" => dictionary! {"F1" => font}});
    let mut kids = vec![];
    for stream in [
        Stream::new(dictionary! {"Filter" => "UnknownFilter"}, vec![1]),
        Stream::new(dictionary! {}, b"BT /F1 12 Tf (second page) Tj ET".to_vec()),
    ] {
        let content = doc.add_object(stream);
        let page = doc.add_object(dictionary! {
            "Type" => "Page", "Parent" => pages, "Contents" => content, "Resources" => resources,
        });
        kids.push(lopdf::Object::Reference(page));
    }
    doc.objects.insert(
        pages,
        dictionary! {
            "Type" => "Pages", "Kids" => kids, "Count" => 2,
        }
        .into(),
    );
    let catalog = doc.add_object(dictionary! {"Type" => "Catalog", "Pages" => pages});
    doc.trailer.set("Root", catalog);
    doc.save(&path).unwrap();
    let result = DocumentExtractor::pdf(&path).unwrap();
    assert_eq!(result.pages, ["", "second page"]);
    assert!(result.notices[0].contains("第 1 页"));
}
