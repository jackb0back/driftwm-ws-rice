use serde::de::{IgnoredAny, MapAccess, SeqAccess, Visitor};
use serde::{Deserialize, Deserializer, Serialize};
use std::fmt;

use crate::geometry::Rect;

/// Canvas or size coordinates as `[x, y]` / `[w, h]`. driftwm's state reply
/// uses arrays; a custom deserializer keeps us tolerant if the shape ever
/// switches to `{"x": .., "y": ..}` like the bookmark reply.
#[derive(Clone, Copy, Debug, Default, PartialEq, Serialize)]
pub struct Pos(pub f64, pub f64);

impl<'de> Deserialize<'de> for Pos {
    fn deserialize<D: Deserializer<'de>>(d: D) -> Result<Self, D::Error> {
        struct PosVisitor;

        impl<'de> Visitor<'de> for PosVisitor {
            type Value = Pos;

            fn expecting(&self, f: &mut fmt::Formatter) -> fmt::Result {
                f.write_str("[x, y] or {x, y}")
            }

            fn visit_seq<S: SeqAccess<'de>>(self, mut seq: S) -> Result<Pos, S::Error> {
                let x = seq
                    .next_element::<f64>()?
                    .ok_or_else(|| serde::de::Error::invalid_length(0, &self))?;
                let y = seq
                    .next_element::<f64>()?
                    .ok_or_else(|| serde::de::Error::invalid_length(1, &self))?;
                Ok(Pos(x, y))
            }

            fn visit_map<M: MapAccess<'de>>(self, mut map: M) -> Result<Pos, M::Error> {
                let (mut x, mut y) = (0.0, 0.0);
                while let Some(key) = map.next_key::<String>()? {
                    match key.as_str() {
                        "x" => x = map.next_value()?,
                        "y" => y = map.next_value()?,
                        _ => {
                            let _: IgnoredAny = map.next_value()?;
                        }
                    }
                }
                Ok(Pos(x, y))
            }
        }

        d.deserialize_any(PosVisitor)
    }
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "snake_case")]
pub struct State {
    /// The focused output's viewport, per the wire format; we read the same
    /// values from `outputs`, so these stay parsed but unused.
    #[allow(dead_code)]
    pub camera: Pos,
    #[allow(dead_code)]
    pub zoom: f64,
    #[serde(default)]
    pub windows: Vec<Window>,
    #[serde(default)]
    pub outputs: Vec<Output>,
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "snake_case")]
pub struct Window {
    pub id: u64,
    pub position: Pos,
    pub size: Pos,
    #[serde(default)]
    pub app_id: String,
    /// Parsed for future debugging/selection use.
    #[allow(dead_code)]
    #[serde(default)]
    pub title: String,
    #[serde(default)]
    pub is_focused: bool,
    #[serde(default)]
    pub is_widget: bool,
    /// A driftwm `tiling_ignore` window rule matched: external tiling skips
    /// this window (it keeps its client-controlled geometry). Older
    /// compositors omit the field.
    #[serde(default)]
    pub tiling_ignore: bool,
    #[serde(default)]
    pub suspended: bool,
    /// "Normal", "Fit" or "Fill"; older compositors omit it.
    #[serde(default = "default_mode")]
    pub mode: String,
}

fn default_mode() -> String {
    "Normal".into()
}

#[derive(Clone, Debug, Deserialize)]
#[serde(rename_all = "snake_case")]
pub struct Output {
    #[allow(dead_code)]
    pub name: String,
    pub camera: Pos,
    pub zoom: f64,
    pub size: Pos,
    #[serde(default)]
    pub active: bool,
}

impl Window {
    pub fn rect(&self) -> Rect {
        Rect::new(self.position.0, self.position.1, self.size.0, self.size.1)
    }
}

impl State {
    pub fn active_output(&self) -> Option<&Output> {
        self.outputs
            .iter()
            .find(|o| o.active)
            .or(self.outputs.first())
    }

    pub fn focused(&self) -> Option<&Window> {
        self.windows.iter().find(|w| w.is_focused)
    }

    /// Windows a tiler may lay out: live, non-widget windows intersecting
    /// the given region — including Fit/Fill ones (a tiler's whole job is
    /// to reclaim windows placed by other actions). Windows a driftwm
    /// `tiling_ignore` rule matched are never laid out.
    pub fn tileable_in(&self, region: &Rect) -> Vec<&Window> {
        self.windows
            .iter()
            .filter(|w| !w.is_widget && !w.suspended && !w.tiling_ignore)
            .filter(|w| region.intersects(&w.rect()))
            .collect()
    }

