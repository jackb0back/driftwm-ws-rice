use crate::geometry::{self, CellGrid, Rect};
use crate::ipc::{self, Ipc};
use crate::state::{self, Window};
use crate::store;
use crate::store::effective_display;
use crate::{Flags, tile};

/// Zone-aware overview TOGGLE: entering it frames the current context —
/// the workspace box when the camera is inside one, else driftwm's native
/// zoom-to-fit — after remembering the exact camera/zoom you left. The
/// next press restores it, so an overview can never carry you into a
/// workspace you weren't in (the native fit relocates the camera, which
/// used to make the second press "adopt" whatever box the fit landed in).
/// `--full` always does a fresh fit-all frame — it skips both the restore
/// branch and the workspace framing, and computes the frame itself so a
/// pending native overview can't swallow it (driftwm's own zoom-to-fit is
/// a toggle: with one pending it RESTORES instead of framing).
pub fn overview(ipc: &mut Ipc, full: bool) -> Result<String, String> {
    let state = state::fetch(ipc)?;
    let out = state.active_output().ok_or("no outputs present")?.clone();

    // already in an overview? restore where you were — but only if you
    // haven't navigated since: the framing left the camera at a known
    // spot, and if the camera moved (hop/nav), the return point is stale
    // and this press RE-ENTERS the overview instead
    if !full && let Some(ret) = store::load_overview() {
        let cur = out.camera;
        let arrived = (cur.0 - ret.framed_camera.0).abs() < 50.0
            && (cur.1 - ret.framed_camera.1).abs() < 50.0
            && (out.zoom - ret.framed_zoom).abs() < 0.02;
        if arrived {
            let applied = ipc::zoom_set(ipc, ret.zoom).map_err(|e| format!("zoom: {e}"))?;
            ipc::wait_zoom_settled(ipc, applied, 1500);
            ipc.request(&ipc::camera_req((ret.camera.0, ret.camera.1)))
                .map_err(|e| format!("camera: {e}"))?;
            store::clear_overview();
            return Ok(format!(
                "back from the overview — camera restored to ({:.0}, {:.0}) at zoom {:.2}",
                ret.camera.0, ret.camera.1, ret.zoom
            ));
        }
    }

    // enter (or re-enter after navigation): remember the return point —
    // where the camera is RIGHT NOW
    let return_point = (out.camera, out.zoom);
    let display = crate::store::effective_display(out.size);

    if !full {
        for ws in store::load_workspaces() {
            if ws.rect().contains_point((out.camera.0, out.camera.1)) {
                // fit the USABLE display (insets subtracted), not the raw
                // output — a bar reserve otherwise clips the box
                let zoom = geometry::fit_zoom_for(ws.rect(), display);
                let applied = ipc::zoom_set(ipc, zoom).map_err(|e| format!("zoom: {e}"))?;
                ipc::wait_zoom_settled(ipc, applied, 1500);
                ipc.request(&ipc::camera_req((ws.cx, ws.cy)))
                    .map_err(|e| format!("camera: {e}"))?;
                let settled = ipc::wait_camera_settled(ipc, 1500);
                store::save_overview(&store::OverviewReturn {
                    camera: return_point.0,
                    zoom: return_point.1,
                    framed_camera: state::Pos(settled.0, settled.1),
                    framed_zoom: applied,
                })?;
                return Ok(format!(
                    "overviewing workspace '{}' — box {:.0}x{:.0} (zoom {:.2})",
                    ws.name, ws.w, ws.h, applied
                ));
            }
        }
    }

    // fit-all, computed ourselves: driftwm's `zoom-to-fit` action toggles
    // a pending overview instead of framing, and its reply gives no
    // geometry back. All canvas windows count — including suspended
    // stand-ins, which are still canvas content (their live windows frame
    // the same spot). driftwm also fits its configured nav_anchors, which
    // IPC doesn't expose — with anchors configured, driftwm's native fit
    // may frame slightly wider.
    let rects: Vec<geometry::Rect> = state
        .windows
        .iter()
        .filter(|w| !w.is_widget)
        .map(|w| w.rect())
        .collect();
    if let Some(bbox) = geometry::union_all(&rects) {
        let zoom = geometry::fit_zoom_for(bbox, display);
        let applied = ipc::zoom_set(ipc, zoom).map_err(|e| format!("zoom: {e}"))?;
        ipc::wait_zoom_settled(ipc, applied, 1500);
        ipc.request(&ipc::camera_req((bbox.cx, bbox.cy)))
            .map_err(|e| format!("camera: {e}"))?;
        let settled = ipc::wait_camera_settled(ipc, 2000);
        store::save_overview(&store::OverviewReturn {
            camera: return_point.0,
            zoom: return_point.1,
            framed_camera: state::Pos(settled.0, settled.1),
            framed_zoom: applied,
        })?;
        return Ok(format!(
            "overview — framed everything at zoom {applied:.2} (press again to return)"
        ));
    }
    // nothing to frame — fall back to driftwm's action (it may still know
    // nav anchors we can't see)
    ipc.request(&ipc::action_req("zoom-to-fit"))
        .map_err(|e| format!("zoom-to-fit: {e}"))?;
    let settled = ipc::wait_camera_settled(ipc, 2000);
    let framed_zoom = ipc
        .request(&ipc::zoom_get_req())
        .ok()
        .and_then(|v| v.get("Zoom").and_then(serde_json::Value::as_f64))
        .unwrap_or(out.zoom);
    store::save_overview(&store::OverviewReturn {
        camera: return_point.0,
        zoom: return_point.1,
        framed_camera: state::Pos(settled.0, settled.1),
        framed_zoom,
    })?;
    Ok("overview — native zoom-to-fit (press again to return)".into())
}

