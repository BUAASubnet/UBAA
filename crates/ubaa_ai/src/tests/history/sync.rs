use super::ALIAS;
use crate::{
    History, PersonalMemories, fetch_ai_conversation_chunks, sync_ai_history, sync_ai_memories,
};
use serde_json::{Value, json};
use std::{
    collections::BTreeMap,
    sync::{Arc, Mutex},
};
use ubaa_core::facade::{
    AccountFence, CloudSyncError, UbaaClient, UserDb,
    cloud_sync::RootVaultKey,
    testing::{
        self, FnTransport, HttpMethod, HttpRequest, HttpResponse, PanicTransport, TestProbe,
        bhpan::{OBJECT, bind_sync_fixture},
    },
};
use ubaa_test_support::{TestTempDir, test_temp_dir};

#[derive(Default)]
struct Cloud {
    files: BTreeMap<String, (String, Vec<u8>)>,
    transfer: String,
    revision: u32,
    requests: usize,
    chunks_read: usize,
    chunks_written: usize,
    fail_index: bool,
    lose_receipt: bool,
}
impl Cloud {
    fn respond(&mut self, req: HttpRequest) -> HttpResponse {
        self.requests += 1;
        if req.url == OBJECT {
            let bytes = if req.method == HttpMethod::Put {
                let name = self.transfer.clone();
                if name.starts_with("chk_") {
                    self.chunks_written += 1;
                }
                if !name.starts_with("key_") {
                    assert!(req.body.starts_with(b"UBAE"));
                }
                self.files
                    .insert(name, (self.revision.to_string(), req.body));
                vec![]
            } else {
                if self.transfer.starts_with("chk_") {
                    self.chunks_read += 1;
                }
                self.files[&self.transfer].1.clone()
            };
            return HttpResponse::new(200, req.url, bytes);
        }
        let b: Value = serde_json::from_slice(&req.body).unwrap_or(Value::Null);
        let id = b["docid"].as_str().unwrap_or_default();
        let rev = self.revision.to_string();
        let data = match req
            .url
            .split('?')
            .next()
            .unwrap()
            .rsplit('/')
            .next()
            .unwrap()
        {
            "owned-doc-lib" => json!([{"id":"root","name":"root"}]),
            "convertpath" => json!({"namepath":"root"}),
            "getinfobypath" => {
                let folder = b["namepath"].as_str().unwrap().rsplit('/').next().unwrap();
                assert!(matches!(folder, "state" | "indexes" | "chunks"));
                json!({"name":folder,"docid":folder,"size":-1,"rev":rev,"modified":1,"client_mtime":1})
            }
            "attribute" => {
                json!({"id":id,"name":id,"rev":rev,"modified":1,"modified_at":"2026-11-05T01:00:00Z"})
            }
            "sub_objects" => {
                let indexes = req.url.contains("/indexes/");
                let files = self
                    .files
                    .iter()
                    .filter(|(name, _)| {
                        !name.starts_with("chk_") && name.starts_with("idx_") == indexes
                    })
                    .map(|(name, (rev, bytes))| {
                        json!({
                            "id":name,"name":name,"size":bytes.len(),"rev":rev,
                            "created_at":"2026-11-05T01:00:00Z","modified_at":"2026-11-05T01:00:00Z"
                        })
                    })
                    .collect::<Vec<_>>();
                json!({"files":files,"dirs":[],"next_marker":""})
            }
            "osdownload" => {
                assert_eq!(b["rev"], self.files[id].0);
                self.transfer = id.into();
                json!({"rev":b["rev"],"size":self.files[id].1.len(),"authrequest":["GET",OBJECT]})
            }
            "osbeginupload" => {
                let name = b["name"].as_str().unwrap();
                if name.starts_with("idx_") && std::mem::take(&mut self.fail_index) {
                    return HttpResponse::new(403, req.url, br#"{"code":403002203}"#.to_vec());
                }
                if name.is_empty() {
                    assert_eq!(b["editedrev"], self.files[id].0);
                    assert_eq!(b["ondup"], 1);
                    self.transfer = id.into();
                } else {
                    assert!(!self.files.contains_key(name));
                    let immutable = name.starts_with("chk_") || name.starts_with("key_");
                    assert_eq!(b["ondup"], if immutable { 1 } else { 3 });
                    self.transfer = name.into();
                }
                self.revision += 1;
                json!({"docid":self.transfer,"rev":self.revision.to_string(),"authrequest":["PUT",OBJECT,"Authorization: object-only"]})
            }
            "osendupload" if id.starts_with("idx_") && std::mem::take(&mut self.lose_receipt) => {
                return HttpResponse::new(500, req.url, vec![]);
            }
            "osendupload" => json!({}),
            _ => panic!("未预期的云盘请求"),
        };
        HttpResponse::new(200, req.url, serde_json::to_vec(&data).unwrap())
    }
}
struct Device {
    root: TestTempDir,
    client: UbaaClient,
    sync: UserDb,
    h: History,
    key: RootVaultKey,
}
impl Device {
    async fn new(cloud: Arc<Mutex<Cloud>>, create: bool) -> Self {
        let root = test_temp_dir("ai_sync").unwrap();
        let client = testing::with_routing_in_config_directory(
            FnTransport(move |req| Ok(cloud.lock().unwrap().respond(req))),
            PanicTransport,
            &root,
            TestProbe::Never,
        )
        .unwrap();
        let guard = AccountFence::new(1);
        bind_sync_fixture(&client, guard.clone()).unwrap();
        let sync = UserDb::open_shared(
            &root,
            ALIAS,
            &ubaa_core::crypto::AccountKey::from_bytes([7; 32]),
            guard,
        )
        .unwrap();
        sync.set_master_enabled(true).unwrap();
        let key = if create {
            client.init_sync_vault(&sync, "合成测试口令", 1).await
        } else {
            client.unlock_sync_vault(&sync, "合成测试口令", None).await
        }
        .unwrap();
        let h = History::open(
            &root,
            ALIAS,
            &ubaa_core::crypto::AccountKey::from_bytes([7; 32]),
        )
        .unwrap();
        Self {
            root,
            client,
            sync,
            h,
            key,
        }
    }
    async fn history(&self, push: bool) -> Result<(), CloudSyncError> {
        sync_ai_history(&self.client, &self.sync, &self.h, &self.key, push, false, 2)
            .await
            .map(drop)
    }
    async fn fetch(&self, id: &str) -> u32 {
        fetch_ai_conversation_chunks(&self.client, &self.sync, &self.h, &self.key, id)
            .await
            .unwrap()
    }
    async fn memory(&self, push: bool) {
        let summary =
            sync_ai_memories(&self.client, &self.sync, &self.h, &self.key, push, false, 3)
                .await
                .unwrap();
        assert_eq!(summary.pending_count, 0);
        assert_eq!(summary.last_synced_at, Some(3));
    }
    fn db(&self) -> rusqlite::Connection {
        rusqlite::Connection::open(self.root.join(format!("accounts/{ALIAS}/ai.sqlite"))).unwrap()
    }
}
#[tokio::test]
async fn 记忆删除覆盖离线旧副本且目录未变仅查属性() {
    let cloud = Arc::new(Mutex::new(Cloud::default()));
    let a = Device::new(cloud.clone(), true).await;
    let b = Device::new(cloud.clone(), false).await;
    let ma = PersonalMemories::open(&a.h).unwrap();
    let mb = PersonalMemories::open(&b.h).unwrap();
    let id = ma.add_memory("旧偏好").unwrap();
    a.memory(true).await;
    b.memory(false).await;
    assert_eq!(mb.list_memories().unwrap()[0].content, "旧偏好");
    let before = cloud.lock().unwrap().requests;
    b.memory(false).await;
    assert_eq!(cloud.lock().unwrap().requests, before + 1);
    mb.add_memory("保留").unwrap();
    b.memory(true).await;
    ma.delete_memory(&id).unwrap();
    a.memory(true).await;
    b.memory(false).await;
    assert_eq!(mb.list_memories().unwrap().len(), 1);
    assert_eq!(mb.list_memories().unwrap()[0].content, "保留");
    assert!(mb.insert_memory("旧偏好", true).unwrap().is_some());
    mb.clear_memories().unwrap();
    b.memory(true).await;
    a.memory(false).await;
    assert!(ma.list_memories().unwrap().is_empty());
}
#[tokio::test]
async fn 分块只传一次按需下载且合并离线追加和标题() {
    let cloud = Arc::new(Mutex::new(Cloud::default()));
    let a = Device::new(cloud.clone(), true).await;
    let b = Device::new(cloud.clone(), false).await;
    let id = a.h.create("本机", "原题").unwrap();
    a.h.append(&id, "本机", 0, "首问", "首答", 1).unwrap();
    let link = json!({"id":uuid::Uuid::new_v4(),"device_id":uuid::Uuid::new_v4(),"sequence":1,
        "updated_at":{"datetime":"2026-11-05T09:00:00+08:00","timezone":"Asia/Shanghai"}});
    let meta = json!({"cards":[{"kind":"Todo","fetched_at_ms":9,"link":link,"rows":[crate::HistoryRow{title:"可见".into(),..Default::default()}]}]});
    a.h.set_test_meta(&id, &meta.to_string());
    assert!(a.h.preview_cards(&id).unwrap().1[0].cards[0].linked);
    cloud.lock().unwrap().fail_index = true;
    assert_eq!(a.history(true).await, Err(CloudSyncError::Conflict));
    a.history(true).await.unwrap();
    assert_eq!(cloud.lock().unwrap().chunks_written, 1);
    b.history(false).await.unwrap();
    assert!(b.h.has_undownloaded_chunks(&id).unwrap());
    assert_eq!(b.h.list().unwrap()[0].service, "");
    assert!(
        b.db()
            .query_row(
                "SELECT service IS NULL FROM conversations WHERE id=?1",
                [&id],
                |r| r.get::<_, bool>(0)
            )
            .unwrap()
    );
    assert_eq!(b.h.messages(&id).unwrap(), vec![]);
    let before = cloud.lock().unwrap().requests;
    b.history(false).await.unwrap();
    assert_eq!(cloud.lock().unwrap().requests, before + 1);
    assert_eq!(cloud.lock().unwrap().chunks_read, 0);
    assert_eq!(b.fetch(&id).await, 1);
    assert_eq!(b.fetch(&id).await, 0);
    let initial_rev = b.h.preview(&id).unwrap().0;
    b.db()
        .execute("UPDATE history_chunks SET downloaded=0", [])
        .unwrap();
    assert_eq!(b.fetch(&id).await, 0);
    assert_eq!(b.h.preview(&id).unwrap().0, initial_rev);
    let (rev, entries) = b.h.preview_cards(&id).unwrap();
    assert!(!entries[0].cards[0].linked);
    assert_eq!(entries[0].cards[0].rows[0].title, "可见");
    a.h.rename(&id, "新标题").unwrap();
    a.h.append(&id, "本机", 1, "甲", "答甲", 1).unwrap();
    b.h.append(&id, "另一台", rev, "乙", "答乙", 1).unwrap();
    b.history(true).await.unwrap();
    a.history(true).await.unwrap();
    b.history(false).await.unwrap();
    for d in [&a, &b] {
        assert_eq!(d.h.list().unwrap()[0].title, "新标题");
        assert_eq!(d.fetch(&id).await, 1);
        assert_eq!(d.fetch(&id).await, 0);
        assert!(!d.h.has_undownloaded_chunks(&id).unwrap());
    }
    assert_eq!(a.h.messages(&id).unwrap(), b.h.messages(&id).unwrap());
    assert_eq!(a.h.messages(&id).unwrap().len(), 6);
    a.h.delete(&id).unwrap();
    a.history(true).await.unwrap();
    b.history(false).await.unwrap();
    assert_eq!(b.h.list().unwrap().len(), 0);
    assert_eq!(b.fetch(&id).await, 0);
}

#[tokio::test]
async fn 索引回执丢失先核对且大对话按分块恢复() {
    let cloud = Arc::new(Mutex::new(Cloud::default()));
    let a = Device::new(cloud.clone(), true).await;
    let b = Device::new(cloud.clone(), false).await;
    let id = a.h.create("本机", "长对话").unwrap();
    let answer = "文".repeat(100_000);
    for (rev, prompt) in [(0, "第一问"), (1, "第二问")] {
        a.h.append(&id, "本机", rev, prompt, &answer, 1).unwrap();
    }
    cloud.lock().unwrap().lose_receipt = true;
    assert_eq!(a.history(true).await, Err(CloudSyncError::OutcomeUnknown));
    let before = cloud.lock().unwrap().revision;
    a.history(true).await.unwrap();
    assert_eq!(cloud.lock().unwrap().revision, before);
    assert_eq!(cloud.lock().unwrap().chunks_written, 2);
    b.history(false).await.unwrap();
    assert_eq!(b.fetch(&id).await, 2);
    let turns = b.h.preview_cards(&id).unwrap().1;
    assert_eq!(turns[0].prompt, "第一问");
    assert_eq!(turns[1].prompt, "第二问");
}

#[tokio::test]
async fn 切换保险库后移除仅有远端分块的对话() {
    let cloud = Arc::new(Mutex::new(Cloud::default()));
    let a = Device::new(cloud.clone(), true).await;
    let b = Device::new(cloud, false).await;
    let id = a.h.create("本机", "远端").unwrap();
    a.h.append(&id, "本机", 0, "问", "答", 1).unwrap();
    a.history(true).await.unwrap();
    b.history(false).await.unwrap();
    assert!(b.h.has_undownloaded_chunks(&id).unwrap());
    b.h.select_vault(uuid::Uuid::new_v4()).unwrap();
    assert!(b.h.list().unwrap().is_empty());
}

#[tokio::test]
async fn 保险库重置后不引用旧分块并保留本机正文() {
    let a = Device::new(Arc::new(Mutex::new(Cloud::default())), true).await;
    let id = a.h.create("本机", "标题").unwrap();
    a.h.append(&id, "本机", 0, "提问", "回答", 1).unwrap();
    a.history(true).await.unwrap();
    let db = a.db();
    let old = a.sync.try_vault_identity().unwrap().unwrap().0;
    assert_eq!(
        db.query_row::<String, _, _>("SELECT vault_id FROM history_chunks", [], |r| r.get(0))
            .unwrap(),
        old.to_string()
    );
    db.execute("UPDATE history_chunks SET downloaded=0", [])
        .unwrap();
    assert!(a.h.has_undownloaded_chunks(&id).unwrap());
    a.sync.reset_sync_metadata().unwrap();
    a.h.select_vault(uuid::Uuid::new_v4()).unwrap();
    assert!(!a.h.has_undownloaded_chunks(&id).unwrap());
    assert_eq!(a.h.messages(&id).unwrap().len(), 2);
    assert_eq!(
        db.query_row::<i64, _, _>(
            "SELECT count(*) FROM turns WHERE chunk_id IS NULL",
            [],
            |r| r.get(0)
        )
        .unwrap(),
        1
    );
}