    /// The dynamic tiler's membership universe: tileable windows CENTERED
    /// in the region. Rect intersection can't serve here — a window filled
    /// (`mod+m`) into an adjacent cell overlaps the watched cell's edge by
    /// a rounding pixel, and the watcher would adopt ("tile") a window
    /// that lives next door. Centers partition: a window belongs to exactly
    /// one watched region (ties on a shared edge go to the right/top one).
    pub fn members_in(&self, region: &Rect) -> Vec<&Window> {
        self.windows
            .iter()
            .filter(|w| !w.is_widget && !w.suspended && !w.tiling_ignore)
            .filter(|w| region.owns_point((w.position.0, w.position.1)))
            .collect()
    }

    /// The connected component containing `anchor` among tileable windows:
    /// rects expanded by `gap` must intersect. driftwm's snap clusters
    /// aren't queryable over IPC, so this is the geometric approximation.
    pub fn cluster_of(&self, anchor: u64, gap: f64) -> Vec<&Window> {
        let pool: Vec<&Window> = self
            .windows
            .iter()
            .filter(|w| !w.is_widget && !w.suspended && !w.tiling_ignore && w.mode == "Normal")
            .collect();
        let Some(start) = pool.iter().position(|w| w.id == anchor) else {
            return Vec::new();
        };

        let mut chosen = vec![false; pool.len()];
        chosen[start] = true;
        loop {
            let chosen_rects: Vec<Rect> = pool
                .iter()
                .enumerate()
                .filter(|(i, _)| chosen[*i])
                .map(|(_, w)| w.rect())
                .collect();
            let mut grew = false;
            for i in 0..pool.len() {
                if chosen[i] {
                    continue;
                }
                let expanded = pool[i].rect().expanded(gap);
                if chosen_rects.iter().any(|r| expanded.intersects(r)) {
                    chosen[i] = true;
                    grew = true;
                }
            }
            if !grew {
                break;
            }
        }
        pool.iter()
            .enumerate()
            .filter(|(i, _)| chosen[*i])
            .map(|(_, w)| *w)
            .collect()
    }
}

pub fn fetch(ipc: &mut crate::ipc::Ipc) -> Result<State, String> {
    let reply = ipc.request(&crate::ipc::state_req())?;
    let inner = reply.get("State").ok_or("unexpected state reply")?;
    serde_json::from_value(inner.clone()).map_err(|e| format!("parse state: {e}"))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn win(id: u64, cx: f64, cy: f64, w: f64, h: f64) -> Window {
        Window {
            id,
            position: Pos(cx, cy),
            size: Pos(w, h),
            app_id: String::new(),
            title: String::new(),
            is_focused: false,
            is_widget: false,
            tiling_ignore: false,
            suspended: false,
            mode: "Normal".into(),
        }
    }

    /// The fill-vs-neighbor-watcher regression: a window filled into its
    /// own cell overlaps the adjacent watched cell by a rounding pixel.
    /// Rect intersection claims it for BOTH regions; center membership
    /// gives it to exactly the one it lives in.
    #[test]
    fn members_partition_adjacent_cells_where_intersection_doubles() {
        // two adjacent 1000-wide cells sharing the x=0 edge
        let left_cell = Rect::new(-500.0, 0.0, 1000.0, 1200.0);
        let right_cell = Rect::new(500.0, 0.0, 1000.0, 1200.0);
        // filled into the left cell: centered at its center, frame ~cell
        // sized — its right edge lands a rounding pixel past the seam
        let filled = win(1, -500.0, 0.0, 1001.0, 1200.0);
        let frame = filled.rect();
        let state = State {
            camera: Pos(0.0, 0.0),
            zoom: 1.0,
            windows: vec![filled],
            outputs: Vec::new(),
        };
        // intersection: BOTH regions see it (the bug — the right cell's
        // watcher adopted it)
        assert!(left_cell.intersects(&frame));
        assert!(right_cell.intersects(&frame));
        // center membership: exactly one owner
        assert_eq!(
            state
                .members_in(&left_cell)
                .iter()
                .map(|w| w.id)
                .collect::<Vec<_>>(),
            vec![1]
        );
        assert!(state.members_in(&right_cell).is_empty());
    }
}
