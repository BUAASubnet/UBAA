//! 宿舍位置与房间电量投影。
use super::client::{BridgeClient, BridgeError, BridgeRouteDecision, catch_panic, map_route};
use ubaa_core::facade as core;

#[derive(Clone, Debug)]
pub struct BridgeDormitoryInfo {
    pub campus: String,
    pub area: String,
    pub building: String,
    pub floor: String,
    pub room: String,
    pub bed: String,
    pub bed_code: String,
}

#[derive(Clone, Debug)]
pub struct BridgeElectricityMeter {
    pub id: u64,
    pub meter_no: String,
    pub kind: String,
    pub address: String,
    pub remaining_kwh: f64,
    pub unit_price_cents: u32,
    pub reference_amount_cents: u64,
    pub reading_time: String,
}

#[derive(Clone, Debug)]
pub struct BridgeDormitorySnapshot {
    pub dormitory: BridgeDormitoryInfo,
    pub meters: Vec<BridgeElectricityMeter>,
    pub meter_notice: Option<String>,
    pub route: BridgeRouteDecision,
}

impl BridgeClient {
    /// 查询当前账号宿舍及唯一匹配到的空调、照明电表。
    ///
    /// # Errors
    /// 会话未就绪或学校读取失败。
    pub async fn dormitory_snapshot(&self) -> Result<BridgeDormitorySnapshot, BridgeError> {
        let client = self.current_client()?;
        catch_panic(async move {
            let result = client
                .dormitory_snapshot()
                .await
                .map_err(BridgeError::from_routed)?;
            client.persist_business_session(result.resolution.mode);
            Ok(BridgeDormitorySnapshot {
                dormitory: BridgeDormitoryInfo {
                    campus: result.data.dormitory.campus,
                    area: result.data.dormitory.area,
                    building: result.data.dormitory.building,
                    floor: result.data.dormitory.floor,
                    room: result.data.dormitory.room,
                    bed: result.data.dormitory.bed,
                    bed_code: result.data.dormitory.bed_code,
                },
                meters: result
                    .data
                    .meters
                    .into_iter()
                    .map(|meter| BridgeElectricityMeter {
                        id: meter.id,
                        meter_no: meter.meter_no,
                        kind: match meter.kind {
                            core::MeterKind::AirConditioning => "air_conditioning".into(),
                            core::MeterKind::Lighting => "lighting".into(),
                        },
                        address: meter.address,
                        remaining_kwh: meter.remaining_kwh,
                        unit_price_cents: meter.unit_price_cents,
                        reference_amount_cents: meter.reference_amount_cents,
                        reading_time: meter.reading_time,
                    })
                    .collect(),
                meter_notice: result.data.meter_notice,
                route: map_route(result.resolution),
            })
        })
        .await
    }
}
