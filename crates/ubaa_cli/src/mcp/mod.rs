//! 桌面 MCP 独占标准流，不经过普通命令输入、渲染或整进程期限。
mod backend;
pub(crate) mod grant;
pub use grant::{McpGrant, McpScope};
mod projection;
mod queries;
mod server;

use crate::session::Session;
pub use server::serve;
use std::{
    ffi::OsString,
    io::{self, IsTerminal, Write},
    path::Path,
};

pub const HELP: &str = "桌面 MCP：ubaa-cli mcp serve（标准流）\n授权与撤销：ubaa-cli mcp --help";
const USAGE: &str = "ubaa-cli mcp serve
ubaa-cli mcp grant [--agenda-read] [--include-personal-titles] [--agenda-write]
  [--academic] [--spaces] [--campus 学院路|沙河|杭州] [--loans] [--campus-info]
  [--files] [--recordings] [--mail] [--all-readonly]
ubaa-cli mcp status
ubaa-cli mcp revoke
可用 --config-dir <绝对路径> 指定 CLI 目录，优先于 UBAA_CONFIG_DIR。
空间及全部只读授权必须指定校区。全部只读不含个人标题和邮箱，读取邮箱必须显式指定 --mail。本机终端确认后替换原范围。";

fn campus(name: &str) -> bool {
    matches!(name, "学院路" | "沙河" | "杭州")
}

fn scope(args: &[&str]) -> Option<McpScope> {
    let mut scope = McpScope::default();
    let mut words = args.iter().copied();
    while let Some(word) = words.next() {
        match word {
            "--agenda-read" => scope.agenda_read = true,
            "--include-personal-titles" => scope.include_personal_titles = true,
            "--agenda-write" => scope.agenda_write = true,
            "--academic" => scope.academic = true,
            "--spaces" => scope.spaces = true,
            "--campus" if scope.campus.is_none() => scope.campus = Some(words.next()?.into()),
            "--loans" => scope.loans = true,
            "--campus-info" => scope.campus_info = true,
            "--files" => scope.files = true,
            "--mail" => scope.mail = true,
            "--recordings" => scope.recordings = true,
            "--all-readonly" => {
                scope.agenda_read = true;
                scope.academic = true;
                scope.spaces = true;
                scope.loans = true;
                scope.campus_info = true;
                scope.files = true;
                scope.recordings = true;
            }
            _ => return None,
        }
    }
    scope.valid().then_some(scope)
}
fn describe(scope: &McpScope) -> String {
    let mut lines: Vec<_> = queries::tools(scope)
        .into_iter()
        .map(|tool| {
            format!(
                "{}：{}",
                tool.name,
                tool.description.as_deref().unwrap_or_default()
            )
        })
        .collect();
    if scope.agenda_read {
        lines.push(format!(
            "个人标题：{}",
            if scope.include_personal_titles {
                "允许读取"
            } else {
                "不提供"
            }
        ));
    }
    lines.join("\n")
}
fn confirm(username: &str, scope: &McpScope) -> io::Result<bool> {
    let mut out = io::stderr().lock();
    writeln!(
        out,
        "账号：{}\n{}\n本机任何能启动此命令的程序均可调用以上工具，结果可能发送给外部服务。\n输入“确认授权”替换原许可，其他输入取消：",
        username.escape_debug(),
        describe(scope)
    )?;
    out.flush()?;
    let mut reply = String::new();
    io::stdin().read_line(&mut reply)?;
    Ok(reply.trim_end_matches(['\r', '\n']) == "确认授权")
}
async fn execute(args: &[&str], root: Option<&Path>) -> io::Result<i32> {
    let grant = match args {
        [] | ["-h" | "--help"] => {
            writeln!(io::stdout(), "{USAGE}")?;
            return Ok(0);
        }
        ["serve" | "status" | "revoke"] => None,
        ["grant", rest @ ..] if let Some(scope) = scope(rest) => {
            if !io::stdin().is_terminal()
                || !io::stderr().is_terminal()
                || !io::stdout().is_terminal()
            {
                writeln!(io::stderr(), "仅允许在本机交互终端明确授权。")?;
                return Ok(2);
            }
            Some(scope)
        }
        _ => {
            writeln!(io::stderr(), "{USAGE}")?;
            return Ok(2);
        }
    };
    let session = Session::desktop(root, || true)
        .await
        .map_err(|_| io::Error::other("账号材料不可用"))?;
    if args[0] == "serve" {
        return Ok(serve(session, crate::dispatch::open_client).await);
    }
    if let Some(scope) = grant {
        let Some(username) = session.username().filter(|_| session.can_restore()) else {
            writeln!(
                io::stderr(),
                "请先通过 ubaa-cli auth login 登录并允许恢复会话。"
            )?;
            return Ok(3);
        };
        let username = username.to_owned();
        let (approved, scope) =
            tokio::task::spawn_blocking(move || (confirm(&username, &scope), scope)).await?;
        if !approved? {
            writeln!(io::stderr(), "已取消，未改变授权。")?;
            return Ok(2);
        }
        session
            .grant_mcp(scope)
            .await
            .map_err(|_| io::Error::other("授权失败"))?;
        writeln!(io::stdout(), "已授权，请重新启动 MCP 客户端连接。")?;
    } else if args[0] == "revoke" {
        session
            .revoke_mcp()
            .await
            .map_err(|_| io::Error::other("撤销失败"))?;
        writeln!(io::stdout(), "已撤销 MCP 授权。")?;
    } else {
        let grant = session
            .mcp_grant()
            .await
            .map_err(|_| io::Error::other("无法读取授权"))?;
        writeln!(
            io::stdout(),
            "{}",
            grant.map_or_else(|| "未授权".to_owned(), |g| describe(&g.scope))
        )?;
    }
    Ok(0)
}

