//! 校园邮箱只读命令。邮箱连接固定直连，不参与统一认证恢复。
use super::io::routed_data::CliRoutedData;
use super::{CLI_JSON_SCHEMA_VERSION, CliFeature, UnresolvedRoutedJsonMeta};
use clap::{Args, Subcommand};
use std::{io::Write, path::PathBuf};
use ubaa_core::facade::{self as core, MailQuery, MailTarget, UbaaClient, UbaaError};

#[derive(Clone, Subcommand)]
pub enum MailCommand {
    /// 管理当前账号的邮箱客户端专用密码。
    Auth {
        #[command(subcommand)]
        command: MailAuth,
    },
    /// 列出文件夹和未读数。
    Folders,
    /// 按 UID 倒序列出邮件。
    List {
        #[command(flatten)]
        page: MailPage,
        #[arg(long, value_parser = clap::value_parser!(u32).range(1..))]
        before_uid: Option<u32>,
    },
    /// 按关键词检索邮件。
    Search {
        #[arg(value_parser = clap::builder::NonEmptyStringValueParser::new())]
        keyword: String,
        #[command(flatten)]
        page: MailPage,
    },
    /// 读取邮件，保留未读状态。
    Read {
        #[command(flatten)]
        target: Target,
        #[arg(long)]
        allow_large: bool,
    },
    /// 下载指定附件到新文件。
    Attachment {
        #[command(flatten)]
        target: Target,
        #[arg(long)]
        index: u32,
        #[arg(long)]
        out: PathBuf,
    },
}
impl std::fmt::Debug for MailCommand {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(match self {
            Self::Auth { .. } => "Auth",
            Self::Folders => "Folders",
            Self::List { .. } => "List",
            Self::Search { .. } => "Search",
            Self::Read { .. } => "Read",
            Self::Attachment { .. } => "Attachment",
        })
    }
}

#[derive(Clone, Subcommand)]
pub enum MailAuth {
    /// 通过 IMAP 校验后存入系统安全存储。
    Set {
        #[arg(long)]
        email: String,
        /// 从标准输入读取一行客户端专用密码。
        #[arg(long)]
        password_stdin: bool,
    },
    /// 查看本机绑定状态。
    Status,
    /// 删除本机绑定。
    Clear,
}
#[derive(Clone, Debug, Args)]
pub struct MailPage {
    #[arg(long, default_value = "INBOX")]
    folder: String,
    #[arg(long, default_value_t = 20, value_parser = clap::value_parser!(u32).range(1..=50))]
    limit: u32,
}
#[derive(Clone, Debug, Args)]
pub struct Target {
    #[arg(value_parser = clap::value_parser!(u32).range(1..))]
    uid: u32,
    #[arg(long)]
    folder: String,
    #[arg(long, value_parser = clap::value_parser!(u32).range(1..))]
    uid_validity: u32,
}
impl From<Target> for MailTarget {
    fn from(t: Target) -> Self {
        Self {
            folder: t.folder,
            uid_validity: t.uid_validity,
            uid: t.uid,
        }
    }
}

// CLI 只恢复主邮箱，保持既有 JSON 字段和架构。
#[derive(serde::Serialize, schemars::JsonSchema)]
struct MailBindingStatus {
    bound: bool,
    email: Option<String>,
    binding_epoch: i64,
}

#[derive(serde::Serialize, schemars::JsonSchema)]
#[serde(rename_all = "camelCase")]
pub struct MailAuthOutput {
    schema_version: u32,
    ok: bool,
    data: MailBindingStatus,
    meta: UnresolvedRoutedJsonMeta,
}
impl MailAuthOutput {
    pub(crate) fn new(data: core::MailBindingStatus) -> Self {
        Self {
            schema_version: CLI_JSON_SCHEMA_VERSION,
            ok: true,
            data: MailBindingStatus {
                bound: data.bound,
                email: data.email,
                binding_epoch: data.binding_epoch,
            },
            meta: UnresolvedRoutedJsonMeta::new(CliFeature::Mail),
        }
    }
    pub(crate) fn render(self, json: bool, out: &mut impl Write, err: &mut impl Write) -> i32 {
        let result = if json {
            super::io::input::write_json(out, &self)
        } else if let Some(email) = self.data.email {
            writeln!(out, "已绑定校园邮箱 {email}")
        } else {
            writeln!(out, "未绑定校园邮箱")
        };
        super::runtime::finish_output(if result.is_ok() { 0 } else { 7 }, out, err)
    }
}

