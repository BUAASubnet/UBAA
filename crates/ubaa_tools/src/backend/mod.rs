mod recording;
pub use recording::{
    ExportedRecordingNotes, ExportedRecordingSlides, RecordingFacts, RecordingNotesExportOptions,
    RecordingQuery, RecordingSlideExportOptions, SlideContent, SlidePage,
};
mod academic;
mod write;
pub use write::*;
mod academic_types;
mod assignments;
mod calendar;
mod file_types;
mod files;
mod finance;
pub use finance::format_yuan;
mod grades;
mod mail;
pub use mail::MailWriteChange;
mod guide;
mod ihome;
mod info;
pub use ihome::{AppealFacts, AppealQuery};
mod info_types;
mod space_types;
mod spaces;

pub use academic_types::*;
pub use calendar::{Timeline, TimelineQuery, TimelineRow};
pub use file_types::*;
pub use info_types::*;
use serde::Serialize;
pub use space_types::*;
use std::{future::Future, sync::Arc};
#[cfg(any(test, feature = "test-support"))]
use ubaa_core::facade::MailBindingStatus;
use ubaa_core::facade::{
    AgendaStore, CachePayload, CacheQuery, ConnectionMode, MailDetail, MailFolder,
    MailInboxSnapshot, MailQuery, MailReplyTemplate, MailTarget, OfflineCache, RoutedError,
    UbaaClient, UbaaError,
};

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum ReadError {
    Business(String),
    AuthRequired,
    Stale,
    Unavailable,
}
impl From<UbaaError> for ReadError {
    fn from(error: UbaaError) -> Self {
        use ubaa_core::facade::ErrorCode;
        if error.is_client_closed()
            || error.is_shared_account_conflict()
            || error.is_session_conflict()
        {
            Self::Stale
        } else if error.permits_primary_reauth() || error.is_captcha_required() {
            Self::AuthRequired
        } else if matches!(
            error.code,
            ErrorCode::BusinessUnavailable | ErrorCode::BusinessRejected
        ) {
            Self::Business(error.message)
        } else {
            Self::Unavailable
        }
    }
}
impl From<RoutedError> for ReadError {
    fn from(error: RoutedError) -> Self {
        error.error.into()
    }
}
pub type ReadResult<T> = Result<T, ReadError>;
pub struct CampusClient {
    pub client: Arc<UbaaClient>,
    pub cache: Option<OfflineCache>,
    pub agenda: Option<AgendaStore>,
    pub campus: String,
    pub route: ConnectionMode,
    pub online: bool,
}
pub enum ReadQuery {
    MailFolders,
    MailList(MailQuery),
    MailDetail {
        target: MailTarget,
        binding_epoch: Option<i64>,
        allow_large: bool,
    },
    MailReplyTemplate {
        target: MailTarget,
        binding_epoch: Option<i64>,
        reply_all: bool,
    },
    MaterializeMailAttachment {
        target: MailTarget,
        binding_epoch: Option<i64>,
        attachment_index: u32,
        dest_path: std::path::PathBuf,
    },
    Appeals(AppealQuery),
    Recording(RecordingQuery),
    Timeline(TimelineQuery),
    Assignments,
    AssignmentDetail {
        course_id: String,
        assignment_id: String,
    },
    JudgeDetail {
        course_id: String,
        assignment_id: String,
    },
    BoyaDetail(i64),
    AttendanceDetail {
        course_id: String,
    },
    Academic(AcademicRequest),
    Info(CampusInfoRequest),
    Files(FilesRequest),
    FileDetail(FileEntry),
    MaterializeFile {
        target: FileEntry,
        dest_path: std::path::PathBuf,
    },
    Loans,
    Spaces(SpaceQuery),
    Booking(Space),
    RefreshSpace(Space),
    CampusWebpage(String),
}
impl ReadQuery {
    fn supports_offline(&self) -> bool {
        matches!(
            self,
            ReadQuery::Timeline(_)
                | ReadQuery::Assignments
                | ReadQuery::Academic(AcademicRequest {
                    scope: AcademicScope::Grades | AcademicScope::Credits | AcademicScope::Courses,
                    ..
                })
                | ReadQuery::Info(CampusInfoRequest {
                    scope: CampusInfoScope::AppStatus
                        | CampusInfoScope::CampusGuide
                        | CampusInfoScope::Finance
                        | CampusInfoScope::Reimbursements
                        | CampusInfoScope::Profile
                        | CampusInfoScope::Network
                        | CampusInfoScope::UnreadMailCount
                        | CampusInfoScope::CampusCard,
                    ..
                })
        )
    }
}
pub enum CampusFacts {
    MailFolders(Vec<MailFolder>),
    MailList {
        binding_epoch: i64,
        page: MailInboxSnapshot,
    },
    MailDetail(Box<MailDetail>),
    MailReplyTemplate(MailReplyTemplate),
    Appeals(AppealFacts),
    Recording(RecordingFacts),
    Timeline(Timeline),
    Detail(Detail),
    MaterializedFile {
        bytes: u64,
    },
    Academic(Box<AcademicPage>),
    Info(Box<CampusInfoPage>),
    Files(FilesPage),
    Loans {
        items: Vec<Loan>,
    },
    Spaces(Spaces),
    CampusWebpage(ubaa_core::facade::CampusWebpageOutcome),
}
#[derive(Serialize)]
pub struct Detail {
    pub body: String,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub file_entries: Vec<FileEntry>,
    pub attachments: Vec<String>,
    pub stale: bool,
}
type ClientSource = dyn Fn(&str, u64) -> ReadResult<CampusClient> + Send + Sync;

