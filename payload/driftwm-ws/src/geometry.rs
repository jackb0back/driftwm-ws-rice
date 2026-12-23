/// Center-based rectangle in canvas coordinates, Y pointing up — the same
/// convention as every driftwm IPC coordinate.
use serde::{Deserialize, Serialize};

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Rect {
    pub cx: f64,
    pub cy: f64,
    pub w: f64,
    pub h: f64,
}

impl Rect {
    pub fn new(cx: f64, cy: f64, w: f64, h: f64) -> Self {
        Self { cx, cy, w, h }
    }

    pub fn left(&self) -> f64 {
        self.cx - self.w / 2.0
    }

    pub fn right(&self) -> f64 {
        self.cx + self.w / 2.0
    }

    pub fn bottom(&self) -> f64 {
        self.cy - self.h / 2.0
    }

    pub fn top(&self) -> f64 {
        self.cy + self.h / 2.0
    }

    /// Workspace membership will key off center-in-box; tests exercise it for now.
    #[allow(dead_code)]
    pub fn contains_point(&self, p: (f64, f64)) -> bool {
        p.0 >= self.left() && p.0 <= self.right() && p.1 >= self.bottom() && p.1 <= self.top()
    }

    pub fn intersects(&self, other: &Rect) -> bool {
        self.left() < other.right()
            && other.left() < self.right()
            && self.bottom() < other.top()
            && other.bottom() < self.top()
    }

    /// Half-open containment: `x ∈ [left, right)`, `y ∈ [bottom, top)` —
    /// the membership test dynamic tiling uses. Adjacent regions share an
    /// edge, so inclusive bounds would hand a window centered exactly on
    /// the seam to BOTH watchers; this convention gives every point to
    /// exactly one region in a grid of cells (each axis is [min, max), so
    /// a seam point goes to the greater-coordinate region).
    pub fn owns_point(&self, p: (f64, f64)) -> bool {
        p.0 >= self.left() && p.0 < self.right() && p.1 >= self.bottom() && p.1 < self.top()
    }

    /// An output's viewport in canvas coordinates: centered on the camera,
    /// sized output_size / zoom.
    /// The zoom-dependent viewport — no longer used by tiling (regions are
    /// display-sized now), but it defined the coordinate convention the
    /// tests pin down.
    #[allow(dead_code)]
    pub fn viewport(camera: (f64, f64), zoom: f64, output: (f64, f64)) -> Rect {
        Rect::new(camera.0, camera.1, output.0 / zoom, output.1 / zoom)
    }

    pub fn shrunk(&self, gap: f64) -> Rect {
        // defensive: a non-finite or negative gap would expand panes into
        // overlaps instead of shrinking them
        let gap = if gap.is_finite() { gap.max(0.0) } else { 0.0 };
        Rect::new(
            self.cx,
            self.cy,
            (self.w - gap).max(1.0),
            (self.h - gap).max(1.0),
        )
    }

    pub fn expanded(&self, by: f64) -> Rect {
        Rect::new(self.cx, self.cy, self.w + 2.0 * by, self.h + 2.0 * by)
    }
}

/// Redistribute a stack of `n` panes along one axis inside `region_len`.
///
/// Windows whose clients clamped their size (the `Some` entries — the
/// committed size they can't be talked out of) keep it; the others share
/// what remains, equally. `gap` is consumed between every pane.
///
/// Returns `None` only when free windows can't get at least 1 px each —
/// redistribution is impossible and the caller keeps the ideal layout and
/// reports. An all-clamped stack always returns `Some` (placement follows
/// the committed sizes; any overlap with the region is reported).
///
/// Lengths are post-shrink (the pane's visible size), so `n` gaps are
/// reserved from the region: `sum(lengths) + n·gap = region_len`.
pub fn stack_redistribute(region_len: f64, gap: f64, clamped: &[Option<f64>]) -> Option<Vec<f64>> {
    if !region_len.is_finite() || !gap.is_finite() || gap < 0.0 {
        return None;
    }
    if clamped.iter().flatten().any(|l| !l.is_finite() || *l < 0.0) {
        return None;
    }
    let n = clamped.len().max(1);
    let clamped_sum: f64 = clamped.iter().flatten().sum();
    let free = clamped.iter().filter(|c| c.is_none()).count();
    let avail = region_len - n as f64 * gap - clamped_sum;
    if free == 0 {
        return Some(clamped.iter().map(|c| c.unwrap()).collect());
    }
    // every free pane needs at least 1 px, not 1 px across all of them
    if avail < free as f64 {
        return None;
    }
    let each = avail / free as f64;
    Some(clamped.iter().map(|c| c.unwrap_or(each)).collect())
}

/// The zoom at which `box` fills the output's viewport exactly (capped at
/// 1.0 — the canvas never magnifies beyond native resolution). Degenerate
/// boxes (zero, negative, non-finite — corrupt stores) frame at native zoom.
pub fn fit_zoom_for(box_: Rect, output: (f64, f64)) -> f64 {
    if !box_.w.is_finite() || !box_.h.is_finite() || box_.w <= 0.0 || box_.h <= 0.0 {
        return 1.0;
    }
    if !output.0.is_finite() || !output.1.is_finite() || output.0 <= 0.0 || output.1 <= 0.0 {
        return 1.0;
    }
    (output.0 / box_.w).min(output.1 / box_.h).clamp(0.05, 1.0)
}

/// Master layout's column split after width clamps: the clamped side keeps
/// its committed pane width (+ its gap), the other side takes the remainder.
/// Returns **column** widths (pre-shrink). `None` when the committed widths
/// can't share the region — master semantics can't express that, and the
/// caller reports it instead of silently overlapping.
pub fn master_width_reflow(
    region_w: f64,
    gap: f64,
    master_committed: Option<f64>,
    right_committed: Option<f64>,
) -> Option<(f64, f64)> {
    if !region_w.is_finite() || !gap.is_finite() || gap < 0.0 {
        return None;
    }
    let committed = |w: f64| w.is_finite() && w > 0.0;
    let (m_col, r_col) = match (master_committed, right_committed) {
        // both sides clamped: honor both only when they fit together —
        // each column gives up a full gap to the shrink, so the check
        // needs TWO gaps (one shorted and the right pane overflowed)
        (Some(mw), Some(rw)) if committed(mw) && committed(rw) => {
            if mw + rw + 2.0 * gap > region_w {
                return None;
            }
            (mw + gap, region_w - mw - gap)
        }
        (Some(mw), _) if committed(mw) => (mw + gap, region_w - mw - gap),
        (None, Some(rw)) if committed(rw) => (region_w - rw - gap, rw + gap),
        _ => return None,
    };
    (m_col > gap && r_col > gap && m_col.is_finite() && r_col.is_finite()).then_some((m_col, r_col))
}

/// The cell grid a workspace box is snapped to: whole multiples of the
/// output's logical size, per the plan's D2 — tiling regions are always
/// display-sized, so a workspace is a grid of display-sized cells. Cell 0
/// is the top-left cell (row-major, top-down), matching `layout_panes`
/// ordering.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct CellGrid {
    pub cols: u32,
    pub rows: u32,
    pub cell_w: f64,
    pub cell_h: f64,
    /// Box center in canvas coordinates.
    pub cx: f64,
    pub cy: f64,
}

impl CellGrid {
    /// Grid for the viewport under `center`/`zoom`: a cell is the output's
    /// logical size at zoom 1.0, and the viewport spans
    /// `round(1/zoom)` cells per axis (never fewer than one).
    pub fn from_viewport(center: (f64, f64), zoom: f64, output: (f64, f64)) -> Self {
        let cols = (output.0 / zoom / output.0).round().max(1.0) as u32;
        let rows = (output.1 / zoom / output.1).round().max(1.0) as u32;
        Self {
            cols,
            rows,
            cell_w: output.0,
            cell_h: output.1,
            cx: center.0,
            cy: center.1,
        }
    }

    pub fn box_rect(&self) -> Rect {
        Rect::new(
            self.cx,
            self.cy,
            self.cols as f64 * self.cell_w,
            self.rows as f64 * self.cell_h,
        )
    }

    /// The cell containing `p`; points outside the box clamp to the nearest
    /// cell (a save camera is inside the viewport by construction, so this
    /// only matters for degenerate sizes).
    pub fn cell_containing(&self, p: (f64, f64)) -> (u32, u32) {
        let b = self.box_rect();
        let cols = self.cols.max(1) as f64;
        let rows = self.rows.max(1) as f64;
        let col = ((p.0 - b.left()) / self.cell_w.max(1.0))
            .floor()
            .clamp(0.0, cols - 1.0) as u32;
        let row = ((b.top() - p.1) / self.cell_h.max(1.0))
            .floor()
            .clamp(0.0, rows - 1.0) as u32;
        (col, row)
    }

    pub fn cell_rect(&self, col: u32, row: u32) -> Rect {
        let b = self.box_rect();
        Rect::new(
            b.left() + self.cell_w * col as f64 + self.cell_w / 2.0,
            b.top() - self.cell_h * row as f64 - self.cell_h / 2.0,
            self.cell_w,
            self.cell_h,
        )
    }
}

/// The layouts the engine supports — validated before any math runs, since
/// an unknown name used to fall into infinite params recursion.
pub const LAYOUTS: [&str; 6] = ["master", "bsp", "spiral", "grid", "vstrip", "hstrip"];

pub fn is_layout(name: &str) -> bool {
    LAYOUTS.contains(&name)
}

fn unknown_layout(layout: &str) -> String {
    format!("unknown layout '{layout}' — layouts: {}", LAYOUTS.join(" "))
}

/// Split `region` into `n` panes for a layout with default parameters:
/// equal splits, `ratio` as master's column fraction. Pane 0 is the
/// topmost / leftmost — the slot the focused window takes, since driftwm's
/// state lists it first.
pub fn layout_panes(
    layout: &str,
    region: Rect,
    n: usize,
    gap: f64,
    ratio: f64,
) -> Result<Vec<Rect>, String> {
    if !is_layout(layout) {
        return Err(unknown_layout(layout));
    }
    layout_panes_p(layout, &default_params(layout, ratio, n), region, n, gap)
}

