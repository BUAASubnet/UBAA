//! 个人文件作业的预检、单次提交与原路线核对。
mod file;
mod upload;

use super::{
    SpocCredential, calendar::normalize_datetime, detail::fetch_submission, files::business_post,
    get_assignment_detail, parser::SubmissionRaw,
};
use crate::{
    domain::{
        ConnectionMode, SpocSubmissionStatus, SpocSubmitAction, SpocSubmitReceipt,
        SpocSubmitSummary,
        bhpan::{BhpanTransferPhase as Phase, transfer::BhpanTransfer},
    },
    error::{ErrorCode, ErrorKind, Result, UbaaError},
    runtime::ClientRuntime,
};
use file::Source;
use std::path::Path;

const CHUNK: u64 = 2_048_000;
const SUBMIT: &str = "https://spoc.buaa.edu.cn/spocnewht/kczy/submitKcz2";
pub(super) fn chunk_count(size: u64) -> u64 {
    (size / CHUNK).max(1)
}
pub(super) fn chunk_len(size: u64, number: u64) -> u64 {
    if number == chunk_count(size) {
        size - (number - 1) * CHUNK
    } else {
        CHUNK
    }
}

/// 仅能消费一次的本机文件意图，路径和摘要不投影到日志或持久缓存。
pub struct SpocPreparedSubmission {
    action: SpocSubmitAction,
    previous: Option<PreviousSubmission>,
    source: Source,
    summary: SpocSubmitSummary,
    route: ConnectionMode,
    generation: uuid::Uuid,
    transfer: BhpanTransfer,
}

struct PreviousSubmission {
    file_id: Option<String>,
    count: Option<u32>,
    submitted_at: Option<String>,
}

impl PreviousSubmission {
    // 秒传可能复用旧文件。预检缺少文件 ID 时，回查补齐 ID 也不能证明提交成功。
    fn advanced(&self, record: &SubmissionRaw) -> bool {
        let time =
            |value: &str| chrono::NaiveDateTime::parse_from_str(value, "%Y-%m-%d %H:%M:%S").ok();
        let submitted_at = normalize_datetime(record.tjsj.as_deref());
        self.count
            .zip(record.submission_count())
            .is_some_and(|(old, new)| new > old)
            || self
                .submitted_at
                .as_deref()
                .and_then(time)
                .zip(submitted_at.as_deref().and_then(time))
                .is_some_and(|(old, new)| new > old)
    }
}

impl SpocPreparedSubmission {
    #[must_use]
    pub fn assignment_id(&self) -> &str {
        &self.action.assignment_id
    }
    #[must_use]
    pub const fn summary(&self) -> &SpocSubmitSummary {
        &self.summary
    }
    pub(crate) const fn route(&self) -> ConnectionMode {
        self.route
    }
}

pub(crate) async fn prepare(
    runtime: &mut ClientRuntime,
    action: &SpocSubmitAction,
    path: &Path,
    name: &str,
    transfer: BhpanTransfer,
) -> Result<SpocPreparedSubmission> {
    transfer.claim()?;
    let result = async {
        file::validate_name(name)?;
        let detail = tokio::select! {
            biased;
            error = transfer.cancelled() => return Err(error),
            result = get_assignment_detail(runtime, &action.assignment_id) => result?,
        };
        let current = detail.submit_action.ok_or_else(|| {
            UbaaError::invalid_input(
                detail
                    .submit_unavailable_reason
                    .unwrap_or_else(|| "请刷新作业详情".into()),
            )
        })?;
        if action.course_id != current.course_id || action.assignment_id != current.assignment_id {
            return Err(UbaaError::invalid_input("作业目标已变化，请重新准备"));
        }
        let source = Source::open(path, name, &current.allowed_extensions, &transfer).await?;
        let now = chrono::DateTime::<chrono::Utc>::from(runtime.now())
            .with_timezone(&chrono_tz::Asia::Shanghai)
            .naive_local();
        let past_due = detail
            .due_time
            .as_deref()
            .and_then(|value| {
                chrono::NaiveDateTime::parse_from_str(value, "%Y-%m-%d %H:%M:%S").ok()
            })
            .map(|deadline| now > deadline);
        let summary = SpocSubmitSummary {
            title: detail.title,
            course_name: detail.course_name,
            file_name: source.name.clone(),
            byte_len: source.size,
            due_time: detail.due_time,
            past_due,
            late_submission_deadline: detail.late_submission_deadline,
            submission_count: detail.submission_count.or_else(|| {
                (detail.submission_status == SpocSubmissionStatus::Unsubmitted).then_some(0)
            }),
        };
        transfer.set(Phase::AwaitingConfirmation, 0, source.size);
        Ok(SpocPreparedSubmission {
            action: current,
            previous: (detail.submitted_file.is_some()
                || detail.submission_status == SpocSubmissionStatus::Submitted)
                .then(|| PreviousSubmission {
                    file_id: detail.submitted_file.map(|file| file.file_id),
                    count: detail.submission_count,
                    submitted_at: detail.submitted_at,
                }),
            source,
            summary,
            route: runtime.mode(),
            generation: runtime.authentication_generation(),
            transfer: transfer.clone(),
        })
    }
    .await;
    if result.is_err() && transfer.ensure_active().is_ok() {
        transfer.set(Phase::Failed, 0, 0);
    }
    result
}

