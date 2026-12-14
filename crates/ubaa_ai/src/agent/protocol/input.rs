use chrono::{NaiveDate, NaiveDateTime, NaiveTime};
use serde::{Deserialize, Serialize};
use std::num::NonZeroU32;

macro_rules! temporal {
    ($name:ident, $kind:ty, $format:literal) => {
        #[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
        #[serde(try_from = "String")]
        pub struct $name(String);

        impl $name {
            #[must_use]
            pub fn as_str(&self) -> &str {
                &self.0
            }
        }

        impl TryFrom<String> for $name {
            type Error = &'static str;
            fn try_from(value: String) -> Result<Self, Self::Error> {
                let parsed = <$kind>::parse_from_str(&value, $format).map_err(|_| "时间无效")?;
                if parsed.format($format).to_string() != value
                    || value.starts_with(['+', '-'])
                    || value.ends_with(":60")
                {
                    return Err("请使用北京时间和规定格式");
                }
                Ok(Self(value))
            }
        }
        impl AsRef<str> for $name {
            fn as_ref(&self) -> &str {
                &self.0
            }
        }
    };
}

temporal!(IsoDate, NaiveDate, "%Y-%m-%d");
temporal!(ClockTime, NaiveTime, "%H:%M");
temporal!(BeijingDateTime, NaiveDateTime, "%Y-%m-%dT%H:%M:%S");

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct PositiveMinutes(pub NonZeroU32);

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Duration {
    DurationMinutes(PositiveMinutes),
    MinDurationMinutes(PositiveMinutes),
}

#[derive(Clone, Debug, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(try_from = "String")]
pub struct RefId(pub(crate) String);

impl RefId {
    #[must_use]
    pub fn as_str(&self) -> &str {
        &self.0
    }
}

impl AsRef<str> for RefId {
    fn as_ref(&self) -> &str {
        &self.0
    }
}

impl TryFrom<String> for RefId {
    type Error = &'static str;
    fn try_from(value: String) -> Result<Self, Self::Error> {
        if value.is_empty()
            || !value
                .bytes()
                .all(|byte| byte.is_ascii_alphanumeric() || byte == b'_')
        {
            return Err("引用格式无效");
        }
        Ok(Self(value))
    }
}

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Pagination {
    #[serde(default = "first_page")]
    pub page: NonZeroU32,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub limit: Option<NonZeroU32>,
    #[serde(default)]
    pub offset: u32,
}

fn first_page() -> NonZeroU32 {
    NonZeroU32::MIN
}
