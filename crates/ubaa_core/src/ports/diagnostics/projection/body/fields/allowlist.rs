use serde_json::Value;
use url::Url;

#[derive(Clone, Copy, PartialEq, Eq)]
pub(super) enum Family {
    Unknown,
    UserCenter,
    LibraryLoans,
    Portal,
    Undergraduate,
    Print,
    PrintPreview,
    Finance,
    Seminar,
    CaptchaCheck,
    Clockin,
    DailyLogin,
    DailySchedule,
    LiberalArts,
    Ihome,
    Spoc,
    Assignments,
    CourseFiles,
    Evaluation,
    Classroom,
    Summary,
    Slides,
    Seats,
}

pub(super) fn family(url: &Url) -> Family {
    match (url.host_str().unwrap_or_default(), url.path()) {
        ("uc.buaa.edu.cn", "/api/uc/userinfo") => Family::UserCenter,
        (
            "space.lib.buaa.edu.cn",
            "/meta-local/opac/users/loans"
            | "/meta-local/opac/users/loan_max_renew_times"
            | "/meta-local/opac/users/batch_renew",
        ) => Family::LibraryLoans,
        ("it.buaa.edu.cn", "/personal/frontend/data/info" | "/personal/frontend/data/detail") => {
            Family::Portal
        }
        (
            "byxt.buaa.edu.cn",
            "/jwapp/sys/homeapp/api/home/student/schoolCalendars.do"
            | "/jwapp/sys/homeapp/api/home/getTermWeeks.do"
            | "/jwapp/sys/homeapp/api/home/student/getMyScheduleDetail.do"
            | "/jwapp/sys/homeapp/api/home/teachingSchedule/detail.do"
            | "/jwapp/sys/homeapp/api/home/student/exams.do"
            | "/jwapp/sys/homeapp/api/home/currentUser.do",
        ) => Family::Undergraduate,
        ("print.lib.buaa.edu.cn", "/api/client/PrintJob/PreviewPage") => Family::PrintPreview,
        (
            "print.lib.buaa.edu.cn",
            "/api/client/Auth/Check"
            | "/api/client/Auth/SSoPage"
            | "/api/client/Scan/Get"
            | "/api/client/Scan/Del"
            | "/api/client/PrintJob/Get"
            | "/api/client/PrintJob/Del"
            | "/api/client/Station/GetSrvList"
            | "/api/client/Station/GetList"
            | "/api/client/Report/DetailPageEx",
        ) => Family::Print,
        ("chaxun.icw.buaa.edu.cn", "/api-zhcx/getStudentSRCX") => Family::Finance,
        ("cgyy.buaa.edu.cn", "/venue-zhjs-server/api/captcha/check") => Family::CaptchaCheck,
        ("cgyy.buaa.edu.cn", path) => seminar(path),
        (
            "ygdk.buaa.edu.cn",
            "/api/Front/Clockin/User/campusAppLogin"
            | "/api/Front/Clockin/Classify/getList"
            | "/api/Front/Clockin/Item/getList"
            | "/api/Front/Clockin/Clockin/getCount"
            | "/api/Front/Clockin/Term/get"
            | "/api/Front/Clockin/Clockin/getList"
            | "/api/Front/Clockin/Clockin/clockin",
        ) => Family::Clockin,
        ("iclass.buaa.edu.cn", "/app/user/login.action") => Family::DailyLogin,
        ("iclass.buaa.edu.cn", "/app/course/get_stu_course_sched.action") => Family::DailySchedule,
        (
            "bykc.buaa.edu.cn",
            "/sscv/getUserProfile"
            | "/sscv/queryStudentSemesterCourseByPage"
            | "/sscv/queryCourseById"
            | "/sscv/getAllConfig"
            | "/sscv/queryChosenCourse"
            | "/sscv/queryStatisticByUserId"
            | "/sscv/choseCourse"
            | "/sscv/delChosenCourse"
            | "/sscv/signCourseByUser",
        ) => Family::LiberalArts,
        ("i.buaa.edu.cn", path) => ihome(path),
        ("spoc.buaa.edu.cn", path) => spoc(path),
        (
            "yjapi.msa.buaa.edu.cn",
            "/courseapi/v3/multi-search/get-course-detail"
            | "/courseapi/v3/web-socket/search-trans-result",
        ) => Family::Classroom,
        ("classroom.msa.buaa.edu.cn", "/courseapi/v3/portal-home-setting/get-sub-info") => {
            Family::Classroom
        }
        ("classroom.msa.buaa.edu.cn", "/pptnote/v1/schedule/search-ppt") => Family::Slides,
        ("classroom.msa.buaa.edu.cn", "/courseapi/v2/intelligent-summary/detail") => {
            Family::Summary
        }
        (
            "booking.lib.buaa.edu.cn",
            "/v4/login/user" | "/v4/space/pcTopFor" | "/v4/space/pick" | "/v4/Space/map"
            | "/v4/Space/seat" | "/v4/member/seat" | "/v4/space/confirm" | "/v4/space/cancel",
        ) => Family::Seats,
        _ => Family::Unknown,
    }
}

