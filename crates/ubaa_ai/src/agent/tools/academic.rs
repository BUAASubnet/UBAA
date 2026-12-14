use super::{ToolRegistry, catalog::Catalog, operations::Operations};

pub(super) fn register(registry: &mut ToolRegistry, beijing: bool) {
    registry.register(Catalog {
        fit_categories: super::schedule::categories(&super::schedule::occupied(beijing)),
        name: "get_academic_info",
        description: "查询教学资料。成绩传 term 或 all_terms；博雅可选课用 fit_free 仅保留空闲时段。课程资料通过 target_ref 进入目录。",
        scopes: &[
            "courses",
            "grades",
            "credits",
            "boya_available",
            "boya_enrolled",
            "boya_progress",
            "evaluations",
            "course_materials",
        ],
    });
    registry.register(Operations {
        name: "run_academic_action",
        description: "按查询引用办理博雅选退课、签到签退或评教。批量评教使用 target_refs。课堂扫码由本人完成。",
        actions: &[
            "boya_select",
            "boya_drop",
            "boya_signin",
            "boya_signout",
            "submit_evaluation",
            "classroom_qr_signin",
        ],
    });
}
