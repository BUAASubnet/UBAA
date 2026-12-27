//! 课堂摘要、章节与逐字稿导出格式化（Markdown / TXT / SRT）。

use std::fmt::Write as _;

use chrono::{DateTime, Datelike as _, Weekday};
use chrono_tz::Asia::Shanghai;

use crate::domain::spoc_classroom::{
    ClassChapter, ClassQuestion, ClassSummary, ClassroomNotesExportOptions, ClassroomNotesFormat,
    ClassroomNotesMetadata, FormattedClassroomNotes, Transcript, TranscriptSegment,
};
use crate::error::{Result, UbaaError};

impl ClassroomNotesFormat {
    #[must_use]
    pub(crate) const fn extension(self) -> &'static str {
        match self {
            Self::Markdown => "md",
            Self::Text => "txt",
            Self::Srt => "srt",
        }
    }
}

/// 将课节摘要、章节与逐字稿格式化为指定文本格式，并生成安全默认文件名。
///
/// # Errors
/// 选项无效（如未勾选内容、SRT 同时勾选摘要/章节）或所选内容均为空时返回输入错误。
pub(crate) fn format_notes(
    metadata: &ClassroomNotesMetadata,
    summary: Option<&ClassSummary>,
    transcript: Option<&Transcript>,
    options: ClassroomNotesExportOptions,
) -> Result<FormattedClassroomNotes> {
    validate_options(options)?;

    let extracted = ExtractedNotes::from_sources(summary, transcript);
    let flags = RenderFlags {
        included_summary: options.include_summary && extracted.has_summary(),
        included_chapters: options.include_chapters && !extracted.chapters.is_empty(),
        included_transcript: options.include_transcript && !extracted.segments.is_empty(),
        include_timestamps: options.include_timestamps,
    };

    if !flags.any_content() {
        let message = if options.format == ClassroomNotesFormat::Srt {
            "本节没有可导出的逐字稿"
        } else {
            "所选内容在本节暂无可用数据"
        };
        return Err(UbaaError::invalid_input(message));
    }

    let content = match options.format {
        ClassroomNotesFormat::Srt => render_srt(&extracted.segments),
        ClassroomNotesFormat::Markdown => render_markdown(metadata, &extracted, flags),
        ClassroomNotesFormat::Text => render_text(metadata, &extracted, flags),
    };

    let suggested_filename = build_filename(metadata, options.format, flags);

    Ok(FormattedClassroomNotes {
        content,
        suggested_filename,
        included_summary: flags.included_summary,
        included_chapters: flags.included_chapters,
        included_transcript: flags.included_transcript,
        chapter_count: if flags.included_chapters {
            u32::try_from(extracted.chapters.len()).unwrap_or(u32::MAX)
        } else {
            0
        },
        qa_count: if flags.included_summary {
            u32::try_from(extracted.qa.len()).unwrap_or(u32::MAX)
        } else {
            0
        },
        transcript_segments: if flags.included_transcript {
            u32::try_from(extracted.segments.len()).unwrap_or(u32::MAX)
        } else {
            0
        },
    })
}

struct ExtractedNotes<'a> {
    summary_text: Option<&'a str>,
    keywords: Vec<&'a str>,
    qa: Vec<&'a ClassQuestion>,
    chapters: Vec<&'a ClassChapter>,
    segments: Vec<&'a TranscriptSegment>,
}

impl<'a> ExtractedNotes<'a> {
    fn from_sources(summary: Option<&'a ClassSummary>, transcript: Option<&'a Transcript>) -> Self {
        let summary_text = summary
            .and_then(|item| item.summary.as_deref())
            .map(str::trim)
            .filter(|text| !text.is_empty());
        let keywords = summary.map_or_else(Vec::new, |item| {
            item.keywords
                .iter()
                .map(String::as_str)
                .map(str::trim)
                .filter(|keyword| !keyword.is_empty())
                .collect()
        });
        let qa = summary.map_or_else(Vec::new, |item| {
            item.qa
                .iter()
                .filter(|pair| !pair.question.trim().is_empty() || !pair.answer.trim().is_empty())
                .collect()
        });
        let chapters = summary.map_or_else(Vec::new, |item| item.chapters.iter().collect());
        let segments = transcript.map_or_else(Vec::new, |item| {
            item.segments
                .iter()
                .filter(|segment| !segment.text.trim().is_empty())
                .collect()
        });
        Self {
            summary_text,
            keywords,
            qa,
            chapters,
            segments,
        }
    }

