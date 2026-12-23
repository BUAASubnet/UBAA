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
    fn send(&mut self, method: &str, mut params: Value) {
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
    }
    fn request(&mut self, method: &str, params: Value) -> Value {
        self.send(method, params);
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
    fn check_all(&mut self) {
        let list = self.request("tools/list", json!({}));
        let tools = list["result"]["tools"].as_array().unwrap();
        assert_eq!(
            tools
                .iter()
                .map(|tool| tool["name"].as_str().unwrap())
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
        assert!(
            tools
                .iter()
                .all(|tool| tool["annotations"]["readOnlyHint"] == true)
        );
        for name in [
            "manage_local_agenda",
            "memory_manage",
            "memory_recall",
            "history_search",
            "spaces_book_or_cancel",
            "library_renew",
            "cgyy_lock_code",
            "academic_action",
            "agenda_manage",
            "agenda_overlay",
            "campus_appeal_react",
            "campus_exercise_checkin",
            "files_manage_drive",
            "files_manage_share",
            "files_manage_print",
            "files_submit_assignment",
            "app_open_page",
            "app_open_classroom",
            "app_update_setting",
            "app_export_ics",
        ] {
            assert!(self.call(name, &json!({}))["error"].is_object());
        }
        let guide = self.call(
            "campus_info",
            &json!({"scope":"campus_guide","query":"图书馆"}),
        );
        assert!(guide["result"]["structuredContent"]["campus_guide"].is_array());
        assert!(
            self.call(
                "campus_files",
                &json!({"scope":"spoc_files","view":"classroom"})
            )["error"]
                .is_object()
        );
        let spaces = self.call(
            "campus_spaces",
            &json!({"scope":"free_classrooms","date":"2099-12-23"}),
        );
        assert_eq!(
            spaces["result"]["structuredContent"]["rooms"][0]["campus"],
            "沙河"
        );
        assert!(
            self.call(
                "campus_spaces",
                &json!({"scope":"free_classrooms","campuses":["杭州"],"date":"2099-12-23"})
            )["error"]
                .is_object()
        );
        assert!(
            self.call(
                "campus_recordings",
                &json!({"course_id":"course","keyword":"关键词"})
            )["error"]
                .is_object()
        );
    }

    fn cancel_queued_write(&mut self) {
        let reading = self.id;
        self.send("tools/call",json!({"name":"manage_local_agenda","arguments":{"action":"create","title":"取消的事项","start":"2026-12-14T09:00:00"}}));
        for request in [self.id, reading] {
            writeln!(self.input,"{}",json!({"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":request}})).unwrap();
        }
        self.send("tools/call",json!({"name":"campus_agenda","arguments":{"sources":["agenda"],"start_date":"2026-12-14","end_date":"2026-12-14"}}));
        loop {
            let mut line = String::new();
            assert!(self.output.read_line(&mut line).unwrap() > 0);
            let reply: Value = serde_json::from_str(&line).unwrap();
            if reply["id"] == self.id {
                assert_eq!(reply["result"]["structuredContent"]["items"], json!([]));
                break;
            }
            assert!(reply["error"].is_object());
        }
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
            for name in [
                "manage_local_agenda",
                "campus_academic",
                "campus_spaces",
                "campus_loans",
                "campus_files",
                "campus_info",
                "campus_recordings",
            ] {
                assert!(self.call(name, &json!({}))["error"].is_object());
            }
            assert!(self.call("campus_agenda", &json!({"sources":["agenda"],"start_date":"2026-12-12","end_date":"2026-12-12","include_personal_titles":true}))["error"].is_object());
            let command =
                json!({"argv":["mcp", "grant", "campus_spaces", "沙河"], "stdin":"确认授权"});
            for name in ["grant", "mcp grant", "ubaa-cli"] {
                assert!(self.call(name, &command)["error"].is_object());
            }
            assert!(self.request("mcp/grant", command)["error"].is_object());
            assert_eq!(
                self.request("tools/list", json!({}))["result"]["tools"],
                list["result"]["tools"]
            );
        }
        let mut args = json!({"sources":["agenda"],"start_date":"2026-12-12","end_date":"2026-12-12","include_titles":true});
        let agenda = self.call("campus_agenda", &args);
        assert_eq!(
            agenda["result"]["structuredContent"],
            json!({"missing_sources":[],"stale":false,"items":[{"source":"agenda","status":"pending","due":"2026-12-12T11:00:00"}]})
        );
        if mode == "both" {
            args["sources"] = json!(["courses"]);
            let schedule = self.call("campus_agenda", &args);
            assert_eq!(
                schedule["result"]["structuredContent"],
                json!({"missing_sources":["courses"],"stale":true,"items":[]})
            );
            args["sources"] = json!(["exams"]);
            let exams = self.call("campus_agenda", &args);
            assert_eq!(
                exams["result"]["structuredContent"],
                json!({"missing_sources":[],"stale":false,"items":[{"source":"exams","title":"合成考试","status":"scheduled","start":"2026-12-12T10:00:00","end":"2026-12-12T12:00:00"}]})
            );
            args["sources"] = json!(["agenda", "assignments"]);
            let mixed = self.call("campus_agenda", &args);
            assert_eq!(
                mixed["result"]["structuredContent"]["missing_sources"],
                json!(["spoc", "judge"])
            );
            assert_eq!(
                mixed["result"]["structuredContent"]["items"],
                agenda["result"]["structuredContent"]["items"]
            );
            let mut long = args.clone();
            long["end_date"] = json!("2027-02-10");
            assert!(self.call("campus_agenda", &long)["error"].is_object());
            assert!(self.call("term_exams", &args)["error"].is_object());
        }
        args["account"] = json!("fixture-owner");
        for name in ["agenda_create", "campus_agenda"] {
            let reject = self.call(name, &args);
            assert!(reject["error"].is_object());
        }
        let mut query = json!({"scope":"free_classrooms","date":"2099-12-23","campuses":["杭州"]});
        assert!(self.call("campus_spaces", &query)["error"].is_object());
        query.as_object_mut().unwrap().remove("campuses");
        let rooms = self.call("campus_spaces", &query);
        if mode == "both" {
            assert_eq!(
                rooms["result"]["structuredContent"]["rooms"],
                json!([{"campus":"沙河","building":"合成楼","title":"合成教室","sections":"6,7,8"}])
            );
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
        .stderr(if matches!(mode, "disconnect" | "cancel") {
            Stdio::piped()
        } else {
            Stdio::inherit()
        })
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
        if mode == "all" {
            peer.check_all();
        } else if mode == "write" {
            let list = peer.request("tools/list", json!({}));
            let tools = list["result"]["tools"].as_array().unwrap();
            assert_eq!(
                tools
                    .iter()
                    .map(|tool| tool["name"].as_str().unwrap())
                    .collect::<Vec<_>>(),
                ["campus_agenda", "manage_local_agenda"]
            );
            assert_eq!(tools[1]["annotations"]["readOnlyHint"], false);
            let created = peer.call(
                "manage_local_agenda",
                &json!({"action":"create","title":"合成待办","start":"2026-12-14T09:00:00"}),
            );
            let id = created["result"]["structuredContent"]["id"]
                .as_str()
                .unwrap();
            let mut args = json!({"sources":["agenda"],"start_date":"2026-12-14","end_date":"2026-12-14","include_titles":true});
            let hidden = peer.call("campus_agenda", &args);
            let item = &hidden["result"]["structuredContent"]["items"][0];
            assert_eq!(item["target"]["id"], id);
            assert!(item.get("title").is_none());
            args["include_personal_titles"] = json!(true);
            let read = peer.call("campus_agenda", &args);
            let item = &read["result"]["structuredContent"]["items"][0];
            assert_eq!(item["title"], "合成待办");
            assert_eq!(item["target"]["id"], id);
            for change in [
                json!({"action":"update","id":id,"title":"修改后的待办"}),
                json!({"action":"set_completion","id":id,"completed":true}),
                json!({"action":"delete","id":id}),
            ] {
                assert_eq!(
                    peer.call("manage_local_agenda", &change)["result"]["structuredContent"]["id"],
                    id
                );
            }
            assert_eq!(
                peer.call("campus_agenda", &args)["result"]["structuredContent"]["items"],
                json!([])
            );
        } else if matches!(mode, "disconnect" | "cancel") {
            peer.send(
                "tools/call",
                json!({"name":"campus_spaces", "arguments":{
                    "scope":"free_classrooms", "date":"2099-12-23"
                }}),
            );
            let mut signal = String::new();
            BufReader::new(child.stderr.take().unwrap())
                .read_line(&mut signal)
                .unwrap();
            assert_eq!(signal.trim(), "已进入模拟查询");
            if mode == "cancel" {
                peer.cancel_queued_write();
            }
        } else {
            peer.check_reads(mode);
        }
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
    for mode in [
        "cancel",
        "all",
        "write",
        "both",
        "denied",
        "agenda",
        "revoke",
        "logout",
        "pending",
        "disconnect",
    ] {
        check(mode);
    }
}