/// Panes for `layout` derived from persistent `params` — the numeric state
/// a resize edits and every pane re-derives from (i3's split ratios,
/// niri's per-column widths, bspwm's split_ratios). Weights are fractions
/// of the region's axis length; the gap comes from the pane shrink, as in
/// the default layouts.
pub fn layout_panes_p(
    layout: &str,
    params: &Params,
    region: Rect,
    n: usize,
    gap: f64,
) -> Result<Vec<Rect>, String> {
    if !is_layout(layout) {
        return Err(unknown_layout(layout));
    }
    if !region.w.is_finite() || !region.h.is_finite() || region.w <= 0.0 || region.h <= 0.0 {
        return Err("the tiling region has a degenerate size".into());
    }
    let n = n.max(1);
    let params = normalize(params, n);
    let panes = match (&params, layout) {
        (Params::Master { frac, rows }, "master") => master_panes(region, n, *frac, rows),
        (Params::Linear { lens }, "vstrip") => strip_panes(region, n, true, lens),
        (Params::Linear { lens }, "hstrip") => strip_panes(region, n, false, lens),
        (Params::Grid { cols, rows }, "grid") => {
            // legacy store: convert to the nested model (normalize usually
            // already did — this arm catches direct calls)
            let mut root = nest_from_legacy(cols, rows);
            nest_adapt(&mut root, n);
            let mut out = Vec::new();
            nest_panes(&root, region, &mut out);
            out
        }
        (Params::Nest { root }, "grid") => {
            let mut out = Vec::new();
            nest_panes(root, region, &mut out);
            out
        }
        (Params::Tree { splits }, "bsp") => bsp_panes(region, n, splits),
        (Params::Tree { splits }, "spiral") => spiral_panes(region, n, splits),
        // stale params from a different layout family — fall back to
        // defaults rather than refusing to tile. Safe from recursion:
        // `layout` is validated above and `default_params` always returns
        // the matching family for a known layout.
        _ => return layout_panes(layout, region, n, gap, 0.5),
    };
    Ok(panes.into_iter().map(|p| p.shrunk(gap)).collect())
}

/// Equal-split (or `ratio` master) parameters for a layout.
pub fn default_params(layout: &str, ratio: f64, n: usize) -> Params {
    let n = n.max(1);
    match layout {
        "master" => {
            let rows = n.saturating_sub(1);
            Params::Master {
                frac: clamp_ratio(ratio),
                rows: vec![1.0 / rows.max(1) as f64; rows],
            }
        }
        "vstrip" | "hstrip" => Params::Linear {
            lens: vec![1.0 / n as f64; n],
        },
        "grid" => Params::Nest {
            root: nest_uniform(n),
        },
        "bsp" | "spiral" => Params::Tree {
            splits: vec![0.5; n.saturating_sub(1)],
        },
        // unknown layouts error later; params don't care
        _ => Params::Linear {
            lens: vec![1.0 / n as f64; n],
        },
    }
}

/// Fit `params` to `n` members: surplus weights truncate from the end
/// (newest members are last in slot order), missing ones extend with the
/// average, and everything renormalizes to sum 1.
pub fn normalize(params: &Params, n: usize) -> Params {
    let n = n.max(1);
    match params {
        Params::Master { frac, rows } => Params::Master {
            frac: clamp_ratio(*frac),
            rows: renorm_to(rows, n.saturating_sub(1)),
        },
        Params::Linear { lens } => Params::Linear {
            lens: renorm_to(lens, n),
        },
        Params::Grid { cols, rows } => {
            // legacy shared-columns grid: convert to nested rows, then
            // adapt (the shared weights become each row's own)
            let mut root = nest_from_legacy(cols, rows);
            nest_adapt(&mut root, n);
            Params::Nest { root }
        }
        Params::Nest { root } => {
            let mut root = root.clone();
            nest_adapt(&mut root, n);
            Params::Nest { root }
        }
        Params::Tree { splits } => Params::Tree {
            splits: fit_to(splits, n.saturating_sub(1)),
        },
    }
}

/// Like `renorm_to` but for independent ratios: truncate/extend to `n`
/// with the neutral 0.5, never renormalize — split k's ratio is a
/// fraction of ITS subtree, not a share of one axis.
fn fit_to(ws: &[f64], n: usize) -> Vec<f64> {
    let mut out: Vec<f64> = ws.iter().copied().filter(|w| w.is_finite()).collect();
    out.truncate(n);
    while out.len() < n {
        out.push(0.5);
    }
    out
}

fn renorm_to(ws: &[f64], n: usize) -> Vec<f64> {
    if n == 0 {
        return Vec::new();
    }
    let mut out: Vec<f64> = ws
        .iter()
        .copied()
        .filter(|w| w.is_finite() && *w > 1e-6)
        .collect();
    if out.is_empty() {
        return vec![1.0 / n as f64; n];
    }
    out.truncate(n);
    while out.len() < n {
        out.push(out.iter().sum::<f64>() / out.len() as f64);
    }
    let sum: f64 = out.iter().sum();
    out.iter().map(|w| w / sum).collect()
}

/// Derive params from the panes members currently occupy — the user
/// resized manually and it settled, so the layout must remember it.
/// `panes` are the members' actual rects in slot order (post-shrink
/// reality); extents read back with the gap added.
pub fn params_from_panes(layout: &str, region: Rect, panes: &[Rect], gap: f64) -> Params {
    let n = panes.len().max(1);
    if panes.is_empty() {
        return default_params(layout, 0.5, n);
    }
    let share = |extents: &[f64]| -> Vec<f64> {
        let sum: f64 = extents.iter().sum();
        if sum > 0.0 {
            extents.iter().map(|e| e / sum).collect()
        } else {
            vec![1.0 / extents.len().max(1) as f64; extents.len()]
        }
    };
    match layout {
        "master" => {
            let rows: Vec<f64> = panes[1..].iter().map(|p| p.h + gap).collect();
            Params::Master {
                frac: clamp_ratio((panes[0].w + gap) / region.w),
                rows: share(&rows),
            }
        }
        "vstrip" | "hstrip" => {
            let vertical = layout == "vstrip";
            let lens: Vec<f64> = panes
                .iter()
                .map(|p| (if vertical { p.w } else { p.h }) + gap)
                .collect();
            Params::Linear { lens: share(&lens) }
        }
        "grid" => {
            // nested derive: contiguous slot-order bands sharing top/bottom
            // edges are rows; each row keeps its OWN column weights (the
            // old shared-average derive is what made one pane's width drag
            // its whole column along)
            let tol = 8.0;
            let mut bands: Vec<(f64, f64, Vec<usize>)> = Vec::new(); // (top, bottom, pane idxs)
            for (i, p) in panes.iter().enumerate() {
                match bands.last_mut() {
                    Some((top, bottom, idxs))
                        if (p.top() - *top).abs() <= tol && (p.bottom() - *bottom).abs() <= tol =>
                    {
                        idxs.push(i);
                    }
                    _ => bands.push((p.top(), p.bottom(), vec![i])),
                }
            }
            let row_h: Vec<f64> = bands.iter().map(|(t, b, _)| (b - t) + gap).collect();
            Params::Nest {
                root: Nest {
                    vertical: false,
                    weights: share(&row_h),
                    children: bands
                        .iter()
                        .map(|(_, _, idxs)| {
                            let widths: Vec<f64> = idxs.iter().map(|&i| panes[i].w + gap).collect();
                            NestChild::Sub(Box::new(Nest {
                                vertical: true,
                                weights: share(&widths),
                                children: vec![NestChild::Pane; idxs.len()],
                            }))
                        })
                        .collect(),
                },
            }
        }
        "bsp" | "spiral" => Params::Tree {
            splits: (0..n.saturating_sub(1))
                .map(|k| {
                    let (vertical, l) = tree_axis(layout, panes, k, gap);
                    clamp_ratio((extent(panes[k], vertical) + gap) / l)
                })
                .collect(),
        },
        _ => Params::Linear {
            lens: vec![1.0 / n as f64; n],
        },
    }
}

fn extent(r: Rect, vertical: bool) -> f64 {
    if vertical { r.w } else { r.h }
}

/// Split k's axis and the pre-shrink length it divides: the subtree B_k
/// (final leaves k..) is what split k created and kept splitting. Its
/// final panes sit inset by gap/2 per side, so the subtree's pre-split
/// extent is the bounding box plus one gap.
fn tree_axis(layout: &str, panes: &[Rect], k: usize, gap: f64) -> (bool, f64) {
    let bbox = panes[k..].iter().copied().reduce(union).unwrap_or(panes[k]);
    let vertical = match layout {
        "spiral" => k.is_multiple_of(2),
        _ => bbox.w >= bbox.h,
    };
    (vertical, extent(bbox, vertical) + gap)
}

/// Which side of split k's boundary leaf k (its first child) occupies —
/// the direction a resize toward leaf k+1 pushes against.
fn tree_side(layout: &str, panes: &[Rect], k: usize, gap: f64) -> Dir {
    match layout {
        "spiral" => match (k.is_multiple_of(2), (k / 2) % 2 == 1) {
            (true, false) => Dir::Left,
            (true, true) => Dir::Right,
            (false, false) => Dir::Up,
            (false, true) => Dir::Down,
        },
        _ => {
            let (vertical, _) = tree_axis(layout, panes, k, gap);
            if vertical { Dir::Left } else { Dir::Up }
        }
    }
}

fn union(a: Rect, b: Rect) -> Rect {
    let left = a.left().min(b.left());
    let right = a.right().max(b.right());
    let bottom = a.bottom().min(b.bottom());
    let top = a.top().max(b.top());
    Rect::new(
        (left + right) / 2.0,
        (bottom + top) / 2.0,
        right - left,
        top - bottom,
    )
}

/// The bounding box of `rects` — used by the overview's own fit-all math.
pub(crate) fn union_all(rects: &[Rect]) -> Option<Rect> {
    rects
        .iter()
        .copied()
        .reduce(union)
        .filter(|r| r.w.is_finite() && r.h.is_finite())
}

/// The smallest pane a resize may produce (canvas px). Deliberately tiny —
/// the REAL floor is each client's own minimum size, which the resize
/// read-back and reflow machinery already honor (a clamped client keeps
/// its committed size and the layout reflows around it). This gate only
/// keeps the geometry math sane; panes may be squeezed far past what any
/// client will accept.
pub const MIN_PANE: f64 = 20.0;

/// The freeform split-ratio bounds — a pane may shrink to ~2% of its span
/// (the old 10–90% cap is what made resizing feel constrictive). Weights
/// must still stay positive: renorm drops non-positive shares, which
/// would make a step silently do nothing.
pub const MIN_RATIO: f64 = 0.02;
pub const MAX_RATIO: f64 = 0.98;

pub fn clamp_ratio(r: f64) -> f64 {
    r.clamp(MIN_RATIO, MAX_RATIO)
}

