//! 与 GUI 一样，在整个 Secret Service 按 account 查找唯一条目，只有新建才指定默认集合。
use crate::vault::{Error, Result, json_store::Document};
use gio::Cancellable;
use libsecret::{
    Collection, CollectionFlags, Item, ItemCreateFlags, Schema, SchemaAttributeType, SchemaFlags,
    SearchFlags, Service, ServiceFlags, Value, prelude::*,
};
use std::collections::HashMap;
use zeroize::Zeroizing;

pub(super) struct SecretService {
    pub(super) cli_layout: bool,
}

fn attributes(cli_layout: bool) -> HashMap<&'static str, &'static str> {
    HashMap::from([(
        "account",
        if cli_layout {
            "cn.edu.ubaa.cli"
        } else {
            "cn.edu.ubaa.secureStorage"
        },
    )])
}

fn schema(cli_layout: bool, flags: SchemaFlags) -> Schema {
    Schema::new(
        if cli_layout {
            "cn.edu.ubaa.cli.vault"
        } else {
            "default"
        },
        flags,
        HashMap::from([("account", SchemaAttributeType::String)]),
    )
}

fn unavailable(_: glib::Error) -> Error {
    Error::Unavailable
}

struct Entry {
    collection: Collection,
    item: Option<Item>,
    // 集合和条目只持有服务的弱引用。
    _service: Service,
}

fn find(cli_layout: bool) -> Result<Entry> {
    let service_type = glib::Type::from_name("UbaaCommandService").ok_or(Error::Unavailable)?;
    let service = Service::open_sync(
        service_type,
        Some("org.freedesktop.secrets"),
        ServiceFlags::OPEN_SESSION,
        Cancellable::NONE,
    )
    .map_err(unavailable)?;
    let collection = Collection::for_alias_sync(
        Some(&service),
        libsecret::COLLECTION_DEFAULT,
        CollectionFlags::NONE,
        Cancellable::NONE,
    )
    .map_err(unavailable)?
    .ok_or(Error::Unavailable)?;
    if collection.is_locked() {
        return Err(Error::Unavailable);
    }
    // 旧条目可以在其他集合。只查默认集合会把旧条目误判为缺失并另建一份。
    let items = glib::MainContext::new()
        .block_on(service.search_future(
            Some(&schema(
                cli_layout,
                if cli_layout {
                    SchemaFlags::NONE
                } else {
                    SchemaFlags::DONT_MATCH_NAME
                },
            )),
            attributes(cli_layout),
            SearchFlags::ALL | SearchFlags::LOAD_SECRETS,
        ))
        .map_err(unavailable)?;
    Ok(Entry {
        collection,
        item: unique_unlocked(items, ItemExt::is_locked)?,
        _service: service,
    })
}

fn unique_unlocked<T>(mut items: Vec<T>, locked: impl FnOnce(&T) -> bool) -> Result<Option<T>> {
    if items.len() > 1 || items.first().is_some_and(locked) {
        return Err(Error::Unavailable);
    }
    Ok(items.pop())
}

impl Document for SecretService {
    fn load(&self) -> Result<Option<Zeroizing<Vec<u8>>>> {
        let entry = find(self.cli_layout)?;
        let Some(item) = &entry.item else {
            return Ok(None);
        };
        let value = item.secret().ok_or(Error::Unavailable)?;
        // 沿用 libsecret 对旧版 GNOME Keyring 的文本兼容。按原长度交给 JSON
        // 解析器检查 UTF-8，避免损坏数据被 C 字符串截断后覆盖原件。
        if !matches!(
            value.content_type().as_str(),
            "text/plain" | "application/octet-stream"
        ) {
            return Err(Error::Unavailable);
        }
        Ok(Some(Zeroizing::new(value.get())))
    }

    fn save(&self, value: &str, existed: bool) -> Result<()> {
        let entry = find(self.cli_layout)?;
        if entry.item.is_some() != existed {
            return Err(Error::Unavailable);
        }
        let secret = Value::new(value, "text/plain");
        if let Some(item) = &entry.item {
            return item
                .set_secret_sync(&secret, Cancellable::NONE)
                .map_err(unavailable);
        }
        Item::create_sync(
            &entry.collection,
            Some(&schema(self.cli_layout, SchemaFlags::NONE)),
            attributes(self.cli_layout),
            if self.cli_layout {
                "cn.edu.ubaa.cli/Vault"
            } else {
                "cn.edu.ubaa/FlutterSecureStorage"
            },
            &secret,
            ItemCreateFlags::NONE,
            Cancellable::NONE,
        )
        .map(drop)
        .map_err(unavailable)
    }
}

#[test]
fn no_prompt_service_is_registered_without_opening_a_session() {
    use glib::prelude::StaticType;
    assert!(
        glib::Type::from_name("UbaaCommandService")
            .is_some_and(|ty| ty.is_a(Service::static_type()) && ty != Service::static_type())
    );
}

#[test]
fn only_a_service_wide_miss_allows_creation() {
    let select = |items| unique_unlocked(items, |item| *item == "locked");
    assert_eq!(select(vec![]), Ok(None));
    assert_eq!(select(vec!["legacy"]), Ok(Some("legacy")));
    assert_eq!(select(vec!["locked"]), Err(Error::Unavailable));
    assert_eq!(select(vec!["default", "legacy"]), Err(Error::Unavailable));
}