/// Our focus logic for `mod+arrows`: focus the nearest window in `dir`
/// **ourselves** (geometry over the containing space's members), then write
/// the final camera once — the cell/zone center at its fit zoom. No
/// driftwm centering runs first, so the camera never fights itself.
///
/// Pass-through: when the focused window lives outside every space, or no
/// candidate exists inside, driftwm's own `center-nearest` runs unchanged.
pub fn nav(ipc: &mut Ipc, dir: &str) -> Result<String, String> {
    let valid = ["up", "down", "left", "right"];
    if !valid.contains(&dir) {
        return Err(format!("direction must be one of: {}", valid.join(" ")));
    }

    let state = state::fetch(ipc)?;
    let out = state.active_output().ok_or("no outputs present")?.clone();
    let Some(focused) = state.focused() else {
        return native_center_nearest(ipc, dir);
    };

    let Some(space) = containing_space(focused.position.0, focused.position.1) else {
        return native_center_nearest(ipc, dir);
    };

    let candidates: Vec<&state::Window> = state
        .tileable_in(&space.rect)
        .into_iter()
        .filter(|w| w.id != focused.id)
        .collect();
    // directional nearest first; at the space's edge, wrap around the
    // space's placement order — the arrow always moves focus (and the
    // camera goes to the workspace center, never to the window)
    let members = state.tileable_in(&space.rect);
    let target = nearest_in_dir(&candidates, focused, dir)
        .or_else(|| cycle_in_space(&members, focused, dir));
    let Some(target) = target else {
        return native_center_nearest(ipc, dir);
    };

    // focus it (driftwm starts panning) and immediately retarget the camera
    // at the final destination — one visible motion, no fight
    ipc.request(&ipc::focus_req(target.id))
        .map_err(|e| format!("focus: {e}"))?;
    center_camera_on_space(ipc, &out, &space, target.position.0, target.position.1)?;

    Ok(format!(
        "focused {} — centered {}",
        target.app_id,
        space.label()
    ))
}

/// `mod+c`: zoom into and center the (sub)workspace containing the focused
/// window — no focus change, one camera write. `--window` overrides to the
/// native center-window.
pub fn center(ipc: &mut Ipc, window: bool) -> Result<String, String> {
    let state = state::fetch(ipc)?;
    let out = state.active_output().ok_or("no outputs present")?.clone();

    if !window
        && let Some(focused) = state.focused()
        && let Some(space) = containing_space(focused.position.0, focused.position.1)
    {
        center_camera_on_space(ipc, &out, &space, focused.position.0, focused.position.1)?;
        return Ok(format!("centered {}", space.label()));
    }
    ipc.request(&ipc::action_req("center-window"))
        .map_err(|e| format!("center-window: {e}"))?;
    Ok("centered the window (native)".into())
}

/// A space the point lives in: the tiling zone first, then a workspace's
/// cell (the sub-workspace).
fn containing_space(x: f64, y: f64) -> Option<Space> {
    if let Some(z) = store::load_zone() {
        let rect = Rect::new(z.cx, z.cy, z.w, z.h);
        if rect.contains_point((x, y)) {
            return Some(Space {
                rect,
                label: "the tiling zone".into(),
                grid: None,
            });
        }
    }
    for ws in store::load_workspaces() {
        if !ws.rect().contains_point((x, y)) {
            continue;
        }
        let (cw, ch) = ws.cell_size();
        let grid = CellGrid {
            cols: ws.cols,
            rows: ws.rows,
            cell_w: cw,
            cell_h: ch,
            cx: ws.cx,
            cy: ws.cy,
        };
        let (col, row) = grid.cell_containing((x, y));
        return Some(Space {
            rect: grid.cell_rect(col, row),
            label: format!("sub-workspace ({col}, {row}) of '{}'", ws.name),
            grid: Some(grid),
        });
    }
    None
}

struct Space {
    rect: Rect,
    label: String,
    /// The workspace's full box grid, when this space is a workspace cell —
    /// lets the camera center the target's own cell inside the box.
    grid: Option<CellGrid>,
}