/// Resize the focused pane along an axis: `right`/`down` grow it,
/// `left`/`up` shrink it (i3's default keybind model). The boundary that
/// moves is the pane's companion on the axis's positive side — right/below
/// — or, at the region edge, the one on the negative side. The same
/// boundary serves both arrows of its axis, so the opposite arrow undoes
/// the previous step: grow with `right`, take it back with `left`, even
/// when the pane sits against the region's left edge.
///
/// Tree layouts adjust the split owning the chosen boundary — an ancestor
/// split cascades through its subtree, bspwm-style. Returns the adjusted
/// params; the caller re-derives panes and enforces MIN_PANE.
#[allow(clippy::too_many_arguments)] // the boundary edit genuinely needs all of these
pub fn adjust_boundary(
    layout: &str,
    params: &Params,
    panes: &[Rect],
    fi: usize,
    dir: Dir,
    delta: f64,
    region: Rect,
    gap: f64,
) -> Result<Params, String> {
    if !(delta.is_finite() && delta > 0.0) {
        return Err("resize amount must be a positive number of px".into());
    }
    let params = normalize(params, panes.len());
    let capped = || {
        format!(
            "that boundary is capped at {:.0}–{:.0}% of its span — a smaller step fits",
            MIN_RATIO * 100.0,
            MAX_RATIO * 100.0
        )
    };
    let negative =
        || "that step would make a pane's share negative — use a smaller step".to_string();
    let grow = matches!(dir, Dir::Right | Dir::Down);
    let horizontal = matches!(dir, Dir::Left | Dir::Right);
    let pos_dir = if horizontal { Dir::Right } else { Dir::Down };
    let neg_dir = pos_dir.opposite();
    let spans = || {
        format!(
            "nothing to resize against {} — the focused pane spans the region on that axis",
            dir.name()
        )
    };
    match (&params, layout) {
        (Params::Master { frac, rows }, "master") => {
            let mut frac = *frac;
            let mut rows = rows.clone();
            if horizontal {
                // the width axis has one boundary: master ↔ stack column.
                // The master grows/shrinks rightward against it; a stack
                // pane has only the master on its left, so its arrows move
                // that same boundary.
                match fi {
                    0 => frac += if grow { delta } else { -delta } / region.w,
                    _ => frac -= if grow { delta } else { -delta } / region.w,
                }
                if !(MIN_RATIO..=MAX_RATIO).contains(&frac) {
                    return Err(capped());
                }
            } else {
                if fi == 0 {
                    return Err(
                        "the master spans the full height — resize left/right instead".into(),
                    );
                }
                let Some(pi) =
                    pane_neighbor(panes, fi, pos_dir).or_else(|| pane_neighbor(panes, fi, neg_dir))
                else {
                    return Err(spans());
                };
                let dh = delta / region.h;
                let (focused, other) = if grow {
                    (rows[fi - 1] + dh, rows[pi - 1] - dh)
                } else {
                    (rows[fi - 1] - dh, rows[pi - 1] + dh)
                };
                // an oversized step must not silently invert a weight —
                // renorm would drop the non-positive share and the layout
                // wouldn't move at all while reporting success
                if focused <= 0.0 || other <= 0.0 || !focused.is_finite() || !other.is_finite() {
                    return Err(negative());
                }
                // freeform still has a floor: shares below MIN_RATIO would
                // become sub-MIN_PANE panes on any sane display
                if focused < MIN_RATIO || other < MIN_RATIO {
                    return Err(capped());
                }
                rows[fi - 1] = focused;
                rows[pi - 1] = other;
            }
            Ok(Params::Master { frac, rows })
        }
        (Params::Linear { lens }, "vstrip" | "hstrip") => {
            let vertical = layout == "vstrip";
            let axis = if vertical { region.w } else { region.h };
            let Some(pi) =
                pane_neighbor(panes, fi, pos_dir).or_else(|| pane_neighbor(panes, fi, neg_dir))
            else {
                return Err(spans());
            };
            let mut lens = lens.clone();
            let dl = delta / axis;
            if grow {
                lens[fi] += dl;
                lens[pi] -= dl;
            } else {
                lens[fi] -= dl;
                lens[pi] += dl;
            }
            if lens[fi] <= 0.0 || lens[pi] <= 0.0 || !lens[fi].is_finite() || !lens[pi].is_finite()
            {
                return Err(negative());
            }
            if lens[fi] < MIN_RATIO || lens[pi] < MIN_RATIO {
                return Err(capped());
            }
            Ok(Params::Linear { lens })
        }
        (Params::Tree { splits }, "bsp" | "spiral") => {
            let mut splits = splits.clone();
            let n = panes.len();
            // leaf fi's two candidate boundaries, each with the direction
            // from leaf fi to the other side: split fi (toward the subtree
            // leaves fi+1..) and split fi-1 (toward leaf fi-1)
            let mut cands: Vec<(usize, Dir)> = Vec::with_capacity(2);
            if fi < n - 1 {
                cands.push((fi, tree_side(layout, panes, fi, gap).opposite()));
            }
            if fi > 0 {
                cands.push((fi - 1, tree_side(layout, panes, fi - 1, gap)));
            }
            let working = cands
                .iter()
                .copied()
                .find(|(_, d)| *d == pos_dir)
                .or_else(|| cands.iter().copied().find(|(_, d)| *d == neg_dir));
            let Some((k, _)) = working else {
                return Err(spans());
            };
            let (_, l) = tree_axis(layout, panes, k, gap);
            let sign = match (k == fi, grow) {
                (true, true) | (false, false) => 1.0, // leaf fi takes / gives back via its own outward split
                (true, false) | (false, true) => -1.0, // the boundary with the previous leaf: taking shrinks it
            };
            let r = splits[k] + sign * delta / l;
            if !(MIN_RATIO..=MAX_RATIO).contains(&r) {
                return Err(capped());
            }
            splits[k] = r;
            Ok(Params::Tree { splits })
        }
        (Params::Nest { root }, "grid") => {
            // the pane's boundary lives in the DEEPEST container holding
            // it along the resize axis — widening a pane takes space from
            // its direct neighbor only; panes in other rows/columns never
            // move with it (the old shared column/row weights did)
            let mut root = root.clone();
            let want_vertical = horizontal; // side-by-side container = X axis
            let path = nest_path(&root, fi).ok_or_else(spans)?;
            // descend, tracking rects, to the deepest matching container
            let mut node = &root;
            let mut rect = region;
            let mut owner: Option<(usize, usize, f64, usize)> = None; // (level, child idx, axis span, child count)
            for (level, &ci) in path.iter().enumerate() {
                if node.vertical == want_vertical {
                    let span = if node.vertical { rect.w } else { rect.h };
                    owner = Some((level, ci, span, node.children.len()));
                }
                let share = *renorm_to(&node.weights, node.children.len())
                    .get(ci)
                    .unwrap_or(&0.0);
                let child_span = if node.vertical {
                    rect.w * share
                } else {
                    rect.h * share
                };
                rect = if node.vertical {
                    Rect::new(rect.left() + child_span / 2.0, rect.cy, child_span, rect.h)
                } else {
                    Rect::new(rect.cx, rect.top() - child_span / 2.0, rect.w, child_span)
                };
                match &node.children[ci] {
                    NestChild::Pane => break,
                    NestChild::Sub(c) => node = c,
                }
            }
            let Some((level, ci, span, child_count)) = owner else {
                return Err(spans());
            };
            // the boundary is between ci and its companion — the +1 side
            // first, the -1 side when ci ends the container
            let companion = if ci + 1 < child_count {
                ci + 1
            } else if ci > 0 {
                ci - 1
            } else {
                return Err(spans());
            };
            let dl = delta / span;
            // mutate: walk to the owner level
            let mut node = &mut root;
            for &step in &path[..level] {
                node = match &mut node.children[step] {
                    NestChild::Pane => return Err(spans()),
                    NestChild::Sub(c) => c,
                };
            }
            let weights = &mut node.weights;
            if weights.len() != node.children.len() {
                return Err(spans());
            }
            if grow {
                weights[ci] += dl;
                weights[companion] -= dl;
            } else {
                weights[ci] -= dl;
                weights[companion] += dl;
            }
            if weights[ci] <= 0.0 || weights[companion] <= 0.0 {
                return Err(negative());
            }
            if weights[ci] < MIN_RATIO || weights[companion] < MIN_RATIO {
                return Err(capped());
            }
            Ok(Params::Nest { root })
        }
        _ => Err(format!("resize isn't supported for layout '{layout}'")),
    }
}
/// Do derived panes reproduce the committed rects (within `tol` per
/// pane)? Gates whether a committed arrangement is representable as
/// params — clamped clients and fallback stacks usually aren't.
pub fn panes_match(derived: &[Rect], actual: &[Rect], tol: f64) -> bool {
    derived.len() == actual.len()
        && derived.iter().zip(actual).all(|(d, a)| {
            (d.cx - a.cx).abs() <= tol
                && (d.cy - a.cy).abs() <= tol
                && (d.w - a.w).abs() <= tol
                && (d.h - a.h).abs() <= tol
        })
}

/// A resize direction, Y-up: `up` points toward larger y.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Dir {
    Left,
    Right,
    Up,
    Down,
}

impl Dir {
    pub fn parse(s: &str) -> Option<Dir> {
        match s {
            "left" => Some(Dir::Left),
            "right" => Some(Dir::Right),
            "up" => Some(Dir::Up),
            "down" => Some(Dir::Down),
            _ => None,
        }
    }

    pub fn name(self) -> &'static str {
        match self {
            Dir::Left => "left",
            Dir::Right => "right",
            Dir::Up => "up",
            Dir::Down => "down",
        }
    }

    pub fn opposite(self) -> Dir {
        match self {
            Dir::Left => Dir::Right,
            Dir::Right => Dir::Left,
            Dir::Up => Dir::Down,
            Dir::Down => Dir::Up,
        }
    }
}

/// The member whose pane lies in `dir` of pane `from` — nearest first by/// perpendicular offset (staying in the same row/column wins), then by
/// distance along the direction. Row-major layouts make the row-first
/// rule the intuitive one: from a master pane, "right" is the stack row
/// closest to the master's center.
pub fn pane_neighbor(panes: &[Rect], from: usize, dir: Dir) -> Option<usize> {
    let f = *panes.get(from)?;
    let mut best: Option<(usize, f64, f64)> = None;
    for (i, p) in panes.iter().enumerate() {
        if i == from {
            continue;
        }
        let (axis, perp) = match dir {
            Dir::Left => (f.cx - p.cx, (p.cy - f.cy).abs()),
            Dir::Right => (p.cx - f.cx, (p.cy - f.cy).abs()),
            Dir::Up => (p.cy - f.cy, (p.cx - f.cx).abs()),
            Dir::Down => (f.cy - p.cy, (p.cx - f.cx).abs()),
        };
        if axis <= 1.0 {
            continue;
        }
        if best.is_none_or(|b| (perp, axis) < (b.1, b.2)) {
            best = Some((i, perp, axis));
        }
    }
    best.map(|b| b.0)
}

