//! 首页持久载荷只保留可再次阅读的字段，不包含学校操作资格。
use crate::domain::{SigninClass, YgdkItem, YgdkOverview, YgdkTermSummary};
use serde::{Deserialize, Serialize};

#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct CachedSigninClass {
    pub course_id: String,
    pub course_name: String,
    pub class_begin_time: String,
    pub class_end_time: String,
    pub sign_status: Option<i32>,
}
impl From<SigninClass> for CachedSigninClass {
    fn from(value: SigninClass) -> Self {
        Self {
            course_id: value.course_id,
            course_name: value.course_name,
            class_begin_time: value.class_begin_time,
            class_end_time: value.class_end_time,
            sign_status: value.sign_status,
        }
    }
}
#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct CachedYgdkItem {
    pub item_id: i32,
    pub name: String,
    pub kind: Option<i32>,
    pub sort: Option<i32>,
}
impl From<YgdkItem> for CachedYgdkItem {
    fn from(value: YgdkItem) -> Self {
        Self {
            item_id: value.item_id,
            name: value.name,
            kind: value.kind,
            sort: value.sort,
        }
    }
}
#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct CachedYgdkOverview {
    #[serde(with = "cached_ygdk_summary")]
    pub summary: YgdkTermSummary,
    pub classify_id: i32,
    pub classify_name: String,
    pub default_item_id: i32,
    pub default_item_name: String,
    pub items: Vec<CachedYgdkItem>,
}
impl From<YgdkOverview> for CachedYgdkOverview {
    fn from(value: YgdkOverview) -> Self {
        Self {
            summary: value.summary,
            classify_id: value.classify_id,
            classify_name: value.classify_name,
            default_item_id: value.default_item_id,
            default_item_name: value.default_item_name,
            items: value.items.into_iter().map(Into::into).collect(),
        }
    }
}

/// 仅从同分类、学期和观察周内的已知字段补齐缺失次数。
pub(crate) fn retain_ygdk_counts(
    incoming: &mut YgdkTermSummary,
    previous: &YgdkTermSummary,
) -> bool {
    let mut retained = false;
    if incoming.term_count_unobserved
        && !previous.term_count_unobserved
        && incoming.term_id.is_some()
    {
        incoming.term_count = previous.term_count;
        incoming.term_count_unobserved = false;
        retained = true;
    }
    for (field, old) in [
        (&mut incoming.week_count, previous.week_count),
        (&mut incoming.month_count, previous.month_count),
        (&mut incoming.day_count, previous.day_count),
        (&mut incoming.good_count, previous.good_count),
    ] {
        if field.is_none() && old.is_some() {
            *field = old;
            retained = true;
        }
    }
    retained
}

impl CachedYgdkOverview {
    pub(crate) fn trim_to_source_date(
        &mut self,
        fetched_at: i64,
        now: i64,
    ) -> super::CacheResult<()> {
        use chrono::Datelike;
        let offset = chrono::FixedOffset::east_opt(8 * 3600).expect("固定校园时区");
        let day = |timestamp| {
            chrono::DateTime::from_timestamp(timestamp, 0)
                .map(|value| value.with_timezone(&offset).date_naive())
                .ok_or(super::CacheError::InvalidInput)
        };
        let source = day(fetched_at)?;
        let today = day(now)?;
        if source != today {
            self.summary.day_count = None;
        }
        if (source.year(), source.month()) != (today.year(), today.month()) {
            self.summary.month_count = None;
        }
        Ok(())
    }
}

mod cached_ygdk_summary {
    use crate::domain::YgdkTermSummary;
    use serde::{Deserialize, Deserializer, Serialize, Serializer};

    #[derive(Serialize, Deserialize)]
    struct StoredSummary {
        #[serde(flatten)]
        summary: YgdkTermSummary,
        #[serde(
            default,
            rename = "termCountUnobserved",
            skip_serializing_if = "std::ops::Not::not"
        )]
        unobserved: bool,
    }

    pub(super) fn serialize<S: Serializer>(
        value: &YgdkTermSummary,
        serializer: S,
    ) -> Result<S::Ok, S::Error> {
        StoredSummary {
            summary: value.clone(),
            unobserved: value.term_count_unobserved,
        }
        .serialize(serializer)
    }

    pub(super) fn deserialize<'de, D: Deserializer<'de>>(
        deserializer: D,
    ) -> Result<YgdkTermSummary, D::Error> {
        let mut stored = StoredSummary::deserialize(deserializer)?;
        stored.summary.term_count_unobserved = stored.unobserved;
        Ok(stored.summary)
    }
}