impl Space {
    fn label(&self) -> &str {
        &self.label
    }
}

/// Write the final camera for a space: when the space belongs to a
/// workspace grid, center the grid cell containing the target point;
/// otherwise center the space itself. Zoom always fits the target rect.
fn center_camera_on_space(
    ipc: &mut Ipc,
    out: &state::Output,
    space: &Space,
    target_x: f64,
    target_y: f64,
) -> Result<(), String> {
    let rect = if let Some(grid) = &space.grid {
        let (col, row) = grid.cell_containing((target_x, target_y));
        grid.cell_rect(col, row)
    } else {
        space.rect
    };
    // fit against the CURRENT usable display, not the stored cell dims —
    // the stored box bakes the insets from save time, and a bar added
    // since would clip the cell
    let (dw, dh) = effective_display(out.size);
    let zoom = geometry::fit_zoom_for(rect, (dw, dh));
    let applied = ipc::zoom_set(ipc, zoom).map_err(|e| format!("zoom: {e}"))?;
    ipc::wait_zoom_settled(ipc, applied, 1500);
    ipc.request(&ipc::camera_req((rect.cx, rect.cy)))
        .map_err(|e| format!("camera: {e}"))?;
    Ok(())
}

/// The nearest candidate whose center lies in the movement direction.
fn nearest_in_dir<'a>(
    candidates: &[&'a state::Window],
    focused: &state::Window,
    dir: &str,
) -> Option<&'a state::Window> {
    let (fx, fy) = (focused.position.0, focused.position.1);
    candidates
        .iter()
        .filter(|w| match dir {
            "up" => w.position.1 > fy + 1.0,
            "down" => w.position.1 < fy - 1.0,
            "left" => w.position.0 < fx - 1.0,
            "right" => w.position.0 > fx + 1.0,
            _ => false,
        })
        .min_by_key(|w| {
            let dx = w.position.0 - fx;
            let dy = w.position.1 - fy;
            ((dx * dx + dy * dy) * 1000.0) as i64
        })
        .copied()
}

/// Edge wrap: step to the next/previous member of the space in its
/// geometric (leftmost-topmost) order, circularly. This is what makes an
/// arrow always move focus when the space has another window at all.
fn cycle_in_space<'a>(
    members: &[&'a state::Window],
    focused: &state::Window,
    dir: &str,
) -> Option<&'a state::Window> {
    if members.len() < 2 {
        return None;
    }
    let mut ordered: Vec<&state::Window> = members.to_vec();
    // leftmost-topmost order: Y is UP, so topmost is the larger y — the
    // old ascending-y sort walked the cycle bottom-first
    ordered.sort_by(|a, b| {
        a.position
            .0
            .partial_cmp(&b.position.0)
            .unwrap_or(std::cmp::Ordering::Equal)
            .then(
                b.position
                    .1
                    .partial_cmp(&a.position.1)
                    .unwrap_or(std::cmp::Ordering::Equal),
            )
    });
    let idx = ordered.iter().position(|w| w.id == focused.id)?;
    let step = if dir == "right" || dir == "down" {
        1
    } else {
        -1
    };
    let next = (idx as i64 + step).rem_euclid(ordered.len() as i64) as usize;
    Some(ordered[next])
}

/// A captured cell's effective gap/ratio: stored values win, CLI flags
/// (and then the 12px/0.5 defaults) fill only the unset sentinel.
fn cell_gap_ratio(ct: &store::CellTiling, flags: &Flags) -> (f64, f64) {
    (
        if ct.gap < 0.0 {
            flags.eff_gap()
        } else {
            ct.gap
        },
        if ct.ratio < 0.0 {
            flags.eff_ratio()
        } else {
            ct.ratio
        },
    )
}