/// 参数从 `mcp` 后的第一个词开始，拒绝无效编码，不回显参数。
/// # Errors
/// 标准流或本机材料不可用时返回错误。
pub async fn run<'args>(args: &'args [OsString], mut root: Option<&'args Path>) -> io::Result<i32> {
    let mut words = Vec::new();
    let mut args = args.iter();
    while let Some(word) = args.next() {
        if word == "--config-dir" && root.is_none() {
            let Some(path) = args.next() else {
                return Ok(2);
            };
            root = Some(Path::new(path));
        } else if let Some(value) = word.to_str() {
            words.push(value);
        } else {
            return Ok(2);
        }
    }
    if root.is_some_and(Path::is_relative) {
        return Ok(2);
    }
    execute(&words, root).await
}

#[cfg(test)]
mod tests {
    use super::{describe, queries::tools, scope};

    #[test]
    fn 分域授权与只读工具白名单() {
        for args in [
            vec![],
            vec!["--spaces"],
            vec!["--spaces", "--campus", "自动"],
            vec!["--include-personal-titles"],
            vec!["--memory"],
            vec!["--agenda-write", "--yes"],
        ] {
            assert!(scope(&args).is_none());
        }
        let grant = scope(&["--all-readonly", "--campus", "杭州"]).unwrap();
        assert!(!grant.include_personal_titles);
        assert!(!grant.mail);
        let mail = scope(&["--mail"]).unwrap();
        assert!(mail.mail);
        let mail_tools = tools(&mail);
        assert_eq!(
            mail_tools
                .iter()
                .map(|tool| tool.name.as_ref())
                .collect::<Vec<_>>(),
            [
                "campus_mail_folders",
                "campus_mail_list",
                "campus_mail_detail"
            ]
        );
        assert!(
            scope(&["--mail", "--all-readonly", "--campus", "沙河"])
                .unwrap()
                .mail
        );
        let list = tools(&grant);
        assert_eq!(
            list.iter()
                .map(|tool| tool.name.as_ref())
                .collect::<Vec<_>>(),
            [
                "campus_agenda",
                "campus_spaces",
                "campus_academic",
                "campus_loans",
                "campus_info",
                "campus_files",
                "campus_recordings"
            ]
        );
        let write = scope(&["--agenda-write"]).unwrap();
        assert_eq!(tools(&write).len(), 1);
        assert!(
            describe(&write)
                .contains("仅写本机日程，若已开启日程云同步则可能随后自动同步至北航云盘")
        );
    }
}