/// Halve `pane` for a split in direction `dir`: the first half is the
/// left/top one, the second the right/bottom one (whichever side `dir`
/// names is where the SECOND half goes). Post-shrink rects with the gap
/// taken out between them.
pub fn split_pane(pane: Rect, dir: Dir, gap: f64) -> (Rect, Rect) {
    let gap = if gap.is_finite() { gap.max(0.0) } else { 0.0 };
    match dir {
        Dir::Left | Dir::Right => {
            let w = ((pane.w - gap) / 2.0).max(1.0);
            let w2 = (pane.w - w - gap).max(1.0);
            (
                Rect::new(pane.left() + w / 2.0, pane.cy, w, pane.h),
                Rect::new(pane.right() - w2 / 2.0, pane.cy, w2, pane.h),
            )
        }
        _ => {
            let h = ((pane.h - gap) / 2.0).max(1.0);
            let h2 = (pane.h - h - gap).max(1.0);
            (
                Rect::new(pane.cx, pane.top() - h / 2.0, pane.w, h),
                Rect::new(pane.cx, pane.bottom() + h2 / 2.0, pane.w, h2),
            )
        }
    }
}

/// The params after splitting pane `fi` in direction `dir`: the family's
/// native cases patch in place (master rows, strips along their axis, the
/// nested chain's last leaf along its rule axis, and the master column's
/// left/right split via a bsp conversion); everything else refuses with
/// the direction that would work. Returns the (possibly new) layout, the
/// patched params, and whether the FIRST child of the new split sits on the
/// right/bottom side (spiral alternates sides) — callers slot the reserved
/// pane accordingly. The pane sequence gains one slot; the left/top half is
/// at `fi` and the right/bottom one at `fi+1` when the flag is false.
pub fn params_with_split(
    params: &Params,
    layout: &str,
    panes: &[Rect],
    fi: usize,
    dir: Dir,
    region: Rect,
    gap: f64,
) -> Result<(String, Params, bool), String> {
    let hint = |try_dir: &str| {
        format!(
            "a {} split doesn't fit a {layout} here — try {try_dir}",
            dir.name()
        )
    };
    let params = normalize(params, panes.len());
    match (&params, layout) {
        (Params::Master { frac, rows }, "master") => match (fi, dir) {
            (0, Dir::Left | Dir::Right) => {
                // two master columns + the stack: not master-shaped, but a
                // chain expresses it — convert
                let (first, second) = split_pane(panes[0], dir, gap);
                let mut target: Vec<Rect> = vec![first, second];
                target.extend_from_slice(&panes[1..]);
                let converted = params_from_panes("bsp", region, &target, gap);
                let derived = layout_panes_p("bsp", &converted, region, target.len(), gap)?;
                if !panes_match(&derived, &target, 2.0) {
                    return Err("that split doesn't map onto a nested layout".into());
                }
                Ok(("bsp".to_string(), converted, false))
            }
            (0, _) => Err(hint("left/right")),
            (_, Dir::Up | Dir::Down) => {
                let mut rows = rows.clone();
                let half = rows[fi - 1] / 2.0;
                rows[fi - 1] = half;
                rows.insert(fi - 1, half);
                Ok((
                    layout.to_string(),
                    Params::Master { frac: *frac, rows },
                    false,
                ))
            }
            (_, _) => Err(hint("up/down")),
        },
        (Params::Linear { lens }, "vstrip" | "hstrip") => {
            let along = (layout == "vstrip" && matches!(dir, Dir::Left | Dir::Right))
                || (layout == "hstrip" && matches!(dir, Dir::Up | Dir::Down));
            if !along {
                let try_dir = if layout == "vstrip" {
                    "left/right"
                } else {
                    "up/down"
                };
                return Err(hint(try_dir));
            }
            let mut lens = lens.clone();
            let half = lens[fi] / 2.0;
            lens[fi] = half;
            lens.insert(fi, half);
            Ok((layout.to_string(), Params::Linear { lens }, false))
        }
        (Params::Nest { root }, "grid") => {
            // split pane fi along dir: the pane's own container handles the
            // split when it runs along dir's axis, otherwise the pane is
            // wrapped in a fresh sub-container of that axis — any pane can
            // split in any direction (the old shared-weights grid couldn't)
            let horizontal = matches!(dir, Dir::Left | Dir::Right);
            let mut root = root.clone();
            let Some(path) = nest_path(&root, fi) else {
                return Err("that pane isn't in the grid anymore".into());
            };
            let wi = *path.last().unwrap();
            // walk to the pane's parent container
            let mut node = &mut root;
            for &step in &path[..path.len() - 1] {
                node = match &mut node.children[step] {
                    NestChild::Pane => return Err("that pane isn't in the grid anymore".into()),
                    NestChild::Sub(c) => c,
                };
            }
            if node.vertical == horizontal {
                // the parent splits along dir's axis: halve the pane's slot
                let half = node.weights[wi] / 2.0;
                node.weights[wi] = half;
                node.weights.insert(wi + 1, half);
                node.children.insert(wi + 1, NestChild::Pane);
            } else {
                // wrap the pane in a fresh container of dir's axis
                node.children[wi] = NestChild::Sub(Box::new(Nest {
                    vertical: horizontal,
                    weights: vec![0.5, 0.5],
                    children: vec![NestChild::Pane, NestChild::Pane],
                }));
            }
            Ok(("grid".to_string(), Params::Nest { root }, false))
        }
        (Params::Grid { .. }, "grid") => {
            // legacy params: normalize() converts before the split — this
            // arm only catches direct callers; tell them the same thing
            Err("grid cells can't split individually — re-tile as master or bsp first".into())
        }
        (Params::Tree { splits }, "bsp" | "spiral") => {
            let n = panes.len();
            if fi + 1 != n {
                return Err(
                    "only the last leaf of a nested layout can split — general tree splits aren't supported yet"
                        .into(),
                );
            }
            // the appended split's index is n-1: bsp takes the leaf's
            // longer axis, spiral alternates vertical/horizontal by index
            // and flips sides every second pair — the old `n % 2` test had
            // the parity backwards
            let (rule_vertical, flipped) = match layout {
                "spiral" => ((n - 1).is_multiple_of(2), !((n - 1) / 2).is_multiple_of(2)),
                _ => (panes[fi].w >= panes[fi].h, false),
            };
            let want_vertical = matches!(dir, Dir::Left | Dir::Right);
            if rule_vertical != want_vertical {
                let try_dir = if rule_vertical {
                    "left/right"
                } else {
                    "up/down"
                };
                return Err(hint(try_dir));
            }
            let mut splits = splits.clone();
            splits.push(0.5);
            Ok((layout.to_string(), Params::Tree { splits }, flipped))
        }
        _ => Err(format!("split isn't supported for layout '{layout}'")),
    }
}

/// Persistent per-region layout parameters — the numeric state panes
/// derive from. Resizing edits these; every pane re-derives on the next
/// placement, and the params survive retiles so a resize is never
/// silently reverted.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "snake_case")]
pub enum Params {
    /// master: the master column's width fraction, then per-row weights
    /// of the stack column (dwm's mfact × i3's splitv).
    Master { frac: f64, rows: Vec<f64> },
    /// vstrip/hstrip: per-pane length weights along the strip axis
    /// (niri's per-column widths, generalized to both axes).
    Linear { lens: Vec<f64> },
    /// LEGACY grid: shared per-column and per-row weights. Superseded by
    /// [`Params::Nest`] — every use converts it, and new writes are Nest.
    Grid { cols: Vec<f64>, rows: Vec<f64> },
    /// grid (current): nested containers — rows of columns, arbitrary
    /// depth. Each container splits along one axis with per-child
    /// weights, so resizing a pane moves ONLY the boundary to its direct
    /// neighbor: widening the top-left window no longer widens the whole
    /// column beneath it (i3's nested-container model).
    Nest { root: Nest },
    /// bsp/spiral: per-split ratios in construction order — split k
    /// divides the current last leaf, its first child takes `splits[k]`
    /// (bspwm's split_ratio).
    Tree { splits: Vec<f64> },
}

/// One nesting container: children along one axis with per-child weights.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Nest {
    /// true = children side by side along X; false = stacked along Y.
    pub vertical: bool,
    #[serde(default)]
    pub weights: Vec<f64>,
    #[serde(default)]
    pub children: Vec<NestChild>,
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(tag = "kind", rename_all = "snake_case")]
pub enum NestChild {
    Pane,
    Sub(Box<Nest>),
}

impl Nest {
    pub fn pane_count(&self) -> usize {
        self.children
            .iter()
            .map(|c| match c {
                NestChild::Pane => 1,
                NestChild::Sub(s) => s.pane_count(),
            })
            .sum()
    }
}

/// The default grid shape: `ceil(sqrt(n))` columns, rows stacked, every
/// child equal. The LAST row's panes span the full width (a lone window
/// takes its row) — one level of fluidity the old shared-columns grid
/// couldn't express.
fn nest_uniform(n: usize) -> Nest {
    let n = n.max(1);
    let cols = (n as f64).sqrt().ceil() as usize;
    let rows = n.div_ceil(cols);
    Nest {
        vertical: false,
        weights: vec![1.0 / rows as f64; rows],
        children: (0..rows)
            .map(|r| {
                let count = cols.min(n - r * cols);
                NestChild::Sub(Box::new(Nest {
                    vertical: true,
                    weights: vec![1.0 / count as f64; count],
                    children: vec![NestChild::Pane; count],
                }))
            })
            .collect(),
    }
}

/// Legacy shared-columns/rows grid → nested rows (each row inherits the
/// shared column weights).
fn nest_from_legacy(cols: &[f64], rows: &[f64]) -> Nest {
    let row_weights = if rows.is_empty() {
        vec![1.0]
    } else {
        rows.to_vec()
    };
    let col_weights = if cols.is_empty() {
        vec![1.0]
    } else {
        cols.to_vec()
    };
    let row_count = row_weights.len();
    Nest {
        vertical: false,
        weights: row_weights,
        children: (0..row_count)
            .map(|_| {
                NestChild::Sub(Box::new(Nest {
                    vertical: true,
                    weights: col_weights.clone(),
                    children: vec![NestChild::Pane; col_weights.len()],
                }))
            })
            .collect(),
    }
}

/// Grow/shrink a nest to exactly `n` panes: new panes append after the
/// current last pane (halving into whatever container holds it — rows
/// fill their ragged last row first), removals take the last pane.
/// User-set weights elsewhere are untouched, so a resize survives
/// windows opening and closing.
fn nest_adapt(root: &mut Nest, n: usize) {
    let target = n.max(1);
    let mut guard = 0;
    while root.pane_count() < target && guard < 10000 {
        nest_add(root);
        guard += 1;
    }
    while root.pane_count() > target && guard < 20000 {
        if !nest_remove_last(root) {
            break;
        }
        guard += 1;
    }
    if root.children.is_empty() {
        root.weights = vec![1.0];
        root.children = vec![NestChild::Pane];
    }
}

fn nest_add(node: &mut Nest) {
    // descend into the last child while it's a container — new panes
    // land inside the deepest last container, keeping the arrangement
    if let Some(NestChild::Sub(c)) = node.children.last_mut() {
        nest_add(c);
        return;
    }
    // last child is a pane (or none): halve its weight for the sibling
    let half = node
        .weights
        .last_mut()
        .map(|w| {
            *w /= 2.0;
            *w
        })
        .unwrap_or(1.0);
    node.weights.push(half.max(1e-6));
    node.children.push(NestChild::Pane);
}