/// Move the focused window into the neighboring sub-workspace: the window
/// lands centered in the target cell, both cells re-tile, the focus and
/// camera follow. One journal entry covers the whole batch.
pub fn move_win(ipc: &mut Ipc, dir: &str, flags: &Flags) -> Result<String, String> {
    let valid = ["up", "down", "left", "right"];
    if !valid.contains(&dir) {
        return Err(format!("direction must be one of: {}", valid.join(" ")));
    }
    let state = state::fetch(ipc)?;
    let out = state.active_output().ok_or("no outputs present")?.clone();
    let focused = state.focused().ok_or("nothing is focused")?;

    let workspaces = store::load_workspaces();
    let Some(ws) = workspaces.iter().find(|ws| {
        ws.rect()
            .contains_point((focused.position.0, focused.position.1))
    }) else {
        return Err(
            "the focused window isn't inside a workspace — nothing to move it between".into(),
        );
    };
    if ws.cols == 1 && ws.rows == 1 {
        return Err(format!(
            "'{}' is 1x1 — no sub-workspaces to move between",
            ws.name
        ));
    }
    let (cw, ch) = ws.cell_size();
    let grid = CellGrid {
        cols: ws.cols,
        rows: ws.rows,
        cell_w: cw,
        cell_h: ch,
        cx: ws.cx,
        cy: ws.cy,
    };
    let (col, row) = grid.cell_containing((focused.position.0, focused.position.1));
    let (dc, dr) = match dir {
        "up" => (0, -1),
        "down" => (0, 1),
        "left" => (-1, 0),
        _ => (1, 0),
    };
    let ncol = col as i64 + dc;
    let nrow = row as i64 + dr;
    if ncol < 0 || nrow < 0 || ncol >= ws.cols as i64 || nrow >= ws.rows as i64 {
        return Ok(format!(
            "no sub-workspace to the {dir} — you're at the '{}' edge",
            ws.name
        ));
    }
    let target_cell = grid.cell_rect(ncol as u32, nrow as u32);
    let origin_cell = grid.cell_rect(col, row);

    // per-cell tiling state: each cell keeps its own seniority/layout/
    // params — the move must retile with the TARGET's arrangement, not
    // the CLI default (a vstrip cell used to come back as default master
    // with its seniority wiped)
    let target_ct = ws.tiling_for(ncol as u32, nrow as u32);
    let origin_ct = ws.tiling_for(col, row);

    // participants: the moved window + both cells' members
    let mut involved: Vec<crate::journal::Geo> = vec![crate::journal::Geo {
        id: focused.id,
        x: focused.position.0,
        y: focused.position.1,
        w: focused.size.0,
        h: focused.size.1,
    }];
    let target_members = state.tileable_in(&target_cell);
    let origin_members = state.tileable_in(&origin_cell);
    for w in target_members.iter().chain(origin_members.iter()) {
        if w.id != focused.id {
            involved.push(crate::journal::Geo {
                id: w.id,
                x: w.position.0,
                y: w.position.1,
                w: w.size.0,
                h: w.size.1,
            });
        }
    }
    let involved_before = involved.clone();

    // 1. drop the window into the target cell's center (its size travels)
    ipc.request(&ipc::move_req(focused.id, (target_cell.cx, target_cell.cy)))
        .map_err(|e| format!("move: {e}"))?;

    // 2. re-tile the target cell around its (new) member set — journaling
    //    is suppressed: this whole batch records as ONE entry below, with
    //    both cells' tiling-state deltas riding along. Each cell retiles
    //    with ITS OWN stored gap/ratio (CLI flags only fill unset ones) —
    //    the process-wide defaults used to clobber a gapless cell here.
    let state2 = state::fetch(ipc)?;
    let target_windows = state2.tileable_in(&target_cell);
    if !target_windows.is_empty() {
        let target_layout = if target_ct.layout.is_empty() {
            flags.layout.clone()
        } else {
            target_ct.layout.clone()
        };
        let (tg, tr) = cell_gap_ratio(&target_ct, flags);
        let target_flags = tile::flags_with(flags, tg, tr);
        let placed = tile::place(
            ipc,
            &target_layout,
            &target_cell,
            "",
            &target_ct.order,
            &target_windows,
            &target_flags,
            &[],
            target_ct.params.as_ref(),
            tile::Journal::None,
        )?;
        // persist the target cell's arrangement FROM THE CAPTURED state:
        // re-reading through tiling_for would miss the legacy fallback now
        // that the target persist made `cells` non-empty, and it must
        // carry the cell's params along instead of dropping them.
        // NEVER save the list back when the workspace vanished — the load
        // may have failed and returned an empty list
        let mut wss = store::load_workspaces();
        match wss.iter_mut().find(|w| w.name == ws.name) {
            Some(w) => {
                let mut ct = target_ct.clone();
                ct.col = ncol as u32;
                ct.row = nrow as u32;
                ct.order = placed.order;
                ct.layout = target_layout;
                if ct.gap < 0.0 {
                    ct.gap = tg;
                }
                if ct.ratio < 0.0 {
                    ct.ratio = tr;
                }
                w.set_cell_tiling(ct);
                store::save_workspaces(&wss)?;
            }
            None => eprintln!(
                "driftwm-ws: workspace '{}' vanished — target cell state not saved",
                ws.name
            ),
        }
    }
    let state3 = state::fetch(ipc)?;
    let origin_windows: Vec<&Window> = state3
        .tileable_in(&origin_cell)
        .into_iter()
        .filter(|w| w.id != focused.id)
        .collect();
    let origin_touched: bool = if !origin_windows.is_empty() {
        let origin_layout = if origin_ct.layout.is_empty() {
            flags.layout.clone()
        } else {
            origin_ct.layout.clone()
        };
        let (og, or) = cell_gap_ratio(&origin_ct, flags);
        let origin_flags = tile::flags_with(flags, og, or);
        let placed = tile::place(
            ipc,
            &origin_layout,
            &origin_cell,
            "",
            &origin_ct.order,
            &origin_windows,
            &origin_flags,
            &[],
            origin_ct.params.as_ref(),
            tile::Journal::None,
        )?;
        let mut wss = store::load_workspaces();
        let Some(w) = wss.iter_mut().find(|w| w.name == ws.name) else {
            eprintln!(
                "driftwm-ws: workspace '{}' vanished — origin cell state not saved",
                ws.name
            );
            return Ok(format!(
                "moved {} to sub-workspace ({ncol}, {nrow}) of '{}' (origin state not saved: the workspace vanished)",
                focused.app_id, ws.name
            ));
        };
        let mut ct = origin_ct.clone();
        ct.col = col;
        ct.row = row;
        ct.order = placed.order;
        ct.layout = origin_layout;
        if ct.gap < 0.0 {
            ct.gap = og;
        }
        if ct.ratio < 0.0 {
            ct.ratio = or;
        }
        w.set_cell_tiling(ct);
        store::save_workspaces(&wss)?;
        true
    } else {
        // the origin cell is now empty: CLEAR its seniority — the moved
        // window's id must not linger in the cell's order, or the next
        // retile would resurrect it there
        let mut wss = store::load_workspaces();
        match wss.iter_mut().find(|w| w.name == ws.name) {
            Some(w) => {
                let mut ct = origin_ct.clone();
                ct.col = col;
                ct.row = row;
                ct.order.clear();
                w.set_cell_tiling(ct);
                store::save_workspaces(&wss)?;
                true
            }
            None => {
                eprintln!(
                    "driftwm-ws: workspace '{}' vanished — origin cell state not cleared",
                    ws.name
                );
                false
            }
        }
    };

    // 3. capture the after state of every participant, and both cells'
    //    tiling state from the store (placements + persists just finished)
    let state4 = state::fetch(ipc)?;
    let after: Vec<crate::journal::Geo> = involved_before
        .iter()
        .filter_map(|g| {
            state4
                .windows
                .iter()
                .find(|w| w.id == g.id)
                .map(|w| crate::journal::Geo {
                    id: w.id,
                    x: w.position.0,
                    y: w.position.1,
                    w: w.size.0,
                    h: w.size.1,
                })
        })
        .collect();
    let to_state = |ct: crate::store::CellTiling| crate::journal::TilingState {
        order: ct.order,
        layout: ct.layout,
        gap: ct.gap,
        ratio: ct.ratio,
        params: ct.params,
    };
    let before_state = |ct: &crate::store::CellTiling| {
        Some(crate::journal::TilingState {
            order: ct.order.clone(),
            layout: ct.layout.clone(),
            gap: ct.gap,
            ratio: ct.ratio,
            params: ct.params.clone(),
        })
    };
    let mut regions: Vec<crate::journal::RegionDelta> = Vec::new();
    if let Some(current) = store::load_workspaces()
        .into_iter()
        .find(|w| w.name == ws.name)
    {
        if !target_windows.is_empty() {
            regions.push(crate::journal::RegionDelta {
                region: crate::journal::RegionRef::Workspace {
                    name: ws.name.clone(),
                    col: ncol as u32,
                    row: nrow as u32,
                },
                before: before_state(&target_ct),
                after: Some(to_state(current.tiling_for(ncol as u32, nrow as u32))),
            });
        }
        if origin_touched {
            regions.push(crate::journal::RegionDelta {
                region: crate::journal::RegionRef::Workspace {
                    name: ws.name.clone(),
                    col,
                    row,
                },
                before: before_state(&origin_ct),
                after: Some(to_state(current.tiling_for(col, row))),
            });
        }
    }
    crate::journal::record(
        crate::journal::Kind::Geometry {
            before: involved_before,
            after,
            regions,
        },
        format!(
            "moved {} to the {dir} sub-workspace of '{}'",
            focused.app_id, ws.name
        ),
    );

    // 4. the focus follows, and the camera centers the target cell
    ipc.request(&ipc::focus_req(focused.id))
        .map_err(|e| format!("focus: {e}"))?;
    // fit the CURRENT usable display (insets may have changed since save)
    let (ew, eh) = effective_display(out.size);
    let zoom = geometry::fit_zoom_for(target_cell, (ew, eh));
    let applied = ipc::zoom_set(ipc, zoom).map_err(|e| format!("zoom: {e}"))?;
    ipc::wait_zoom_settled(ipc, applied, 1500);
    ipc.request(&ipc::camera_req((target_cell.cx, target_cell.cy)))
        .map_err(|e| format!("camera: {e}"))?;
    Ok(format!(
        "moved {} to sub-workspace ({ncol}, {nrow}) of '{}'",
        focused.app_id, ws.name
    ))
}

