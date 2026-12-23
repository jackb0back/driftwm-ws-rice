use crate::boxes;
use crate::geometry::CellGrid;
use crate::ipc::{self, Ipc};
use crate::state;
use crate::store::{self, Workspace};
use serde_json::Value;

pub fn save(ipc: &mut Ipc, name: &str) -> Result<String, String> {
    // refuse early when the store can't be written (a newer binary's file,
    // say) — BEFORE the bookmark export, so rollback never has to undo it
    store::ensure_workspaces_writable()?;
    let state = state::fetch(ipc)?;
    let out = state.active_output().ok_or("no outputs present")?.clone();
    let display = crate::store::effective_display(out.size);
    // a `cols:rows` size spec in the name — the whole argument (`2:2`) or a
    // token in it (`proj 2:3`) — fixes the grid instead of deriving it from
    // the zoom. Cells stay display-sized (D2), so the box grows to
    // cols×rows displays centered at the camera. The token is consumed as
    // geometry: a bare `2:2` auto-names the workspace.
    let size_spec = parse_size_spec(name)?;
    let mut workspaces = store::load_workspaces();
    let name = match &size_spec {
        Some((_, _, rest)) if !rest.is_empty() => {
            valid_name(rest)?;
            rest.to_string()
        }
        Some((_, _, _)) => next_auto_name(&workspaces),
        None if name.is_empty() => next_auto_name(&workspaces),
        None => {
            valid_name(name)?;
            name.to_string()
        }
    };
    let grid = match &size_spec {
        Some((cols, rows, _)) => CellGrid {
            cols: (*cols).max(1),
            rows: (*rows).max(1),
            cell_w: display.0,
            cell_h: display.1,
            cx: out.camera.0,
            cy: out.camera.1,
        },
        None => CellGrid::from_viewport((out.camera.0, out.camera.1), out.zoom, display),
    };
    let (cam_col, cam_row) = grid.cell_containing((out.camera.0, out.camera.1));
    let boxr = grid.box_rect();
    const PALETTE: [&str; 6] = [
        "#4FC3F7", "#AED581", "#FFB74D", "#CE93D8", "#F06292", "#80CBC4",
    ];
    let color = workspaces
        .iter()
        .find(|w| w.name == name)
        .and_then(|w| w.color.clone())
        .unwrap_or_else(|| PALETTE[workspaces.len() % PALETTE.len()].to_string());
    // re-saving keeps the existing tiling arrangement (per-cell seniority
    // survives a geometry refresh) and the color. A still-unmigrated
    // LEGACY workspace (empty `cells`) carries its whole-workspace fields
    // over too — dropping them here used to wipe a v1 arrangement on a
    // plain geometry refresh.
    let previous: Option<(usize, Workspace)> = workspaces
        .iter()
        .enumerate()
        .find(|(_, w)| w.name == name)
        .map(|(i, w)| (i, w.clone()));
    let (cells, order, layout, gap, ratio, params) = match &previous {
        Some((_, prev)) => (
            prev.cells.clone(),
            prev.order.clone(),
            prev.layout.clone(),
            prev.gap,
            prev.ratio,
            prev.params.clone(),
        ),
        None => (
            Vec::new(),
            Vec::new(),
            String::new(),
            store::UNSET,
            store::UNSET,
            None,
        ),
    };
    let tiling = previous.as_ref().map(|(_, w)| w.tiling).unwrap_or(false);
    let fresh = Workspace {
        name: name.clone(),
        cx: boxr.cx,
        cy: boxr.cy,
        w: boxr.w,
        h: boxr.h,
        zoom: Some(out.zoom),
        cols: grid.cols,
        rows: grid.rows,
        cam_col,
        cam_row,
        output: out.name.clone(),
        output_size: out.size,
        tiling,
        color: Some(color),
        order,
        layout,
        gap,
        ratio,
        params,
        cells,
    };

    // The bookmark export is the only fallible EXTERNAL step — do it
    // before committing anything locally, so a refusal (registry full,
    // out-of-range point) leaves the store untouched instead of a
    // half-applied save. Snapshot the bookmark's PRIOR state first: the
    // name may hold a user's manual bookmark (D5 last-write-wins), and a
    // rollback must restore exactly what was there — not blindly delete.
    let prior_bookmark: Option<(f64, f64)> =
        match ipc.request(&serde_json::json!({ "Bookmark": { "name": name } })) {
            Ok(v) => {
                let b = &v["Bookmark"];
                Some((
                    b["x"].as_f64().unwrap_or(0.0),
                    b["y"].as_f64().unwrap_or(0.0),
                ))
            }
            Err(_) => None,
        };
    ipc.request(&ipc::bookmark_set_req(&name, (boxr.cx, boxr.cy)))
        .map_err(|e| format!("bookmark export failed: {e}"))?;

    let index = previous
        .as_ref()
        .map(|(i, _)| *i)
        .unwrap_or(workspaces.len());
    workspaces.retain(|w| w.name != name);
    workspaces.push(fresh.clone());
    if let Err(e) = store::save_workspaces(&workspaces) {
        // roll the export back to the bookmark's EXACT prior state — a
        // same-named manual bookmark must survive a failed save untouched
        match prior_bookmark {
            Some((x, y)) => {
                let _ = ipc.request(&ipc::bookmark_set_req(&name, (x, y)));
            }
            None => {
                let _ = ipc.request(&ipc::bookmark_delete_req(&name));
            }
        }
        return Err(e);
    }
    crate::journal::record(
        crate::journal::Kind::WorkspaceSave {
            index,
            before: previous.map(|(_, w)| Box::new(w)),
            workspace: Box::new(fresh),
        },
        format!("saved workspace '{name}'"),
    );

    // Boxes follow the store when the config already points at the
    // generated shader; failures warn but never fail the save.
    match boxes::regen_if_active() {
        Ok(true) => {}
        Ok(false) => {}
        Err(e) => eprintln!("driftwm-ws: boxes regen skipped: {e}"),
    }

    let snapped = match &size_spec {
        Some((cols, rows, _)) => format!(" (sized {}x{})", (*cols).max(1), (*rows).max(1)),
        None if grid.cols == 1 && grid.rows == 1 => String::new(),
        None => format!(" (snapped to {}x{} cells)", grid.cols, grid.rows),
    };
    Ok(format!(
        "saved workspace '{name}' — box {:.0}x{:.0} centered at ({:.0}, {:.0}), zoom {:.2}{}, camera in cell ({}, {})",
        boxr.w, boxr.h, boxr.cx, boxr.cy, out.zoom, snapped, cam_col, cam_row
    ))
}

