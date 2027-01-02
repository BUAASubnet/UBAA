use super::*;
use crate::{
    domain::bhpan::{BhpanItem, BhpanItemKind, BhpanTransferPhase},
    facade::testing::{
        EncryptedFileSessionStore, FakeBhpanTransport as Transport, TestProbe,
        bhpan::{OBJECT, ObjectStep},
    },
};
use serde_json::json;
use std::{
    path::PathBuf,
    sync::{Arc, atomic::Ordering},
};
mod download;
mod upload;
struct Fixture {
    client: UbaaClient,
    transport: Transport,
    root: ubaa_test_support::TestTempDir,
    parent: BhpanItem,
}
impl Fixture {
    fn new() -> Self {
        Self::with_transport(Transport::default())
    }
    fn with_transport(transport: Transport) -> Self {
        let root = ubaa_test_support::test_temp_dir("ubaa_core_bhpan_transfer").unwrap();
        let config = Some(crate::facade::ConnectionMode::Direct);
        let mut client = UbaaClient::with_routing(
            transport.clone(),
            transport.clone(),
            EncryptedFileSessionStore::fixture(&root).unwrap(),
            config,
            TestProbe::Never,
        )
        .unwrap();
        client
            .runtime_for(ConnectionMode::Direct)
            .refresh_authentication(&mut || {})
            .unwrap();
        {
            let mut bhpan = client.lock_bhpan();
            bhpan.binding = Some(client.bhpan_binding());
            bhpan.token = Some(SecretValue::new("personal-fixture"));
        }
        let parent = super::tests::item(&mut client, BhpanScope::Personal);
        Self {
            client,
            transport,
            root,
            parent,
        }
    }
    fn bind_cache_for_write_event(&self) -> (crate::events::CoreEventReceiver, u64) {
        let repo = crate::cache::OfflineRepository::open(
            &self.root,
            "0123456789abcdef0123456789abcdef",
            &crate::cache::AccountKey::from_bytes([4; 32]),
            crate::cache::CacheLimits::default(),
        )
        .unwrap();
        self.client.bind_sqlite_repository(repo);
        (
            self.client.subscribe_events(),
            self.client.check_mutation_seq().unwrap(),
        )
    }

    fn assert_write_event(&self, mut events: crate::events::CoreEventReceiver, before: u64) {
        let seq = self.client.check_mutation_seq().unwrap();
        assert_eq!(seq, before + 1);
        assert_eq!(
            events.try_recv(),
            Some(crate::events::CoreEvent::ResourceUpdated {
                resource: "bhpan".into(),
                scope_key: None,
                mutation_seq: seq,
                batch_final: true,
            })
        );
        assert!(events.try_recv().is_none());
    }

    fn source(&self, length: u64) -> PathBuf {
        let path = self.root.join("upload.fixture");
        std::fs::File::create(&path)
            .unwrap()
            .set_len(length)
            .unwrap();
        path
    }
    fn begin(&self, length: u64) {
        self.transport.add(HttpMethod::Post,"/api/efast/v1/file/osbeginupload",Some(json!({"docid":"gns://fixture/target","length":length,"name":"notes.txt","ondup":1})),serde_json::to_vec(&json!({"docid":"gns://fixture/created","rev":"upload-revision","authrequest":["PUT",OBJECT,"Authorization: object-only"]})).unwrap().as_slice());
    }
    fn end(&self, response: &[u8]) {
        self.transport.add(
            HttpMethod::Post,
            "/api/efast/v1/file/osendupload",
            Some(json!({"docid":"gns://fixture/created","rev":"upload-revision"})),
            response,
        );
    }
    fn file(&mut self, length: u64) -> BhpanItem {
        let mut bhpan = self.client.lock_bhpan();
        let mut authority = bhpan.item(&self.parent.handle).unwrap();
        authority.item.kind = BhpanItemKind::File;
        authority.item.bytes = Some(i64::try_from(length).unwrap());
        authority.item.id = "gns://fixture/file".into();
        bhpan.publish(authority)
    }
    fn download_auth(&self, bytes: Vec<u8>) {
        self.transport.add(
            HttpMethod::Post,
            "/api/efast/v1/file/osdownload",
            Some(json!({"docid":"gns://fixture/file","authtype":"QUERY_STRING"})),
            serde_json::to_vec(&json!({"authrequest":["GET",OBJECT,"Authorization: object-only"]}))
                .unwrap()
                .as_slice(),
        );
        self.transport.push_object(ObjectStep {
            status: 200,
            etag: None,
            length: None,
            bytes,
        });
    }
    fn finish(self) {
        self.transport.done();
        assert_eq!(self.transport.objects.lock().unwrap().len(), 0);
        drop(self);
    }
}
mod versions;

mod agenda_snapshot;
mod sync;
