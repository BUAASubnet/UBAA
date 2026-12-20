use super::{Answer, Campus, Continuity, Room, Section, StudyRequest};
use ubaa_core::facade::ClassroomQuery;

// 与 Core agenda/schedule.rs 的 STANDARD 和宿主 scheduleSectionTimes 一致。
// 只用 1–14 节的校历作息计算参考时段，不向两节之间延伸。
const STARTS: [u16; 14] = [
    480, 530, 590, 640, 690, 840, 890, 950, 1000, 1050, 1140, 1190, 1240, 1290,
];
const LIMIT: usize = 5;

#[derive(Clone, Copy)]
struct Slot {
    number: u8,
    start: u16,
    end: u16,
}
impl Slot {
    fn section(self) -> Section {
        let time = |minute: u16| format!("{:02}:{:02}", minute / 60, minute % 60);
        Section {
            number: self.number,
            start: time(self.start),
            end: time(self.end),
        }
    }
}

fn available(raw: &str, start_minute: u16, end_minute: u16, partial: &mut bool) -> Vec<Slot> {
    let mut selected = [false; 14];
    for token in raw.split(',').map(str::trim).filter(|s| !s.is_empty()) {
        // 与宿主节次筛选一样只认完整令牌，不展开区间、补零或提取子串。
        if let Ok(n @ 1..=14) = token.parse::<u8>()
            && n.to_string() == token
        {
            selected[usize::from(n - 1)] = true;
        } else {
            *partial = true;
        }
    }
    if !selected.contains(&true) {
        *partial = true;
    }
    (1..=14u8)
        .filter_map(|number| {
            let i = usize::from(number - 1);
            let start = STARTS[i].max(start_minute);
            let end = (STARTS[i] + 45).min(end_minute);
            (selected[i] && start < end).then_some(Slot { number, start, end })
        })
        .collect()
}

#[must_use]
pub fn free_sections(raw: &str, start: u16, end: u16) -> Vec<Section> {
    available(raw, start, end, &mut false)
        .into_iter()
        .map(Slot::section)
        .collect()
}

/// 将同一时段（上午 1–5 节、下午 6–10 节、晚上 11–14 节）内的连续空闲节次合并为连续区间，便于按自习时长筛选。
#[must_use]
pub fn free_runs(raw: &str, start: u16, end: u16) -> Vec<Section> {
    let slots = available(raw, start, end, &mut false);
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

fn matching(slots: &[Slot], min: u16) -> Option<&[Slot]> {
    if let Some(one) = slots.iter().find(|slot| slot.end - slot.start >= min) {
        return Some(std::slice::from_ref(one));
    }
    // 跨节只给候选。午休和晚休分开计算，短课间也不计入空闲分钟。
    slots
        .chunk_by(|a, b| a.number + 1 == b.number && !matches!(a.number, 5 | 10))
        .find(|run| run.iter().map(|s| s.end - s.start).sum::<u16>() >= min)
}

pub(super) fn filter(
    response: ClassroomQuery,
    request: StudyRequest,
    campus: Campus,
    date: String,
) -> Answer {
    let mut partial = false;
    let mut rooms = Vec::new();
    let mut continuity = Continuity::NoMatch;
    let mut more = false;
    for (building, entries) in response.floors {
        for room in entries {
            let slots = available(
                &room.available_sections,
                request.start_minute,
                request.end_minute,
                &mut partial,
            );
            let Some(run) = matching(&slots, request.min_minutes) else {
                continue;
            };
            if room.name.trim().is_empty() {
                partial = true;
                continue;
            }
            if run.len() == 1 {
                if continuity == Continuity::BreaksUnknown {
                    rooms.clear();
                    more = false;
                }
                continuity = Continuity::WithinSection;
            } else if continuity == Continuity::WithinSection {
                continue;
            } else {
                continuity = Continuity::BreaksUnknown;
            }
            if rooms.len() == LIMIT {
                more = true;
                continue;
            }
            rooms.push(Room {
                building: building.clone(),
                name: room.name,
                sections: run.iter().copied().map(Slot::section).collect(),
            });
        }
    }
    Answer::Rooms {
        date,
        campus,
        min_minutes: request.min_minutes,
        continuity,
        rooms,
        partial,
        more,
    }
}