pub fn jump(ipc: &mut Ipc, name: &str) -> Result<String, String> {
    let ws = store::load_workspaces()
        .into_iter()
        .find(|w| w.name == name)
        .ok_or_else(|| format!("no workspace '{name}' — see `driftwm-ws workspace list`"))?;

    let state = state::fetch(ipc)?;
    let out = state.active_output().ok_or("no outputs present")?;
    // A workspace is a canvas region, so it can be framed from ANY output:
    // the box (and its cells) keep the size they were saved at, and the fit
    // zoom uses the current display. The saved output is informational —
    // only warn when that same output has changed size since the save.
    if !ws.output.is_empty() && out.name == ws.output && out.size != ws.output_size {
        eprintln!(
            "driftwm-ws: note: output '{}' is now {}x{} (cells saved for {}x{}) — re-run `workspace save {name}` to refresh the cells",
            ws.output, out.size.0, out.size.1, ws.output_size.0, ws.output_size.1
        );
    }

    // frame the ENTIRE workspace: zoom fits the whole box, camera centers
    // it — a 2x2 workspace lands at ~0.5 showing all four sub-workspaces,
    // a 1x1 lands at native. (The saved per-cell camera is kept in the
    // store for `send` targets, but jumping shows the whole box.)
    let display = crate::store::effective_display(out.size);
    let zoom = crate::geometry::fit_zoom_for(ws.rect(), display);
    // use what driftwm actually applied — the setter clamps, and waiting
    // on the requested value used to spin the whole timeout window
    let applied = ipc::zoom_set(ipc, zoom).map_err(|e| format!("zoom: {e}"))?;
    ipc::wait_zoom_settled(ipc, applied, 1500);
    ipc.request(&ipc::camera_req((ws.cx, ws.cy)))
        .map_err(|e| format!("camera: {e}"))?;
    // settle before returning: a follow-up command reads the camera to
    // pick its region, and the animated pan has a tail
    ipc::wait_camera_settled(ipc, 1500);
    Ok(format!(
        "jumped to '{name}' — framed the box {:.0}x{:.0} at zoom {:.2}",
        ws.w, ws.h, applied
    ))
}

/// Cycle workspaces by name. The "current" one is the box containing the
/// active camera; when none does, cycling starts from the first by name.
pub fn cycle(ipc: &mut Ipc, dir: i32) -> Result<String, String> {
    let state = state::fetch(ipc)?;
    let cam = state
        .active_output()
        .map(|o| o.camera)
        .ok_or("no outputs present")?;
    let (_, next) = cycle_step(&store::load_workspaces(), dir, (cam.0, cam.1))?;
    jump(ipc, &next.name)
}

