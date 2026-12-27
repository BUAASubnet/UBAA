use super::McpScope;
use super::queries::{Open, invalid, read_error, runtime_error, unavailable};
use crate::session::{Binding, Session};
use rmcp::ErrorData;
use schemars::JsonSchema;
use serde::{Deserialize, de::DeserializeOwned};
use serde_json::Value;
use std::sync::Arc;
use ubaa_core::facade::{CampusArea, ConnectionMode, RoutePolicy, with_command_route_owner};
use ubaa_tools::backend::{
    AcademicRequest, CampusClient, FileEntry, FilesRequest, FilesScope, FilesView, ReadQuery,
    RecordingQuery, SpaceQuery, SpaceScope,
};

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub(super) struct Empty {}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub(super) struct Files {
    scope: FilesScope,
    view: Option<FilesView>,
    target: Option<FileEntry>,
    #[serde(default)]
    detail: bool,
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub(super) struct Recording {
    course_id: String,
    sub_id: Option<String>,
    keyword: Option<String>,
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub(super) struct MailList {
    folder: Option<String>,
    before_uid: Option<u32>,
    #[schemars(range(min = 1, max = 50))]
    limit: Option<u32>,
    keyword: Option<String>,
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub(super) struct MailDetail {
    folder: String,
    uid_validity: u32,
    uid: u32,
}

fn parse<T: DeserializeOwned>(args: Value) -> Result<T, ErrorData> {
    serde_json::from_value(args).map_err(|_| invalid())
}

fn file_query(args: Value) -> Result<ReadQuery, ErrorData> {
    let Files {
        scope,
        view,
        target,
        detail,
    } = parse(args)?;
    if let Some(selected) = view.or_else(|| target.as_ref().map(|file| file.view))
        && (!matches!(
            (scope, selected),
            (
                FilesScope::Bhpan,
                FilesView::Directory | FilesView::Shares | FilesView::Trash
            ) | (
                FilesScope::CloudPrint,
                FilesView::Documents | FilesView::Scans
            ) | (
                FilesScope::SpocFiles,
                FilesView::Courses | FilesView::Assignments
            )
        ) || target.as_ref().is_some_and(|file| file.view != selected))
    {
        return Err(invalid());
    }
    Ok(if detail {
        let file = target.ok_or_else(invalid)?;
        if !matches!(file.view, FilesView::Directory | FilesView::Courses) {
            return Err(invalid());
        }
        ReadQuery::FileDetail(file)
    } else {
        ReadQuery::Files(FilesRequest {
            scope,
            view,
            target,
        })
    })
}

fn mail_list(args: Value) -> Result<ReadQuery, ErrorData> {
    let list: MailList = parse(args)?;
    let limit = list.limit.unwrap_or(20);
    let folder = list.folder.unwrap_or_else(|| "INBOX".into());
    if !(1..=50).contains(&limit)
        || list.before_uid == Some(0)
        || folder.trim().is_empty()
        || list.keyword.as_ref().is_some_and(|s| s.trim().is_empty())
    {
        return Err(invalid());
    }
    Ok(ReadQuery::MailList(ubaa_core::facade::MailQuery {
        folder,
        limit,
        before_uid: list.before_uid,
        keyword: list.keyword,
    }))
}

fn query(
    scope: &McpScope,
    name: &str,
    args: Value,
) -> Result<(ReadQuery, Option<String>), ErrorData> {
    let mut keyword = None;
    let query = match name {
        "campus_mail_folders" if scope.mail => {
            let _: Empty = parse(args)?;
            ReadQuery::MailFolders
        }
        "campus_mail_list" if scope.mail => mail_list(args)?,
        "campus_mail_detail" if scope.mail => {
            let MailDetail {
                folder,
                uid_validity,
                uid,
            } = parse(args)?;
            if folder.trim().is_empty() || uid_validity == 0 || uid == 0 {
                return Err(invalid());
            }
            ReadQuery::MailDetail {
                target: ubaa_core::facade::MailTarget {
                    folder,
                    uid_validity,
                    uid,
                },
                binding_epoch: None,
                allow_large: false,
            }
        }
        "campus_academic" if scope.academic => {
            let request: AcademicRequest = parse(args)?;
            if request.fit_free == Some(true) && !scope.agenda_read {
                return Err(invalid());
            }
            ReadQuery::Academic(request)
        }
        "campus_loans" if scope.loans => {
            let _: Empty = parse(args)?;
            ReadQuery::Loans
        }
        "campus_info" if scope.campus_info => ReadQuery::Info(parse(args)?),
        "campus_files" if scope.files => file_query(args)?,
        "campus_spaces" if scope.spaces => {
            if args.as_object().is_none_or(|fields| {
                fields.keys().any(|key| {
                    !matches!(
                        key.as_str(),
                        "scope" | "campuses" | "date" | "building" | "start_time" | "end_time"
                    )
                })
            }) {
                return Err(invalid());
            }
            let mut request: SpaceQuery = parse(args)?;
            let campus = scope.campus.as_ref().ok_or_else(invalid)?;
            if request
                .campuses
                .as_ref()
                .is_some_and(|names| names.as_slice() != std::slice::from_ref(campus))
                || (!matches!(request.scope, SpaceScope::MyBookings)
                    && request
                        .date
                        .as_deref()
                        .is_none_or(|day| day.parse::<chrono::NaiveDate>().is_err()))
            {
                return Err(invalid());
            }
            request.campuses = Some(vec![campus.clone()]);
            ReadQuery::Spaces(request)
        }
        "campus_recordings" if scope.recordings => {
            let Recording {
                course_id,
                sub_id,
                keyword: search,
            } = parse(args)?;
            if course_id.trim().is_empty() || sub_id.as_ref().is_some_and(|id| id.trim().is_empty())
            {
                return Err(invalid());
            }
            ReadQuery::Recording(match (sub_id, search) {
                (None, None) => RecordingQuery::Catalog(course_id),
                (Some(sub_id), None) => RecordingQuery::Summary { course_id, sub_id },
                (Some(sub_id), Some(term)) if (2..=64).contains(&term.trim().chars().count()) => {
                    keyword = Some(term.trim().to_owned());
                    RecordingQuery::Transcript { course_id, sub_id }
                }
                _ => return Err(invalid()),
            })
        }
        _ => return Err(invalid()),
    };
    Ok((query, keyword))
}

pub(super) struct FileSession {
    backend: CampusClient,
    _lease: crate::session::ClientLease,
}

pub(super) async fn read(
    session: &Session,
    scope: &McpScope,
    open: &Open,
    name: &str,
    args: Value,
    files: &mut Option<FileSession>,
) -> Result<Value, ErrorData> {
    let (request, keyword) = query(scope, name, args)?;
    let owner = session.username().ok_or_else(unavailable)?.to_owned();
    let is_file = name == "campus_files";
    let connection = if is_file && let Some(existing) = files.take() {
        existing
    } else {
        connect(session, open, &request).await?
    };
    let facts = with_command_route_owner(owner, Box::pin(connection.backend.execute(request)))
        .await
        .map_err(read_error)?;
    if is_file {
        *files = Some(connection);
    }
    super::projection::output(
        facts,
        scope,
        keyword.as_deref(),
        session.username().ok_or_else(unavailable)?,
    )
}

async fn connect(
    session: &Session,
    open: &Open,
    request: &ReadQuery,
) -> Result<FileSession, ErrorData> {
    let client = Arc::new(open(session.root()).map_err(runtime_error)?);
    let lease = session.listen(client.clone(), false);
    let cache = session
        .bind_online(&client, Binding::Read)
        .await
        .map_err(runtime_error)?;
    let route = match client.default_route_policy() {
        RoutePolicy::Auto => client
            .active_routes()
            .first()
            .copied()
            .unwrap_or(ConnectionMode::Direct),
        RoutePolicy::Direct => ConnectionMode::Direct,
        RoutePolicy::WebVpn => ConnectionMode::WebVpn,
    };
    let campus = match client.account_scope().effective_campus() {
        CampusArea::Beijing => "北京",
        CampusArea::Hangzhou => "杭州",
    };
    let agenda = if matches!(
        request,
        ReadQuery::Academic(AcademicRequest {
            fit_free: Some(true),
            ..
        })
    ) {
        Some(session.agenda().map_err(runtime_error)?)
    } else {
        None
    };
    let backend = CampusClient {
        client,
        cache,
        agenda,
        campus: campus.into(),
        route,
        online: true,
    };
    Ok(FileSession {
        backend,
        _lease: lease,
    })
}

#[test]
fn 邮箱须独立授权且不能更改已读状态或放宽大小限制() {
    use serde_json::json;
    let grant = McpScope {
        mail: true,
        ..Default::default()
    };
    let target = json!({"folder":"INBOX","uid_validity":2,"uid":3});
    for (name, args) in [
        ("campus_mail_folders", json!({})),
        ("campus_mail_list", json!({"keyword":"通知"})),
        ("campus_mail_detail", target.clone()),
    ] {
        assert!(query(&McpScope::default(), name, args.clone()).is_err());
        assert!(query(&grant, name, args).is_ok());
    }
    for key in ["peek_only", "allow_large"] {
        let mut args = target.clone();
        args[key] = json!(true);
        assert!(query(&grant, "campus_mail_detail", args).is_err());
    }
    assert!(query(&grant, "campus_mail_send", json!({})).is_err());
}
