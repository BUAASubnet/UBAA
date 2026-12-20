use super::{
    Input, Invocation, Recording, ToolError, ToolOutput, ToolProjection, UntrustedContent, json,
    private,
};
use ubaa_tools::backend::{SlideContent, SlidePage};

fn clean(text: &str, recording: &Recording) -> String {
    let cleaned = super::super::detail::external(text);
    if private(&cleaned, recording) {
        "[已隐藏]".into()
    } else {
        cleaned
    }
}

pub(super) fn transcript(
    input: &Input,
    recording: &Recording,
    transcript: &ubaa_core::facade::Transcript,
) -> Result<ToolProjection, ToolError> {
    let start = u64::from(input.start_secs.unwrap_or_default()) * 1000;
    let end = input
        .end_secs
        .map_or(u64::MAX, |secs| u64::from(secs) * 1000);
    let offset = input.offset.unwrap_or_default();
    let limit = input.max_chars.unwrap_or(10000).min(10000);
    let mut remaining = offset;
    let mut output = String::new();
    let mut count = 0;
    for segment in &transcript.segments {
        if segment.begin_ms >= end || (segment.begin_ms < start && segment.end_ms <= start) {
            continue;
        }
        let line = format!(
            "[{}s] {}\n",
            segment.begin_ms / 1000,
            clean(&segment.text, recording)
        );
        for character in line.chars() {
            if remaining > 0 {
                remaining -= 1;
                continue;
            }
            if count == limit {
                return text_page(output, Some(offset + count));
            }
            output.push(character);
            count += 1;
        }
    }
    text_page(output, None)
}
fn text_page(output: String, next: Option<usize>) -> Result<ToolProjection, ToolError> {
    ToolProjection::new(ToolOutput::ok(
        json!({"content":UntrustedContent::new(output),"has_more":next.is_some(),"next_offset":next}),
    ))
}

#[test]
fn 逐字稿按脱敏字符续读且区间外不返回() {
    use ubaa_core::facade::{Transcript, TranscriptSegment};
    let recording = Recording {
        course_id: "course".into(),
        sub_id: "lesson".into(),
        resource_guid: "secret-guid".into(),
    };
    let source = Transcript {
        segments: [
            "前文".into(),
            "secret-guid".into(),
            "例".repeat(10001),
            "后文".into(),
        ]
        .into_iter()
        .zip(0_u64..)
        .map(|(text, index)| TranscriptSegment {
            text,
            begin_ms: index * 1000,
            end_ms: (index + 1) * 1000,
        })
        .collect(),
    };
    let mut input = Input {
        mode: Some("read_transcript".into()),
        target_ref: super::RefId("obj_1".into()),
        query: None,
        start_secs: Some(1),
        end_secs: Some(3),
        offset: None,
        max_chars: Some(12000),
        pages: None,
    };
    let first = transcript(&input, &recording, &source)
        .unwrap()
        .model_view
        .data
        .unwrap();
    let text = first["content"]["text"].as_str().unwrap();
    assert_eq!(text.chars().count(), 10000);
    assert_eq!(first["content"]["untrusted"], true);
    assert_eq!(first["has_more"], true);
    assert_eq!(first["next_offset"], 10000);
    input.offset = Some(10000);
    let second = transcript(&input, &recording, &source)
        .unwrap()
        .model_view
        .data
        .unwrap();
    assert_eq!(second["has_more"], false);
    assert_eq!(
        format!("{text}{}", second["content"]["text"].as_str().unwrap()),
        format!("[1s] [已隐藏]\n[2s] {}\n", "例".repeat(10001))
    );
}

pub(super) async fn slides(
    call: &Invocation<'_>,
    recording: &Recording,
    total: usize,
    rows: Vec<SlidePage>,
) -> Result<ToolProjection, ToolError> {
    let mut items = Vec::new();
    for row in rows {
        let mut item = json!({"page":row.page,"seconds":row.seconds});
        if let Some(chapter) = row.chapter {
            item["chapter"] = json!(UntrustedContent::new(clean(&chapter, recording)));
        }
        match row.content {
            SlideContent::Timeline => (),
            SlideContent::Skipped(reason) => item["skipped"] = json!(reason),
            SlideContent::Image(bytes, mime) => {
                let guard = call.context.binding()?.guard;
                match call
                    .context
                    .assistant()
                    .recognize_slide_bytes(&bytes, mime, guard)
                    .await
                {
                    Ok(text) => {
                        item["content"] = json!(UntrustedContent::new(clean(&text, recording)));
                    }
                    Err(crate::AiError::Cancelled) => return Err(ToolError::stale()),
                    Err(
                        crate::AiError::Configuration
                        | crate::AiError::Authentication
                        | crate::AiError::SensitiveInput
                        | crate::AiError::RateLimited
                        | crate::AiError::Unavailable
                        | crate::AiError::InvalidResponse
                        | crate::AiError::IncompleteAgenda
                        | crate::AiError::History
                        | crate::AiError::ContextLimit,
                    ) => {
                        item["error"] =
                            json!("当前模型无法识别这页图片，请改用逐字稿或切换支持视觉的模型");
                    }
                }
            }
        }
        items.push(item);
    }
    ToolProjection::new(ToolOutput::ok(json!({"total_pages":total,"items":items})))
}