pub fn list() -> Result<String, String> {
    let workspaces = store::load_workspaces();
    if workspaces.is_empty() {
        return Ok(
            "no workspaces saved — create one with `driftwm-ws workspace save <name>`".into(),
        );
    }
    let mut lines = vec![format!(
        "{:<16} {:>22}  {:>9}  {:>5}  {}",
        "name", "box center (canvas)", "size", "cells", "zoom"
    )];
    for ws in &workspaces {
        lines.push(format!(
            "{:<16} ({:>9.0}, {:>9.0})  {:>4.0}x{:<4.0}  {:>2}x{:<3}  {}",
            ws.name,
            ws.cx,
            ws.cy,
            ws.w,
            ws.h,
            ws.cols,
            ws.rows,
            ws.zoom
                .map(|z| format!("{z:.2}"))
                .unwrap_or_else(|| "—".into())
        ));
    }
    Ok(lines.join("\n"))
}

/// The dot palette for workspaces without a stored color — deterministic
/// rotation so a workspace's dot never changes color between renders.
/// Muted enough to sit on the #171717 sidebar.
pub(crate) const DOT_PALETTE: [&str; 10] = [
    "#4FC3F7", "#FFB74D", "#81C784", "#E57373", "#BA68C8", "#4DD0E1", "#AED581", "#F06292",
    "#FFD54F", "#90A4AE",
];

pub(crate) fn dot_color(index: usize, stored: Option<&str>) -> String {
    stored
        .map(|s| s.to_string())
        .unwrap_or_else(|| DOT_PALETTE[index % DOT_PALETTE.len()].to_string())
}

/// The GUI-facing workspace list for the sidebar and pallet: name, dot
/// color, box geometry and cell grid. One short-lived process per read.
pub fn list_json() -> Result<String, String> {
    let workspaces = store::load_workspaces();
    let out = workspaces_json(&workspaces);
    serde_json::to_string(&out).map_err(|e| format!("serialize workspaces: {e}"))
}

pub(crate) fn workspaces_json(workspaces: &[store::Workspace]) -> Vec<serde_json::Value> {
    workspaces
        .iter()
        .enumerate()
        .map(|(i, ws)| {
            serde_json::json!({
                "name": ws.name,
                "color": dot_color(i, ws.color.as_deref()),
                "cx": ws.cx,
                "cy": ws.cy,
                "w": ws.w,
                "h": ws.h,
                "cols": ws.cols,
                "rows": ws.rows,
                "output": ws.output,
            })
        })
        .collect()
}

pub fn remove(ipc: &mut Ipc, name: &str) -> Result<String, String> {
    let mut workspaces = store::load_workspaces();
    let Some((index, removed)) = workspaces
        .iter()
        .enumerate()
        .find(|(_, w)| w.name == name)
        .map(|(i, w)| (i, w.clone()))
    else {
        return Err(format!("no workspace '{name}'"));
    };
    workspaces.retain(|w| w.name != name);
    store::save_workspaces(&workspaces)?;
    crate::journal::record(
        crate::journal::Kind::WorkspaceRemove {
            index,
            workspace: Box::new(removed),
        },
        format!("removed workspace '{name}'"),
    );
    let _ = boxes::regen_if_active();
    // the exported bookmark goes with it — save created it
    let bookmark_gone = ipc.request(&ipc::bookmark_delete_req(name)).is_ok();
    Ok(format!(
        "removed '{name}'{}",
        if bookmark_gone {
            " (bookmark deleted)"
        } else {
            " (no bookmark to delete)"
        }
    ))
}

/// Rename a workspace. The store record, the exported bookmark and any
/// per-cell watchers all carry the name, so all three move together:
/// watchers are STOPPED (they address the workspace by name on every poll;
/// leaving them would make them write a dead name), and the bookmark keeps
/// its exact position instead of snapping to the box center.
pub fn rename(ipc: &mut Ipc, old: &str, new: &str) -> Result<String, String> {
    if old == new {
        return Ok(format!("'{old}' already has that name"));
    }
    valid_name(new)?;
    let mut workspaces = store::load_workspaces();
    let Some(index) = workspaces.iter().position(|w| w.name == old) else {
        return Err(format!(
            "no workspace '{old}' — see `driftwm-ws workspace list`"
        ));
    };
    if workspaces.iter().any(|w| w.name == new) {
        return Err(format!("a workspace named '{new}' already exists"));
    }
    let before = workspaces[index].clone();
    let mut renamed = before.clone();
    renamed.name = new.to_string();
    let mut stopped = 0usize;
    for cell in &mut renamed.cells {
        if cell.pid != 0 && crate::watch::kill_watcher_if_ours(cell.pid) {
            stopped += 1;
        }
        // never journal a pid: the watcher is gone and the number may be
        // reused by an unrelated process after a restart
        cell.pid = 0;
    }
    let mut before = before;
    for cell in &mut before.cells {
        cell.pid = 0;
    }

    // Keep the bookmark where it was: a user may have moved it without
    // moving the box. Fall back to the box center — what `save` exported
    // for a workspace without a bookmark.
    let prior = ipc
        .request(&ipc::bookmark_get_req(old))
        .ok()
        .and_then(|v| v.get("Bookmark").cloned())
        .and_then(|v| bookmark_point(&v));
    let (bx, by) = prior.unwrap_or((renamed.cx, renamed.cy));
    // mirror `save`: export first, then commit the store, and undo the
    // export if the store refuses — no bookmark for a record that failed
    // to save
    if ipc.request(&ipc::bookmark_set_req(new, (bx, by))).is_err() {
        eprintln!("driftwm-ws: bookmark export for '{new}' failed (workspace still renamed)");
    }
    workspaces[index] = renamed.clone();
    if let Err(e) = store::save_workspaces(&workspaces) {
        let _ = ipc.request(&ipc::bookmark_delete_req(new));
        return Err(e);
    }
    let _ = ipc.request(&ipc::bookmark_delete_req(old));
    crate::journal::record(
        crate::journal::Kind::WorkspaceRename {
            index,
            before: Box::new(before),
            after: Box::new(renamed),
        },
        format!("renamed workspace '{old}' to '{new}'"),
    );
    match boxes::regen_if_active() {
        Ok(_) => {}
        Err(e) => eprintln!("driftwm-ws: boxes regen skipped: {e}"),
    }
    Ok(format!(
        "renamed '{old}' to '{new}'{}{}",
        if stopped == 0 {
            String::new()
        } else {
            format!(" — stopped {stopped} tiling watcher(s); run `tile auto` to restart")
        },
        if prior.is_none() {
            " — no bookmark to move"
        } else {
            ""
        }
    ))
}

