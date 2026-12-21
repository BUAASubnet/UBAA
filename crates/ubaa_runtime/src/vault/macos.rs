use crate::vault::{Backend, Error, Result};
use security_framework::passwords::{
    delete_generic_password, get_generic_password, set_generic_password,
};
use security_framework_sys::base::errSecItemNotFound;
use zeroize::Zeroizing;

// AppleOptions.defaultAccountName 对应 service；材料全名对应 account。
// MacOsOptions 未启用数据保护钥匙串。只更新条目数据，沿用原 ACL。
const SERVICE: &str = "flutter_secure_storage_service";

pub(super) struct Keychain;

impl Backend for Keychain {
    fn read(&self, key: &str) -> Result<Option<Zeroizing<String>>> {
        match get_generic_password(SERVICE, key) {
            Ok(bytes) => {
                let data = Zeroizing::new(bytes);
                let text = std::str::from_utf8(&data).map_err(|_| Error::Unavailable)?;
                Ok(Some(Zeroizing::new(text.to_owned())))
            }
            Err(error) if error.code() == errSecItemNotFound => Ok(None),
            Err(_) => Err(Error::Unavailable),
        }
    }

    fn write(&self, key: &str, value: &str) -> Result<()> {
        set_generic_password(SERVICE, key, value.as_bytes()).map_err(|_| Error::Unavailable)
    }

    fn delete(&self, key: &str) -> Result<()> {
        match delete_generic_password(SERVICE, key) {
            Ok(()) => Ok(()),
            Err(error) if error.code() == errSecItemNotFound => Ok(()),
            Err(_) => Err(Error::Unavailable),
        }
    }
}