pub(crate) async fn confirm(
    runtime: &mut ClientRuntime,
    prepared: SpocPreparedSubmission,
) -> Result<SpocSubmitReceipt> {
    let progress = &prepared.transfer;
    let result = async {
        if prepared.generation != runtime.authentication_generation() {
            return Err(UbaaError::invalid_input("作业会话已变化，请重新准备"));
        }
        let mut file = prepared.source.verify(progress).await?;
        let (id, credential) =
            upload::upload(runtime, &prepared.source, &mut file, progress).await?;
        progress.ensure_active()?;
        progress.set(
            Phase::Submitting,
            prepared.source.size,
            prepared.source.size,
        );
        submit_and_verify(
            runtime,
            &prepared.action,
            &prepared.source,
            &id,
            &credential,
            progress,
            prepared.previous.as_ref(),
        )
        .await
    }
    .await;
    let phase = match &result {
        Ok(_) => Phase::Completed,
        Err(error) if error.code == ErrorCode::OutcomeUnknown => Phase::OutcomeUnknown,
        Err(_) => Phase::Failed,
    };
    progress.set(phase, progress.progress().bytes, prepared.source.size);
    result
}

async fn submit_and_verify(
    runtime: &mut ClientRuntime,
    action: &SpocSubmitAction,
    source: &Source,
    id: &str,
    credential: &SpocCredential,
    progress: &BhpanTransfer,
    previous: Option<&PreviousSubmission>,
) -> Result<SpocSubmitReceipt> {
    let url = runtime.url(SUBMIT)?;
    let mut request = business_post(url.clone(), credential)
        .with_header("Content-Type", "application/x-www-form-urlencoded");
    // ytjcs=2 是官方提交页的固定值，与学生实际已提交次数无关。
    request.body = encode(&[
        ("kczyid", &action.assignment_id),
        ("tjfs", "5"),
        ("scwjid", id),
        ("scwjid_name", &source.name),
        ("tjlx", "5"),
        ("ytjcs", "2"),
        ("sskcid", &action.course_id),
    ])
    .into_bytes();
    // 上传和最终提交分别判断是否发出。最终 POST 收到拦截页也只能原路核对；
    // 即使最终请求未发送，先前发出的分片或合并请求仍禁止重放整条命令。
    let uploaded = runtime.has_sent_write();
    runtime.begin_non_idempotent_operation();
    let response = runtime
        .request_non_idempotent_with_pre_send_check(request, |_| progress.ensure_active())
        .await;
    let sent = runtime.has_sent_write() || runtime.ctx.campus_network_write_status.is_some();
    runtime.ctx.non_idempotent_boundary_crossed = uploaded || sent;
    match response {
        Err(error) if !sent => return Err(error),
        Ok(response) if response.status == 200 && response.final_url == url => {
            if let Ok(envelope) =
                serde_json::from_slice::<super::Envelope<serde_json::Value>>(&response.body)
                && envelope.code != 200
                && let Some(message) = envelope.msg.filter(|msg| !msg.trim().is_empty())
            {
                return Err(UbaaError::new(
                    ErrorCode::BusinessRejected,
                    ErrorKind::Upstream,
                    false,
                    "学校未接受本次作业提交",
                )
                .with_private_display_message(message));
            }
        }
        _ => {}
    }
    progress.set(Phase::Checking, source.size, source.size);
    let record = fetch_submission(runtime, action.assignment_id.clone(), credential)
        .await
        .ok()
        .flatten()
        .filter(|record| {
            record.scwjid.as_deref() == Some(id)
                && super::map_submission_status(record.tjzt.as_deref(), true)
                    == SpocSubmissionStatus::Submitted
                && previous.is_none_or(|old| {
                    old.file_id.as_deref().is_some_and(|prior| prior != id) || old.advanced(record)
                })
        })
        .ok_or_else(|| {
            UbaaError::outcome_unknown("作业提交结果未知，请刷新详情核对，不要重复提交")
        })?;
    Ok(SpocSubmitReceipt {
        file_name: source.name.clone(),
        file_id: id.into(),
        submitted_at: normalize_datetime(record.tjsj.as_deref()),
    })
}

