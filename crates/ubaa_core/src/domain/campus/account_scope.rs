use serde::{Deserialize, Serialize};

#[derive(Clone, Copy, Debug, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "lowercase")]
pub enum StudentKind {
    Undergraduate,
    Graduate,
}

#[derive(Clone, Copy, Debug, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "lowercase")]
pub enum CampusArea {
    Beijing,
    Hangzhou,
}

#[derive(Clone, Copy, Debug, Default, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "lowercase")]
pub enum CampusPreference {
    #[default]
    Auto,
    Beijing,
    Hangzhou,
}

#[derive(Clone, Copy, Debug, Default, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct AccountScope {
    pub academic: Option<StudentKind>,
    pub detected_campus: Option<CampusArea>,
    pub campus_preference: CampusPreference,
}

impl AccountScope {
    #[must_use]
    pub const fn effective_campus(&self) -> CampusArea {
        match self.campus_preference {
            CampusPreference::Beijing => CampusArea::Beijing,
            CampusPreference::Hangzhou => CampusArea::Hangzhou,
            CampusPreference::Auto => match self.detected_campus {
                Some(area) => area,
                None => CampusArea::Beijing,
            },
        }
    }
}

/// 根据院系名称和学号识别校区。
#[must_use]
pub fn detect_campus(department: Option<&str>, school_id: Option<&str>) -> Option<CampusArea> {
    let department = department.map(str::trim).filter(|name| !name.is_empty());
    let digits = school_id
        .map(|id| {
            id.trim()
                .trim_start_matches(|ch: char| ch.is_ascii_alphabetic())
        })
        .filter(|id| id.len() >= 6 && id.bytes().all(|byte| byte.is_ascii_digit()));
    let hangzhou_department = department.is_some_and(|name| {
        ["杭州", "中法航空", "中法未来"]
            .into_iter()
            .any(|keyword| name.contains(keyword))
    });
    let hangzhou_school_code = matches!(
        digits.and_then(|id| id.get(2..4)),
        Some("57" | "60" | "61" | "63")
    );
    if hangzhou_department || hangzhou_school_code {
        Some(CampusArea::Hangzhou)
    } else if department.is_some() || digits.is_some() {
        Some(CampusArea::Beijing)
    } else {
        None
    }
}

#[cfg(test)]
mod tests {
    use super::{AccountScope, CampusArea, CampusPreference, StudentKind, detect_campus};

    #[test]
    fn 校区综合院系与学号识别并保留未知状态() {
        for (department, school_id, expected) in [
            (Some(" 杭州国际校园 "), None, Some(CampusArea::Hangzhou)),
            (Some("中法航空学院"), None, Some(CampusArea::Hangzhou)),
            (
                Some("中法未来学院"),
                Some("23060001"),
                Some(CampusArea::Hangzhou),
            ),
            (Some(" 中法工程师学院 "), None, Some(CampusArea::Beijing)),
            (
                Some("中法工程师学院"),
                Some(" ZY2657001 "),
                Some(CampusArea::Hangzhou),
            ),
            (None, Some("23600001"), Some(CampusArea::Hangzhou)),
            (None, Some("23610001"), Some(CampusArea::Hangzhou)),
            (None, Some("23630001"), Some(CampusArea::Hangzhou)),
            (None, Some("SY2306001"), Some(CampusArea::Beijing)),
            (None, Some("236100"), Some(CampusArea::Hangzhou)),
            (None, Some("23610"), None),
            (None, Some("ＺＹ2657001"), None),
            (None, Some("26５7001"), None),
            (None, Some("26ZY57001"), None),
            (Some(" \t "), Some("fixture-user"), None),
            (None, None, None),
        ] {
            assert_eq!(detect_campus(department, school_id), expected);
        }
    }

    #[test]
    fn 手动偏好优先且学段序列化兼容已有旁车() {
        let mut scope = AccountScope::default();
        assert_eq!(scope.effective_campus(), CampusArea::Beijing);
        scope.detected_campus = Some(CampusArea::Hangzhou);
        assert_eq!(scope.effective_campus(), CampusArea::Hangzhou);
        scope.campus_preference = CampusPreference::Beijing;
        assert_eq!(scope.effective_campus(), CampusArea::Beijing);
        scope.campus_preference = CampusPreference::Hangzhou;
        scope.detected_campus = Some(CampusArea::Beijing);
        scope.academic = Some(StudentKind::Graduate);
        assert_eq!(scope.effective_campus(), CampusArea::Hangzhou);
        assert_eq!(
            serde_json::to_value(scope).unwrap(),
            serde_json::json!({
                "academic": "graduate",
                "detectedCampus": "beijing",
                "campusPreference": "hangzhou",
            })
        );
        assert_eq!(
            serde_json::from_str::<StudentKind>(r#""undergraduate""#).unwrap(),
            StudentKind::Undergraduate,
        );
    }
}
