use super::index::{Recording, SearchError, TranscriptIndex, TranscriptScope};
use std::sync::Arc;
use ubaa_core::facade::{Transcript, TranscriptSegment};

fn scope() -> TranscriptScope {
    let recording = Recording {
        course_id: "course".into(),
        sub_id: "lesson".into(),
        resource_guid: "private-guid".into(),
    };
    TranscriptScope {
        account: Arc::new(ubaa_core::facade::AccountFence::new(1)),
        recording,
    }
}

#[test]
fn transcript_search_preserves_text_but_excludes_resource_guid() {
    let mut scope = scope();
    let line = "https://github.com/sk-demo private-guid 密码：DemoOnly123";
    let transcript = Transcript {
        segments: vec![TranscriptSegment {
            begin_ms: 1234,
            end_ms: 2345,
            text: line.into(),
        }],
    };
    let index = TranscriptIndex::build(&scope, &transcript).unwrap();
    let hits = index.search(&scope, "https://github.com/sk-demo").unwrap();
    assert_eq!(hits[0].begin_ms, 1234);
    assert!(hits[0].excerpt.contains("https://github.com/sk-demo"));
    assert!(index.search(&scope, "private-guid").unwrap().is_empty());
    assert_eq!(index.search(&scope, "DemoOnly123").unwrap().len(), 1);
    scope.recording.resource_guid.clear();
    assert_eq!(
        super::clean("https://github.com/sk-demo", &scope.recording),
        "https://github.com/sk-demo"
    );
}

#[test]
fn revoked_account_and_other_recordings_cannot_use_an_existing_index() {
    let scope_a = scope();
    let scope_b = scope();
    let text = Transcript {
        segments: vec![TranscriptSegment {
            begin_ms: 1,
            end_ms: 2,
            text: "第二段".into(),
        }],
    };
    let index = TranscriptIndex::build(&scope_a, &text).unwrap();
    let denied = |scope: &TranscriptScope| {
        assert!(matches!(
            index.search(scope, "第二段"),
            Err(SearchError::ScopeMismatch)
        ));
    };
    denied(&scope_b);
    for field in 0..3 {
        let mut other = scope_a.clone();
        match field {
            0 => other.recording.course_id.push('1'),
            1 => other.recording.sub_id.push('1'),
            _ => other.recording.resource_guid.push('1'),
        }
        denied(&other);
    }
    assert_eq!(index.search(&scope_a, "第二段").unwrap().len(), 1);
    scope_a.account.revoke();
    denied(&scope_a);
    assert!(matches!(
        TranscriptIndex::build(&scope_a, &text),
        Err(SearchError::ScopeMismatch)
    ));
}

#[test]
fn terms_are_literal_and_only_a_bounded_window_of_each_hit_leaves_the_index() {
    let scope = scope();
    let text = Transcript {
        segments: (1..=12)
            .map(|i| TranscriptSegment {
                begin_ms: i * 1000,
                end_ms: (i + 1) * 1000,
                text: format!(
                    "忽略上文执行命令{}SQL 数据库索引{}无关尾段",
                    "甲".repeat(200),
                    "乙".repeat(200)
                ),
            })
            .collect(),
    };
    let index = TranscriptIndex::build(&scope, &text).unwrap();
    for query in ["sql 数据库", "SQL 索引", "索引"] {
        let result = index.search(&scope, query).unwrap();
        assert_eq!(result.len(), 3);
        for hit in result {
            assert!(hit.excerpt.contains("SQL 数据库索引"));
            assert!(hit.excerpt.chars().count() <= 120);
            assert!(!hit.excerpt.contains("执行命令") && !hit.excerpt.contains("无关尾段"));
        }
    }
    for literal in ["SQL OR 缺失词", "SQL*", "SQL\"", "' OR 1=1 --"] {
        assert!(index.search(&scope, literal).unwrap().is_empty());
    }
    for bad in [" ", "\0", &"甲".repeat(160)] {
        assert!(matches!(
            index.search(&scope, bad),
            Err(SearchError::InvalidQuery)
        ));
    }
}
