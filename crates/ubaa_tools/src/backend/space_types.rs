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