/// Remove the last pane; false when the container itself is empty.
fn nest_remove_last(node: &mut Nest) -> bool {
    match node.children.last_mut() {
        Some(NestChild::Sub(c)) => {
            if !nest_remove_last(c) {
                node.children.pop();
                node.weights.pop();
            }
        }
        _ => {
            node.children.pop();
            node.weights.pop();
        }
    }
    !node.children.is_empty()
}

/// Depth-first, left-to-right pane rects of a nest within `rect`.
fn nest_panes(node: &Nest, rect: Rect, out: &mut Vec<Rect>) {
    let weights = renorm_to(&node.weights, node.children.len());
    let total = if node.vertical { rect.w } else { rect.h };
    let mut cursor = if node.vertical {
        rect.left()
    } else {
        rect.top()
    };
    for (w, child) in weights.iter().zip(&node.children) {
        let span = total * w;
        let child_rect = if node.vertical {
            Rect::new(cursor + span / 2.0, rect.cy, span, rect.h)
        } else {
            Rect::new(rect.cx, cursor - span / 2.0, rect.w, span)
        };
        match child {
            NestChild::Pane => out.push(child_rect),
            NestChild::Sub(c) => nest_panes(c, child_rect, out),
        }
        cursor += if node.vertical { span } else { -span };
    }
}

/// The child-index path from `node` to pane `fi` (row-major traversal).
fn nest_path(node: &Nest, fi: usize) -> Option<Vec<usize>> {
    let mut remaining = fi;
    for (i, child) in node.children.iter().enumerate() {
        let count = match child {
            NestChild::Pane => 1,
            NestChild::Sub(c) => c.pane_count(),
        };
        if remaining < count {
            let mut path = vec![i];
            if let NestChild::Sub(c) = child {
                path.extend(nest_path(c, remaining)?);
            }
            return Some(path);
        }
        remaining -= count;
    }
    None
}

fn master_panes(region: Rect, n: usize, frac: f64, rows: &[f64]) -> Vec<Rect> {
    if n == 1 {
        return vec![region];
    }
    let master_w = region.w * clamp_ratio(frac);
    let master = Rect::new(
        region.left() + master_w / 2.0,
        region.cy,
        master_w,
        region.h,
    );
    let rest_w = region.w - master_w;
    let rest_cx = region.right() - rest_w / 2.0;
    let weights = renorm_to(rows, n - 1);
    let mut panes = vec![master];
    let mut top = region.top();
    for w in &weights {
        let h = region.h * w;
        panes.push(Rect::new(rest_cx, top - h / 2.0, rest_w, h));
        top -= h;
    }
    panes
}

/// BSP: repeatedly split the newest leaf along its longer axis, first
/// child taking `splits[k]` of the leaf. Leaf 0 stays the top-left master
/// slot — the focused window's pane.
fn bsp_panes(region: Rect, n: usize, splits: &[f64]) -> Vec<Rect> {
    let mut leaves = vec![region];
    for k in 0..n - 1 {
        let r = leaves.pop().unwrap();
        let frac = split_frac(splits, k);
        let (a, b) = if r.w >= r.h {
            let w = r.w * frac;
            (
                Rect::new(r.left() + w / 2.0, r.cy, w, r.h),
                Rect::new(r.right() - (r.w - w) / 2.0, r.cy, r.w - w, r.h),
            )
        } else {
            let h = r.h * frac;
            (
                Rect::new(r.cx, r.top() - h / 2.0, r.w, h),
                Rect::new(r.cx, r.bottom() + (r.h - h) / 2.0, r.w, r.h - h),
            )
        };
        leaves.push(a);
        leaves.push(b);
    }
    leaves
}

/// Spiral: alternating vertical/horizontal splits with alternating sides —
/// panes wind around the first (focused) slot.
fn spiral_panes(region: Rect, n: usize, splits: &[f64]) -> Vec<Rect> {
    let mut leaves = vec![region];
    for k in 0..n - 1 {
        let r = leaves.pop().unwrap();
        let vertical = k % 2 == 0;
        let flip = (k / 2) % 2 == 1;
        let (a, b) = split_side(r, vertical, flip, split_frac(splits, k));
        leaves.push(a);
        leaves.push(b);
    }
    leaves
}

fn split_frac(splits: &[f64], k: usize) -> f64 {
    splits
        .get(k)
        .copied()
        .unwrap_or(0.5)
        .clamp(MIN_RATIO, MAX_RATIO)
}

fn split_side(r: Rect, vertical: bool, flip: bool, frac: f64) -> (Rect, Rect) {
    if vertical {
        let w1 = r.w * frac;
        let left = Rect::new(r.left() + w1 / 2.0, r.cy, w1, r.h);
        let right = Rect::new(r.right() - (r.w - w1) / 2.0, r.cy, r.w - w1, r.h);
        if flip { (right, left) } else { (left, right) }
    } else {
        let h1 = r.h * frac;
        let top = Rect::new(r.cx, r.top() - h1 / 2.0, r.w, h1);
        let bottom = Rect::new(r.cx, r.bottom() + (r.h - h1) / 2.0, r.w, r.h - h1);
        if flip { (bottom, top) } else { (top, bottom) }
    }
}

