//! 桌面 MCP 独占标准流，不经过普通命令输入、渲染或整进程期限。
mod queries;
mod server;

pub use server::serve;
use std::{
    ffi::OsString,
    io::{self, IsTerminal, Write},
};
use ubaa_runtime::{McpScope, Session};
use ubaa_tools::classrooms::Campus;

pub const HELP: &str =
    "桌面只读 MCP：ubaa-cli mcp serve（标准流）\n授权与撤销：ubaa-cli mcp --help";
const USAGE: &str = "ubaa-cli mcp serve\nubaa-cli mcp grant [campus_agenda] [find_study_classrooms 校区]\nubaa-cli mcp status\nubaa-cli mcp revoke\n\n授权时至少选择一个工具。校区为学院路、沙河或杭州。请在本机终端确认，重新授权将替换原范围。";

fn campus(name: &str) -> Option<Campus> {
    serde_json::from_value(serde_json::Value::String(name.to_owned())).ok()
}

fn scope(args: &[&str]) -> Option<McpScope> {
    let agenda = args.first() == Some(&queries::AGENDA);
    let campus = match &args[usize::from(agenda)..] {
        [] if agenda => None,
        [queries::ROOMS, name] if campus(name).is_some() => Some((*name).to_owned()),
        _ => return None,
    };
    Some(McpScope { agenda, campus })
}
fn describe(scope: &McpScope) -> String {
    let mut tools = Vec::new();
    if scope.agenda {
        tools.push(
            "campus_agenda：本机个人安排时间及学校缓存（可含课程、考试、作业名称和地点）"
                .to_owned(),
        );
    }
    if let Some(campus) = &scope.campus {
        tools.push(format!(
            "find_study_classrooms：使用当前登录在线查询{}空教室",
            campus.escape_debug()
        ));
    }
    tools.join("\n")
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
async fn execute(args: &[&str]) -> io::Result<i32> {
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
    let session = Session::desktop(None, || true)
        .await
        .map_err(|_| io::Error::other("账号材料不可用"))?;
    if args[0] == "serve" {
        return Ok(serve(session, crate::dispatch::open_client).await);
    }
    if let Some(scope) = grant {
        let Some(username) = session.username().filter(|_| session.can_restore()) else {
            writeln!(io::stderr(), "请先在桌面登录并允许恢复会话。")?;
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
pub async fn run(args: &[OsString]) -> io::Result<i32> {
    let Some(words) = args.iter().map(|s| s.to_str()).collect::<Option<Vec<_>>>() else {
        return Ok(2);
    };
    execute(&words).await
}

#[cfg(test)]
mod tests {
    use super::{
        queries::{AGENDA, ROOMS, tools},
        scope,
    };

    #[test]
    fn 授权仅列出终端明确指定的工具且校区必选() {
        for args in [
            vec![],
            vec![ROOMS],
            vec![ROOMS, "自动"],
            vec![AGENDA, "--yes"],
            vec!["agenda_create"],
        ] {
            assert!(scope(&args).is_none());
        }
        for (args, names) in [
            (vec![AGENDA], vec![AGENDA]),
            (vec![ROOMS, "学院路"], vec![ROOMS]),
            (vec![AGENDA, ROOMS, "杭州"], vec![AGENDA, ROOMS]),
        ] {
            let list = tools(&scope(&args).unwrap());
            assert_eq!(
                list.iter()
                    .map(|tool| tool.name.as_ref())
                    .collect::<Vec<_>>(),
                names
            );
        }
    }
}
