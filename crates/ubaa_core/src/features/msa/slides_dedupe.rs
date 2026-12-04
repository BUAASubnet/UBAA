//! 课堂 PPT 连续重复页与渐进揭示页（160×90 边缘保留算法）判定。

use image::GrayImage;
use image::imageops::FilterType;

use crate::domain::spoc_classroom::ClassroomSlideExportItem;

const DUP_THUMB_WIDTH: u32 = 160;
const DUP_THUMB_HEIGHT: u32 = 90;
const DUP_TILE_COLS: usize = 8;
const DUP_TILE_ROWS: usize = 5;
const DUP_TILE_WIDTH: usize = (DUP_THUMB_WIDTH as usize) / DUP_TILE_COLS;
const DUP_TILE_HEIGHT: usize = (DUP_THUMB_HEIGHT as usize) / DUP_TILE_ROWS;
const DUP_DIFF_THRESHOLD: u8 = 20;
const DUP_EDGE_RANGE_THRESHOLD: u8 = 22;
const DUP_MIN_PREV_EDGE_PIXELS: u64 = 24;
const DUP_BPS_SCALE: u64 = 10_000;
const DUP_NEAR_IDENTICAL_CHG_BPS: u64 = 100;
const DUP_NEAR_IDENTICAL_TILE_CHG_BPS: u64 = 1_000;
const DUP_MAX_LOST_EDGE_BPS: u64 = 60;
const DUP_MAX_LOST_EDGE_OF_PREV_BPS: u64 = 300;
const DUP_MAX_TILE_LOST_EDGE_BPS: u64 = 600;

#[derive(Clone)]
pub(super) struct SlideFingerprint {
    pub(super) width: u32,
    pub(super) height: u32,
    pub(super) luma: Vec<u8>,
}

pub(super) fn build_slide_fingerprint(
    gray: &GrayImage,
    width: u32,
    height: u32,
) -> SlideFingerprint {
    let small = image::imageops::resize(
        gray,
        DUP_THUMB_WIDTH,
        DUP_THUMB_HEIGHT,
        FilterType::Triangle,
    );
    SlideFingerprint {
        width,
        height,
        luma: small.into_raw(),
    }
}

fn local_range_3x3_at(luma: &[u8], width: usize, height: usize, x: usize, y: usize) -> u8 {
    let x_start = x.saturating_sub(1);
    let x_end = (x + 1).min(width.saturating_sub(1));
    let y_start = y.saturating_sub(1);
    let y_end = (y + 1).min(height.saturating_sub(1));
    let mut min_px = u8::MAX;
    let mut max_px = u8::MIN;
    for ny in y_start..=y_end {
        let row = ny * width;
        for nx in x_start..=x_end {
            let px = luma[row + nx];
            min_px = min_px.min(px);
            max_px = max_px.max(px);
        }
    }
    max_px.saturating_sub(min_px)
}

fn is_superseded_by_next(prev: &SlideFingerprint, cur: &SlideFingerprint) -> bool {
    let thumb_w = DUP_THUMB_WIDTH as usize;
    let thumb_h = DUP_THUMB_HEIGHT as usize;
    let expected_len = thumb_w * thumb_h;
    if prev.luma.len() != expected_len || cur.luma.len() != expected_len {
        return false;
    }
    if prev.width == 0 || prev.height == 0 || cur.width == 0 || cur.height == 0 {
        return false;
    }
    // 纵横比差异超过 5% 视为版式切换，不折叠。
    let lhs = u64::from(prev.width) * u64::from(cur.height);
    let rhs = u64::from(cur.width) * u64::from(prev.height);
    if lhs.abs_diff(rhs) * 20 > lhs.max(rhs) {
        return false;
    }

    let mut total_changed = 0_u64;
    let mut total_prev_edges = 0_u64;
    let mut total_lost_edges = 0_u64;
    let mut max_tile_changed = 0_u64;
    let mut max_tile_lost_edges = 0_u64;

    for tile_y in 0..DUP_TILE_ROWS {
        let y0 = tile_y * DUP_TILE_HEIGHT;
        for tile_x in 0..DUP_TILE_COLS {
            let x0 = tile_x * DUP_TILE_WIDTH;
            let mut tile_changed = 0_u64;
            let mut tile_lost_edges = 0_u64;
            for dy in 0..DUP_TILE_HEIGHT {
                let y = y0 + dy;
                let row = y * thumb_w;
                for dx in 0..DUP_TILE_WIDTH {
                    let x = x0 + dx;
                    let idx = row + x;
                    let changed = prev.luma[idx].abs_diff(cur.luma[idx]) >= DUP_DIFF_THRESHOLD;
                    let is_prev_edge = local_range_3x3_at(&prev.luma, thumb_w, thumb_h, x, y)
                        >= DUP_EDGE_RANGE_THRESHOLD;
                    if is_prev_edge {
                        total_prev_edges += 1;
                    }
                    if changed {
                        total_changed += 1;
                        tile_changed += 1;
                        if is_prev_edge {
                            total_lost_edges += 1;
                            tile_lost_edges += 1;
                        }
                    }
                }
            }
            max_tile_changed = max_tile_changed.max(tile_changed);
            max_tile_lost_edges = max_tile_lost_edges.max(tile_lost_edges);
        }
    }

    let total_pixels = expected_len as u64;
    let tile_pixels = (DUP_TILE_WIDTH * DUP_TILE_HEIGHT) as u64;
    let near_identical = total_changed * DUP_BPS_SCALE <= total_pixels * DUP_NEAR_IDENTICAL_CHG_BPS
        && max_tile_changed * DUP_BPS_SCALE <= tile_pixels * DUP_NEAR_IDENTICAL_TILE_CHG_BPS;
    let progressive_reveal = total_prev_edges >= DUP_MIN_PREV_EDGE_PIXELS
        && total_lost_edges * DUP_BPS_SCALE <= total_pixels * DUP_MAX_LOST_EDGE_BPS
        && total_lost_edges * DUP_BPS_SCALE <= total_prev_edges * DUP_MAX_LOST_EDGE_OF_PREV_BPS
        && max_tile_lost_edges * DUP_BPS_SCALE <= tile_pixels * DUP_MAX_TILE_LOST_EDGE_BPS;
    near_identical || progressive_reveal
}

pub(super) fn mark_consecutive_duplicates(
    items: &mut [ClassroomSlideExportItem],
    fingerprints: &[Option<SlideFingerprint>],
) {
    let mut prev_active: Option<usize> = None;
    for i in 0..items.len() {
        let active = {
            let item = &items[i];
            item.local_path.is_some() && !item.is_iclass_signin && !item.is_dark_blank
        };
        if !active {
            continue;
        }
        let Some(cur_fp) = fingerprints.get(i).and_then(Option::as_ref) else {
            continue;
        };
        if let Some(prev_idx) = prev_active
            && let Some(prev_fp) = fingerprints.get(prev_idx).and_then(Option::as_ref)
            && is_superseded_by_next(prev_fp, cur_fp)
            && let Some(prev_item) = items.get_mut(prev_idx)
        {
            prev_item.duplicate_of_next = true;
        }
        prev_active = Some(i);
    }
}