/// Hop between sub-workspaces: pan+zoom to the neighboring cell of the
/// What a sub-workspace hop can do from the camera's current cell.
enum Hop {
    /// Moved to the target cell (focus and camera already written).
    Moved(String),
    /// The camera is inside this workspace, but there is no neighbor.
    Edge(String),
    /// The camera is outside every saved workspace.
    Outside,
}

/// The destination of one sub-workspace hop.
struct HopMove<'a> {
    ws: &'a store::Workspace,
    cell: Rect,
    ncol: u32,
    nrow: u32,
    dir: &'a str,
    /// Usable display size the cell should be fitted into.
    display: (f64, f64),
}

/// Mouse `back`: navigate toward the nearest screen edge (or `dir` when
/// given): step into the neighboring sub-workspace when there is one, else
/// focus the nearest window that way (wrapping inside the containing
/// space). Unlike `hop`, being outside a workspace never falls through to
/// driftwm's send-to-output — a navigation button must not move a window to
/// another monitor.
pub fn back(ipc: &mut Ipc, dir: Option<&str>) -> Result<String, String> {
    // A repeated press can land while the previous camera pan is still
    // animating. Settle first, or the "current" cell — and so the neighbor —
    // is a half-way position.
    ipc::wait_camera_settled(ipc, 600);
    let dir = match dir {
        Some(d) => {
            if !["up", "down", "left", "right"].contains(&d) {
                return Err("direction must be one of: up down left right".into());
            }
            Some(d)
        }
        None => pointer_zone(ipc)?,
    };
    // No direction: the pointer is nearest the middle of the screen, so do
    // what `mod+c` does — center the focused window's (sub)workspace.
    let Some(dir) = dir else {
        return center(ipc, false);
    };
    match try_hop(ipc, dir)? {
        Hop::Moved(msg) => Ok(msg),
        Hop::Edge(_) | Hop::Outside => nav(ipc, dir),
    }
}