fn encode(pairs: &[(&str, &str)]) -> String {
    url::form_urlencoded::Serializer::new(String::new())
        .extend_pairs(pairs.iter().copied())
        .finish()
}

#[cfg(test)]
mod boundary_tests {
    use super::{chunk_count, chunk_len};

    #[test]
    fn 文件实际分片覆盖完整长度且遵守整除计算() {
        let fixture: serde_json::Value = serde_json::from_str(include_str!(concat!(
            env!("CARGO_MANIFEST_DIR"),
            "/../../fixtures/business_contracts/boundaries.json"
        )))
        .unwrap();
        for row in fixture["spocChunks"].as_array().unwrap() {
            let size = row[0].as_u64().unwrap();
            let expected = row[1].as_u64().unwrap();
            let count = chunk_count(size);
            assert_eq!(count, expected, "长度 {size}");
            assert_eq!((1..=count).map(|i| chunk_len(size, i)).sum::<u64>(), size);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::ports::{HttpRequest, HttpResponse, HttpTransport};
    use crate::session::FileSessionStore;
    use std::sync::{
        Arc,
        atomic::{AtomicUsize, Ordering},
    };

    struct Readback {
        failure: ErrorCode,
        calls: Arc<AtomicUsize>,
    }
    #[async_trait::async_trait]
    impl HttpTransport for Readback {
        async fn execute(&self, request: HttpRequest) -> Result<HttpResponse> {
            let seq = self.calls.fetch_add(1, Ordering::SeqCst);
            if seq == 0 {
                assert_eq!(request.url, SUBMIT);
                if self.failure == ErrorCode::UpstreamChanged {
                    return Err(UbaaError::upstream_changed("合成响应超限"));
                }
                return Err(UbaaError::new(
                    self.failure,
                    ErrorKind::Network,
                    true,
                    "合成写后失败",
                ));
            }
            assert_eq!(seq, 1);
            assert!(
                request
                    .url
                    .starts_with(super::super::detail::SUBMISSION_URL)
            );
            Ok(HttpResponse::new(
                200,
                request.url,
                br#"{"code":200,"content":{"scwjid":"fixture-file","tjzt":"1"}}"#.to_vec(),
            ))
        }
    }

    #[tokio::test]
    async fn sent_submit_reads_back_after_transport_or_body_failure() {
        let root = crate::test_tmp::test_temp_dir("ubaa_spoc_submit_readback").unwrap();
        let path = root.join("report.txt");
        std::fs::write(&path, "fixture").unwrap();
        let action = SpocSubmitAction {
            assignment_id: "fixture-assignment".into(),
            course_id: "fixture-course".into(),
            allowed_extensions: vec!["txt".into()],
            max_submissions: None,
            due_time: None,
            late_submission_deadline: None,
        };
        for failure in [
            ErrorCode::Timeout,
            ErrorCode::NetworkError,
            ErrorCode::OutcomeUnknown,
            ErrorCode::UpstreamChanged,
        ] {
            let progress = BhpanTransfer::new();
            let source = Source::open(&path, "report.txt", &action.allowed_extensions, &progress)
                .await
                .unwrap();
            let calls = Arc::new(AtomicUsize::new(0));
            let mut runtime = ClientRuntime::new(
                ConnectionMode::Direct,
                Readback {
                    failure,
                    calls: Arc::clone(&calls),
                },
                FileSessionStore::new(&root).unwrap(),
            )
            .unwrap();
            runtime.refresh_authentication(&mut || {}).unwrap();
            let credential = SpocCredential::new("fixture".into(), "01".into());
            runtime.begin_non_idempotent_operation();
            let result = submit_and_verify(
                &mut runtime,
                &action,
                &source,
                "fixture-file",
                &credential,
                &progress,
                None,
            )
            .await
            .unwrap();
            assert_eq!(result.file_id, "fixture-file");
            assert_eq!(calls.load(Ordering::SeqCst), 2);
            assert_eq!(progress.progress().phase, Phase::Checking);
        }
    }
}
