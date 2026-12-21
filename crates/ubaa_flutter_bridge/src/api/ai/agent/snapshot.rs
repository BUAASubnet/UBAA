use super::academic::{BridgeGradeFact, BridgeGradeTotals};
#[flutter_rust_bridge::frb(sync)]
pub fn summarize_grades(rows: Vec<BridgeGradeFact>) -> BridgeGradeTotals {
    let stats = ubaa_core::facade::summarize_undergraduate_grades(
        rows.iter().map(|row| (row.credit, row.score.as_deref())),
    );
    BridgeGradeTotals {
        term: None,
        course_count: stats.course_count,
        total_credits: stats.total_credits,
        gpa: stats.gpa,
        weighted_average: stats.weighted_average,
        arithmetic_average: stats.arithmetic_average,
        gpa_credits: None,
        average_credits: None,
    }
}