impl MailCommand {
    pub(crate) async fn read(self, client: &UbaaClient) -> core::RoutedResult<CliRoutedData> {
        let mode = core::ConnectionMode::Direct;
        let resolution = core::RouteResolution {
            mode,
            policy: core::RoutePolicy::Direct,
            diagnostic: core::RouteDiagnostic::new(core::NetworkState::Unknown, mode),
        };
        self.execute(client)
            .await
            .map(|data| core::Routed { data, resolution })
            .map_err(|error| core::RoutedError {
                error,
                resolution: Some(resolution),
            })
    }

    async fn execute(self, client: &UbaaClient) -> core::Result<CliRoutedData> {
        let epoch = client.mail_binding_status().binding_epoch;
        let (page, before_uid, keyword) = match self {
            Self::Auth { .. } => return Err(UbaaError::invalid_input("邮箱绑定需要本机账号会话")),
            Self::Folders => return Ok(client.mail_folders(epoch).await?.into()),
            Self::List { page, before_uid } => (page, before_uid, None),
            Self::Search { keyword, page } => (page, None, Some(keyword)),
            Self::Read {
                target,
                allow_large,
            } => {
                return Ok(Box::new(
                    client
                        .mail_detail(epoch, &target.into(), None, allow_large)
                        .await?,
                )
                .into());
            }
            Self::Attachment { target, index, out } => {
                client
                    .mail_download_attachment(epoch, &target.into(), index, &out)
                    .await?;
                return Ok(out.into());
            }
        };
        Ok(client
            .mail_list(
                epoch,
                &MailQuery {
                    folder: page.folder,
                    limit: page.limit,
                    before_uid,
                    keyword,
                },
            )
            .await?
            .into())
    }
}

#[test]
fn 绑定输出和架构保持原有字段() {
    let output = MailAuthOutput::new(core::MailBindingStatus {
        bound: true,
        email: Some("me@buaa.edu.cn".into()),
        binding_epoch: 3,
        aliases: vec!["alias@buaa.edu.cn".into()],
    });
    assert_eq!(
        serde_json::to_value(output).unwrap()["data"],
        serde_json::json!({
            "bound": true, "email": "me@buaa.edu.cn", "binding_epoch": 3
        })
    );
    let schema: serde_json::Value = schemars::schema_for!(MailAuthOutput).into();
    assert_eq!(
        schema["$defs"]["MailBindingStatus"]["properties"]
            .as_object()
            .unwrap()
            .len(),
        3
    );
}

#[test]
fn 只接受终端或标准输入专用密码且拒绝发信() {
    use super::parse;
    let set = [
        "ubaa-cli",
        "mail",
        "auth",
        "set",
        "--email",
        "fixture@buaa.edu.cn",
    ];
    for extra in [
        vec!["fixture-secret"],
        vec!["--password", "fixture-secret"],
        vec!["--password=fixture-secret"],
    ] {
        let error = parse(set.into_iter().chain(extra)).err().unwrap();
        let mut err = Vec::new();
        assert_ne!(error.render(&mut Vec::new(), &mut err), 0);
        assert!(!String::from_utf8(err).unwrap().contains("fixture-secret"));
    }
    for extra in [vec![], vec!["--password-stdin"]] {
        assert!(
            parse(set.into_iter().chain(extra))
                .unwrap()
                .requirements()
                .stdin
        );
    }
    assert!(parse(["ubaa-cli", "mail", "send"]).is_err());
}

#[test]
fn 邮箱只读命令不触发统一认证恢复且详情必须指定完整目标() {
    use super::{CommandClass, parse};
    let plan = |args: &[&str]| parse(["ubaa-cli", "mail"].into_iter().chain(args.iter().copied()));
    for args in [
        &["folders"][..],
        &[
            "list",
            "--folder",
            "INBOX",
            "--limit",
            "10",
            "--before-uid",
            "99",
        ],
        &["search", "通知", "--folder", "INBOX", "--limit", "20"],
        &[
            "read",
            "3",
            "--folder",
            "INBOX",
            "--uid-validity",
            "2",
            "--allow-large",
        ],
        &[
            "attachment",
            "3",
            "--folder",
            "INBOX",
            "--uid-validity",
            "2",
            "--index",
            "0",
            "--out",
            "fixture",
        ],
    ] {
        let command = plan(args).unwrap();
        assert_eq!(command.cli().feature(), CliFeature::Mail);
        assert_eq!(command.requirements().class, CommandClass::Readonly);
        assert!(command.requirements().recovery_target.is_none());
    }
    assert!(plan(&["read", "3", "--folder", "INBOX"]).is_err());
    assert!(plan(&["read", "3", "--uid-validity", "2"]).is_err());
}