pub struct CampusBackend(BackendInner);
enum BackendInner {
    Live(Box<ClientSource>),
    #[cfg(any(test, feature = "test-support"))]
    Stub(CampusStub, Box<dyn Fn() -> MailBindingStatus + Send + Sync>),
}
#[cfg(any(test, feature = "test-support"))]
use futures_util::future::BoxFuture;
#[cfg(any(test, feature = "test-support"))]
type StubCall<Input, Output> = Box<dyn Fn(&str, u64, Input) -> Output + Send + Sync>;
#[cfg(any(test, feature = "test-support"))]
pub struct CampusStub {
    pub read: StubCall<ReadQuery, BoxFuture<'static, ReadResult<CampusFacts>>>,
    pub prepare: StubCall<CampusWrite, ReadResult<PreparedWrite>>,
    pub submit: StubCall<PreparedWrite, BoxFuture<'static, CampusOutcome>>,
}
impl CampusBackend {
    pub fn live(
        source: impl Fn(&str, u64) -> ReadResult<CampusClient> + Send + Sync + 'static,
    ) -> Self {
        Self(BackendInner::Live(Box::new(source)))
    }
    #[cfg(any(test, feature = "test-support"))]
    #[must_use]
    pub fn stub(stub: CampusStub) -> Self {
        Self::stub_with_mail(stub, || MailBindingStatus {
            bound: false,
            email: None,
            aliases: Vec::new(),
            binding_epoch: 0,
        })
    }
    #[cfg(any(test, feature = "test-support"))]
    pub fn stub_with_mail(
        stub: CampusStub,
        status: impl Fn() -> MailBindingStatus + Send + Sync + 'static,
    ) -> Self {
        Self(BackendInner::Stub(stub, Box::new(status)))
    }
    #[doc = "# Errors\n账号或授权代次已变化、读取失败时返回错误。"]
    pub async fn read(
        &self,
        account: &str,
        generation: u64,
        query: ReadQuery,
    ) -> ReadResult<CampusFacts> {
        #[allow(clippy::infallible_destructuring_match)]
        let source = match &self.0 {
            BackendInner::Live(source) => source,
            #[cfg(any(test, feature = "test-support"))]
            BackendInner::Stub(stub, _) => return (stub.read)(account, generation, query).await,
        };
        let current = source(account, generation)?;
        let result = Box::pin(current.execute(query)).await;
        let after = source(account, generation)?;
        if !Arc::ptr_eq(&current.client, &after.client) {
            return Err(ReadError::Stale);
        }
        result
    }
}
fn route(mode: ConnectionMode) -> String {
    match mode {
        ConnectionMode::Direct => "direct",
        ConnectionMode::WebVpn => "webvpn",
    }
    .into()
}
impl CampusClient {
    async fn cached(
        &self,
        query: CacheQuery,
        ttl: i64,
        fetch: impl Future<Output = ReadResult<CachePayload>>,
    ) -> ReadResult<(CachePayload, bool)> {
        let cached = self.client.read_cached_query(query).ok().flatten();
        if let Some(record) = cached.as_ref()
            && record.is_fresh(chrono::Utc::now().timestamp(), ttl)
        {
            return Ok((record.payload.clone(), false));
        }
        if self.online {
            match fetch.await {
                Ok(data) => return Ok((data, false)),
                Err(ReadError::Unavailable | ReadError::Business(_)) if cached.is_some() => {}
                Err(error) => return Err(error),
            }
        }
        cached
            .map(|record| (record.payload, true))
            .ok_or(ReadError::Unavailable)
    }
    #[doc = "执行已绑定账号的只读查询。\n# Errors\n会话失效或来源不可用时返回读取错误。"]
    pub async fn execute(&self, query: ReadQuery) -> ReadResult<CampusFacts> {
        if !self.online && !query.supports_offline() {
            return Err(ReadError::Unavailable);
        }
        Ok(match query {
            ReadQuery::MailFolders
            | ReadQuery::MailList(_)
            | ReadQuery::MailDetail { .. }
            | ReadQuery::MailReplyTemplate { .. }
            | ReadQuery::MaterializeMailAttachment { .. } => return self.read_mail(query).await,
            ReadQuery::Appeals(query) => CampusFacts::Appeals(self.appeals(query).await?),
            ReadQuery::Recording(query) => CampusFacts::Recording(self.recording(query).await?),
            ReadQuery::Timeline(query) => CampusFacts::Timeline(self.timeline(query).await?),
            ReadQuery::Assignments => CampusFacts::Timeline(self.assignments().await?),
            ReadQuery::AssignmentDetail {
                course_id,
                assignment_id,
            } => CampusFacts::Detail(self.assignment(&course_id, &assignment_id, false).await?),
            ReadQuery::JudgeDetail {
                course_id,
                assignment_id,
            } => CampusFacts::Detail(self.judge_detail(&course_id, &assignment_id).await?),
            ReadQuery::BoyaDetail(id) => CampusFacts::Detail(self.boya_detail(id).await?),
            ReadQuery::AttendanceDetail { course_id } => {
                CampusFacts::Detail(self.attendance_detail(&course_id).await?)
            }
            ReadQuery::Academic(query) => {
                CampusFacts::Academic(Box::new(self.academic(query).await?))
            }
            ReadQuery::Info(query) => CampusFacts::Info(Box::new(self.info(query).await?)),
            ReadQuery::Files(query) => CampusFacts::Files(self.files(query).await?),
            ReadQuery::MaterializeFile { target, dest_path } => CampusFacts::MaterializedFile {
                bytes: self
                    .materialize_file(
                        target,
                        dest_path,
                        ubaa_core::facade::bhpan::BhpanTransfer::new(),
                    )
                    .await?,
            },
            ReadQuery::FileDetail(target) => CampusFacts::Detail(self.detail(target).await?),
            ReadQuery::Spaces(query) => CampusFacts::Spaces(self.spaces(query).await?),
            ReadQuery::Booking(target) => {
                CampusFacts::Spaces(self.refresh_space(target, true).await?)
            }
            ReadQuery::RefreshSpace(target) => {
                CampusFacts::Spaces(self.refresh_space(target, false).await?)
            }
            ReadQuery::CampusWebpage(url) => {
                let result = self.client.fetch_campus_webpage(&url).await?;
                CampusFacts::CampusWebpage(result.data)
            }
            ReadQuery::Loans => {
                let result = self.client.current_library_loans().await?;
                if result.data.entries.len() != result.data.total as usize {
                    return Err(ReadError::Unavailable);
                }
                let route = route(result.resolution.mode);
                CampusFacts::Loans {
                    items: result
                        .data
                        .entries
                        .into_iter()
                        .map(|row| Loan {
                            id: row.id,
                            title: row.title,
                            loan_date: row.loan_date,
                            due_date: row.due_date,
                            renew_times: row.renew_times,
                            remaining: row.can_renew_times,
                            overdue: match row.status {
                                ubaa_core::facade::LibraryLoanStatus::Other => None,
                                ubaa_core::facade::LibraryLoanStatus::Normal
                                | ubaa_core::facade::LibraryLoanStatus::Soon => Some(false),
                                ubaa_core::facade::LibraryLoanStatus::Overdue => Some(true),
                            },
                            route: route.clone(),
                        })
                        .collect(),
                }
            }
        })
    }
}
