//! Plan cropped source rows and their output offsets.

use super::ComposeConfig;
use crate::error::{StitchError, StitchResult};

pub(super) struct RowLayout {
    pub source_height: u32,
    pub offsets: Vec<u32>,
    pub out_rows: Vec<u32>,
    pub crop_top: Vec<u32>,
    pub crop_bottom: Vec<u32>,
    pub last_main_rows: u32,
    pub last_tail_start: u32,
    pub last_tail_rows: u32,
}

struct RowPlanner<'a> {
    heights: &'a [u32],
    config: &'a ComposeConfig,
    crop_top: Vec<u32>,
    crop_bottom: Vec<u32>,
    last_main_rows: u32,
    last_tail_start: u32,
    last_tail_rows: u32,
}

pub(super) fn plan_rows(heights: &[u32], config: &ComposeConfig) -> StitchResult<RowLayout> {
    let mut planner = RowPlanner::new(heights, config);
    let mut offsets = Vec::with_capacity(heights.len());
    let mut out_rows = Vec::with_capacity(heights.len());
    let mut source_height = 0u32;
    for index in 0..heights.len() {
        offsets.push(source_height);
        let rows = planner.rows_for_image(index)?;
        out_rows.push(rows);
        let increment = if index + 1 < heights.len() {
            planner.next_offset(index)?
        } else {
            rows
        };
        source_height = source_height.saturating_add(increment);
    }
    if source_height == 0 {
        return Err(StitchError::Export("输出高度为 0".into()));
    }
    Ok(RowLayout {
        source_height,
        offsets,
        out_rows,
        crop_top: planner.crop_top,
        crop_bottom: planner.crop_bottom,
        last_main_rows: planner.last_main_rows,
        last_tail_start: planner.last_tail_start,
        last_tail_rows: planner.last_tail_rows,
    })
}

impl<'a> RowPlanner<'a> {
    fn new(heights: &'a [u32], config: &'a ComposeConfig) -> Self {
        let mut crop_top = vec![0; heights.len()];
        let mut crop_bottom = vec![0; heights.len()];
        for (index, height) in heights.iter().copied().enumerate() {
            if index > 0 || config.remove_first_status_bar {
                crop_top[index] = config.top_bars[index].min(height);
            }
            if index + 1 < heights.len() {
                crop_bottom[index] = config.bottom_bars[index].min(height);
            }
        }
        Self {
            heights,
            config,
            crop_top,
            crop_bottom,
            last_main_rows: 0,
            last_tail_start: 0,
            last_tail_rows: 0,
        }
    }

    fn rows_for_image(&mut self, index: usize) -> StitchResult<u32> {
        let height = self.heights[index];
        if index + 1 == self.heights.len() && self.config.bottom_bars[index] > 0 {
            return self.final_rows(index);
        }
        let cropped = self.crop_top[index].saturating_add(self.crop_bottom[index]);
        if cropped > height {
            return Err(StitchError::Export(format!(
                "第 {} 张图片的固定区域裁切超出图片高度",
                index + 1
            )));
        }
        Ok(height - cropped)
    }

    fn final_rows(&mut self, index: usize) -> StitchResult<u32> {
        let height = self.heights[index];
        let bar_height = self.config.bottom_bars[index].min(height);
        let bar_start = height - bar_height;
        let blank = if self.config.trim_last_bottom_whitespace {
            self.config.last_bottom_whitespace.min(bar_start)
        } else {
            0
        };
        let retained = self.config.retained_bottom_edge.min(blank);
        let main_end = bar_start - blank + retained;
        if main_end < self.crop_top[index] {
            return Err(StitchError::Export("末图留白裁切后无有效内容".into()));
        }
        self.crop_bottom[index] = height - main_end;
        self.last_main_rows = main_end - self.crop_top[index];
        self.last_tail_start = bar_start;
        self.last_tail_rows = bar_height;
        Ok(self.last_main_rows + self.last_tail_rows)
    }

    fn next_offset(&self, index: usize) -> StitchResult<u32> {
        let next = i64::from(self.config.seams[index].dy) + i64::from(self.crop_top[index + 1])
            - i64::from(self.crop_top[index]);
        if next < 0 {
            return Err(StitchError::Export(format!(
                "第 {} 个接缝在裁切固定区域后无效",
                index + 1
            )));
        }
        let end = i64::from(self.crop_top[index]) + next;
        let content_end = i64::from(self.heights[index].saturating_sub(self.crop_bottom[index]));
        if end > content_end {
            return Err(StitchError::Export(format!(
                "第 {} 个接缝超出第 {} 张图片有效内容范围 (结束行 {}，范围上限 {})",
                index + 1,
                index + 1,
                end,
                content_end
            )));
        }
        Ok(next as u32)
    }
}
