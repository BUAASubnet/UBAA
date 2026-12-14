use ubaa_ai::SchoolAction;

/// 仅为本机提供操作建议，不携带学校目标或权限。
#[derive(PartialEq, Eq)]
pub enum BridgeAiBusiness {
    BykcSelect,
    BykcDeselect,
    BykcSignIn,
    BykcSignOut,
    LoanRenew,
    IhomeFollow,
    IhomeUnfollow,
    IhomeSupport,
    IhomeUnsupport,
    BookingCancel,
    SeatCancel,
    VenueCancel,
    HangzhouCancel,
    Evaluation,
    ScanSignin,
    SeatReserve,
    VenueReserve,
    HangzhouReserve,
    Ygdk,
    CourseDownload,
    ClassroomPptExport,
    SpocSubmit,
    SpocAttachmentDownload,
    SpocSubmissionDownload,
    BhpanDownload,
    BhpanPreview,
    BhpanUpload,
    BhpanCreateFolder,
    BhpanRename,
    BhpanMove,
    BhpanCopy,
    BhpanRecycle,
    BhpanRestore,
    BhpanDeleteForever,
    BhpanCreateShare,
    BhpanUpdateShare,
    BhpanCancelShare,
    BhpanSaveReceived,
    BhpanCopyLink,
    BhpanDownloadReceived,
    PrintUpload,
    ScanSave,
    PrintPreview,
    ScanPreview,
    PrintDelete,
    ScanDelete,
}

/// 无账号、权限、候选编号和执行能力，只用于当前用户消息。
pub struct BridgeAiBusinessPlan {
    pub operation: BridgeAiBusiness,
    pub target_ref: Option<String>,
    pub terms: Vec<String>,
    pub exclude: Vec<String>,
    pub day: Option<String>,
    pub period: Option<String>,
    pub folder: Option<String>,
    pub destination: Option<String>,
    pub new_name: Option<String>,
}

/// 模型给出的查询范围，不能替代本机候选核实和本人确认。
pub struct BridgeAiBusinessDecision {
    pub plan: BridgeAiBusinessPlan,
    pub fields: Option<Vec<String>>,
    pub allow_choice: bool,
    pub preferred: Vec<String>,
    pub latest: Option<bool>,
}

impl From<&ubaa_ai::task::local::Business> for BridgeAiBusinessDecision {
    fn from(value: &ubaa_ai::task::local::Business) -> Self {
        Self {
            plan: BridgeAiBusinessPlan {
                operation: value.operation.into(),
                target_ref: value.target_ref.clone(),
                terms: value.terms.clone(),
                exclude: value.exclude.clone(),
                day: value.day.map(|day| day.to_string()),
                period: value.period.clone(),
                folder: value.folder.clone(),
                destination: value.destination.clone(),
                new_name: value.new_name.clone(),
            },
            fields: value.fields.clone(),
            allow_choice: value.suggest
                || value
                    .fields
                    .as_ref()
                    .is_some_and(|fields| fields.iter().any(|f| f == "batchAll")),
            preferred: value.preferred.clone(),
            latest: value.latest,
        }
    }
}

impl From<SchoolAction> for BridgeAiBusiness {
    fn from(action: SchoolAction) -> Self {
        match action {
            SchoolAction::BookingCancel => BridgeAiBusiness::BookingCancel,
            SchoolAction::BykcSelect => BridgeAiBusiness::BykcSelect,
            SchoolAction::BykcDeselect => BridgeAiBusiness::BykcDeselect,
            SchoolAction::BykcSignIn => BridgeAiBusiness::BykcSignIn,
            SchoolAction::BykcSignOut => BridgeAiBusiness::BykcSignOut,
            SchoolAction::LoanRenew => BridgeAiBusiness::LoanRenew,
            SchoolAction::IhomeFollow => BridgeAiBusiness::IhomeFollow,
            SchoolAction::IhomeUnfollow => BridgeAiBusiness::IhomeUnfollow,
            SchoolAction::IhomeSupport => BridgeAiBusiness::IhomeSupport,
            SchoolAction::IhomeUnsupport => BridgeAiBusiness::IhomeUnsupport,
            SchoolAction::SeatCancel => BridgeAiBusiness::SeatCancel,
            SchoolAction::VenueCancel => BridgeAiBusiness::VenueCancel,
            SchoolAction::HangzhouCancel => BridgeAiBusiness::HangzhouCancel,
            SchoolAction::Evaluation => BridgeAiBusiness::Evaluation,
            SchoolAction::ScanSignin => BridgeAiBusiness::ScanSignin,
            SchoolAction::SeatReserve => BridgeAiBusiness::SeatReserve,
            SchoolAction::VenueReserve => BridgeAiBusiness::VenueReserve,
            SchoolAction::HangzhouReserve => BridgeAiBusiness::HangzhouReserve,
            SchoolAction::Ygdk => BridgeAiBusiness::Ygdk,
            SchoolAction::CourseDownload => BridgeAiBusiness::CourseDownload,
            SchoolAction::ClassroomPptExport => BridgeAiBusiness::ClassroomPptExport,
            SchoolAction::SpocSubmit => BridgeAiBusiness::SpocSubmit,
            SchoolAction::SpocAttachmentDownload => BridgeAiBusiness::SpocAttachmentDownload,
            SchoolAction::SpocSubmissionDownload => BridgeAiBusiness::SpocSubmissionDownload,
            SchoolAction::BhpanDownload => BridgeAiBusiness::BhpanDownload,
            SchoolAction::BhpanPreview => BridgeAiBusiness::BhpanPreview,
            SchoolAction::BhpanUpload => BridgeAiBusiness::BhpanUpload,
            SchoolAction::BhpanCreateFolder => BridgeAiBusiness::BhpanCreateFolder,
            SchoolAction::BhpanRename => BridgeAiBusiness::BhpanRename,
            SchoolAction::BhpanMove => BridgeAiBusiness::BhpanMove,
            SchoolAction::BhpanCopy => BridgeAiBusiness::BhpanCopy,
            SchoolAction::BhpanRecycle => BridgeAiBusiness::BhpanRecycle,
            SchoolAction::BhpanRestore => BridgeAiBusiness::BhpanRestore,
            SchoolAction::BhpanDeleteForever => BridgeAiBusiness::BhpanDeleteForever,
            SchoolAction::BhpanCreateShare => BridgeAiBusiness::BhpanCreateShare,
            SchoolAction::BhpanUpdateShare => BridgeAiBusiness::BhpanUpdateShare,
            SchoolAction::BhpanCancelShare => BridgeAiBusiness::BhpanCancelShare,
            SchoolAction::BhpanSaveReceived => BridgeAiBusiness::BhpanSaveReceived,
            SchoolAction::BhpanCopyLink => BridgeAiBusiness::BhpanCopyLink,
            SchoolAction::BhpanDownloadReceived => BridgeAiBusiness::BhpanDownloadReceived,
            SchoolAction::PrintUpload => BridgeAiBusiness::PrintUpload,
            SchoolAction::ScanSave => BridgeAiBusiness::ScanSave,
            SchoolAction::PrintPreview => BridgeAiBusiness::PrintPreview,
            SchoolAction::ScanPreview => BridgeAiBusiness::ScanPreview,
            SchoolAction::PrintDelete => BridgeAiBusiness::PrintDelete,
            SchoolAction::ScanDelete => BridgeAiBusiness::ScanDelete,
        }
    }
}
