use super::{ToolRegistry, catalog::Catalog};

pub(super) fn register(registry: &mut ToolRegistry) {
    registry.register(Catalog {
        fit_categories: vec![],
        name: "get_campus_info",
        description: "查询院系、校园卡余额、流量、未读邮件数量、运动进度、指南或应用状态。收入和体测需单独授权。",
        scopes: &[
            "profile",
            "campus_card",
            "network",
            "unread_mail_count",
            "exercise_progress",
            "campus_guide",
            "app_status",
            "finance",
            "fitness",
        ],
    });
}
