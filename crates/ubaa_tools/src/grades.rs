#[derive(Debug, PartialEq)]
pub struct GradeStatistics {
    pub course_count: u32,
    pub total_credits: Option<f64>,
    pub gpa: Option<f64>,
    pub weighted_average: Option<f64>,
    pub arithmetic_average: Option<f64>,
}

fn convert(score: &str) -> Option<(f64, f64)> {
    Some(match score.trim() {
        "优" | "优秀" => (4.0, 90.0),
        "良" | "良好" => (3.5, 80.0),
        "中" | "中等" => (2.8, 70.0),
        "及格" => (1.7, 60.0),
        "不及格" => (0.0, 0.0),
        text => {
            let numeric = text.parse::<f64>().ok().filter(|value| value.is_finite())?;
            let gap = 100.0 - numeric;
            (
                if numeric < 60.0 {
                    0.0
                } else {
                    4.0 - 3.0 * gap * gap / 1600.0
                },
                numeric,
            )
        }
    })
}

fn average(sum: f64, divisor: f64) -> Option<f64> {
    let value = sum / divisor;
    let scaled = value * 100.0;
    (divisor.is_finite() && value.is_finite()).then(|| {
        if scaled.is_finite() {
            scaled.round_ties_even() / 100.0
        } else {
            value
        }
    })
}

pub fn statistics<'row>(
    rows: impl IntoIterator<Item = (Option<f64>, Option<&'row str>)>,
) -> GradeStatistics {
    let mut course_count = 0;
    let (mut credits, mut participating, mut count) = (0.0, 0.0, 0.0);
    let (mut points, mut weighted, mut arithmetic) = (0.0, 0.0, 0.0);
    for (credit, score) in rows {
        course_count += 1;
        let Some(credit) = credit.filter(|value| value.is_finite() && *value > 0.0) else {
            continue;
        };
        credits += credit;
        if let Some((point, number)) = score.and_then(convert) {
            participating += credit;
            points += point * credit;
            weighted += number * credit;
            arithmetic += number;
            count += 1.0;
        }
    }
    GradeStatistics {
        course_count,
        total_credits: credits.is_finite().then_some(credits),
        gpa: average(points, participating),
        weighted_average: average(weighted, participating),
        arithmetic_average: average(arithmetic, count),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn summary(rows: &[(&str, f64)]) -> GradeStatistics {
        statistics(
            rows.iter()
                .map(|&(score, credit)| (Some(credit), Some(score))),
        )
    }

    #[test]
    fn weights_levels_and_rounding() {
        let scores = summary(&[("100", 2.0), ("80", 3.0)]);
        assert_eq!(
            scores,
            GradeStatistics {
                course_count: 2,
                total_credits: Some(5.0),
                gpa: Some(3.55),
                weighted_average: Some(88.0),
                arithmetic_average: Some(90.0)
            }
        );
        let levels = summary(&[("优", 2.0), ("良", 2.0), ("通过", 5.0), ("不通过", 5.0)]);
        assert_eq!(
            levels,
            GradeStatistics {
                course_count: 4,
                total_credits: Some(14.0),
                gpa: Some(3.75),
                weighted_average: Some(85.0),
                arithmetic_average: Some(85.0)
            }
        );
        let all = summary(&["优秀", "良好", "中等", "及格", "不及格"].map(|score| (score, 1.0)));
        assert_eq!(
            (all.gpa, all.weighted_average, all.arithmetic_average),
            (Some(2.4), Some(60.0), Some(60.0))
        );
        assert_eq!(summary(&[("60", 1.0)]).gpa, Some(1.0));
        assert_eq!(summary(&[("及格", 1.0)]).gpa, Some(1.7));
        assert_eq!(summary(&[("80.125", 1.0)]).weighted_average, Some(80.12));
        assert_eq!(summary(&[("80.375", 1.0)]).arithmetic_average, Some(80.38));
    }

    #[test]
    fn only_valid_scores_participate() {
        assert_eq!(summary(&[]).total_credits, Some(0.0));
        let value = statistics([
            (Some(2.0), Some("通过")),
            (Some(2.0), Some("不通过")),
            (Some(3.0), None),
        ]);
        assert_eq!(
            value,
            GradeStatistics {
                course_count: 3,
                total_credits: Some(7.0),
                gpa: None,
                weighted_average: None,
                arithmetic_average: None
            }
        );
        let value = summary(&[
            ("80", 2.0),
            ("NaN", 1.0),
            ("Infinity", 1.0),
            ("99", f64::INFINITY),
            ("100", 0.0),
            ("100", -1.0),
        ]);
        assert_eq!(
            value,
            GradeStatistics {
                course_count: 6,
                total_credits: Some(4.0),
                gpa: Some(3.25),
                weighted_average: Some(80.0),
                arithmetic_average: Some(80.0)
            }
        );
    }
}