/// Set (or clear) a workspace's dot/outline color. `None` returns the
/// workspace to the deterministic palette rotation (`dot_color`), which is
/// also what the canvas labels and the tool panel render.
pub fn set_color(name: &str, raw: Option<&str>) -> Result<String, String> {
    let color = match raw {
        None | Some("none") | Some("auto") | Some("default") => None,
        Some(hex) => {
            crate::parse_hex(hex)?; // validates #RRGGBB, good error text
            Some(hex.to_string())
        }
    };
    let mut workspaces = store::load_workspaces();
    let Some(ws) = workspaces.iter_mut().find(|w| w.name == name) else {
        return Err(format!(
            "no workspace '{name}' — see `driftwm-ws workspace list`"
        ));
    };
    if ws.color == color {
        return Ok(match color {
            Some(_) => format!("'{name}' already has that color"),
            None => format!("'{name}' already uses the automatic palette"),
        });
    }
    let before = ws.color.clone();
    ws.color = color.clone();
    store::save_workspaces(&workspaces)?;
    crate::journal::record(
        crate::journal::Kind::WorkspaceColor {
            name: name.to_string(),
            before,
            after: color.clone(),
        },
        match &color {
            Some(c) => format!("recolored workspace '{name}' to {c}"),
            None => format!("reset workspace '{name}' to the automatic color"),
        },
    );
    match boxes::regen_if_active() {
        Ok(_) => {}
        Err(e) => eprintln!("driftwm-ws: boxes regen skipped: {e}"),
    }
    match color {
        Some(c) => Ok(format!("colored '{name}' {c}")),
        None => Ok(format!("'{name}' back on the automatic palette")),
    }
}

