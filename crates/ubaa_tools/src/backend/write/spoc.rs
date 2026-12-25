use super::{
    CampusOutcome, CampusWrite, PreparedWrite, ReadError, ReadResult, write_error_outcome,
};
use crate::backend::CampusClient;
use ubaa_core::facade::{SpocSubmitAction, bhpan::BhpanTransfer};

#[derive(Clone, Default, serde::Serialize, serde::Deserialize)]
pub struct SpocSubmitChange {
    pub course_id: String,
    pub assignment_id: String,
    pub course_name: Option<String>,
    pub assignment_title: Option<String>,
    #[serde(skip)]
    pub action: Option<SpocSubmitAction>,
    pub deadline: Option<String>,
    pub allowed_extensions: Vec<String>,
    pub existing_submission: Option<String>,
    #[serde(skip)]
    pub source_path: Option<std::path::PathBuf>,
    pub source_name: Option<String>,
    pub source_size: Option<u64>,
    pub source_origin: Option<String>,
}

impl SpocSubmitChange {
    fn validate_extension(&self) -> ReadResult<()> {
        if let Some(name) = &self.source_name
            && !self.allowed_extensions.is_empty()
        {
            let extension = std::path::Path::new(name)
                .extension()
                .and_then(|s| s.to_str())
                .unwrap_or_default();
            if !self
                .allowed_extensions
                .iter()
                .any(|ext| ext.trim_start_matches('.').eq_ignore_ascii_case(extension))
            {
                return Err(ReadError::Business(format!(
                    "作业仅接受以下格式：{}",
                    self.allowed_extensions.join("、")
                )));
            }
        }
        Ok(())
    }
}

impl CampusClient {
    pub(super) async fn prepare_spoc_submit(
        &self,
        mut change: Box<SpocSubmitChange>,
    ) -> ReadResult<PreparedWrite> {
        if !self.online {
            return Err(ReadError::Unavailable);
        }
        let row = self
            .client
            .spoc_assignment(&change.assignment_id)
            .await?
            .data;
        if row.course_id != change.course_id || row.assignment_id != change.assignment_id {
            return Err(ReadError::Stale);
        }
        change.action = Some(row.submit_action.ok_or_else(|| {
            ReadError::Business(
                row.submit_unavailable_reason
                    .unwrap_or_else(|| "当前作业不可提交".into()),
            )
        })?);
        change.allowed_extensions = row.allowed_extensions;
        change.deadline = row.due_time;
        change.existing_submission = row.submitted_file.and_then(|f| f.file_name);
        change.validate_extension()?;
        let target = format!("{} · {}", row.course_name, row.title);
        change.course_name = Some(row.course_name);
        change.assignment_title = Some(row.title);
        let mut consequence = format!(
            "提交「{}」",
            change
                .source_name
                .as_deref()
                .unwrap_or("确认时选择的本地文件")
        );
        if let Some(previous) = &change.existing_submission {
            use std::fmt::Write;
            let _ = write!(consequence, "，将覆盖已提交的「{previous}」");
        }
        Ok(PreparedWrite {
            action_label: "提交 SPOC 作业".into(),
            command: CampusWrite::SpocSubmit(change),
            target,
            consequence,
            conflicts: vec![],
            baseline: None,
        })
    }

    pub(super) async fn commit_spoc_submit(&self, change: SpocSubmitChange) -> CampusOutcome {
        let (Some(action), Some(path), Some(name)) =
            (change.action, change.source_path, change.source_name)
        else {
            return CampusOutcome::Rejected(None);
        };
        match self
            .client
            .spoc_submit_assignment(action, path, name, BhpanTransfer::new())
            .await
        {
            Ok(_) => CampusOutcome::applied(change.assignment_id, None),
            Err(error) => write_error_outcome(&error.error),
        }
    }
}

#[test]
fn 提交前按作业要求校验扩展名且不序列化本机路径() {
    let mut change = SpocSubmitChange {
        allowed_extensions: vec![".pdf".into()],
        ..Default::default()
    };
    assert!(change.validate_extension().is_ok());
    change.source_name = Some("报告.PDF".into());
    change.source_path = Some("不可外发".into());
    assert!(change.validate_extension().is_ok());
    assert!(!serde_json::json!(change).to_string().contains("不可外发"));
    change.source_name = Some("报告.pdf.zip".into());
    assert!(matches!(
        change.validate_extension(),
        Err(ReadError::Business(_))
    ));
}