    fn has_summary(&self) -> bool {
        self.summary_text.is_some() || !self.keywords.is_empty() || !self.qa.is_empty()
    }
}

#[derive(Clone, Copy)]
#[expect(
    clippy::struct_excessive_bools,
    reason = "汇总导出内容开关与时间戳开关，供渲染和命名共用"
)]
struct RenderFlags {
    included_summary: bool,
    included_chapters: bool,
    included_transcript: bool,
    include_timestamps: bool,
}

impl RenderFlags {
    const fn any_content(self) -> bool {
        self.included_summary || self.included_chapters || self.included_transcript
    }
}

fn validate_options(options: ClassroomNotesExportOptions) -> Result<()> {
    if options.format == ClassroomNotesFormat::Srt {
        if options.include_summary || options.include_chapters {
            return Err(UbaaError::invalid_input("SRT 字幕格式仅支持导出逐字稿"));
        }
        if !options.include_transcript {
            return Err(UbaaError::invalid_input("请至少选择一项要导出的内容"));
        }
        return Ok(());
    }
    if !options.include_summary && !options.include_chapters && !options.include_transcript {
        return Err(UbaaError::invalid_input("请至少选择一项要导出的内容"));
    }
    Ok(())
}

fn render_markdown(
    metadata: &ClassroomNotesMetadata,
    notes: &ExtractedNotes<'_>,
    flags: RenderFlags,
) -> String {
    let mut out = String::new();
    let title = document_title(metadata);
    let _ = writeln!(out, "# {title}");

    if let Some(meta_line) = metadata_line(metadata) {
        let _ = writeln!(out, "\n> {meta_line}");
    }

    if flags.included_summary {
        out.push_str("\n## 摘要\n");
        if let Some(text) = notes.summary_text {
            let _ = writeln!(out, "\n{text}");
        }
        if !notes.keywords.is_empty() {
            let _ = writeln!(out, "\n### 关键词\n\n{}", notes.keywords.join("、"));
        }
        if !notes.qa.is_empty() {
            out.push_str("\n### 问答\n");
            for item in &notes.qa {
                let question = normalize_inline(&item.question);
                let answer = item.answer.trim();
                let heading = if question.is_empty() {
                    "问题"
                } else {
                    question.as_str()
                };
                if flags.include_timestamps {
                    let _ = writeln!(out, "\n#### {heading}（{}）", media_clock(item.start_ms));
                } else {
                    let _ = writeln!(out, "\n#### {heading}");
                }
                if !answer.is_empty() {
                    let _ = writeln!(out, "\n{answer}");
                }
            }
        }
    }

    if flags.included_chapters {
        out.push_str("\n## 章节\n");
        for (index, chapter) in notes.chapters.iter().enumerate() {
            let headline = chapter_title(chapter, index);
            if flags.include_timestamps {
                let _ = writeln!(
                    out,
                    "\n### {}. {headline}（{} – {}）",
                    index + 1,
                    media_clock(chapter.start_ms),
                    media_clock(chapter.end_ms),
                );
            } else {
                let _ = writeln!(out, "\n### {}. {headline}", index + 1);
            }
            let detail = chapter.summary.trim();
            if !detail.is_empty() {
                let _ = writeln!(out, "\n{detail}");
            }
        }
    }

    if flags.included_transcript {
        out.push_str("\n## 逐字稿\n");
        let groups = group_transcript_by_chapters(&notes.segments, &notes.chapters);
        for group in groups {
            if let Some((index, chapter)) = group.chapter {
                let headline = chapter_title(chapter, index);
                if flags.include_timestamps {
                    let _ = writeln!(
                        out,
                        "\n### {headline}（{} – {}）\n",
                        media_clock(chapter.start_ms),
                        media_clock(chapter.end_ms),
                    );
                } else {
                    let _ = writeln!(out, "\n### {headline}\n");
                }
            } else {
                out.push('\n');
            }
            for segment in group.segments {
                let line = normalize_inline(&segment.text);
                if flags.include_timestamps {
                    let _ = writeln!(out, "- [{}] {line}", media_clock(segment.begin_ms));
                } else {
                    let _ = writeln!(out, "{line}");
                }
            }
        }
    }

    out
}