/// Move the focused window — or its whole geometric cluster — into the
/// target workspace's saved camera cell, preserving relative offsets.
/// `next`/`prev` cycle the target the same way `jump next|prev` does;
/// a leading `=` (`=next`) addresses a workspace literally, escaping the
/// cycling names. `only` sends that window id instead of the focused one
/// (the minimap's right-click menu must not steal focus).
pub fn send(
    ipc: &mut Ipc,
    raw_name: &str,
    cluster: bool,
    gap: f64,
    only: Option<u64>,
) -> Result<String, String> {
    let workspaces = store::load_workspaces();
    let name = raw_name.strip_prefix('=').unwrap_or(raw_name);
    let target = match name {
        "next" | "prev" => {
            let cam_state = state::fetch(ipc)?;
            let cam = cam_state
                .active_output()
                .map(|o| o.camera)
                .ok_or("no outputs present")?;
            cycle_step(
                &workspaces,
                if name == "next" { 1 } else { -1 },
                (cam.0, cam.1),
            )?
            .1
        }
        _ => workspaces
            .iter()
            .find(|w| w.name == name)
            .ok_or_else(|| format!("no workspace '{name}' — see `driftwm-ws workspace list`"))?
            .clone(),
    };
    let state = state::fetch(ipc)?;
    let focused: &crate::state::Window = match only {
        Some(id) => state
            .windows
            .iter()
            .find(|w| w.id == id)
            .ok_or_else(|| format!("no window with id {id}"))?,
        None => state.focused().ok_or("nothing is focused")?,
    };
    if focused.is_widget || focused.suspended {
        return Err("the focused window can't be sent".into());
    }

    let members: Vec<&crate::state::Window> = if cluster {
        state.cluster_of(focused.id, gap)
    } else {
        vec![focused]
    };
    // journal the batch: before-geometry of every member
    let before: Vec<crate::journal::Geo> = members
        .iter()
        .map(|m| crate::journal::Geo {
            id: m.id,
            x: m.position.0,
            y: m.position.1,
            w: m.size.0,
            h: m.size.1,
        })
        .collect();

    let (cw, ch) = target.cell_size();
    // the saved camera cell can point outside the grid after a resize —
    // clamp it, or windows land beyond the box
    let cam_col = target.cam_col.min(target.cols.max(1) - 1);
    let cam_row = target.cam_row.min(target.rows.max(1) - 1);
    let dest = stored_grid(&target, cw, ch).cell_rect(cam_col, cam_row);
    let anchor = focused.rect();
    let dx = dest.cx - anchor.cx;
    let dy = dest.cy - anchor.cy;

    let mut sent = 0usize;
    for m in &members {
        match ipc.request(&ipc::move_req(m.id, (m.position.0 + dx, m.position.1 + dy))) {
            Ok(_) => sent += 1,
            Err(e) => eprintln!("driftwm-ws: move {} ({}): {e}", m.id, m.app_id),
        }
    }
    if sent == 0 {
        return Err(
            "driftwm refused every move (are the windows pinned or grabbing?) — nothing was sent"
                .into(),
        );
    }

    // journal: read back where the members actually are now. The readback
    // is AUXILIARY — a fetch failure must not turn a completed send into
    // exit code 1 (the core effect already happened), so it degrades to
    // skipping the journal entry with a warning.
    let after: Vec<crate::journal::Geo> = match state::fetch(ipc) {
        Ok(after_state) => before
            .iter()
            .filter_map(|g| {
                after_state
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
            .collect(),
        Err(e) => {
            eprintln!("driftwm-ws: send journal readback skipped: {e}");
            Vec::new()
        }
    };
    if !after.is_empty() {
        crate::journal::record(
            crate::journal::Kind::Geometry {
                before,
                after,
                regions: Vec::new(),
            },
            format!(
                "sent {} window(s) to '{}`s cell ({cam_col}, {cam_row})",
                members.len(),
                target.name
            ),
        );
    }
    Ok(format!(
        "sent {} window(s) to '{}' cell ({}, {}) — camera untouched, jump there to see them",
        members.len(),
        target.name,
        cam_col,
        cam_row
    ))
}

/// The workspace a cycle step lands on: the successor of the box containing
/// the camera; when no box contains it, `next` starts from the first by
/// name and `prev` from the last. Cycling is BY NAME (plan §5.1) — store
/// insertion order made removal+re-add shuffle the cycle.
fn cycle_step(
    workspaces: &[Workspace],
    dir: i32,
    cam: (f64, f64),
) -> Result<(usize, Workspace), String> {
    if workspaces.is_empty() {
        return Err("no workspaces saved — create one with `workspace save <name>`".into());
    }
    let mut sorted: Vec<&Workspace> = workspaces.iter().collect();
    sorted.sort_by(|a, b| a.name.cmp(&b.name));
    let current_idx = sorted
        .iter()
        .position(|w| w.rect().contains_point(cam))
        .unwrap_or(if dir < 0 { sorted.len() } else { usize::MAX });
    let next_idx = (current_idx as i64 + dir as i64).rem_euclid(sorted.len() as i64) as usize;
    Ok((next_idx, sorted[next_idx].clone()))
}

/// First free `ws<N>` — auto-named saves need no name argument, which is
/// what makes workspace creation key-bindable.
fn next_auto_name(workspaces: &[Workspace]) -> String {
    let taken: std::collections::HashSet<&str> =
        workspaces.iter().map(|w| w.name.as_str()).collect();
    (1..)
        .map(|i| format!("ws{i}"))
        .find(|n| !taken.contains(n.as_str()))
        .unwrap()
}

/// The stored box rebuilt as the grid it was saved against.
fn stored_grid(ws: &Workspace, cell_w: f64, cell_h: f64) -> CellGrid {
    CellGrid {
        cols: ws.cols,
        rows: ws.rows,
        cell_w,
        cell_h,
        cx: ws.cx,
        cy: ws.cy,
    }
}

/// Change a workspace's cell grid: `w`/`h` recompute from the cell size,
/// keeping the box center. The saved camera cell is clamped to the new
/// grid (a 3x3→1x1 resize used to leave `send` targeting a cell outside
/// the box). The outline's grid lines follow automatically.
/// Move a workspace box — and every window inside it — so the box center
/// lands on `target`. `None` means "here": the active output's camera, the
/// same convention as `workspace save` and `scratch on`.
///
/// Contents = every tileable window intersecting the box (tiled members
/// and floaters alike); they all translate by the same delta, so the
/// arrangement inside survives intact. Pinned or refusing windows stay
/// behind and are reported. Suspended stand-ins don't move — relaunching
/// one later lands outside the box, where the cell watcher won't adopt it.
pub fn move_to(ipc: &mut Ipc, name: &str, target: Option<(f64, f64)>) -> Result<String, String> {
    let state = state::fetch(ipc)?;
    let out = state.active_output().ok_or("no outputs present")?.clone();
    let target = target.unwrap_or((out.camera.0, out.camera.1));

    let mut workspaces = store::load_workspaces();
    let Some(ws) = workspaces.iter().find(|w| w.name == name).cloned() else {
        return Err(format!(
            "no workspace '{name}' — see `driftwm-ws workspace list`"
        ));
    };
    let dx = target.0 - ws.cx;
    let dy = target.1 - ws.cy;
    if dx.abs() < 0.5 && dy.abs() < 0.5 {
        return Ok(format!("'{name}' is already here"));
    }

    // contents: tileable windows intersecting the PRE-move box
    let movers = state.tileable_in(&ws.rect());
    let geo = |w: &crate::state::Window, d: (f64, f64)| crate::journal::Geo {
        id: w.id,
        x: w.position.0 + d.0,
        y: w.position.1 + d.1,
        w: w.size.0,
        h: w.size.1,
    };
    let windows_before: Vec<crate::journal::Geo> =
        movers.iter().map(|w| geo(w, (0.0, 0.0))).collect();
    let windows_after: Vec<crate::journal::Geo> = movers.iter().map(|w| geo(w, (dx, dy))).collect();

    // translate the contents — per-window errors keep going; a total
    // refusal (pinned/grabbing) fails the move without touching anything
    let mut moved = 0usize;
    let mut refused: Vec<u64> = Vec::new();
    for w in &movers {
        match ipc.request(&ipc::move_req(w.id, (w.position.0 + dx, w.position.1 + dy))) {
            Ok(_) => moved += 1,
            Err(e) => {
                eprintln!("driftwm-ws: move {} ({}): {e}", w.id, w.app_id);
                refused.push(w.id);
            }
        }
    }
    if !movers.is_empty() && moved == 0 {
        return Err(
            "driftwm refused every move (windows pinned or grabbing?) — nothing was moved".into(),
        );
    }

    let center_after = target;
    let center_before = (ws.cx, ws.cy);
    let box_after = crate::geometry::Rect::new(target.0, target.1, ws.w, ws.h);
    if let Some(ws) = workspaces.iter_mut().find(|w| w.name == name) {
        ws.cx = target.0;
        ws.cy = target.1;
    }
    if let Err(e) = store::save_workspaces(&workspaces) {
        // the store committed nothing — put the windows back
        for w in &movers {
            let _ = ipc.request(&ipc::move_req(w.id, (w.position.0, w.position.1)));
        }
        return Err(e);
    }
    let _ = ipc.request(&ipc::bookmark_set_req(name, center_after));
    crate::journal::record(
        crate::journal::Kind::WorkspaceMove {
            name: name.to_string(),
            center_before,
            center_after,
            windows_before,
            windows_after,
        },
        format!("moved workspace '{name}'"),
    );
    match boxes::regen_if_active() {
        Ok(_) => {}
        Err(e) => eprintln!("driftwm-ws: boxes regen skipped: {e}"),
    }
    Ok(format!(
        "moved '{name}' to ({:.0}, {:.0}) — box now {:.0}x{:.0} at that point; {} window(s) came along{}",
        center_after.0,
        center_after.1,
        box_after.w,
        box_after.h,
        moved,
        if refused.is_empty() {
            String::new()
        } else {
            format!(", {} stayed behind (pinned or refusing)", refused.len())
        }
    ))
}

pub fn resize(name: &str, cols: u32, rows: u32) -> Result<String, String> {
    let mut workspaces = store::load_workspaces();
    let Some(ws) = workspaces.iter_mut().find(|w| w.name == name) else {
        return Err(format!("no workspace '{name}'"));
    };
    // capture BEFORE mutating — the old code snapshotted after the change,
    // making every workspace-resize undo a no-op
    let before_dims = crate::journal::Dims {
        w: ws.w,
        h: ws.h,
        cols: ws.cols,
        rows: ws.rows,
        cam_col: ws.cam_col,
        cam_row: ws.cam_row,
    };
    let (cw, ch) = ws.cell_size();
    ws.cols = cols.max(1);
    ws.rows = rows.max(1);
    ws.w = cw * ws.cols as f64;
    ws.h = ch * ws.rows as f64;
    ws.cam_col = ws.cam_col.min(ws.cols - 1);
    ws.cam_row = ws.cam_row.min(ws.rows - 1);
    let after_dims = crate::journal::Dims {
        w: ws.w,
        h: ws.h,
        cols: ws.cols,
        rows: ws.rows,
        cam_col: ws.cam_col,
        cam_row: ws.cam_row,
    };
    let (w_done, h_done, c_done, r_done) = (ws.w, ws.h, ws.cols, ws.rows);
    store::save_workspaces(&workspaces)?;
    crate::journal::record(
        crate::journal::Kind::WorkspaceResize {
            name: name.to_string(),
            before: before_dims,
            after: after_dims,
        },
        format!("resized '{name}' to {c_done}x{r_done}"),
    );
    let _ = boxes::regen_if_active();
    Ok(format!(
        "resized '{name}' to {c_done}x{r_done} cells — box {w_done:.0}x{h_done:.0}"
    ))
}

/// A `cols:rows` size spec in a save name: the whole string (`2:2`) or one
/// whitespace-separated token in it (`proj 2:3`). Returns the grid size and
/// the name with the spec token removed (empty for a whole-string spec —
/// the caller auto-names). A spec-shaped token whose numbers don't parse
/// (`99999999999:2`, `2:`) is an Err, not a name — the user clearly meant
/// the size syntax; anything else (no colon, `1:2:3`, `1:x`) is just a
/// name and lands in [`valid_name`]'s charset check.
fn parse_size_spec(name: &str) -> Result<Option<(u32, u32, String)>, String> {
    fn spec_shape(t: &str) -> Option<(&str, &str)> {
        if !t.contains(':')
            || !t.chars().all(|c| c.is_ascii_digit() || c == ':')
            || t.matches(':').count() != 1
        {
            return None;
        }
        t.split_once(':')
    }
    let parse_halves = |a: &str, b: &str| -> Result<(u32, u32), String> {
        if a.is_empty() || b.is_empty() {
            return Err(format!("size spec '{a}:{b}' needs two numbers, like 2:3"));
        }
        let c = a
            .parse::<u32>()
            .map_err(|_| format!("size spec '{a}:{b}': '{a}' is too large"))?;
        let r = b
            .parse::<u32>()
            .map_err(|_| format!("size spec '{a}:{b}': '{b}' is too large"))?;
        Ok((c, r))
    };

    let trimmed = name.trim();
    if let Some((a, b)) = spec_shape(trimmed) {
        let (cols, rows) = parse_halves(a, b)?;
        return Ok(Some((cols, rows, String::new())));
    }
    let mut rest: Vec<&str> = Vec::new();
    for (i, token) in trimmed.split_whitespace().enumerate() {
        if let Some((a, b)) = spec_shape(token) {
            let (cols, rows) = parse_halves(a, b)?;
            // the name is everything except the spec token: tokens before
            // it (already scanned) plus the ones after it
            rest.extend(trimmed.split_whitespace().skip(i + 1));
            let remainder = rest.join(" ");
            return Ok(Some((cols, rows, remainder)));
        }
        rest.push(token);
    }
    Ok(None)
}

/// A bookmark position from driftwm's get reply — `{"x", "y"}` today, with
/// the `[x, y]` spelling accepted too (the list shape).
fn bookmark_point(value: &Value) -> Option<(f64, f64)> {
    if let Some(arr) = value.as_array() {
        return Some((arr.first()?.as_f64()?, arr.get(1)?.as_f64()?));
    }
    Some((value.get("x")?.as_f64()?, value.get("y")?.as_f64()?))
}

fn valid_name(name: &str) -> Result<(), String> {
    if name.is_empty()
        || !name
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || c == '-' || c == '_')
    {
        return Err("workspace names may contain only letters, digits, '-' and '_'".into());
    }
    // these names are reserved for cycling (`jump next|prev`, `send next`)
    if name == "next" || name == "prev" {
        return Err("the names 'next' and 'prev' are reserved for cycling".into());
    }
    // driftwm's bookmark registry refuses names past 256 bytes — reject at
    // save time instead of failing the export after the store committed
    if name.len() > 256 {
        return Err("workspace names are at most 256 bytes (the bookmark export limit)".into());
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::state::Pos;

    #[test]
    fn size_specs_parse_from_whole_and_token_names() {
        // whole-string spec: empty remainder (auto-name)
        assert_eq!(parse_size_spec("2:2").unwrap(), Some((2, 2, String::new())));
        // token spec: the rest is the name
        assert_eq!(
            parse_size_spec("proj 2:3").unwrap(),
            Some((2, 3, "proj".into()))
        );
        // token anywhere, spacing normalized
        assert_eq!(
            parse_size_spec("  my proj   1:4  ").unwrap(),
            Some((1, 4, "my proj".into()))
        );
        // not a spec at all
        assert_eq!(parse_size_spec("proj").unwrap(), None);
        assert_eq!(parse_size_spec("2x3").unwrap(), None);
        assert_eq!(parse_size_spec("1:2:3").unwrap(), None);
        assert_eq!(parse_size_spec("1:x").unwrap(), None);
        assert_eq!(parse_size_spec("").unwrap(), None);
        // spec-shaped but broken → helpful errors, not charset errors
        assert!(parse_size_spec("2:").is_err());
        assert!(parse_size_spec(":3").is_err());
        assert!(parse_size_spec("99999999999:2").is_err());
        // zero clamps to 1 like `workspace resize`
        assert_eq!(parse_size_spec("0:5").unwrap(), Some((0, 5, String::new())));
    }

    #[test]
    fn size_spec_clamps_to_display_sized_cells() {
        // 1:2 → box is 1 display wide and 2 tall, centered at the camera
        let grid = CellGrid {
            cols: 1,
            rows: 2,
            cell_w: 1920.0,
            cell_h: 1108.0,
            cx: 100.0,
            cy: 200.0,
        };
        let b = grid.box_rect();
        assert_eq!(b.w, 1920.0);
        assert_eq!(b.h, 2216.0);
        assert_eq!(b.cx, 100.0);
    }

    fn ws(name: &str, cx: f64, cy: f64) -> Workspace {
        Workspace {
            name: name.into(),
            cx,
            cy,
            w: 100.0,
            h: 100.0,
            zoom: None,
            cols: 1,
            rows: 1,
            cam_col: 0,
            cam_row: 0,
            output: String::new(),
            output_size: Pos(0.0, 0.0),
            tiling: false,
            color: None,
            order: Vec::new(),
            layout: String::new(),
            gap: 0.0,
            ratio: 0.0,
            params: None,
            cells: Vec::new(),
        }
    }

    #[test]
    fn auto_names_skip_taken_ones() {
        let mut wss = vec![ws("ws1", 0.0, 0.0), ws("ws3", 500.0, 0.0)];
        assert_eq!(next_auto_name(&wss), "ws2");
        wss.push(ws("ws2", 900.0, 0.0));
        assert_eq!(next_auto_name(&wss), "ws4");
    }

    #[test]
    fn cycle_steps_through_the_containing_box() {
        let wss = [ws("a", 0.0, 0.0), ws("b", 500.0, 0.0), ws("c", 1000.0, 0.0)];
        let (_, next) = cycle_step(&wss, 1, (0.0, 0.0)).unwrap(); // inside 'a'
        assert_eq!(next.name, "b");
        let (_, prev) = cycle_step(&wss, -1, (0.0, 0.0)).unwrap();
        assert_eq!(prev.name, "c");
    }

    #[test]
    fn cycle_wraps_and_falls_back_by_name_order() {
        let wss = [ws("a", 0.0, 0.0), ws("b", 500.0, 0.0)];
        let (_, next) = cycle_step(&wss, 1, (9000.0, 0.0)).unwrap(); // outside everything
        assert_eq!(next.name, "a");
        let (_, last) = cycle_step(&wss, -1, (9000.0, 0.0)).unwrap();
        assert_eq!(last.name, "b");
        let (_, wrapped) = cycle_step(&wss, 1, (500.0, 0.0)).unwrap(); // inside 'b' → wraps to 'a'
        assert_eq!(wrapped.name, "a");
    }

    #[test]
    fn cycle_is_by_name_regardless_of_store_order() {
        // insertion order: c first — cycling must still follow names
        let wss = [ws("c", 0.0, 0.0), ws("a", 500.0, 0.0), ws("b", 9000.0, 0.0)];
        let (_, next) = cycle_step(&wss, 1, (0.0, 0.0)).unwrap(); // inside 'c'
        assert_eq!(
            next.name, "a",
            "next after the last name wraps to the first"
        );
        let (_, next) = cycle_step(&wss, 1, (500.0, 0.0)).unwrap(); // inside 'a'
        assert_eq!(next.name, "b");
        let (_, prev) = cycle_step(&wss, -1, (500.0, 0.0)).unwrap(); // inside 'a'
        assert_eq!(prev.name, "c");
    }

    #[test]
    fn set_color_validates_the_hex_form() {
        // set_color validates BEFORE touching the store, so a bad hex fails
        // with a helpful error and never writes — no IPC or config dir
        // needed for these
        assert!(super::set_color("no-such-ws", Some("#GGGGGG")).is_err());
        assert!(super::set_color("no-such-ws", Some("red")).is_err());
        assert!(super::set_color("no-such-ws", Some("#F00")).is_err());
        // accepted spellings get past validation (and then fail on the
        // missing workspace, since the test env has none)
        assert!(
            super::set_color("no-such-ws", Some("#FF0000"))
                .err()
                .is_some_and(|e| e.contains("no workspace"))
        );
        assert!(
            super::set_color("no-such-ws", Some("none"))
                .err()
                .is_some_and(|e| e.contains("no workspace"))
        );
    }

    #[test]
    fn reserved_cycling_names_are_rejected() {
        assert!(valid_name("next").is_err());
        assert!(valid_name("prev").is_err());
        assert!(valid_name("work").is_ok());
        assert!(valid_name(&"x".repeat(257)).is_err());
        assert!(valid_name(&"x".repeat(256)).is_ok());
    }
}