fn spoc(path: &str) -> Family {
    match path {
        "/spocnewht/inco/ht/queryListByPage" => Family::Assignments,
        "/spocnewht/kcwj/queryListPageXs" | "/spocnewht/grwj1/queryKcwjListgr" => {
            Family::CourseFiles
        }
        "/spocnewht/inco/ht/queryOne"
        | "/spocnewht/jxkj/queryKclb"
        | "/spocnewht/kczy/queryKczyInfoByid"
        | "/spocnewht/kczy/queryXsSubmitKczyInfo"
        | "/spocnewht/kczy/submitKcz2" => Family::Spoc,
        "/pjxt/personnelEvaluation/listObtainPersonnelEvaluationTasks"
        | "/pjxt/evaluationMethodSix/getQuestionnaireListToTask"
        | "/pjxt/evaluationMethodSix/getRequiredReviewsData"
        | "/pjxt/evaluationMethodSix/getQuestionnaireTopic" => Family::Evaluation,
        _ => Family::Unknown,
    }
}

fn ihome(path: &str) -> Family {
    match path {
        "/api/appeal"
        | "/api/appeal/my_appreal"
        | "/api/appeal/my_follow"
        | "/api/appraise/my_appraise"
        | "/api/general_set_more"
        | "/api/mobile/types"
        | "/api/notice" => Family::Ihome,
        _ if numeric_suffix(
            path,
            &[
                "/api/appeal/",
                "/api/appeal/my_appreal/",
                "/api/appeal_follow/",
                "/api/appeal/appeal_praise/",
            ],
        ) =>
        {
            Family::Ihome
        }
        _ => Family::Unknown,
    }
}

fn seminar(path: &str) -> Family {
    match path.strip_prefix("/venue-zhjs-server") {
        Some(
            "/api/login"
            | "/api/captcha/get"
            | "/api/front/website/venues"
            | "/api/codes"
            | "/api/reservation/day/info"
            | "/api/orders/mine"
            | "/api/orders/lock/code"
            | "/api/reservation/order/info"
            | "/api/reservation/order/submit",
        ) => Family::Seminar,
        Some(path) if numeric_suffix(path, &["/api/orders/", "/api/orders/new/cancel/"]) => {
            Family::Seminar
        }
        _ => Family::Unknown,
    }
}

fn numeric_suffix(path: &str, prefixes: &[&str]) -> bool {
    prefixes.iter().any(|prefix| {
        path.strip_prefix(prefix).is_some_and(|suffix| {
            !suffix.is_empty() && suffix.bytes().all(|byte| byte.is_ascii_digit())
        })
    })
}

pub(super) fn allows(family: Family, path: &[Option<&str>], value: &Value) -> bool {
    use Family::{
        Assignments, CaptchaCheck, Classroom, Clockin, CourseFiles, DailyLogin, DailySchedule,
        Evaluation, Finance, Ihome, LiberalArts, LibraryLoans, Portal, Print, PrintPreview, Seats,
        Seminar, Slides, Spoc, Summary, Undergraduate, UserCenter,
    };
    match (family, path) {
        (UserCenter | LibraryLoans, [Some("code")]) => value.as_i64() == Some(0),
        (Portal, [Some("e")]) => matches!(value.as_i64(), Some(0 | 10013)),
        (Undergraduate, [Some("code")]) | (LiberalArts, [Some("status")]) => {
            value.as_str() == Some("0")
        }
        (Print | PrintPreview, [Some("code")]) => {
            matches!(value.as_i64(), Some(0 | 4))
                || matches!(value.as_str(), Some("0" | "4"))
                || (family == PrintPreview
                    && (value.as_i64() == Some(1) || value.as_str() == Some("1")))
        }
        (Finance, [Some("code")]) => matches!(value.as_i64(), Some(200 | 401)),
        (Seminar | CaptchaCheck, [Some("code")]) => {
            value.as_i64() == Some(200) || value.as_str() == Some("200")
        }
        (CaptchaCheck, [Some("data"), Some("success")])
        | (LiberalArts | Ihome | Summary, [Some("success")])
        | (Assignments | CourseFiles, [Some("content"), Some("hasNextPage")]) => value.is_boolean(),
        (Clockin, [Some("code")]) => {
            matches!(value.as_i64(), Some(1 | -98)) || matches!(value.as_str(), Some("1" | "-98"))
        }
        (DailyLogin | DailySchedule, [Some("STATUS")]) => {
            matches!(value.as_i64(), Some(0 | 200))
                || matches!(value.as_str(), Some("0" | "200" | "success"))
                || (family == DailySchedule
                    && (value.as_i64() == Some(2) || value.as_str() == Some("2")))
        }
        (LiberalArts, [Some("msg" | "errmsg")]) => value
            .as_str()
            .is_some_and(crate::error::safe_upstream_message),
        (Ihome, [Some("code")]) => value.as_i64() == Some(20000),
        (Spoc | Assignments | CourseFiles, [Some("code")]) => value.as_i64() == Some(200),
        (Evaluation, [Some("code")]) => {
            matches!(value.as_i64(), Some(0 | 200))
                || matches!(value.as_str(), Some("0" | "200" | "success"))
        }
        (Classroom | Slides | Summary, [Some("code")]) => matches!(value.as_i64(), Some(0 | 5002)),
        (Summary, [Some("result"), Some("code")]) => matches!(value.as_i64(), Some(200 | 5002)),
        (Seats, [Some("code")]) => {
            matches!(value.as_i64(), Some(0 | 1 | 500))
                || matches!(value.as_str(), Some("0" | "1" | "500"))
        }
        (Assignments, [Some("content"), Some("pageNum" | "pageSize" | "total")])
        | (Assignments | CourseFiles, [Some("content"), Some("pages")]) => {
            value.as_u64().is_some_and(|n| n <= 100_000)
        }
        _ => false,
    }
}