/// The zone the pointer is in — `Some(dir)` for the nearest edge, `None`
/// when the middle of the screen is nearer than every edge (the `mod+c`
/// "center here" press). `driftwm msg cursor` carries the pointer's canvas
/// coords and its output; with that output's camera/zoom/size the pointer
/// maps back to output-local screen coords exactly, scaled outputs included.
/// Older replies only have global x/y, so fall back to the output layout from
/// `xrandr --query`, then to the focused output at the origin.
fn pointer_zone(ipc: &mut Ipc) -> Result<Option<&'static str>, String> {
    let reply = ipc.request(&ipc::cursor_req())?;
    let cursor = reply
        .get("Cursor")
        .ok_or("unexpected cursor reply from driftwm")?;
    let x = cursor
        .get("x")
        .and_then(serde_json::Value::as_f64)
        .ok_or("cursor reply has no x")?;
    let y = cursor
        .get("y")
        .and_then(serde_json::Value::as_f64)
        .ok_or("cursor reply has no y")?;
    let name = cursor
        .get("output")
        .and_then(serde_json::Value::as_str)
        .unwrap_or("");

    let snapshot = state::fetch(ipc)?;
    let output = snapshot
        .outputs
        .iter()
        .find(|o| o.name == name)
        .or_else(|| snapshot.active_output());
    let Some(out) = output else {
        return Err("no outputs present".into());
    };
    let size = out.size;
    let camera = out.camera;

    if let Some(canvas) = cursor.get("canvas")
        && let (Some(cx), Some(cy)) = (
            canvas.get("x").and_then(serde_json::Value::as_f64),
            canvas.get("y").and_then(serde_json::Value::as_f64),
        )
    {
        let (sx, sy) =
            screen_from_canvas((cx, cy), (camera.0, camera.1), out.zoom, (size.0, size.1));
        return Ok(nearest_zone(sx, sy, size.0, size.1));
    }

    if let Some((ox, oy, ow, oh)) = output_rect(name) {
        return Ok(nearest_zone(x - ox, y - oy, ow, oh));
    }
    Ok(nearest_zone(x, y, size.0, size.1))
}

/// Canvas (center-based, Y-up) → output-local screen coords (Y-down), using
/// the output's camera and zoom. The inverse of driftwm's own projection.
fn screen_from_canvas(
    canvas: (f64, f64),
    camera: (f64, f64),
    zoom: f64,
    size: (f64, f64),
) -> (f64, f64) {
    let (w, h) = size;
    (
        w / 2.0 + (canvas.0 - camera.0) * zoom,
        h / 2.0 - (canvas.1 - camera.1) * zoom,
    )
}

/// The nearest zone for a point in output-local coords (screen space,
/// Y-down): the closest of the four edges, or `None` when the screen center
/// is strictly closer than every edge. Ties favor the edge, so the center
/// only wins in the middle of the screen.
fn nearest_zone(x: f64, y: f64, w: f64, h: f64) -> Option<&'static str> {
    let to_center = ((x - w / 2.0).powi(2) + (y - h / 2.0).powi(2)).sqrt();
    let (dir, to_edge) = [("up", y), ("down", h - y), ("left", x), ("right", w - x)]
        .into_iter()
        .min_by(|a, b| a.1.partial_cmp(&b.1).unwrap_or(std::cmp::Ordering::Equal))
        .unwrap_or(("left", f64::INFINITY));
    if to_center < to_edge { None } else { Some(dir) }
}

