//! 仅此测试可执行文件构造合成账号，父进程始终通过真实管道访问子进程。
mod fixture;
use serde_json::{Value, json};
use std::{
    io::{BufRead, BufReader, Write},
    process::{ChildStdin, ChildStdout, Command, Stdio},
    time::Duration,
};

struct Peer {
    input: ChildStdin,
    output: BufReader<ChildStdout>,
    stateless: bool,
    id: u32,
}
impl Peer {
    fn request(&mut self, method: &str, mut params: Value) -> Value {
        self.id += 1;
        if self.stateless {
            params["_meta"] = json!({
                "io.modelcontextprotocol/protocolVersion":"2026-07-28",
                "io.modelcontextprotocol/clientInfo":{"name":"fixture","version":"1"},
                "io.modelcontextprotocol/clientCapabilities":{}
            });
        }
        writeln!(
            self.input,
            "{}",
            json!({"jsonrpc":"2.0","id":self.id,"method":method,"params":params})
        )
        .unwrap();
        let mut line = String::new();
        assert!(
            self.output.read_line(&mut line).unwrap() > 0,
            "未收到协议响应"
        );
        for forbidden in [
            "fixture-owner",
            "内部编号",
            "不应回显",
            "内部楼层",
            "本机标题",
            "内部考试键",
            "座位号",
        ] {
            assert!(!line.contains(forbidden));
        }
        let reply: Value = serde_json::from_str(&line).unwrap();
        assert_eq!(reply["jsonrpc"], "2.0");
        assert_eq!(reply["id"], self.id);
        reply
    }
    fn connect(&mut self) {
        if self.stateless {
            let discovery = self.request("server/discover", json!({}));
            assert!(discovery["result"]["capabilities"]["tools"].is_object());
        } else {
            let init = self.request(
                "initialize",
                json!({
                    "protocolVersion":"2025-11-25", "capabilities":{},
                    "clientInfo":{"name":"fixture","version":"1"}
                }),
            );
            assert!(init["result"]["capabilities"]["tools"].is_object());
            writeln!(
                self.input,
                "{}",
                json!({"jsonrpc":"2.0","method":"notifications/initialized"})
            )
            .unwrap();
        }
    }
    fn call(&mut self, name: &str, args: &Value) -> Value {
        self.request("tools/call", json!({"name":name,"arguments":args}))
    }
    fn check_reads(&mut self, mode: &str) {
        let list = self.request("tools/list", json!({}));
        let tools = list["result"]["tools"].as_array().unwrap();
        assert_eq!(tools.len(), if mode == "agenda" { 1 } else { 2 });
        assert!(
            tools
                .iter()
                .all(|t| t["annotations"]["readOnlyHint"] == true)
        );
        assert_eq!(tools[0]["name"], "campus_agenda");
        if mode == "agenda" {
            let command = json!({"argv":["mcp", "grant", "find_study_classrooms", "沙河"], "stdin":"确认授权"});
            for name in ["grant", "mcp grant", "ubaa-cli"] {
                assert!(self.call(name, &command)["error"].is_object());
            }
            assert!(self.request("mcp/grant", command)["error"].is_object());
            assert_eq!(
                self.request("tools/list", json!({}))["result"]["tools"],
                list["result"]["tools"]
            );
        }
        let mut args = json!({"task":{"kind":"personal"},"from":"2026-12-12","to":"2026-12-13","include_titles":true});
        let agenda = self.call("campus_agenda", &args);
        assert_eq!(
            agenda["result"]["structuredContent"]["answer"]["items"][0]["source"],
            "personal"
        );
        if mode == "both" {
            args["task"]["kind"] = json!("schedule");
            let schedule = self.call("campus_agenda", &args);
            assert_eq!(
                schedule["result"]["structuredContent"]["sources"][0]["state"],
                "stale"
            );
            args["task"]["kind"] = json!("exams");
            let exams = self.call("campus_agenda", &args);
            assert_eq!(
                exams["result"]["structuredContent"]["sources"][0]["state"],
                "complete"
            );
            assert_eq!(
                exams["result"]["structuredContent"]["answer"]["items"][0]["title"],
                "合成考试"
            );
        }
        args["account"] = json!("fixture-owner");
        for name in ["agenda_create", "campus_agenda"] {
            let reject = self.call(name, &args);
            assert!(reject["error"].is_object());
        }
        let mut query =
            json!({"day":{"next_week":3},"start_minute":840,"end_minute":1095,"min_minutes":120});
        query["campus"] = json!("杭州");
        assert!(self.call("find_study_classrooms", &query)["error"].is_object());
        query.as_object_mut().unwrap().remove("campus");
        let rooms = self.call("find_study_classrooms", &query);
        if mode == "both" {
            assert_eq!(
                rooms["result"]["structuredContent"]["rooms"][0]["name"],
                "合成教室"
            );
            assert_eq!(rooms["result"]["structuredContent"]["campus"], "沙河");
        } else {
            assert!(rooms["error"].is_object());
            assert!(!rooms.to_string().contains("合成教室"));
            let updated = self.request("tools/list", json!({}));
            assert_eq!(updated["error"].is_object(), mode != "agenda");
        }
    }
}
fn check(mode: &str) {
    let mut child = Command::new(std::env::current_exe().unwrap())
        .args(["worker", mode])
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .spawn()
        .unwrap();
    let mut peer = Peer {
        input: child.stdin.take().unwrap(),
        output: BufReader::new(child.stdout.take().unwrap()),
        stateless: mode == "both",
        id: 0,
    };
    if mode != "denied" {
        peer.connect();
        peer.check_reads(mode);
    }
    drop(peer.input);
    assert_eq!(
        child.wait().unwrap().code(),
        Some(if mode == "denied" { 3 } else { 0 })
    );
    assert_eq!(peer.output.fill_buf().unwrap().len(), 0);
}
fn main() {
    if std::env::args().nth(1).as_deref() == Some("worker") {
        let rt = tokio::runtime::Runtime::new().unwrap();
        let exit = rt.block_on(async {
            tokio::time::timeout(
                Duration::from_secs(15),
                fixture::run(std::env::args().nth(2).unwrap()),
            )
            .await
            .unwrap()
        });
        rt.shutdown_background();
        std::process::exit(exit);
    }
    for mode in ["both", "denied", "agenda", "revoke", "logout", "pending"] {
        check(mode);
    }
}