fn render_text(
    metadata: &ClassroomNotesMetadata,
    notes: &ExtractedNotes<'_>,
    flags: RenderFlags,
) -> String {
    let mut out = String::new();
    let title = document_title(metadata);
    let _ = writeln!(out, "{title}");
    if let Some(meta_line) = metadata_line(metadata) {
        let _ = writeln!(out, "{meta_line}");
    }

    if flags.included_summary {
        out.push_str("\n【摘要】\n");
        if let Some(text) = notes.summary_text {
            let _ = writeln!(out, "{text}");
        }
        if !notes.keywords.is_empty() {
            if notes.summary_text.is_some() {
                out.push('\n');
            }
            let _ = writeln!(out, "关键词：{}", notes.keywords.join("、"));
        }
        if !notes.qa.is_empty() {
            out.push_str("\n问答：\n");
            for (index, item) in notes.qa.iter().enumerate() {
                if index > 0 {
                    out.push('\n');
                }
                let question = normalize_inline(&item.question);
                let answer = item.answer.trim();
                if flags.include_timestamps {
                    let _ = writeln!(out, "Q（{}）：{question}", media_clock(item.start_ms));
                } else {
                    let _ = writeln!(out, "Q：{question}");
                }
                if !answer.is_empty() {
                    let _ = writeln!(out, "A：{answer}");
                }
            }
        }
    }

    if flags.included_chapters {
        out.push_str("\n【章节】\n");
        for (index, chapter) in notes.chapters.iter().enumerate() {
            if index > 0 {
                out.push('\n');
            }
            let headline = chapter_title(chapter, index);
            if flags.include_timestamps {
                let _ = writeln!(
                    out,
                    "{}. [{} – {}] {headline}",
                    index + 1,
                    media_clock(chapter.start_ms),
                    media_clock(chapter.end_ms),
                );
            } else {
                let _ = writeln!(out, "{}. {headline}", index + 1);
            }
            let detail = chapter.summary.trim();
            if !detail.is_empty() {
                let _ = writeln!(out, "{detail}");
            }
        }
    }

    if flags.included_transcript {
        out.push_str("\n【逐字稿】\n");
        let groups = group_transcript_by_chapters(&notes.segments, &notes.chapters);
        for (group_index, group) in groups.into_iter().enumerate() {
            if group_index > 0 {
                out.push('\n');
            }
            if let Some((index, chapter)) = group.chapter {
                let headline = chapter_title(chapter, index);
                if flags.include_timestamps {
                    let _ = writeln!(
                        out,
                        "--- {headline}（{} – {}）---",
                        media_clock(chapter.start_ms),
                        media_clock(chapter.end_ms),
                    );
                } else {
                    let _ = writeln!(out, "--- {headline} ---");
                }
            }
            for segment in group.segments {
                let line = normalize_inline(&segment.text);
                if flags.include_timestamps {
                    let _ = writeln!(out, "[{}] {line}", media_clock(segment.begin_ms));
                } else {
                    let _ = writeln!(out, "{line}");
                }
            }
        }
    }

    out
}

fn render_srt(segments: &[&TranscriptSegment]) -> String {
    let mut out = String::new();
    for (index, segment) in segments.iter().enumerate() {
        if index > 0 {
            out.push('\n');
        }
        let begin_ms = segment.begin_ms.max(0);
        let next_begin = segments
            .get(index + 1)
            .map(|next| next.begin_ms.max(0))
            .filter(|next| *next > begin_ms);
        let end_ms = if segment.end_ms > begin_ms {
            segment.end_ms
        } else if let Some(next) = next_begin {
            next
        } else {
            begin_ms.saturating_add(1_000)
        };
        let text = normalize_srt_text(&segment.text);
        let _ = writeln!(out, "{}", index + 1);
        let _ = writeln!(out, "{} --> {}", srt_clock(begin_ms), srt_clock(end_ms));
        let _ = writeln!(out, "{text}");
    }
    out
}

struct TranscriptChapterGroup<'a> {
    chapter: Option<(usize, &'a ClassChapter)>,
    segments: Vec<&'a TranscriptSegment>,
}