/// `WxH+X+Y` for `name` from `xrandr --query` text. XWayland mirrors the
/// compositor's output layout, so this is where multi-monitor origins come
/// from without another Wayland client.
fn output_rect(name: &str) -> Option<(f64, f64, f64, f64)> {
    let out = std::process::Command::new("xrandr")
        .arg("--query")
        .output()
        .ok()?;
    if !out.status.success() {
        return None;
    }
    parse_xrandr(&String::from_utf8_lossy(&out.stdout), name)
}

fn parse_xrandr(text: &str, name: &str) -> Option<(f64, f64, f64, f64)> {
    for line in text.lines() {
        let mut tokens = line.split_whitespace();
        if tokens.next() != Some(name) {
            continue;
        }
        if !tokens.clone().any(|t| t == "connected") {
            continue;
        }
        for token in tokens {
            if let Some(rect) = parse_geometry(token) {
                return Some(rect);
            }
        }
    }
    None
}

fn parse_geometry(token: &str) -> Option<(f64, f64, f64, f64)> {
    let (size, offsets) = token.split_once('+')?;
    let (w, h) = size.split_once('x')?;
    let mut parts = offsets.split('+');
    let x: f64 = parts.next()?.parse().ok()?;
    let y: f64 = parts.next()?.parse().ok()?;
    if parts.next().is_some() {
        return None;
    }
    Some((x, y, w.parse().ok()?, h.parse().ok()?))
}

/// `hop`, but reporting *why* it could not move instead of acting on it: the
/// back button needs "at the edge" (focus a window here) and "outside every
/// workspace" (also focus a window) to share one fallback.
fn try_hop(ipc: &mut Ipc, dir: &str) -> Result<Hop, String> {
    let snapshot = state::fetch(ipc)?;
    let Some(out) = snapshot.active_output().cloned() else {
        return Ok(Hop::Outside);
    };
    let workspaces = store::load_workspaces();
    let Some(ws) = workspaces
        .iter()
        .find(|ws| ws.rect().contains_point((out.camera.0, out.camera.1)))
    else {
        return Ok(Hop::Outside);
    };
    let (cw, ch) = ws.cell_size();
    let grid = CellGrid {
        cols: ws.cols,
        rows: ws.rows,
        cell_w: cw,
        cell_h: ch,
        cx: ws.cx,
        cy: ws.cy,
    };
    let (col, row) = grid.cell_containing((out.camera.0, out.camera.1));
    let (dc, dr) = match dir {
        "up" => (0, -1),
        "down" => (0, 1),
        "left" => (-1, 0),
        _ => (1, 0),
    };
    let ncol = col as i64 + dc;
    let nrow = row as i64 + dr;
    if ncol < 0 || nrow < 0 || ncol >= ws.cols as i64 || nrow >= ws.rows as i64 {
        return Ok(Hop::Edge(ws.name.clone()));
    }
    let ncol = ncol as u32;
    let nrow = nrow as u32;
    hop_to(
        ipc,
        &snapshot,
        HopMove {
            ws,
            cell: grid.cell_rect(ncol, nrow),
            ncol,
            nrow,
            dir,
            display: effective_display(out.size),
        },
    )
    .map(Hop::Moved)
}

/// Move the camera to the cell and focus its nearest member. (The old body
/// of `hop`, now shared with `back`.)
fn hop_to(ipc: &mut Ipc, snapshot: &state::State, move_: HopMove<'_>) -> Result<String, String> {
    let HopMove {
        ws,
        cell,
        ncol,
        nrow,
        dir,
        display,
    } = move_;
    let zoom = geometry::fit_zoom_for(cell, display);
    let applied = ipc::zoom_set(ipc, zoom).map_err(|e| format!("zoom: {e}"))?;
    ipc::wait_zoom_settled(ipc, applied, 1500);

    // focus the member window nearest the target cell's center, if any —
    // its focus-pan is immediately overridden by our camera write
    let mut target = None;
    let mut best = f64::INFINITY;
    for w in snapshot
        .windows
        .iter()
        .filter(|w| !w.is_widget && !w.suspended)
    {
        if cell.contains_point((w.position.0, w.position.1)) {
            let d = (w.position.0 - cell.cx).powi(2) + (w.position.1 - cell.cy).powi(2);
            if d < best {
                best = d;
                target = Some(w);
            }
        }
    }
    if let Some(t) = target {
        ipc.request(&ipc::focus_req(t.id))
            .map_err(|e| format!("focus: {e}"))?;
    }
    ipc.request(&ipc::camera_req((cell.cx, cell.cy)))
        .map_err(|e| format!("camera: {e}"))?;
    let focus_note = target
        .map(|t| format!(", focused {}", t.app_id))
        .unwrap_or_else(|| " (empty)".into());
    Ok(format!(
        "hopped {dir} to sub-workspace ({ncol}, {nrow}) of '{ws_name}'{focus_note}",
        ws_name = ws.name
    ))
}

