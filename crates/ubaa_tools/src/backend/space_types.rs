#[derive(schemars::JsonSchema, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum SpaceScope {
    FreeClassrooms,
    Venues,
    LibrarySeats,
    MyBookings,
}
#[derive(Clone, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
pub struct Loan {
    pub id: String,
    pub title: String,
    pub loan_date: Option<String>,
    pub due_date: Option<String>,
    pub renew_times: Option<u32>,
    pub remaining: Option<u32>,
    pub overdue: Option<bool>,
    pub route: String,
}
#[derive(schemars::JsonSchema, serde::Serialize, serde::Deserialize)]
#[schemars(deny_unknown_fields)]
pub struct SpaceQuery {
    pub scope: SpaceScope,
    pub date: Option<String>,
    pub campuses: Option<Vec<String>>,
    pub building: Option<String>,
    pub start_time: Option<String>,
    pub end_time: Option<String>,
}
#[derive(Clone, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
pub struct Space {
    pub provider: String,
    pub id: String,
    pub title: String,
    pub campus: String,
    pub building: String,
    pub start: String,
    pub end: String,
    pub route: String,
    pub eligible: bool,
    pub status: String,
    pub site: Option<String>,
    pub area: Option<String>,
    pub segment: Option<String>,
    pub page: Option<u32>,
}
#[derive(Clone, Debug, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
pub struct SeatAreaSummary {
    pub library: String,
    pub storey: Option<String>,
    pub campus: String,
    pub free_num: i32,
    pub total_num: i32,
}
#[derive(serde::Serialize, serde::Deserialize)]
pub struct VenueSiteSummary {
    pub campus: String,
    pub building: String,
    pub site_name: String,
    pub available_slots: usize,
    pub status: String,
}
#[derive(serde::Serialize, serde::Deserialize)]
pub struct ClassroomBuildingSummary {
    pub campus: String,
    pub building: String,
    pub room_count: usize,
}
#[derive(serde::Serialize, Default)]
pub struct Spaces {
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub venue_summaries: Vec<VenueSiteSummary>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub classroom_summaries: Vec<ClassroomBuildingSummary>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub summaries: Vec<SeatAreaSummary>,
    pub rooms: Option<Vec<RoomAvailability>>,
    pub items: Vec<Space>,
    pub missing_sources: Vec<String>,
}
#[derive(serde::Serialize)]
pub struct RoomAvailability {
    pub id: String,
    pub title: String,
    pub campus: String,
    pub building: String,
    pub sections: String,
    pub route: String,
}

pub struct Section {
    pub number: u8,
    pub start: String,
    pub end: String,
}
// 与 Core agenda/schedule.rs 的 STANDARD 和宿主 scheduleSectionTimes 一致。
// 只用 1–14 节的校历作息计算参考时段，不向两节之间延伸。
const STARTS: [u16; 14] = [
    480, 530, 590, 640, 690, 840, 890, 950, 1000, 1050, 1140, 1190, 1240, 1290,
];
#[derive(Clone, Copy)]
struct Slot {
    number: u8,
    start: u16,
    end: u16,
}
fn available(raw: &str, start_minute: u16, end_minute: u16) -> Vec<Slot> {
    let mut selected = [false; 14];
    for token in raw.split(',').map(str::trim) {
        if let Ok(number @ 1..=14) = token.parse::<u8>()
            && number.to_string() == token
        {
            selected[usize::from(number - 1)] = true;
        }
    }
    (1..=14u8)
        .filter_map(|number| {
            let index = usize::from(number - 1);
            let start = STARTS[index].max(start_minute);
            let end = (STARTS[index] + 45).min(end_minute);
            (selected[index] && start < end).then_some(Slot { number, start, end })
        })
        .collect()
}

/// 将同一时段（上午 1–5 节、下午 6–10 节、晚上 11–14 节）内的连续空闲节次合并为连续区间，便于按自习时长筛选。
#[must_use]
pub fn free_runs(raw: &str, start: u16, end: u16) -> Vec<Section> {
    let slots = available(raw, start, end);
    let time = |minute: u16| format!("{:02}:{:02}", minute / 60, minute % 60);
    slots
        .chunk_by(|a, b| a.number + 1 == b.number && !matches!(a.number, 5 | 10))
        .filter_map(|run| {
            let first = run.first()?;
            let last = run.last()?;
            Some(Section {
                number: first.number,
                start: time(first.start),
                end: time(last.end),
            })
        })
        .collect()
}

#[test]
fn 连续节次不跨午休和晚休() {
    let runs = free_runs("11,6,5,4,7,8,9,10,12,05,13-14", 660, 1220);
    assert_eq!(
        runs.iter()
            .map(|section| (section.number, section.start.as_str(), section.end.as_str()))
            .collect::<Vec<_>>(),
        [
            (4, "11:00", "12:15"),
            (6, "14:00", "18:15"),
            (11, "19:00", "20:20")
        ]
    );
}