/// 将逐字稿按章节起止时间分段：保持原顺序、不丢句，每个章节标题最多出现一次。
fn group_transcript_by_chapters<'a>(
    segments: &[&'a TranscriptSegment],
    chapters: &[&'a ClassChapter],
) -> Vec<TranscriptChapterGroup<'a>> {
    if chapters.is_empty() {
        return vec![TranscriptChapterGroup {
            chapter: None,
            segments: segments.to_vec(),
        }];
    }

    let mut ordered_chapters: Vec<(usize, &'a ClassChapter)> =
        chapters.iter().copied().enumerate().collect();
    ordered_chapters.sort_by_key(|(index, chapter)| (chapter.start_ms, chapter.end_ms, *index));

    let mut groups: Vec<TranscriptChapterGroup<'a>> = Vec::new();
    let mut cursor: usize = 0;

    for &segment in segments {
        let begin = segment.begin_ms.max(0);
        let target = if begin < ordered_chapters[0].1.start_ms {
            None
        } else {
            while cursor + 1 < ordered_chapters.len()
                && ordered_chapters[cursor + 1].1.start_ms <= begin
            {
                cursor += 1;
            }
            Some(ordered_chapters[cursor])
        };

        let same_group = groups
            .last()
            .is_some_and(|last| last.chapter.map(|(idx, _)| idx) == target.map(|(idx, _)| idx));
        if same_group {
            if let Some(last) = groups.last_mut() {
                last.segments.push(segment);
            }
        } else {
            groups.push(TranscriptChapterGroup {
                chapter: target,
                segments: vec![segment],
            });
        }
    }

    groups
}

fn document_title(metadata: &ClassroomNotesMetadata) -> String {
    let course = metadata.course_title.trim();
    let session = metadata.session_title.trim();
    match (course.is_empty(), session.is_empty()) {
        (false, false) => format!("{course} — {session}"),
        (false, true) => course.to_owned(),
        (true, false) => session.to_owned(),
        (true, true) => "课堂笔记".to_owned(),
    }
}

fn metadata_line(metadata: &ClassroomNotesMetadata) -> Option<String> {
    let mut parts = Vec::new();
    if let Some(time_range) = format_session_time(metadata.start_secs, metadata.end_secs) {
        parts.push(time_range);
    }
    if let Some(room) = metadata
        .room
        .as_deref()
        .map(str::trim)
        .filter(|value| !value.is_empty())
    {
        parts.push(room.to_owned());
    }
    if let Some(lecturer) = metadata
        .lecturer
        .as_deref()
        .map(str::trim)
        .filter(|value| !value.is_empty())
    {
        parts.push(lecturer.to_owned());
    }
    (!parts.is_empty()).then(|| parts.join(" · "))
}

fn format_session_time(start_secs: Option<i64>, end_secs: Option<i64>) -> Option<String> {
    let start_ts = start_secs?;
    let start = DateTime::from_timestamp(start_ts, 0)?.with_timezone(&Shanghai);
    let weekday = match start.weekday() {
        Weekday::Mon => "周一",
        Weekday::Tue => "周二",
        Weekday::Wed => "周三",
        Weekday::Thu => "周四",
        Weekday::Fri => "周五",
        Weekday::Sat => "周六",
        Weekday::Sun => "周日",
    };
    let date_prefix = format!("{} {weekday}", start.format("%Y-%m-%d"));
    let start_clock = start.format("%H:%M");
    if let Some(end_ts) = end_secs
        && let Some(end) = DateTime::from_timestamp(end_ts, 0).map(|dt| dt.with_timezone(&Shanghai))
        && end_ts >= start_ts
    {
        if start.date_naive() == end.date_naive() {
            return Some(format!(
                "{date_prefix} {start_clock}–{}",
                end.format("%H:%M")
            ));
        }
        return Some(format!(
            "{date_prefix} {start_clock}–{}",
            end.format("%Y-%m-%d %H:%M")
        ));
    }
    Some(format!("{date_prefix} {start_clock}"))
}

fn chapter_title(chapter: &ClassChapter, index: usize) -> String {
    let trimmed = normalize_inline(&chapter.headline);
    if trimmed.is_empty() {
        format!("第 {} 章", index + 1)
    } else {
        trimmed
    }
}

fn normalize_inline(raw: &str) -> String {
    raw.split_whitespace().collect::<Vec<_>>().join(" ")
}

fn normalize_srt_text(raw: &str) -> String {
    let lines: Vec<String> = raw
        .lines()
        .map(str::trim)
        .filter(|line| !line.is_empty())
        .map(str::to_owned)
        .collect();
    if lines.is_empty() {
        normalize_inline(raw)
    } else {
        lines.join("\n")
    }
}

fn media_clock(ms: i64) -> String {
    let total_secs = ms.max(0) / 1_000;
    let h = total_secs / 3_600;
    let m = (total_secs % 3_600) / 60;
    let s = total_secs % 60;
    if h > 0 {
        format!("{h}:{m:02}:{s:02}")
    } else {
        format!("{m:02}:{s:02}")
    }
}

fn srt_clock(ms: i64) -> String {
    let clamped = ms.max(0);
    let h = clamped / 3_600_000;
    let m = (clamped % 3_600_000) / 60_000;
    let s = (clamped % 60_000) / 1_000;
    let millis = clamped % 1_000;
    format!("{h:02}:{m:02}:{s:02},{millis:03}")
}

fn sanitize_filename_segment(raw: &str, max_chars: usize) -> String {
    let mut out = String::new();
    let mut prev_underscore = false;
    for ch in raw.trim().chars() {
        if out.chars().count() >= max_chars {
            break;
        }
        let unsafe_char =
            ch.is_control() || matches!(ch, '/' | '\\' | ':' | '*' | '?' | '"' | '<' | '>' | '|');
        if unsafe_char {
            if !prev_underscore {
                out.push('_');
                prev_underscore = true;
            }
        } else {
            out.push(ch);
            prev_underscore = ch == '_';
        }
    }
    out.trim_matches(['_', '.', ' ']).to_owned()
}

fn build_filename(
    metadata: &ClassroomNotesMetadata,
    format: ClassroomNotesFormat,
    flags: RenderFlags,
) -> String {
    let kind = match (
        format,
        flags.included_summary,
        flags.included_chapters,
        flags.included_transcript,
    ) {
        (ClassroomNotesFormat::Srt, ..) | (_, false, false, true) => "逐字稿",
        (_, true, false, false) => "摘要",
        (_, false, true, false) => "章节",
        _ => "课堂笔记",
    };
    let course = sanitize_filename_segment(&metadata.course_title, 24);
    let session = sanitize_filename_segment(&metadata.session_title, 24);
    let mut parts = Vec::new();
    if !course.is_empty() {
        parts.push(course);
    }
    if !session.is_empty() {
        parts.push(session);
    }
    parts.push(kind.to_owned());
    format!("{}.{}", parts.join("_"), format.extension())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sample_metadata() -> ClassroomNotesMetadata {
        ClassroomNotesMetadata {
            course_title: "数学分析/1".into(),
            session_title: "第3周 第1,2节".into(),
            // 2026-11-26 14:00:00 +08:00 -> 1795672800
            start_secs: Some(1_795_672_800),
            end_secs: Some(1_795_678_800),
            room: Some("沙河教3-201".into()),
            lecturer: Some("张老师".into()),
        }
    }

    fn sample_summary() -> ClassSummary {
        ClassSummary {
            summary: Some("本节讲解导数定义与求导法则。".into()),
            keywords: vec!["导数".into(), "微积分".into()],
            qa: vec![ClassQuestion {
                question: "可导与连续的关系是什么？".into(),
                answer: "可导必连续，连续不一定可导。".into(),
                start_ms: 65_000,
            }],
            chapters: vec![
                ClassChapter {
                    start_ms: 10_000,
                    end_ms: 60_000,
                    headline: "导数定义".into(),
                    summary: "从瞬时变化率引入导数。".into(),
                },
                ClassChapter {
                    start_ms: 60_000,
                    end_ms: 120_000,
                    headline: String::new(),
                    summary: "讨论可导与连续。".into(),
                },
            ],
        }
    }

    fn sample_transcript() -> Transcript {
        Transcript {
            segments: vec![
                TranscriptSegment {
                    begin_ms: 2_000,
                    end_ms: 5_000,
                    text: "大家好，准备上课。".into(),
                },
                TranscriptSegment {
                    begin_ms: 12_000,
                    end_ms: 18_000,
                    text: "先看导数的定义。".into(),
                },
                TranscriptSegment {
                    begin_ms: 65_000,
                    end_ms: 65_000,
                    text: "可导一定连续。\n\n反之不成立。".into(),
                },
            ],
        }
    }

    #[test]
    fn markdown_导出全部内容并按章节分组逐字稿() {
        let result = format_notes(
            &sample_metadata(),
            Some(&sample_summary()),
            Some(&sample_transcript()),
            ClassroomNotesExportOptions {
                format: ClassroomNotesFormat::Markdown,
                include_summary: true,
                include_chapters: true,
                include_transcript: true,
                include_timestamps: true,
            },
        )
        .unwrap();

        assert_eq!(
            result.suggested_filename,
            "数学分析_1_第3周 第1,2节_课堂笔记.md"
        );
        assert!(result.included_summary);
        assert!(result.included_chapters);
        assert!(result.included_transcript);
        assert_eq!(result.chapter_count, 2);
        assert_eq!(result.qa_count, 1);
        assert_eq!(result.transcript_segments, 3);

        assert!(result.content.contains("# 数学分析/1 — 第3周 第1,2节"));
        assert!(
            result
                .content
                .contains("> 2026-11-26 周四 14:00–15:40 · 沙河教3-201 · 张老师")
        );
        assert!(result.content.contains("## 摘要"));
        assert!(result.content.contains("导数、微积分"));
        assert!(
            result
                .content
                .contains("#### 可导与连续的关系是什么？（01:05）")
        );
        assert!(result.content.contains("## 章节"));
        assert!(result.content.contains("### 1. 导数定义（00:10 – 01:00）"));
        assert!(result.content.contains("### 2. 第 2 章（01:00 – 02:00）"));
        assert!(result.content.contains("## 逐字稿"));
        // 章节前的开场白不丢失，章节内的片段归入各自小标题。
        let transcript_section = result.content.split("## 逐字稿").nth(1).unwrap();
        let intro_pos = transcript_section
            .find("- [00:02] 大家好，准备上课。")
            .unwrap();
        let ch1_pos = transcript_section
            .find("### 导数定义（00:10 – 01:00）")
            .unwrap();
        let ch1_seg = transcript_section
            .find("- [00:12] 先看导数的定义。")
            .unwrap();
        let ch2_pos = transcript_section
            .find("### 第 2 章（01:00 – 02:00）")
            .unwrap();
        let ch2_seg = transcript_section
            .find("- [01:05] 可导一定连续。 反之不成立。")
            .unwrap();
        assert!(intro_pos < ch1_pos && ch1_pos < ch1_seg && ch1_seg < ch2_pos && ch2_pos < ch2_seg);
    }

    #[test]
    fn txt_关闭时间戳时不输出时间并保持章节分段() {
        let result = format_notes(
            &sample_metadata(),
            Some(&sample_summary()),
            Some(&sample_transcript()),
            ClassroomNotesExportOptions {
                format: ClassroomNotesFormat::Text,
                include_summary: false,
                include_chapters: false,
                include_transcript: true,
                include_timestamps: false,
            },
        )
        .unwrap();

        assert_eq!(
            result.suggested_filename,
            "数学分析_1_第3周 第1,2节_逐字稿.txt"
        );
        assert!(!result.included_summary);
        assert!(!result.included_chapters);
        assert!(result.included_transcript);
        assert!(result.content.contains("【逐字稿】"));
        assert!(result.content.contains("--- 导数定义 ---"));
        assert!(result.content.contains("先看导数的定义。"));
        assert!(!result.content.contains("[00:12]"));
        assert!(!result.content.contains("00:10 – 01:00"));
    }

    #[test]
    fn srt_处理精确毫秒与异常结束时间和多行空行() {
        let result = format_notes(
            &sample_metadata(),
            None,
            Some(&sample_transcript()),
            ClassroomNotesExportOptions {
                format: ClassroomNotesFormat::Srt,
                include_summary: false,
                include_chapters: false,
                include_transcript: true,
                include_timestamps: true,
            },
        )
        .unwrap();

        assert_eq!(
            result.suggested_filename,
            "数学分析_1_第3周 第1,2节_逐字稿.srt"
        );
        assert_eq!(
            result.content,
            concat!(
                "1\n00:00:02,000 --> 00:00:05,000\n大家好，准备上课。\n",
                "\n",
                "2\n00:00:12,000 --> 00:00:18,000\n先看导数的定义。\n",
                "\n",
                "3\n00:01:05,000 --> 00:01:06,000\n可导一定连续。\n反之不成立。\n",
            )
        );
    }

    #[test]
    fn srt_同时选摘要或空内容时返回明确错误() {
        let conflict = format_notes(
            &sample_metadata(),
            Some(&sample_summary()),
            Some(&sample_transcript()),
            ClassroomNotesExportOptions {
                format: ClassroomNotesFormat::Srt,
                include_summary: true,
                include_chapters: false,
                include_transcript: true,
                include_timestamps: true,
            },
        );
        assert!(conflict.is_err());

        let empty = format_notes(
            &sample_metadata(),
            Some(&ClassSummary::default()),
            Some(&Transcript { segments: vec![] }),
            ClassroomNotesExportOptions {
                format: ClassroomNotesFormat::Markdown,
                include_summary: true,
                include_chapters: true,
                include_transcript: true,
                include_timestamps: true,
            },
        );
        assert!(empty.is_err());
    }
}