/// Move the camera to the neighboring sub-workspace inside the workspace
/// the camera is inside, focusing the nearest window there.
/// At the workspace's edge (no neighbor) the command says so — it never
/// leaves the box by accident. Pass-through: outside every workspace the
/// native send-to-output stands.
pub fn hop(ipc: &mut Ipc, dir: &str) -> Result<String, String> {
    let valid = ["up", "down", "left", "right"];
    if !valid.contains(&dir) {
        return Err(format!("direction must be one of: {}", valid.join(" ")));
    }
    match try_hop(ipc, dir)? {
        Hop::Moved(msg) => Ok(msg),
        Hop::Edge(name) => Ok(format!(
            "no sub-workspace to the {dir} — you're at the '{name}' edge"
        )),
        Hop::Outside => native_send_to_output(ipc, dir),
    }
}

fn native_send_to_output(ipc: &mut Ipc, dir: &str) -> Result<String, String> {
    ipc.request(&ipc::action_req(&format!("send-to-output {dir}")))
        .map_err(|e| format!("send-to-output: {e}"))?;
    Ok(format!("send-to-output {dir} (native pass-through)"))
}

fn native_center_nearest(ipc: &mut Ipc, dir: &str) -> Result<String, String> {
    ipc.request(&ipc::action_req(&format!("center-nearest {dir}")))
        .map_err(|e| format!("center-nearest: {e}"))?;
    Ok(format!("center-nearest {dir} (native pass-through)"))
}

#[cfg(test)]
mod tests {
    use super::{nearest_zone, parse_xrandr, screen_from_canvas};

    #[test]
    fn nearest_zone_picks_the_closest_side() {
        // 1920x1200 output, screen coords (Y down)
        assert_eq!(nearest_zone(960.0, 20.0, 1920.0, 1200.0), Some("up"));
        assert_eq!(nearest_zone(960.0, 1180.0, 1920.0, 1200.0), Some("down"));
        assert_eq!(nearest_zone(20.0, 600.0, 1920.0, 1200.0), Some("left"));
        assert_eq!(nearest_zone(1900.0, 600.0, 1920.0, 1200.0), Some("right"));
    }

    #[test]
    fn nearest_zone_is_center_when_the_middle_is_closest() {
        // dead center, and points off center but still nearer the middle
        // than any edge (the center zone is the inscribed circle)
        assert_eq!(nearest_zone(960.0, 600.0, 1920.0, 1200.0), None);
        assert_eq!(nearest_zone(960.0, 320.0, 1920.0, 1200.0), None);
        assert_eq!(nearest_zone(1300.0, 600.0, 1920.0, 1200.0), None);
        // ties go to the edge, so the side bands stay directional
        assert_eq!(nearest_zone(480.0, 600.0, 1920.0, 1200.0), Some("left"));
        assert_eq!(nearest_zone(960.0, 300.0, 1920.0, 1200.0), Some("up"));
    }

    #[test]
    fn nearest_zone_is_local_to_the_output() {
        // a pointer at global x=1925 on an output starting at x=1920 is 5px
        // from that output's left edge, not 1925px from the layout origin
        assert_eq!(
            nearest_zone(1925.0 - 1920.0, 600.0, 1920.0, 1200.0),
            Some("left")
        );
    }

    #[test]
    fn screen_from_canvas_inverts_the_projection() {
        // canvas == camera -> the center of the output, at any zoom
        assert_eq!(
            screen_from_canvas((100.0, 50.0), (100.0, 50.0), 2.0, (800.0, 600.0)),
            (400.0, 300.0)
        );
        // +100 canvas at zoom 2 -> +200 screen px; canvas Y-up -> screen Y-down
        assert_eq!(
            screen_from_canvas((200.0, 100.0), (100.0, 50.0), 2.0, (800.0, 600.0)),
            (600.0, 200.0)
        );
    }

    #[test]
    fn parse_xrandr_finds_the_named_output_geometry() {
        let text = "\
Screen 0: minimum 16 x 16, current 3840 x 1200, maximum 32767 x 32767
eDP-1 connected 1920x1200+0+0 (normal left inverted right x axis y axis) 300mm x 190mm
HDMI-1 connected primary 1920x1080+1920+120 (normal left inverted right x axis y axis) 500mm x 280mm
DP-1 disconnected (normal left inverted right x axis y axis)
";
        assert_eq!(
            parse_xrandr(text, "eDP-1"),
            Some((0.0, 0.0, 1920.0, 1200.0))
        );
        assert_eq!(
            parse_xrandr(text, "HDMI-1"),
            Some((1920.0, 120.0, 1920.0, 1080.0))
        );
        assert_eq!(parse_xrandr(text, "DP-1"), None);
    }
}
