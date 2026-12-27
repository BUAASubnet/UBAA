use crate::command::{
    AgendaCommand, AuthCommand, Command, CommandClass,
    agenda::{self, LocalError, sync::AgendaSyncCommandResult},
    execute_auth_attempt,
    runtime::execute_school_command,
};
use crate::session::{Binding, Error, Session};
use crate::{Delivery, Outcome, Request, runtime::internal};
use chrono::Timelike;
use core::app_service::ConfirmedAccount;
use std::{path::Path, sync::Arc};
use ubaa_core::facade::{self as core, CacheError, ErrorCode, ErrorKind, UbaaClient, UbaaError};

type Result<T> = std::result::Result<T, Error>;

pub(super) async fn desktop_session(
    root: Option<std::path::PathBuf>,
    control: crate::command::CommandControl,
) -> Result<Session> {
    Session::desktop(root.as_deref(), move || control.check().is_ok()).await
}

pub(super) fn open_client(root: &Path) -> Result<UbaaClient> {
    let client = UbaaClient::open(root)?;
    if let Some(service) = crate::app_service::open(root) {
        client.bind_app_service(Arc::new(service));
    }
    Ok(client)
}
pub(super) async fn execute(
    request: Request,
    session: Result<Session>,
    open: impl FnOnce(&Path) -> Result<UbaaClient>,
    confirmed: &mut Option<ConfirmedAccount>,
) -> Delivery {
    let class = request.plan.requirements().class;
    let local = class == CommandClass::Local;
    let mut session = match session {
        Ok(session) => session,
        Err(error) => return Delivery::new(failure(error, local)),
    };
    let outcome = if local {
        local_agenda(&request, &session, open).await
    } else {
        Box::pin(online(&request, &mut session, open, confirmed)).await
    };
    let scope = session.guard();
    if ubaa_core::facade::AccountFence::check_delivery(scope.as_ref()).is_err() {
        if class == CommandClass::SchoolWrite
            && !matches!(
                &request.plan.cli().command,
                Command::Agenda(crate::command::AgendaArgs {
                    command: AgendaCommand::Sync { pull: true, .. }
                })
            )
        {
            // 代次失效后丢弃正文。已交给写执行器的请求可能到达学校，不能提示重新提交。
            let unknown = || {
                UbaaError::outcome_unknown("账号已变更，写入结果未知，请先只读核对，禁止自动重试")
            };
            match outcome {
                Ok(Outcome::Command(handle)) => {
                    return Delivery::new(Outcome::Command(handle.replace_error(unknown())));
                }
                Ok(Outcome::AgendaSync(_)) => return Delivery::new(Outcome::Error(unknown())),
                Ok(
                    Outcome::MailAuth(_)
                    | Outcome::Agenda(_)
                    | Outcome::Error(_)
                    | Outcome::LocalError(_),
                )
                | Err(_) => (),
            }
        }
        return Delivery::new(failure(Error::Conflict, local));
    }
    if class == CommandClass::SchoolWrite && outcome.is_ok() {
        *confirmed = confirmed_account(&session);
    }
    Delivery {
        outcome: outcome.unwrap_or_else(|error| failure(error, local)),
        scope,
    }
}
fn confirmed_account(session: &Session) -> Option<ConfirmedAccount> {
    Some(ConfirmedAccount::from_bound_account(
        session.guard()?,
        session.username()?.to_owned(),
    ))
}
fn failure(error: Error, local: bool) -> Outcome {
    if local {
        return Outcome::LocalError(match error {
            Error::Conflict => LocalError::RegistrationRequired,
            Error::MissingKey => LocalError::CacheKeyMissing,
            Error::MissingCache => LocalError::CacheMissing,
            Error::Material => LocalError::MaterialUnavailable,
            Error::Cache(e) => e.into(),
            Error::Client(_) => LocalError::Storage,
        });
    }
    Outcome::Error(match error {
        Error::Conflict | Error::Cache(CacheError::Inactive | CacheError::Superseded) => {
            UbaaError::new(
                ErrorCode::AuthenticationRequired,
                ErrorKind::Authentication,
                false,
                "当前账号不能执行此命令，请登录后重试",
            )
        }
        Error::Client(e) => e,
        Error::Cache(_) | Error::Material | Error::MissingCache | Error::MissingKey => {
            internal("本机材料或命令运行资源不可用")
        }
    })
}
async fn local_agenda(
    request: &Request,
    session: &Session,
    open: impl FnOnce(&Path) -> Result<UbaaClient>,
) -> Result<Outcome> {
    let store = session.agenda()?;
    let Command::Agenda(args) = &request.plan.cli().command else {
        return Err(Error::Conflict);
    };
    let cache = if matches!(
        args.command,
        AgendaCommand::List {
            school_cache: true,
            ..
        } | AgendaCommand::Export {
            school_cache: true,
            ..
        }
    ) {
        let client = open(session.root())?;
        match session.school_cache(&client).await {
            Err(Error::Cache(CacheError::Corrupt | CacheError::UnsupportedVersion)) => {
                return Ok(Outcome::LocalError(LocalError::CacheCorrupt));
            }
            result => Some(result?),
        }
    } else {
        None
    };
    Ok(Outcome::Agenda(Box::new(agenda::execute_shared_agenda(
        &request.prepared,
        &store,
        cache.as_ref(),
        session.guard().ok_or(Error::Conflict)?,
        &request.control,
    ))))
}
async fn online(
    request: &Request,
    session: &mut Session,
    open: impl FnOnce(&Path) -> Result<UbaaClient>,
    confirmed: &mut Option<ConfirmedAccount>,
) -> Result<Outcome> {
    let command = &request.plan.cli().command;
    if let Command::Auth(args) = command {
        return Box::pin(auth(request, session, &args.command, open, confirmed)).await;
    }
    if !session.can_restore() {
        return Err(Error::Conflict);
    }
    let username = session.username().ok_or(Error::Conflict)?;
    let client = Arc::new(open(session.root())?);
    let _lease = session.listen(client.clone(), true);
    if let Command::Agenda(args) = command
        && let AgendaCommand::Sync { pull, create, .. } = args.command
    {
        session.bind_online(&client, Binding::Sync).await?;
        let action = if pull {
            core::AgendaSyncAction::Pull
        } else if create {
            core::AgendaSyncAction::CreateConfirmed
        } else {
            core::AgendaSyncAction::Push
        };
        return Box::pin(sync(session, &client, username, action)).await;
    }
    let mode = if request.plan.requirements().class == CommandClass::SchoolWrite {
        Binding::Write
    } else {
        Binding::Read
    };
    session.bind_online(&client, mode).await?;
    if let Command::Mail(crate::command::mail::MailCommand::Auth { command }) = command {
        let status = session
            .mail_auth(&client, command, &request.prepared.input)
            .await?;
        return Ok(Outcome::MailAuth(
            crate::command::mail::MailAuthOutput::new(status),
        ));
    }
    let run = execute_school_command(
        &request.prepared,
        &client,
        &request.control,
        &request.transfer,
    );
    Ok(Outcome::Command(
        core::with_command_route_owner(username.to_owned(), Box::pin(run)).await,
    ))
}
async fn auth(
    request: &Request,
    session: &mut Session,
    action: &AuthCommand,
    open: impl FnOnce(&Path) -> Result<UbaaClient>,
    confirmed: &mut Option<ConfirmedAccount>,
) -> Result<Outcome> {
    // 从未登记时仍允许聚合状态检查；显式退出后其他资料目录中的旧双槽不再授权。
    if matches!(action, AuthCommand::Status) && session.guard().is_some() && !session.can_restore()
    {
        return Err(Error::Conflict);
    }
    let logout = if matches!(action, AuthCommand::Logout { .. }) {
        Some(session.revoke().await?)
    } else {
        None
    };
    let client = Arc::new(open(session.root())?);
    let _lease = session.listen(client.clone(), matches!(action, AuthCommand::Status));
    let mut cleanup = Ok(());
    if let Some(logout) = logout {
        cleanup = logout.prepare(&client).await;
        // 清理错误延后报告；守卫一旦失效则不能清理新账号的会话。
        session.guard().ok_or(Error::Conflict)?.check()?;
    } else if matches!(action, AuthCommand::Login(_)) {
        client.check_school_requests()?;
        client.begin_login_candidate()?;
    } else if session.username().is_some() {
        session.bind_online(&client, Binding::Read).await?;
    }
    let result = Box::pin(execute_auth_attempt(
        &request.prepared,
        &client,
        &request.control,
    ))
    .await
    .into_result();
    cleanup?;
    if matches!(action, AuthCommand::Logout { clear_data: true }) && session.username().is_some() {
        session.clear_local().await?;
    }
    if let AuthCommand::Login(options) = action
        && result.authentication_succeeded()
    {
        return Ok(Outcome::Command(
            match session.register(client, options.clear_previous).await {
                Ok(()) => {
                    *confirmed = confirmed_account(session);
                    result.registration_succeeded()
                }
                Err(Error::Client(error))
                    if error.code == ubaa_core::facade::ErrorCode::InvalidInput =>
                {
                    return Ok(Outcome::Error(error));
                }
                Err(_) => result.registration_failed(),
            },
        ));
    }
    Ok(Outcome::Command(result))
}
async fn sync(
    session: &Session,
    client: &UbaaClient,
    username: &str,
    action: core::AgendaSyncAction,
) -> Result<Outcome> {
    let store = session.agenda()?;
    let result = if let Err(e) = Box::pin(client.verify_bhpan_owner(username)).await {
        Err(core::AgendaSyncError::Remote(e.error))
    } else {
        let mut service = core::AgendaSyncService::new(store, session.root().join("agenda_sync"));
        let now = chrono::Utc::now()
            .with_nanosecond(0)
            .ok_or(Error::Material)?
            .fixed_offset();
        Box::pin(service.run(client, action, core::AgendaTime::new(now))).await
    };
    Ok(Outcome::AgendaSync(AgendaSyncCommandResult(result)))
}
