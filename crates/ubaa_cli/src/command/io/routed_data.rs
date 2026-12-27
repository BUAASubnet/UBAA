use super::schema::RecordSummary;
use crate::command::bhpan::BhpanOutput;
use ubaa_core::facade as core;

macro_rules! routed_data {
    ($($variant:ident($ty:ty)),+ $(,)?) => {
        #[derive(serde::Serialize, schemars::JsonSchema)]
        #[serde(untagged)]
        pub(crate) enum CliRoutedData { $($variant($ty)),+ }
        $(impl From<$ty> for CliRoutedData {
            fn from(data: $ty) -> Self { Self::$variant(data) }
        })+
    };
}

routed_data! {
    Bhpan(BhpanOutput),
    MailFolders(Vec<core::MailFolder>),
    MailList(core::MailInboxSnapshot),
    MailDetail(Box<core::MailDetail>),
    MailAttachment(std::path::PathBuf),
    YgdkRecords(core::YgdkRecordsPage<RecordSummary>),
    PortalProfile(core::PortalProfile),
    CampusMetrics(core::CampusMetrics),
    FinanceIncomes(core::FinanceIncomes),
    FinancePrivateReimbursements(core::FinancePrivateReimbursements),
    DormitoryInfo(core::DormitoryInfo),
    ElectricityMeters(core::ElectricityMeters),
    NetworkUsage(core::NetworkUsage),
    IhomeNotice(core::IhomeNotice),
    IhomeNoticeList(Vec<core::IhomeNotice>),
    IhomeConfig(core::IhomeConfig),
    IhomeAppeal(core::IhomeAppeal),
    IhomePage(core::IhomePage),
    EvaluationCoursesResponse(core::EvaluationCoursesResponse),
    EvaluationCourseList(Vec<core::EvaluationCourse>),
    EvaluationBatchResult(core::EvaluationBatchResult),
    SigninClassList(Vec<core::SigninClass>),
    SigninActionResult(core::SigninActionResult),
    LibBookLibraryList(Vec<core::LibBookLibrary>),
    LibBookAreaList(Vec<core::LibBookArea>),
    LibBookAreaDetail(core::LibBookAreaDetail),
    LibBookSeatList(Vec<core::LibBookSeat>),
    LibBookBookingsPage(core::LibBookBookingsPage),
    LibBookReserveResult(core::LibBookReserveResult),
    LibBookCancelResult(core::LibBookCancelResult),
    CgyyVenueSiteList(Vec<core::CgyyVenueSite>),
    CgyyLockCode(core::CgyyLockCode),
    CgyyPurposeTypeList(Vec<core::CgyyPurposeType>),
    CgyyDayInfo(core::CgyyDayInfo),
    CgyyOrdersPage(core::CgyyOrdersPage),
    CgyyOrder(core::CgyyOrder),
    CgyyCancelOrderResult(core::CgyyCancelOrderResult),
    CgyyReservationResult(core::CgyyReservationResult),
    BykcUserProfile(core::BykcUserProfile),
    BykcCoursePage(core::BykcCoursePage),
    BykcCourse(core::BykcCourse),
    BykcChosenCourseList(Vec<core::BykcChosenCourse>),
    BykcStatistics(core::BykcStatistics),
    BykcActionResult(core::BykcActionResult),
    YgdkOverview(core::YgdkOverview),
    YgdkClockinSubmitResult(core::YgdkClockinSubmitResult),
    UserProfile(core::UserProfile),
    TermList(Vec<core::Term>),
    GradeOverview(core::GradeOverview),
    WeekList(Vec<core::Week>),
    WeeklySchedule(core::WeeklySchedule),
    TodayClassList(Vec<core::TodayClass>),
    ExamArrangement(core::ExamArrangement),
    GradeData(core::GradeData),
    ClassroomQuery(core::ClassroomQuery),
    SpocAssignments(core::SpocAssignments),
    SpocAssignmentsDiagnostics(core::SpocAssignmentsDiagnostics),
    SpocAssignmentDetail(core::SpocAssignmentDetail),
    JudgeAssignmentSummaryList(Vec<core::JudgeAssignmentSummary>),
    JudgeAssignmentsDiagnostics(core::JudgeAssignmentsDiagnostics),
    JudgeAssignmentDetail(core::JudgeAssignmentDetail),
    JudgeAssignmentDetailList(Vec<core::JudgeAssignmentDetail>),
}