fn strip_panes(region: Rect, n: usize, vertical: bool, lens: &[f64]) -> Vec<Rect> {
    let axis_len = if vertical { region.w } else { region.h };
    let mut lo = if vertical {
        region.left()
    } else {
        region.top()
    };
    renorm_to(lens, n)
        .into_iter()
        .map(|w| {
            let len = axis_len * w;
            let pane = if vertical {
                Rect::new(lo + len / 2.0, region.cy, len, region.h)
            } else {
                Rect::new(region.cx, lo - len / 2.0, region.w, len)
            };
            lo = if vertical { lo + len } else { lo - len };
            pane
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    const EPS: f64 = 1e-9;

    fn assert_close(a: f64, b: f64) {
        assert!((a - b).abs() < EPS, "{a} != {b}");
    }

    #[test]
    fn viewport_scales_output_size_by_zoom() {
        let vp = Rect::viewport((500.0, 300.0), 0.5, (1920.0, 1080.0));
        assert_close(vp.cx, 500.0);
        assert_close(vp.cy, 300.0);
        assert_close(vp.w, 3840.0);
        assert_close(vp.h, 2160.0);
        assert!(vp.contains_point((500.0, 300.0)));
        assert!(!vp.contains_point((2500.0, 300.0)));
    }

    #[test]
    fn owns_point_partitions_adjacent_regions() {
        // two side-by-side cells sharing the x=0 edge (Y-up)
        let left = Rect::new(-50.0, 0.0, 100.0, 100.0);
        let right = Rect::new(50.0, 0.0, 100.0, 100.0);
        // a center on the seam belongs to exactly ONE region — the right
        // one (left edges are inclusive, right edges exclusive)
        assert!(right.owns_point((0.0, 0.0)));
        assert!(!left.owns_point((0.0, 0.0)));
        // vertical seams: each axis is [min, max) — a seam point belongs
        // to the cell ABOVE (the greater-coordinate one)
        let below = Rect::new(0.0, -50.0, 100.0, 100.0);
        let above = Rect::new(0.0, 50.0, 100.0, 100.0);
        assert!(above.owns_point((0.0, 0.0)));
        assert!(!below.owns_point((0.0, 0.0)));
        // strictly interior points stay unambiguous
        assert!(left.owns_point((-49.0, 1.0)));
        assert!(!right.owns_point((-49.0, 1.0)));
        assert!(left.owns_point((-1.0, 40.0)));
        assert!(!right.owns_point((-1.0, 40.0)));
    }

    #[test]
    fn owns_point_matches_contains_point_in_the_interior() {
        let r = Rect::new(10.0, -20.0, 400.0, 300.0);
        for p in [(10.0, -20.0), (0.0, -100.0), (150.0, 50.0)] {
            assert_eq!(r.owns_point(p), r.contains_point(p), "{p:?}");
        }
    }

    #[test]
    fn master_two_is_half_halves() {
        let panes = layout_panes("master", Rect::new(0.0, 0.0, 100.0, 100.0), 2, 0.0, 0.5).unwrap();
        assert_eq!(panes.len(), 2);
        assert_close(panes[0].w, 50.0);
        assert_close(panes[0].h, 100.0);
        assert_close(panes[0].cx, -25.0);
        assert_close(panes[1].cx, 25.0);
    }

    #[test]
    fn master_three_rows_the_rest() {
        let panes = layout_panes("master", Rect::new(0.0, 0.0, 100.0, 90.0), 3, 0.0, 0.5).unwrap();
        assert_close(panes[0].cx, -25.0);
        assert_close(panes[1].cy, 22.5);
        assert_close(panes[2].cy, -22.5);
    }

    #[test]
    fn master_ratio_widens_the_master_column() {
        let panes =
            layout_panes("master", Rect::new(0.0, 0.0, 100.0, 100.0), 2, 0.0, 0.75).unwrap();
        assert_close(panes[0].w, 75.0);
        assert_close(panes[0].cx, -12.5);
        assert_close(panes[1].cx, 37.5);
        assert_close(panes[1].w, 25.0);
    }

    #[test]
    fn grid_three_is_two_by_two() {
        let panes = layout_panes("grid", Rect::new(0.0, 0.0, 100.0, 100.0), 3, 0.0, 0.5).unwrap();
        assert_eq!(panes.len(), 3);
        assert_close(panes[0].cx, -25.0);
        assert_close(panes[0].cy, 25.0);
        assert_close(panes[1].cx, 25.0);
        assert_close(panes[2].cy, -25.0);
    }

    #[test]
    fn strips_fill_top_to_bottom() {
        let panes = layout_panes("hstrip", Rect::new(0.0, 0.0, 100.0, 90.0), 3, 0.0, 0.5).unwrap();
        assert_close(panes[0].cy, 30.0);
        assert_close(panes[1].cy, 0.0);
        assert_close(panes[2].cy, -30.0);
    }

    #[test]
    fn gap_shrinks_each_pane() {
        let panes =
            layout_panes("vstrip", Rect::new(0.0, 0.0, 100.0, 100.0), 2, 12.0, 0.5).unwrap();
        assert_close(panes[0].w, 38.0);
        assert_close(panes[0].left(), -44.0);
    }

    #[test]
    fn bsp_splits_along_the_longer_axis() {
        // wide region: first split is vertical → two half-width panes
        let panes = layout_panes("bsp", Rect::new(0.0, 0.0, 200.0, 100.0), 2, 0.0, 0.5).unwrap();
        assert_close(panes[0].w, 100.0);
        assert_close(panes[0].cx, -50.0);
        assert_close(panes[1].cx, 50.0);
        // 3 windows: the newest leaf (right, 100x100 square) splits
        // vertically (w >= h tie-break) into two 50x100 panes
        let panes = layout_panes("bsp", Rect::new(0.0, 0.0, 200.0, 100.0), 3, 0.0, 0.5).unwrap();
        assert_close(panes[1].w, 50.0);
        assert_close(panes[1].cy, 0.0);
        assert_close(panes[2].cx, 75.0);
    }

    #[test]
    fn spiral_winds_alternate_sides() {
        let panes = layout_panes("spiral", Rect::new(0.0, 0.0, 200.0, 100.0), 4, 0.0, 0.5).unwrap();
        assert_eq!(panes.len(), 4);
        // area sums to the region (all half-splits)
        let area: f64 = panes.iter().map(|p| p.w * p.h).sum();
        assert_close(area, 200.0 * 100.0);
    }

    #[test]
    fn stack_redistribute_shares_the_remainder() {
        // 100 long, 3 panes, 1 gap each: free panes split what's left
        let out = stack_redistribute(100.0, 4.0, &[Some(40.0), None, None]).unwrap();
        assert_close(out[0], 40.0);
        assert_close(out[1], 24.0);
        assert_close(out[2], 24.0);
        assert_close(out.iter().sum::<f64>() + 3.0 * 4.0, 100.0);
    }

    #[test]
    fn stack_redistribute_all_clamped_when_it_fits() {
        let out = stack_redistribute(100.0, 4.0, &[Some(30.0), Some(30.0), Some(30.0)]);
        assert!(out.is_some());
    }

    #[test]
    fn stack_redistribute_overflow_returns_none() {
        // free windows can't get 1px each after the clamped ones
        let out = stack_redistribute(100.0, 4.0, &[Some(60.0), Some(60.0), None]);
        assert!(out.is_none());
        // all-clamped overflow still places — committed sizes are the truth
        let out = stack_redistribute(100.0, 4.0, &[Some(60.0), Some(60.0)]).unwrap();
        assert_eq!(out, &[60.0, 60.0]);
    }

    #[test]
    fn stack_redistribute_all_free_is_equal_split() {
        let out = stack_redistribute(90.0, 5.0, &[None, None, None]).unwrap();
        assert_close(out[0], 25.0);
        assert_close(out[2], 25.0);
    }

    #[test]
    fn master_width_reflow_gives_the_clamped_side_its_due() {
        // master clamped wider than its ideal column: right column yields
        let (m, r) = master_width_reflow(100.0, 4.0, Some(70.0), None).unwrap();
        assert_close(m, 74.0);
        assert_close(r, 26.0);
        // right clamped wider: master yields
        let (m, r) = master_width_reflow(100.0, 4.0, None, Some(80.0)).unwrap();
        assert_close(m, 16.0);
        assert_close(r, 84.0);
    }

    #[test]
    fn master_width_reflow_fills_the_region_returns_none() {
        assert!(master_width_reflow(100.0, 4.0, Some(99.0), None).is_none());
    }

    #[test]
    fn cell_grid_is_display_sized_cells() {
        let g = CellGrid::from_viewport((500.0, 300.0), 1.0, (1920.0, 1200.0));
        assert_eq!((g.cols, g.rows), (1, 1));
        assert_close(g.box_rect().w, 1920.0);
        assert_close(g.box_rect().h, 1200.0);
        assert_close(g.box_rect().cx, 500.0);
    }

    #[test]
    fn zoomed_out_viewport_spans_more_cells() {
        let g = CellGrid::from_viewport((0.0, 0.0), 0.5, (1920.0, 1200.0));
        assert_eq!((g.cols, g.rows), (2, 2));
        assert_close(g.box_rect().w, 3840.0);
    }

    #[test]
    fn zoomed_in_snaps_up_to_one_cell() {
        let g = CellGrid::from_viewport((0.0, 0.0), 1.3, (1920.0, 1200.0));
        assert_eq!((g.cols, g.rows), (1, 1));
    }

    #[test]
    fn cells_index_from_top_left() {
        let g = CellGrid::from_viewport((0.0, 0.0), 0.5, (1000.0, 1000.0));
        assert_eq!(g.cell_containing((0.0, 0.0)), (1, 1)); // box center
        let tl = g.cell_rect(0, 0);
        assert_close(tl.cx, -500.0);
        assert_close(tl.cy, 500.0);
        let br = g.cell_rect(1, 1);
        assert_close(br.cx, 500.0);
        assert_close(br.cy, -500.0);
        assert_eq!(g.cell_containing((-900.0, 900.0)), (0, 0));
    }

    #[test]
    fn default_params_reproduce_the_legacy_layouts() {
        let region = Rect::new(0.0, 0.0, 200.0, 100.0);
        for layout in ["master", "bsp", "spiral", "grid", "vstrip", "hstrip"] {
            for n in [2usize, 3, 5] {
                let legacy = layout_panes(layout, region, n, 0.0, 0.5).unwrap();
                let params = default_params(layout, 0.5, n);
                let derived = layout_panes_p(layout, &params, region, n, 0.0).unwrap();
                assert_eq!(legacy, derived, "{layout} n={n}");
            }
        }
    }

    #[test]
    fn master_rows_weights_redistribute_the_stack() {
        let region = Rect::new(0.0, 0.0, 100.0, 100.0);
        let params = Params::Master {
            frac: 0.5,
            rows: vec![0.75, 0.25],
        };
        let panes = layout_panes_p("master", &params, region, 3, 0.0).unwrap();
        assert_close(panes[1].h, 75.0);
        assert_close(panes[2].h, 25.0);
        // the stack still spans the full height
        assert_close(panes[1].top(), 50.0);
        assert_close(panes[2].bottom(), -50.0);
    }

    #[test]
    fn linear_weights_widthen_a_strip_pane() {
        let region = Rect::new(0.0, 0.0, 100.0, 100.0);
        let params = Params::Linear {
            lens: vec![0.75, 0.25],
        };
        let panes = layout_panes_p("vstrip", &params, region, 2, 0.0).unwrap();
        assert_close(panes[0].w, 75.0);
        assert_close(panes[0].left(), -50.0);
        assert_close(panes[1].right(), 50.0);
    }

    #[test]
    fn tree_splits_drive_the_construction() {
        let region = Rect::new(0.0, 0.0, 200.0, 100.0);
        let params = Params::Tree {
            splits: vec![0.75, 0.5],
        };
        let panes = layout_panes_p("bsp", &params, region, 3, 0.0).unwrap();
        // split 0: A0 takes 75% of the width; split 1 halves the rest
        // (the 50x100 remainder splits horizontally)
        assert_close(panes[0].w, 150.0);
        assert_close(panes[1].w, 50.0);
        assert_close(panes[1].h, 50.0);
        assert_close(panes[2].h, 50.0);
    }

    #[test]
    fn params_round_trip_through_committed_panes() {
        let region = Rect::new(0.0, 0.0, 3840.0, 2160.0);
        for layout in ["master", "bsp", "spiral", "grid", "vstrip", "hstrip"] {
            for n in [2usize, 3, 5] {
                let panes = layout_panes(layout, region, n, 12.0, 0.6).unwrap();
                let params = params_from_panes(layout, region, &panes, 12.0);
                let derived = layout_panes_p(layout, &params, region, n, 12.0).unwrap();
                assert!(
                    panes_match(&derived, &panes, 1e-6),
                    "{layout} n={n}: {params:?}"
                );
            }
        }
    }

    #[test]
    fn master_resize_grows_the_master_column() {
        let region = Rect::new(0.0, 0.0, 200.0, 100.0);
        let panes = layout_panes("master", region, 2, 0.0, 0.5).unwrap();
        let params = default_params("master", 0.5, 2);
        let adjusted =
            adjust_boundary("master", &params, &panes, 0, Dir::Right, 20.0, region, 0.0).unwrap();
        let Params::Master { frac, .. } = adjusted else {
            panic!("expected master params");
        };
        assert_close(frac, 0.6);
        // stack rows: up/down size the row's height. The last row has no
        // row below, so its boundary is the row above — and `up` SHRINKS
        // the focused row (arrows size the window, i3-model)
        let panes3 = layout_panes("master", region, 3, 0.0, 0.5).unwrap();
        let params3 = default_params("master", 0.5, 3);
        let adjusted =
            adjust_boundary("master", &params3, &panes3, 2, Dir::Up, 10.0, region, 0.0).unwrap();
        let Params::Master { rows, .. } = adjusted else {
            panic!("expected master params");
        };
        assert_close(rows[1], 0.4); // the focused row shrank
        assert_close(rows[0], 0.6); // the row above took the space
    }

    #[test]
    fn master_width_boundary_serves_both_arrows() {
        let region = Rect::new(0.0, 0.0, 200.0, 100.0);
        let panes = layout_panes("master", region, 2, 0.0, 0.5).unwrap();
        let params = default_params("master", 0.5, 2);
        // the master sits against the region's left edge — `left` shrinks
        // it instead of refusing (grow with right, undo with left)
        let adjusted =
            adjust_boundary("master", &params, &panes, 0, Dir::Left, 20.0, region, 0.0).unwrap();
        let Params::Master { frac, .. } = adjusted else {
            panic!("expected master params");
        };
        assert_close(frac, 0.4);
        // a stack pane's only width boundary is the master: `right` grows
        // it leftward, `left` shrinks it back
        let adjusted =
            adjust_boundary("master", &params, &panes, 1, Dir::Right, 20.0, region, 0.0).unwrap();
        let Params::Master { frac, .. } = adjusted else {
            panic!("expected master params");
        };
        assert_close(frac, 0.4);
        // the master still has no height boundary — it spans the region
        assert!(adjust_boundary("master", &params, &panes, 0, Dir::Up, 20.0, region, 0.0).is_err());
    }

    #[test]
    fn linear_resize_sizes_the_focused_pane() {
        let region = Rect::new(0.0, 0.0, 100.0, 100.0);
        let panes = layout_panes("vstrip", region, 3, 0.0, 0.5).unwrap();
        let params = default_params("vstrip", 0.5, 3);
        // middle pane: right grows into the right neighbor...
        let adjusted =
            adjust_boundary("vstrip", &params, &panes, 1, Dir::Right, 10.0, region, 0.0).unwrap();
        let Params::Linear { lens } = adjusted else {
            panic!("expected linear params");
        };
        assert_close(lens[1], 1.0 / 3.0 + 0.1);
        assert_close(lens[2], 1.0 / 3.0 - 0.1);
        assert_close(lens[0], 1.0 / 3.0);
        // ...and left shrinks it back along the same boundary
        let adjusted =
            adjust_boundary("vstrip", &params, &panes, 1, Dir::Left, 10.0, region, 0.0).unwrap();
        let Params::Linear { lens } = adjusted else {
            panic!("expected linear params");
        };
        assert_close(lens[1], 1.0 / 3.0 - 0.1);
        assert_close(lens[2], 1.0 / 3.0 + 0.1);
        // the rightmost pane grows leftward off its left neighbor
        let adjusted =
            adjust_boundary("vstrip", &params, &panes, 2, Dir::Right, 10.0, region, 0.0).unwrap();
        let Params::Linear { lens } = adjusted else {
            panic!("expected linear params");
        };
        assert_close(lens[2], 1.0 / 3.0 + 0.1);
        assert_close(lens[1], 1.0 / 3.0 - 0.1);
        // and the leftmost pane shrinks rightward — no edge refusals
        let adjusted =
            adjust_boundary("vstrip", &params, &panes, 0, Dir::Left, 10.0, region, 0.0).unwrap();
        let Params::Linear { lens } = adjusted else {
            panic!("expected linear params");
        };
        assert_close(lens[0], 1.0 / 3.0 - 0.1);
        assert_close(lens[1], 1.0 / 3.0 + 0.1);
    }

    #[test]
    fn tree_resize_sizes_the_focused_leaf() {
        // region 200x100, bsp n=3, default splits: [A0 -100..0 | A1 0..50 | B1 50..100]
        let region = Rect::new(0.0, 0.0, 200.0, 100.0);
        let panes = layout_panes("bsp", region, 3, 0.0, 0.5).unwrap();
        let params = default_params("bsp", 0.5, 3);
        // A1 (fi=1) `right` grows into B1 across split 1...
        let adjusted =
            adjust_boundary("bsp", &params, &panes, 1, Dir::Right, 10.0, region, 0.0).unwrap();
        let Params::Tree { splits } = adjusted else {
            panic!("expected tree params");
        };
        assert_close(splits[1], 0.6);
        assert_close(splits[0], 0.5);
        // ...and `left` shrinks it back along the same boundary
        let adjusted =
            adjust_boundary("bsp", &params, &panes, 1, Dir::Left, 10.0, region, 0.0).unwrap();
        let Params::Tree { splits } = adjusted else {
            panic!("expected tree params");
        };
        assert_close(splits[1], 0.4);
        assert_close(splits[0], 0.5);
        // A0 `right` grows across split 0; its `left` shrinks back
        let adjusted =
            adjust_boundary("bsp", &params, &panes, 0, Dir::Right, 10.0, region, 0.0).unwrap();
        let Params::Tree { splits } = adjusted else {
            panic!("expected tree params");
        };
        assert_close(splits[0], 0.55);
        let adjusted =
            adjust_boundary("bsp", &params, &panes, 0, Dir::Left, 10.0, region, 0.0).unwrap();
        let Params::Tree { splits } = adjusted else {
            panic!("expected tree params");
        };
        assert_close(splits[0], 0.45);
    }

    #[test]
    fn pane_neighbor_prefers_the_same_row() {
        // master: pane 0 is the left column, panes 1-3 stack on the right
        let region = Rect::new(0.0, 0.0, 200.0, 300.0);
        let panes = layout_panes("master", region, 4, 0.0, 0.5).unwrap();
        // from the master, "right" is the middle stack row (closest in y)
        assert_eq!(pane_neighbor(&panes, 0, Dir::Right), Some(2));
        // from the top stack row, "down" is the next row down
        assert_eq!(pane_neighbor(&panes, 1, Dir::Down), Some(2));
        // from the top stack row there is nothing above
        assert_eq!(pane_neighbor(&panes, 1, Dir::Up), None);
        // from the bottom stack row, "left" is the master
        assert_eq!(pane_neighbor(&panes, 3, Dir::Left), Some(0));
    }

    #[test]
    fn split_pane_halves_with_the_gap() {
        let pane = Rect::new(100.0, 0.0, 900.0, 1100.0);
        let (left, right) = split_pane(pane, Dir::Right, 12.0);
        assert_close(left.w, 444.0);
        assert_close(right.w, 444.0);
        assert_close(left.right() + 12.0, right.left()); // the gap between
        assert_close(left.top(), 550.0);
        assert_close(right.bottom(), -550.0);
        let (top, bottom) = split_pane(pane, Dir::Down, 12.0);
        assert_close(top.h, 544.0);
        assert_close(bottom.h, 544.0);
        assert_close(top.bottom() - 12.0, bottom.top()); // Y-up: below is smaller
    }

    #[test]
    fn master_row_split_inserts_two_half_rows() {
        let region = Rect::new(0.0, 0.0, 1920.0, 1160.0);
        let panes = layout_panes("master", region, 4, 12.0, 0.5).unwrap();
        let params = default_params("master", 0.5, 4);
        let (new_layout, new_params, _) =
            params_with_split(&params, "master", &panes, 2, Dir::Down, region, 12.0).unwrap();
        assert_eq!(new_layout, "master");
        let Params::Master { rows, .. } = &new_params else {
            panic!("expected master params");
        };
        assert_eq!(rows.len(), 4); // was 3: the row split in half
        assert_close(rows[1], 0.5 * 1.0 / 3.0);
        assert_close(rows[2], 0.5 * 1.0 / 3.0);
        // the derived panes gain the slot and the halves tile the old row
        let derived = layout_panes_p("master", &new_params, region, 5, 12.0).unwrap();
        assert_eq!(derived.len(), 5);
        assert_close(derived[2].h, panes[2].h / 2.0 - 6.0);
        assert_close(derived[3].h, panes[2].h / 2.0 - 6.0);
        assert_close(derived[2].bottom(), panes[2].cy + 6.0); // the gap straddles the old center
    }

    #[test]
    fn master_column_split_converts_to_bsp() {
        let region = Rect::new(0.0, 0.0, 1920.0, 1160.0);
        let panes = layout_panes("master", region, 3, 12.0, 0.5).unwrap();
        let params = default_params("master", 0.5, 3);
        let (new_layout, new_params, _) =
            params_with_split(&params, "master", &panes, 0, Dir::Right, region, 12.0).unwrap();
        assert_eq!(new_layout, "bsp");
        // the derived panes reproduce the target: master halved side by
        // side, the stack rows unchanged
        let derived = layout_panes_p("bsp", &new_params, region, 4, 12.0).unwrap();
        assert_eq!(derived.len(), 4);
        assert_close(derived[0].w, panes[0].w / 2.0 - 6.0);
        assert_close(derived[1].w, panes[0].w / 2.0 - 6.0);
        assert_close(derived[2].w, panes[1].w);
        assert_close(derived[2].h, panes[1].h);
    }

    #[test]
    fn strip_splits_along_their_axis_and_refuse_perpendicular() {
        let region = Rect::new(0.0, 0.0, 1920.0, 1160.0);
        let panes = layout_panes("vstrip", region, 3, 12.0, 0.5).unwrap();
        let params = default_params("vstrip", 0.5, 3);
        let (new_layout, new_params, _) =
            params_with_split(&params, "vstrip", &panes, 1, Dir::Right, region, 12.0).unwrap();
        assert_eq!(new_layout, "vstrip");
        let Params::Linear { lens } = &new_params else {
            panic!("expected linear params");
        };
        assert_eq!(lens.len(), 4);
        assert_close(lens[1], 1.0 / 6.0);
        assert_close(lens[2], 1.0 / 6.0);
        assert!(params_with_split(&params, "vstrip", &panes, 1, Dir::Down, region, 12.0).is_err());
        // hstrip mirrors
        let panes = layout_panes("hstrip", region, 3, 12.0, 0.5).unwrap();
        let params = default_params("hstrip", 0.5, 3);
        assert!(params_with_split(&params, "hstrip", &panes, 1, Dir::Right, region, 12.0).is_err());
        let (l, p, _) =
            params_with_split(&params, "hstrip", &panes, 1, Dir::Down, region, 12.0).unwrap();
        assert_eq!(l, "hstrip");
        assert!(matches!(p, Params::Linear { .. }));
    }

    #[test]
    fn tree_splits_only_the_last_leaf_along_its_rule_axis() {
        let region = Rect::new(0.0, 0.0, 200.0, 100.0);
        let panes = layout_panes("bsp", region, 3, 0.0, 0.5).unwrap();
        let params = default_params("bsp", 0.5, 3);
        // the last leaf (50x100, taller) only splits up/down
        assert!(params_with_split(&params, "bsp", &panes, 1, Dir::Right, region, 0.0).is_err());
        let (l, p, _) =
            params_with_split(&params, "bsp", &panes, 2, Dir::Down, region, 0.0).unwrap();
        assert_eq!(l, "bsp");
        let Params::Tree { splits } = &p else {
            panic!("expected tree params");
        };
        assert_eq!(splits.len(), 3); // was 2: one appended
        assert_close(splits[2], 0.5);
        // mid-chain leaves refuse outright
        assert!(params_with_split(&params, "bsp", &panes, 0, Dir::Right, region, 0.0).is_err());
    }

    #[test]
    fn adjust_boundary_never_panics_across_layouts_positions_and_dirs() {
        let region = Rect::new(0.0, 0.0, 1920.0, 1160.0);
        for layout in ["master", "bsp", "spiral", "grid", "vstrip", "hstrip"] {
            for n in 2..=8usize {
                let panes = layout_panes(layout, region, n, 12.0, 0.5).unwrap();
                let from_panes = params_from_panes(layout, region, &panes, 12.0);
                for params in [default_params(layout, 0.5, n), from_panes.clone()] {
                    for fi in 0..n {
                        for dir in [Dir::Left, Dir::Right, Dir::Up, Dir::Down] {
                            let adjusted = adjust_boundary(
                                layout, &params, &panes, fi, dir, 60.0, region, 12.0,
                            );
                            if let Ok(new_params) = adjusted {
                                let derived =
                                    layout_panes_p(layout, &new_params, region, n, 12.0).unwrap();
                                assert_eq!(derived.len(), n, "{layout} n={n} fi={fi} {dir:?}");
                                for p in &derived {
                                    assert!(p.w.is_finite() && p.h.is_finite());
                                    assert!(
                                        p.w > 0.0 && p.h > 0.0,
                                        "{layout} n={n} fi={fi} {dir:?}"
                                    );
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    #[test]
    fn normalize_truncates_newest_and_extends_with_the_average() {
        let params = Params::Linear {
            lens: vec![0.6, 0.3, 0.1],
        };
        let Params::Linear { lens } = normalize(&params, 2) else {
            panic!("expected linear params");
        };
        assert_eq!(lens.len(), 2);
        assert_close(lens[0], 2.0 / 3.0); // newest (0.1) dropped, renormalized
        assert_close(lens[1], 1.0 / 3.0);
        let Params::Linear { lens } = normalize(&params, 4) else {
            panic!("expected linear params");
        };
        assert_eq!(lens.len(), 4);
        assert!((lens.iter().sum::<f64>() - 1.0).abs() < 1e-9);
    }

    #[test]
    fn unknown_layout_errors_instead_of_recurring() {
        let region = Rect::new(0.0, 0.0, 100.0, 100.0);
        let err = layout_panes("bogus", region, 2, 0.0, 0.5).unwrap_err();
        assert!(err.contains("unknown layout"), "{err}");
        let err =
            layout_panes_p("bogus", &default_params("vstrip", 0.5, 2), region, 2, 0.0).unwrap_err();
        assert!(err.contains("unknown layout"), "{err}");
        for name in LAYOUTS {
            layout_panes(name, region, 3, 4.0, 0.5).unwrap();
        }
    }

    #[test]
    fn spiral_split_parity_follows_the_construction_rule() {
        // one pane: the appended split (index 0) is vertical — `down` must
        // be refused and `right` accepted with an unflipped first child
        let region = Rect::new(0.0, 0.0, 200.0, 100.0);
        let panes = layout_panes("spiral", region, 1, 0.0, 0.5).unwrap();
        let params = default_params("spiral", 0.5, 1);
        assert!(params_with_split(&params, "spiral", &panes, 0, Dir::Down, region, 0.0).is_err());
        let (l, p, flipped) =
            params_with_split(&params, "spiral", &panes, 0, Dir::Right, region, 0.0).unwrap();
        assert_eq!(l, "spiral");
        assert!(!flipped);
        let Params::Tree { splits } = &p else {
            panic!("expected tree params")
        };
        assert_eq!(splits.len(), 1);
        // derived panes: split 0 of spiral is vertical, so the two slots
        // are side by side
        let derived = layout_panes_p("spiral", &p, region, 2, 0.0).unwrap();
        assert_close(derived[0].w, 100.0);
        assert_close(derived[0].h, 100.0);
        // three panes: the appended split (index 2) is vertical with a
        // flipped first child (right half first)
        let panes = layout_panes("spiral", region, 3, 0.0, 0.5).unwrap();
        let params = default_params("spiral", 0.5, 3);
        let (_, _, flipped) =
            params_with_split(&params, "spiral", &panes, 2, Dir::Right, region, 0.0).unwrap();
        assert!(flipped, "spiral split 2 puts its first child on the right");
    }

    #[test]
    fn stack_redistribute_needs_a_pixel_per_free_pane() {
        // 5 px left for nine free panes: unusable — must refuse
        let clamped: Vec<Option<f64>> = std::iter::once(Some(95.0))
            .chain(std::iter::repeat_n(None, 9))
            .collect();
        assert_eq!(stack_redistribute(100.0, 0.0, &clamped), None);
        // and a 1 px-per-pane budget is exactly enough
        let clamped: Vec<Option<f64>> = std::iter::once(Some(91.0))
            .chain(std::iter::repeat_n(None, 9))
            .collect();
        assert!(stack_redistribute(100.0, 0.0, &clamped).is_some());
        // non-finite committed sizes are refused outright
        assert_eq!(
            stack_redistribute(100.0, 0.0, &[Some(f64::NAN), None]),
            None
        );
    }

    #[test]
    fn master_width_reflow_honors_both_clamped_sides() {
        // both clamped and they don't fit together: give up, don't ignore
        // the right column's commit. The fit needs TWO gaps (each column
        // shrinks by one) — a one-gap check let 50+45 squeeze into 100
        // and silently overflow the right client by 7px
        assert_eq!(
            master_width_reflow(100.0, 4.0, Some(70.0), Some(60.0)),
            None
        );
        assert_eq!(
            master_width_reflow(100.0, 4.0, Some(50.0), Some(45.0)),
            None
        );
        // both clamped and they fit: both keep their due (visible widths
        // after the per-column shrink)
        let (m, r) = master_width_reflow(100.0, 4.0, Some(40.0), Some(30.0)).unwrap();
        assert_close(m, 44.0);
        assert_close(r, 56.0);
        assert!(m - 4.0 >= 40.0 && r - 4.0 >= 30.0);
    }

    #[test]
    fn resize_steps_that_invert_weights_are_refused() {
        let region = Rect::new(0.0, 0.0, 100.0, 100.0);
        let panes = layout_panes("vstrip", region, 2, 0.0, 0.5).unwrap();
        let params = default_params("vstrip", 0.5, 2);
        // growing a 50px pane by 60px would make the neighbor's weight negative
        let err = adjust_boundary("vstrip", &params, &panes, 0, Dir::Right, 60.0, region, 0.0)
            .unwrap_err();
        assert!(err.contains("negative"), "{err}");
    }

    #[test]
    fn grid_resize_moves_only_the_adjacent_pane() {
        // the request: in a 2-row grid, making one window longer must not
        // drag the whole column beneath it — the nested grid keeps every
        // row's own column widths
        let region = Rect::new(0.0, 0.0, 400.0, 200.0);
        let panes = layout_panes("grid", region, 4, 0.0, 0.5).unwrap();
        let params = default_params("grid", 0.5, 4);
        // widen pane 0 by 40px: pane 1 (its direct neighbor) yields…
        let widened_params =
            adjust_boundary("grid", &params, &panes, 0, Dir::Right, 40.0, region, 0.0).unwrap();
        let widened = layout_panes_p("grid", &widened_params, region, 4, 0.0).unwrap();
        assert_close(widened[0].w, panes[0].w + 40.0);
        assert_close(widened[1].w, panes[1].w - 40.0);
        // …and the BOTTOM row keeps its own widths entirely
        assert_close(widened[2].w, panes[2].w);
        assert_close(widened[3].w, panes[3].w);

        // shrinking back along the same boundary undoes it
        let back = adjust_boundary(
            "grid",
            &widened_params,
            &panes,
            0,
            Dir::Left,
            40.0,
            region,
            0.0,
        )
        .unwrap();
        let back = layout_panes_p("grid", &back, region, 4, 0.0).unwrap();
        assert_close(back[0].w, panes[0].w);
        assert_close(back[1].w, panes[1].w);

        // vertical: pane 0 grows down into pane 2. Pane 1 shares the row,
        // so it grows too (a row is the container — that's what a
        // hierarchy means); the bottom row's WIDTHS stay untouched
        let grown_params =
            adjust_boundary("grid", &params, &panes, 0, Dir::Down, 20.0, region, 0.0).unwrap();
        let grown = layout_panes_p("grid", &grown_params, region, 4, 0.0).unwrap();
        assert_close(grown[0].h, panes[0].h + 20.0);
        assert_close(grown[2].h, panes[2].h - 20.0);
        assert_close(grown[1].h, panes[1].h + 20.0);
        assert_close(grown[2].w, panes[2].w);
        assert_close(grown[3].w, panes[3].w);
    }

    #[test]
    fn grid_split_works_on_any_pane_in_any_direction() {
        let region = Rect::new(0.0, 0.0, 400.0, 200.0);
        let panes = layout_panes("grid", region, 4, 0.0, 0.5).unwrap();
        let params = default_params("grid", 0.5, 4);
        // split pane 0 down: its slot wraps into a stacked pair
        let (layout, p, flipped) =
            params_with_split(&params, "grid", &panes, 0, Dir::Down, region, 0.0).unwrap();
        assert_eq!(layout, "grid");
        assert!(!flipped);
        let derived = layout_panes_p("grid", &p, region, 5, 0.0).unwrap();
        assert_eq!(derived.len(), 5);
        assert_close(derived[0].h, panes[0].h / 2.0);
        assert_close(derived[1].h, panes[0].h / 2.0);
        assert_close(derived[0].w, panes[0].w);
        // a right split halves the pane's width within its row
        let (_, p2, _) =
            params_with_split(&params, "grid", &panes, 0, Dir::Right, region, 0.0).unwrap();
        let d2 = layout_panes_p("grid", &p2, region, 5, 0.0).unwrap();
        assert_close(d2[0].w, panes[0].w / 2.0);
        assert_close(d2[1].w, panes[0].w / 2.0);
        assert_close(d2[0].h, panes[0].h);
    }

    #[test]
    fn nest_membership_changes_keep_user_weights() {
        let region = Rect::new(0.0, 0.0, 400.0, 200.0);
        let panes = layout_panes("grid", region, 4, 0.0, 0.5).unwrap();
        let params = default_params("grid", 0.5, 4);
        // widen pane 0, then close a window: the 3-window adaptation keeps
        // the customized row-0 widths
        let widened =
            adjust_boundary("grid", &params, &panes, 0, Dir::Right, 40.0, region, 0.0).unwrap();
        let adapted = normalize(&widened, 3);
        let Params::Nest { root } = &adapted else {
            panic!("expected nest params");
        };
        assert_eq!(root.pane_count(), 3);
        let derived = layout_panes_p("grid", &adapted, region, 3, 0.0).unwrap();
        assert_eq!(derived.len(), 3);
        // row 0's customized split survives the membership change
        let Params::Nest { root: widened_root } = &widened else {
            panic!("expected nest params");
        };
        let NestChild::Sub(widened_row) = &widened_root.children[0] else {
            panic!("expected a row container");
        };
        assert_close(derived[0].w, widened_row.weights[0] * region.w);
    }

    #[test]
    fn resize_reaches_the_freeform_ratio_bounds() {
        // the old 10–90% cap refused anything past a tenth of the span —
        // freeform lets a pane run all the way to the 2% floor
        let region = Rect::new(0.0, 0.0, 1000.0, 100.0);
        let panes = layout_panes("vstrip", region, 2, 0.0, 0.5).unwrap();
        let params = default_params("vstrip", 0.5, 2);
        // shrink pane 0 by 480px: weight 0.5 → 0.02, exactly at the floor
        let adjusted =
            adjust_boundary("vstrip", &params, &panes, 0, Dir::Left, 480.0, region, 0.0).unwrap();
        let Params::Linear { lens } = &adjusted else {
            panic!("expected linear params");
        };
        assert_close(lens[0], MIN_RATIO);
        assert_close(lens[1], MAX_RATIO);
        // one step more crosses the floor and is refused with the new bounds
        let err = adjust_boundary("vstrip", &params, &panes, 0, Dir::Left, 490.0, region, 0.0)
            .unwrap_err();
        assert!(err.contains("capped at 2–98%"), "{err}");

        // master and tree ratios have the same reach
        let panes = layout_panes("master", region, 2, 0.0, 0.5).unwrap();
        let params = default_params("master", 0.5, 2);
        let adjusted =
            adjust_boundary("master", &params, &panes, 0, Dir::Left, 480.0, region, 0.0).unwrap();
        let Params::Master { frac, .. } = adjusted else {
            panic!("expected master params");
        };
        assert_close(frac, MIN_RATIO);

        let panes = layout_panes("bsp", region, 2, 0.0, 0.5).unwrap();
        let params = default_params("bsp", 0.5, 2);
        let adjusted =
            adjust_boundary("bsp", &params, &panes, 0, Dir::Left, 480.0, region, 0.0).unwrap();
        let Params::Tree { splits } = adjusted else {
            panic!("expected tree params");
        };
        assert_close(splits[0], MIN_RATIO);
    }
}
