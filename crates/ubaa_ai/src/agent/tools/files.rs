use super::{
    DetailRegistry, DetailResolver, ToolRegistry, catalog::Catalog, detail::Spoc,
    operations::Operations,
};
use crate::agent::{
    protocol::ToolProjection,
    runtime::{DataCategory, Invocation, ToolFuture},
};

pub(super) fn register(registry: &mut ToolRegistry, details: &mut DetailRegistry) {
    registry.register(Catalog {
        fit_categories: vec![],
        name: "list_files",
        description: "云盘 view 为 directory、shares、trash；云打印 documents、scans；SPOC courses、assignments、classroom。用 target_ref 进入目录。",
        scopes: &[
            "bhpan",
            "cloud_print",
            "spoc_files",
        ],
    });
    registry.register(Operations {
        name: "manage_files",
        description: "按文件引用办理。移动复制须给 destination_ref；新建和改名用 name；上传由本人选择文件。不得提供路径或提取码。",
        actions: &[
            "download",
            "download_submission",
            "upload",
            "submit_assignment",
            "preview",
            "open",
            "create_folder",
            "rename",
            "move",
            "copy",
            "recycle",
            "restore",
            "delete_forever",
            "create_share",
            "update_share",
            "cancel_share",
            "copy_link",
            "save_received",
            "download_received",
            "print_submit",
            "print_cancel",
            "export_ppt",
            "delete_scan",
        ],
    });
    details.register("course_material", Body);
    details.register("file", Body);
}
struct Body;
impl DetailResolver for Body {
    fn category(&self) -> DataCategory {
        DataCategory::Sensitive("file_body".into())
    }
    fn resolve<'call>(
        &'call self,
        call: &'call Invocation<'_>,
        offset: usize,
    ) -> ToolFuture<'call, ToolProjection> {
        Spoc.resolve(call, offset)
    }
}
