//! 宿舍房间与唯一匹配电表的轻量绑定缓存（仅保存定位元信息，不保存全量目录或实时余额）。
use std::fmt;

use crate::domain::{DormitoryInfo, MeterKind};
use serde::{Deserialize, Serialize};

/// 宿舍电表绑定本地缓存 TTL（30 天）；余额每次仍从学校接口实时读取。
pub const DORMITORY_METERS_TTL_SECS: i64 = 30 * 24 * 60 * 60;

/// 电表所属的公开水电主机。
#[derive(Clone, Copy, Debug, Deserialize, Eq, Ord, PartialEq, PartialOrd, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum CachedMeterSource {
    Shsd,
    Xylktsd,
}

/// 单个已唯一匹配电表的定位元信息（不含余额、不含认证材料）。
#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct CachedDormitoryMeter {
    pub source: CachedMeterSource,
    pub id: i64,
    pub kind: MeterKind,
    pub address: String,
}

/// 当前账号宿舍位置与唯一匹配到的空调、照明电表绑定。
#[derive(Clone, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct CachedDormitoryMeters {
    pub campus: String,
    pub building: String,
    pub floor: String,
    pub room: String,
    pub meters: Vec<CachedDormitoryMeter>,
}

impl fmt::Debug for CachedDormitoryMeters {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter
            .debug_struct("CachedDormitoryMeters")
            .field("meter_count", &self.meters.len())
            .finish_non_exhaustive()
    }
}

impl CachedDormitoryMeters {
    /// 基于实时宿舍位置和完整双表匹配结果构造轻量绑定记录。
    #[must_use]
    pub fn from_dormitory(dormitory: &DormitoryInfo, meters: Vec<CachedDormitoryMeter>) -> Self {
        Self {
            campus: dormitory.campus.clone(),
            building: dormitory.building.clone(),
            floor: dormitory.floor.clone(),
            room: dormitory.room.clone(),
            meters,
        }
    }

    /// 校对缓存绑定是否仍属于当前实时宿舍位置（换房/换楼立即失效）。
    #[must_use]
    pub fn matches_dormitory(&self, dormitory: &DormitoryInfo) -> bool {
        self.campus == dormitory.campus
            && self.building == dormitory.building
            && self.floor == dormitory.floor
            && self.room == dormitory.room
    }

    /// 仅接受位置字段完整且包含唯一空调 + 照明两块表的绑定。
    #[must_use]
    pub fn valid(&self) -> bool {
        let non_empty = |value: &str| !value.trim().is_empty() && value.len() <= 256;
        if !non_empty(&self.campus)
            || !non_empty(&self.building)
            || !non_empty(&self.floor)
            || !non_empty(&self.room)
            || self.meters.len() != 2
        {
            return false;
        }
        let has_ac = self
            .meters
            .iter()
            .filter(|meter| meter.kind == MeterKind::AirConditioning)
            .count()
            == 1;
        let has_lighting = self
            .meters
            .iter()
            .filter(|meter| meter.kind == MeterKind::Lighting)
            .count()
            == 1;
        has_ac
            && has_lighting
            && self
                .meters
                .iter()
                .all(|meter| meter.id >= 0 && non_empty(&meter.address))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sample_dormitory() -> DormitoryInfo {
        DormitoryInfo {
            campus: "沙河校区".into(),
            area: "西区".into(),
            building: "沙河01公寓".into(),
            floor: "3层".into(),
            room: "312B".into(),
            bed: "1号床".into(),
            bed_code: "fixture-bed-code".into(),
        }
    }

    fn sample_meters() -> Vec<CachedDormitoryMeter> {
        vec![
            CachedDormitoryMeter {
                source: CachedMeterSource::Shsd,
                id: 40558,
                kind: MeterKind::AirConditioning,
                address: "1公寓北楼-3-312[空调]".into(),
            },
            CachedDormitoryMeter {
                source: CachedMeterSource::Shsd,
                id: 41073,
                kind: MeterKind::Lighting,
                address: "1公寓北楼-3-312[照明]".into(),
            },
        ]
    }

    #[test]
    fn 宿舍电表绑定校验完整性且调试输出不泄露位置() {
        let dorm = sample_dormitory();
        let cached = CachedDormitoryMeters::from_dormitory(&dorm, sample_meters());
        assert!(cached.valid());
        assert!(cached.matches_dormitory(&dorm));

        let moved = DormitoryInfo {
            room: "312N".into(),
            ..dorm
        };
        assert!(!cached.matches_dormitory(&moved));

        let rendered = format!("{cached:?}");
        assert!(!rendered.contains("312B"));
        assert!(!rendered.contains("沙河01公寓"));

        let incomplete = CachedDormitoryMeters {
            meters: vec![sample_meters().remove(0)],
            ..cached
        };
        assert!(!incomplete.valid());
    }
}
