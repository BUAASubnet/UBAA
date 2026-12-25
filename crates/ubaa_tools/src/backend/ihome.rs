use super::{CampusClient, ReadError, ReadResult};
use ubaa_core::facade::{IhomeAppeal, IhomeNotice, IhomePage, IhomeQuery};

pub enum AppealQuery {
    List(IhomeQuery, Option<String>),
    Notices,
    Detail(i64, bool),
    Notice(i64),
}
pub enum AppealFacts {
    List(IhomePage),
    Notices(Vec<IhomeNotice>),
    Detail(Box<IhomeAppeal>),
    Notice(IhomeNotice),
}
impl CampusClient {
    pub(super) async fn appeals(&self, request: AppealQuery) -> ReadResult<AppealFacts> {
        Ok(match request {
            AppealQuery::List(mut query, category) => {
                if let Some(name) = category {
                    let categories = self.client.ihome_config().await?.data.categories;
                    let name = name.trim();
                    let mut matches = categories.iter().filter(|item| item.name.contains(name));
                    let category = categories
                        .iter()
                        .find(|item| item.name == name)
                        .or_else(|| {
                            let first = matches.next()?;
                            matches.next().is_none().then_some(first)
                        })
                        .ok_or_else(|| {
                            ReadError::Business("分类不存在或匹配多项，请填写完整分类名".into())
                        })?;
                    query.category_id = Some(category.id);
                }
                AppealFacts::List(self.client.ihome_page(query).await?.data)
            }
            AppealQuery::Notices => AppealFacts::Notices(self.client.ihome_notices().await?.data),
            AppealQuery::Notice(id) => {
                AppealFacts::Notice(self.client.ihome_notice(id).await?.data)
            }
            AppealQuery::Detail(id, mine) => {
                AppealFacts::Detail(Box::new(self.client.ihome_detail(id, mine).await?.data))
            }
        })
    }
}
