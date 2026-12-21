//! Windows 和 Linux 各保存一整份 JSON。只有明确缺失才允许新建。
use crate::vault::{Backend, Error, Result};
use std::collections::BTreeMap;
use zeroize::Zeroizing;

pub(super) trait Document: Send + Sync {
    fn load(&self) -> Result<Option<Zeroizing<Vec<u8>>>>;
    fn save(&self, value: &str, existed: bool) -> Result<()>;
}

type Values = BTreeMap<String, Zeroizing<String>>;

fn load(store: &impl Document) -> Result<Option<Values>> {
    store
        .load()?
        .map(|bytes| serde_json::from_slice(&bytes).map_err(|_| Error::Unavailable))
        .transpose()
}

fn save(store: &impl Document, values: &Values, existed: bool) -> Result<()> {
    let encoded = Zeroizing::new(serde_json::to_string(values).map_err(|_| Error::Unavailable)?);
    store.save(&encoded, existed)
}

impl<T: Document> Backend for T {
    fn read(&self, key: &str) -> Result<Option<Zeroizing<String>>> {
        Ok(load(self)?.and_then(|mut values| values.remove(key)))
    }
    fn write(&self, key: &str, value: &str) -> Result<()> {
        let current = load(self)?;
        let existed = current.is_some();
        let mut values = current.unwrap_or_default();
        values.insert(key.to_owned(), Zeroizing::new(value.to_owned()));
        save(self, &values, existed)
    }
    fn delete(&self, key: &str) -> Result<()> {
        if let Some(mut values) = load(self)?
            && values.remove(key).is_some()
        {
            save(self, &values, true)?;
        }
        Ok(())
    }
}

#[cfg(any(test, feature = "test-support"))]
#[derive(Default)]
pub(super) struct Memory(pub(super) std::sync::Mutex<Option<Vec<u8>>>);

#[cfg(any(test, feature = "test-support"))]
impl Document for Memory {
    fn load(&self) -> Result<Option<Zeroizing<Vec<u8>>>> {
        let current = self.0.lock().map_err(|_| Error::Unavailable)?;
        Ok(current.clone().map(Zeroizing::new))
    }

    fn save(&self, value: &str, existed: bool) -> Result<()> {
        let mut current = self.0.lock().map_err(|_| Error::Unavailable)?;
        assert_eq!(current.is_some(), existed);
        *current = Some(value.as_bytes().to_vec());
        Ok(())
    }
}
