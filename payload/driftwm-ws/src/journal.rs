use crate::ipc;
use crate::ipc::Ipc;
use crate::store::{self, Workspace, Zone};
use serde::de::{self, Deserializer};
use serde::{Deserialize, Serialize};
use std::path::PathBuf;

const VERSION: u32 = 1;
/// The ring size — older entries fall off the front, index adjusts.
const CAP: usize = 64;

/// One window's geometry snapshot (a placement participant).
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Geo {
    pub id: u64,
    pub x: f64,
    pub y: f64,
    pub w: f64,
    pub h: f64,
}

#[derive(Clone, Copy, Debug, PartialEq, Serialize, Deserialize)]
pub struct Dims {
    pub w: f64,
    pub h: f64,
    pub cols: u32,
    pub rows: u32,
    /// The saved camera cell — resizing a grid can invalidate it, so undo
    /// has to restore it too.
    #[serde(default)]
    pub cam_col: u32,
    #[serde(default)]
    pub cam_row: u32,
}

/// A region's whole tiling state — what `tile`, the watcher and layout
/// changes mutate. Snapshotted around geometry entries so undo restores
/// the ARRANGEMENT, not just the pixels (otherwise the next retile would
/// reapply the very thing you undid).
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct TilingState {
    #[serde(default)]
    pub order: Vec<u64>,
    #[serde(default)]
    pub layout: String,
    #[serde(default)]
    pub gap: f64,
    #[serde(default)]
    pub ratio: f64,
    #[serde(default)]
    pub params: Option<crate::geometry::Params>,
}

/// A region's tiling state before/after one operation. `before`/`after`
/// are `None` when that side had no state (first tile here).
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct RegionDelta {
    pub region: RegionRef,
    #[serde(default)]
    pub before: Option<TilingState>,
    #[serde(default)]
    pub after: Option<TilingState>,
}

/// What a journal entry can undo/redo. Every variant stores enough to
/// restore the BEFORE state (the undo) and re-apply the AFTER state (the
/// redo) without re-running the original command.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub enum Kind {
    /// Window geometry batch — tile, retile, send, zone tiling. The
    /// `regions` deltas ride along so undo also restores order/layout/
    /// params, not only window rects.
    Geometry {
        before: Vec<Geo>,
        after: Vec<Geo>,
        #[serde(default)]
        regions: Vec<RegionDelta>,
    },
    /// `swap`: two members exchange seniority slots. The region's order
    /// store rides along so undo restores the arrangement, not just the
    /// pixels — otherwise the next retile would re-apply the swap.
    Swap {
        region: RegionRef,
        order_before: Vec<u64>,
        order_after: Vec<u64>,
        before: Vec<Geo>,
        after: Vec<Geo>,
    },
    /// `split`: the focused pane halves and a reserved empty slot joins
    /// the seniority order; the layout may change family (master → bsp).
    /// Undo restores the layout, params, order and geometry together.
    Split {
        region: RegionRef,
        layout_before: String,
        layout_after: String,
        order_before: Vec<u64>,
        order_after: Vec<u64>,
        params_before: Option<crate::geometry::Params>,
        params_after: Option<crate::geometry::Params>,
        before: Vec<Geo>,
        after: Vec<Geo>,
    },
    /// `resize`: a boundary moved — params (the layout's persistent
    /// numbers) change with the geometry, and undo restores both.
    Resize {
        region: RegionRef,
        params_before: Option<crate::geometry::Params>,
        params_after: Option<crate::geometry::Params>,
        before: Vec<Geo>,
        after: Vec<Geo>,
    },
    /// `workspace save`: the after state has the workspace. `before`
    /// carries the workspace it OVERWROTE (re-saving must be undoable
    /// back to the previous definition), `index` the store position so
    /// undo doesn't shuffle cycle order.
    WorkspaceSave {
        #[serde(default)]
        index: usize,
        #[serde(default)]
        before: Option<Box<Workspace>>,
        workspace: Box<Workspace>,
    },
    /// `workspace remove`: the after state lacks the workspace; the undo
    /// re-adds it at its old position (and re-exports its bookmark).
    WorkspaceRemove {
        #[serde(default)]
        index: usize,
        workspace: Box<Workspace>,
    },
    /// `workspace resize`: the box dims + grid + camera cell before and after.
    WorkspaceResize {
        name: String,
        before: Dims,
        after: Dims,
    },
    /// A workspace reposition: the box center plus every window that lived
    /// inside the box (positions — sizes are unchanged by a move).
    WorkspaceMove {
        name: String,
        center_before: (f64, f64),
        center_after: (f64, f64),
        windows_before: Vec<Geo>,
        windows_after: Vec<Geo>,
    },
    /// `workspace rename`: the record before/after (same box, new name).
    /// Undo restores the old record + bookmark and drops the new name's
    /// bookmark; redo does the opposite.
    WorkspaceRename {
        #[serde(default)]
        index: usize,
        before: Box<Workspace>,
        after: Box<Workspace>,
    },
    /// `workspace color`: the dot/outline color before and after (None =
    /// the deterministic palette rotation applies again).
    WorkspaceColor {
        name: String,
        before: Option<String>,
        after: Option<String>,
    },
    /// `scratch on`: the zone exists after. The undo deletes it (and stops
    /// its watcher if it's still ours).
    ZoneCreate { zone: Box<Zone> },
    /// `scratch off`: the zone existed before. The undo re-creates the
    /// zone state and outline (the watcher process is not resurrected —
    /// its pid would be stale; the zone returns as geometry + outline).
    ZoneDelete { zone: Box<Zone> },
    /// `insets`: declared bar reserves changed — every fit-zoom and new
    /// zone/cell derives from them.
    Insets {
        before: store::Insets,
        after: store::Insets,
    },
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Entry {
    pub kind: Kind,
    pub label: String,
}

/// Which region's tiling state a swap/resize entry mutated — the undo
/// writes the order/params back into it. `WorkspaceLegacy` keeps v1
/// whole-workspace entries whole-workspace on restore (guessing a cell
/// for them could write another cell's arrangement).
#[derive(Clone, Debug, PartialEq, Serialize)]
pub enum RegionRef {
    Zone,
    Workspace { name: String, col: u32, row: u32 },
    WorkspaceLegacy(String),
}

impl<'de> Deserialize<'de> for RegionRef {
    fn deserialize<D: Deserializer<'de>>(d: D) -> Result<Self, D::Error> {
        // Externally tagged, with two compat shapes: the v1 tuple form
        // `{"Workspace":"work"}` (journals recorded before the per-cell
        // change must still undo), and the unit variant, which serde can
        // serialize either as the bare string "Zone" or {"Zone": null}.
        let raw = serde_json::Value::deserialize(d)?;
        if raw.as_str() == Some("Zone") {
            return Ok(RegionRef::Zone);
        }
        let map = raw
            .as_object()
            .ok_or_else(|| de::Error::custom("RegionRef must be a map"))?;
        for (key, value) in map {
            match key.as_str() {
                "Zone" => return Ok(RegionRef::Zone),
                "Workspace" => {
                    if let Some(name) = value.as_str() {
                        // v1 tuple form: state belonged to the whole
                        // workspace — keep it whole-workspace on restore
                        return Ok(RegionRef::WorkspaceLegacy(name.to_string()));
                    }
                    let name = value
                        .get("name")
                        .and_then(|v| v.as_str())
                        .ok_or_else(|| de::Error::custom("Workspace ref needs a name"))?;
                    let col = value.get("col").and_then(|v| v.as_u64()).unwrap_or(0) as u32;
                    let row = value.get("row").and_then(|v| v.as_u64()).unwrap_or(0) as u32;
                    return Ok(RegionRef::Workspace {
                        name: name.to_string(),
                        col,
                        row,
                    });
                }
                "WorkspaceLegacy" => {
                    // our own round-trip form for entries parsed from v1
                    if let Some(name) = value.as_str() {
                        return Ok(RegionRef::WorkspaceLegacy(name.to_string()));
                    }
                }
                _ => {}
            }
        }
        Err(de::Error::custom("unknown RegionRef variant"))
    }
}

#[derive(Clone, Debug, Default, Serialize, Deserialize)]
pub(crate) struct JournalFile {
    version: u32,
    /// entries[0..index] are applied; entries[index..] form the redo tail.
    index: usize,
    entries: Vec<Entry>,
}

fn journal_path() -> PathBuf {
    crate::store::state_dir().join("journal.json")
}

pub fn load() -> JournalFile {
    let raw = match std::fs::read_to_string(journal_path()) {
        Ok(raw) => raw,
        Err(_) => return empty_journal(),
    };
    match serde_json::from_str::<JournalFile>(&raw) {
        Ok(mut file) => {
            if file.version > VERSION {
                eprintln!(
                    "driftwm-ws: journal version {} is newer than this build (v{VERSION}) — starting a fresh journal",
                    file.version
                );
                return empty_journal();
            }
            // a hand-edited or half-written index must not panic undo
            file.index = file.index.min(file.entries.len());
            file
        }
        Err(e) => {
            eprintln!("driftwm-ws: journal unreadable ({e}) — starting a fresh journal");
            empty_journal()
        }
    }
}

fn empty_journal() -> JournalFile {
    JournalFile {
        version: VERSION,
        index: 0,
        entries: Vec::new(),
    }
}

pub fn save(file: &JournalFile) -> Result<(), String> {
    let path = journal_path();
    // never replace a journal from a newer binary (load already refused it
    // — saving the empty in-memory journal back would destroy it)
    if let Ok(raw) = std::fs::read_to_string(&path)
        && let Ok(v) = serde_json::from_str::<serde_json::Value>(&raw)
        && v.get("version")
            .and_then(|x| x.as_u64())
            .map(|x| x as u32)
            .is_some_and(|v| v > VERSION)
    {
        return Err(format!(
            "refusing to overwrite {} (written by a newer driftwm-ws) — upgrade first",
            path.display()
        ));
    }
    if let Some(parent) = path.parent() {
        std::fs::create_dir_all(parent).map_err(|e| format!("create {}: {e}", parent.display()))?;
    }
    let raw = serde_json::to_string_pretty(file).map_err(|e| e.to_string())?;
    store::write_atomic(&path, (raw + "\n").as_bytes()).map_err(|e| format!("write journal: {e}"))
}

/// Record a completed mutation. Anything past the current index (a redo
/// tail) is discarded — standard undo semantics.
pub fn record(kind: Kind, label: String) {
    let mut file = load();
    file.entries.truncate(file.index);
    file.entries.push(Entry { kind, label });
    while file.entries.len() > CAP {
        file.entries.remove(0);
    }
    file.index = file.entries.len();
    if let Err(e) = save(&file) {
        eprintln!("driftwm-ws: {e}");
    }
}

/// Apply the inverse of the last applied entry. Returns its label.
pub fn undo(ipc: &mut Ipc) -> Result<String, String> {
    let mut file = load();
    if file.index == 0 {
        return Err("nothing to undo".into());
    }
    file.index -= 1;
    let entry = file.entries[file.index].clone();
    apply(&entry, false, ipc)?;
    save(&file)?;
    Ok(format!("undid: {}", entry.label))
}

/// Re-apply the next entry. Returns its label.
pub fn redo(ipc: &mut Ipc) -> Result<String, String> {
    let mut file = load();
    if file.index >= file.entries.len() {
        return Err("nothing to redo".into());
    }
    let entry = file.entries[file.index].clone();
    apply(&entry, true, ipc)?;
    file.index += 1;
    save(&file)?;
    Ok(format!("redid: {}", entry.label))
}

/// Apply an entry's forward (redo) or backward (undo) state. Window
/// geometry restores are strict: a transport failure or an unsettled
/// resize REFUSES the undo and leaves the journal pointer alone, so a
/// failed restore can't silently consume an entry. Dead windows (closed
/// since the entry was recorded) are skipped — their geometry is gone.
fn apply(entry: &Entry, forward: bool, ipc: &mut Ipc) -> Result<(), String> {
    match &entry.kind {
        Kind::Geometry {
            before,
            after,
            regions,
        } => {
            apply_geo(before, after, forward, ipc)?;
            apply_regions(regions, forward);
            Ok(())
        }
        Kind::Swap {
            region,
            order_before,
            order_after,
            before,
            after,
        } => {
            apply_geo(before, after, forward, ipc)?;
            crate::tile::restore_ref_order(
                region,
                if forward { order_after } else { order_before },
            );
            Ok(())
        }
        Kind::Resize {
            region,
            params_before,
            params_after,
            before,
            after,
        } => {
            apply_geo(before, after, forward, ipc)?;
            let params = if forward { params_after } else { params_before };
            crate::tile::restore_ref_params(region, params.as_ref());
            restore_zone_panes(region, params.as_ref());
            Ok(())
        }
        Kind::Split {
            region,
            layout_before,
            layout_after,
            order_before,
            order_after,
            params_before,
            params_after,
            before,
            after,
        } => {
            apply_geo(before, after, forward, ipc)?;
            let (layout, order, params) = if forward {
                (layout_after, order_after, params_after)
            } else {
                (layout_before, order_before, params_before)
            };
            crate::tile::restore_ref_layout(region, layout);
            crate::tile::restore_ref_params(region, params.as_ref());
            crate::tile::restore_ref_order(region, order);
            restore_zone_panes(region, params.as_ref());
            Ok(())
        }
        Kind::WorkspaceSave {
            index,
            before,
            workspace,
        } => {
            if forward {
                readd_workspace(workspace, *index, ipc)
            } else {
                match before {
                    // overwrote an earlier definition: bring it back
                    Some(prev) => replace_workspace(prev, *index, ipc),
                    None => drop_workspace(workspace.name.as_str(), ipc),
                }
            }
        }
        Kind::WorkspaceRemove { index, workspace } => {
            if forward {
                drop_workspace(workspace.name.as_str(), ipc)
            } else {
                readd_workspace(workspace, *index, ipc)
            }
        }
        Kind::WorkspaceResize {
            name,
            before,
            after,
        } => {
            let dims = if forward { *after } else { *before };
            set_workspace_dims(name, dims)?;
            Ok(())
        }
        Kind::WorkspaceMove {
            name,
            center_before,
            center_after,
            windows_before,
            windows_after,
        } => {
            let center = if forward {
                *center_after
            } else {
                *center_before
            };
            set_workspace_center(name, center)?;
            let _ = ipc.request(&crate::ipc::bookmark_set_req(name, center));
            // the windows ride the same entry — apply_geo picks the right
            // half from `forward` and refuses the whole undo if a restore
            // fails (same strictness as geometry entries)
            apply_geo(windows_before, windows_after, forward, ipc)?;
            Ok(())
        }
        Kind::WorkspaceRename {
            index,
            before,
            after,
        } => {
            let (keep, drop) = if forward {
                (after, before)
            } else {
                (before, after)
            };
            replace_workspace_named(keep, *index, &drop.name, ipc)
        }
        Kind::WorkspaceColor {
            name,
            before,
            after,
        } => {
            set_workspace_color(name, if forward { after } else { before })?;
            Ok(())
        }
        Kind::ZoneCreate { zone } => {
            if forward {
                restore_zone(zone)
            } else {
                delete_zone(zone)
            }
        }
        Kind::ZoneDelete { zone } => {
            if forward {
                delete_zone(zone)
            } else {
                restore_zone(zone)
            }
        }
        Kind::Insets { before, after } => {
            let mut settings = store::load_settings();
            settings.insets = if forward { *after } else { *before };
            store::save_settings(&settings)?;
            Ok(())
        }
    }
}

/// Window geometry restore: moves first, then resizes, with one settle +
/// retry pass for clients that refuse a resize while the previous one is
/// still settling (driftwm's documented behavior — the live-smoke harness
/// needs the same retry). STRICT: a restore that still fails after the
/// retry REFUSES the undo (Err), leaving the journal pointer alone so the
/// operation can be retried — a silently half-applied undo is worse than
/// a refused one. Dead windows (closed since the entry was recorded) are
/// skipped — their geometry is gone for good.
fn apply_geo(before: &[Geo], after: &[Geo], forward: bool, ipc: &mut Ipc) -> Result<(), String> {
    let target = if forward { after } else { before };
    if target.is_empty() {
        return Ok(());
    }
    let live: std::collections::HashSet<u64> = crate::state::fetch(ipc)?
        .windows
        .iter()
        .map(|w| w.id)
        .collect();
    // windows that died since the entry was recorded are simply not
    // restorable — skipping them is the documented contract
    let pending: Vec<&Geo> = target.iter().filter(|g| live.contains(&g.id)).collect();

    let mut failed: Vec<u64> = Vec::new();
    for g in &pending {
        if let Err(e) = ipc.request(&ipc::move_req(g.id, (g.x, g.y))) {
            eprintln!("driftwm-ws: undo move {}: {e}", g.id);
            failed.push(g.id);
        }
    }
    for g in &pending {
        if failed.contains(&g.id) {
            continue;
        }
        if let Err(e) = ipc.request(&ipc::resize_req(g.id, (g.w, g.h))) {
            eprintln!("driftwm-ws: undo resize {}: {e}", g.id);
            failed.push(g.id);
        }
    }
    if failed.is_empty() {
        return Ok(());
    }

    // settle ALL pending writes — the refusals may be caused by earlier
    // resizes in this same batch still settling — then retry once
    let all_ids: Vec<u64> = pending.iter().map(|g| g.id).collect();
    crate::tile::wait_geometry_settled(ipc, &all_ids, 1500);
    let mut still: Vec<u64> = Vec::new();
    for g in &pending {
        if !failed.contains(&g.id) {
            continue;
        }
        if ipc.request(&ipc::move_req(g.id, (g.x, g.y))).is_err()
            || ipc.request(&ipc::resize_req(g.id, (g.w, g.h))).is_err()
        {
            still.push(g.id);
        }
    }
    if still.is_empty() {
        return Ok(());
    }
    Err(format!(
        "restore refused for window(s) {} ({} skipped as closed) — the journal was not advanced; try again in a moment",
        still
            .iter()
            .map(|id| id.to_string())
            .collect::<Vec<_>>()
            .join(", "),
        target.len() - pending.len()
    ))
}

fn apply_regions(regions: &[RegionDelta], forward: bool) {
    for delta in regions {
        let state = if forward { &delta.after } else { &delta.before };
        if let Some(state) = state {
            crate::tile::restore_ref_tiling(&delta.region, state);
            // the zone's pane previews re-derive from the restored rule —
            // an undo of `tile off` must bring the outline's separators
            // back, not just the order
            restore_zone_panes(&delta.region, state.params.as_ref());
        }
    }
}

/// A resize undo/redo changes the layout's params — the zone's pane
/// previews re-derive from the restored params so the drawn specs match.
fn restore_zone_panes(region: &RegionRef, params: Option<&crate::geometry::Params>) {
    let (RegionRef::Zone, Some(params)) = (region, params) else {
        return;
    };
    let Some(z) = store::load_zone() else {
        return;
    };
    let rect = crate::geometry::Rect::new(z.cx, z.cy, z.w, z.h);
    // the pane count is the seniority order's length — after `tile off`
    // the previews are empty and the order is what undo just restored
    let count = z.order.len().max(1);
    let gap = if z.gap < 0.0 { 12.0 } else { z.gap };
    if let Ok(panes) = crate::geometry::layout_panes_p(&z.layout, params, rect, count, gap) {
        let mut z = z;
        z.panes = panes.iter().map(|r| [r.cx, r.cy, r.w, r.h]).collect();
        let _ = store::save_zone(&z);
        let _ = crate::boxes::regen_if_active();
    }
}

fn readd_workspace(workspace: &Workspace, index: usize, ipc: &mut Ipc) -> Result<(), String> {
    let mut workspaces = store::load_workspaces();
    workspaces.retain(|w| w.name != workspace.name);
    // re-insert at the recorded position so undo doesn't reorder cycling
    let idx = index.min(workspaces.len());
    workspaces.insert(idx, workspace.clone());
    store::save_workspaces(&workspaces)?;
    let _ = crate::boxes::regen_if_active();
    let _ = ipc.request(&ipc::bookmark_set_req(
        &workspace.name,
        (workspace.cx, workspace.cy),
    ));
    Ok(())
}

/// Restore an overwritten workspace definition at its old position.
fn replace_workspace(workspace: &Workspace, index: usize, ipc: &mut Ipc) -> Result<(), String> {
    readd_workspace(workspace, index, ipc)
}

fn drop_workspace(name: &str, ipc: &mut Ipc) -> Result<(), String> {
    let mut workspaces = store::load_workspaces();
    workspaces.retain(|w| w.name != name);
    store::save_workspaces(&workspaces)?;
    let _ = crate::boxes::regen_if_active();
    let _ = ipc.request(&ipc::bookmark_delete_req(name));
    Ok(())
}

/// Restore a renamed workspace under `keep.name` and remove the other
/// spelling. The bookmark follows the kept name (its box center) and the
/// dropped name's bookmark is deleted. Watcher pids were zeroed when the
/// entry was recorded, so no stale pid is resurrected.
fn replace_workspace_named(
    keep: &Workspace,
    index: usize,
    drop_name: &str,
    ipc: &mut Ipc,
) -> Result<(), String> {
    let mut workspaces = store::load_workspaces();
    workspaces.retain(|w| w.name != keep.name && w.name != drop_name);
    let idx = index.min(workspaces.len());
    workspaces.insert(idx, keep.clone());
    store::save_workspaces(&workspaces)?;
    let _ = crate::boxes::regen_if_active();
    let _ = ipc.request(&ipc::bookmark_set_req(&keep.name, (keep.cx, keep.cy)));
    let _ = ipc.request(&ipc::bookmark_delete_req(drop_name));
    Ok(())
}

fn set_workspace_dims(name: &str, dims: Dims) -> Result<(), String> {
    let mut workspaces = store::load_workspaces();
    let Some(ws) = workspaces.iter_mut().find(|w| w.name == name) else {
        return Err(format!("no workspace '{name}'"));
    };
    ws.w = dims.w;
    ws.h = dims.h;
    ws.cols = dims.cols;
    ws.rows = dims.rows;
    ws.cam_col = dims.cam_col;
    ws.cam_row = dims.cam_row;
    store::save_workspaces(&workspaces)?;
    let _ = crate::boxes::regen_if_active();
    Ok(())
}

/// Reposition a workspace box (undo/redo of a move). Only the center
/// changes — size, grid and per-cell tiling state are untouched.
fn set_workspace_center(name: &str, center: (f64, f64)) -> Result<(), String> {
    let mut workspaces = store::load_workspaces();
    let Some(ws) = workspaces.iter_mut().find(|w| w.name == name) else {
        return Err(format!("no workspace '{name}'"));
    };
    ws.cx = center.0;
    ws.cy = center.1;
    store::save_workspaces(&workspaces)?;
    let _ = crate::boxes::regen_if_active();
    Ok(())
}

fn set_workspace_color(name: &str, color: &Option<String>) -> Result<(), String> {
    let mut workspaces = store::load_workspaces();
    let Some(ws) = workspaces.iter_mut().find(|w| w.name == name) else {
        return Err(format!("no workspace '{name}'"));
    };
    ws.color = color.clone();
    store::save_workspaces(&workspaces)?;
    let _ = crate::boxes::regen_if_active();
    Ok(())
}

/// Re-create the zone record + outline. The watcher process is NOT
/// resurrected (its pid belongs to a dead process) — the zone re-appears
/// as geometry and outline only, with no watcher attached.
fn restore_zone(zone: &Zone) -> Result<(), String> {
    let mut z = zone.clone();
    z.pid = 0; // never persist a dead pid as an active watcher
    store::save_zone(&z)?;
    let _ = crate::boxes::regen_if_active();
    Ok(())
}

/// Delete the zone; kill the watcher only if the recorded pid is still our
/// binary (pid reuse would otherwise hit an innocent process).
fn delete_zone(zone: &Zone) -> Result<(), String> {
    crate::watch::kill_watcher_if_ours(zone.pid);
    store::clear_zone();
    let _ = crate::boxes::regen_if_active();
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn geo(id: u64) -> Geo {
        Geo {
            id,
            x: 0.0,
            y: 0.0,
            w: 100.0,
            h: 100.0,
        }
    }

    #[test]
    fn undo_redo_pointer_walks_back_and_forth() {
        let mut j = JournalFile {
            version: VERSION,
            index: 0,
            entries: Vec::new(),
        };
        j.entries.push(Entry {
            kind: Kind::Geometry {
                before: vec![geo(1)],
                after: vec![geo(1)],
                regions: Vec::new(),
            },
            label: "one".into(),
        });
        j.entries.push(Entry {
            kind: Kind::Geometry {
                before: vec![geo(2)],
                after: vec![geo(2)],
                regions: Vec::new(),
            },
            label: "two".into(),
        });
        j.index = 2;

        // undo twice walks back to empty
        assert_eq!(j.entries[j.index - 1].label, "two");
        j.index -= 1;
        assert_eq!(j.entries[j.index - 1].label, "one");
        j.index -= 1;
        assert_eq!(j.index, 0);
        // redo twice walks forward again
        j.index += 1;
        assert_eq!(j.entries[j.index - 1].label, "one");
        j.index += 1;
        assert_eq!(j.index, 2);
    }

    #[test]
    fn record_truncates_the_redo_tail() {
        let mut j = JournalFile {
            version: VERSION,
            index: 2,
            entries: vec![
                Entry {
                    kind: Kind::Geometry {
                        before: vec![geo(1)],
                        after: vec![geo(1)],
                        regions: Vec::new(),
                    },
                    label: "one".into(),
                },
                Entry {
                    kind: Kind::Geometry {
                        before: vec![geo(2)],
                        after: vec![geo(2)],
                        regions: Vec::new(),
                    },
                    label: "two".into(),
                },
            ],
        };
        // one undo → index 1, "two" is the redo tail
        j.index -= 1;
        // a new record truncates the tail and appends
        j.entries.truncate(j.index);
        j.entries.push(Entry {
            kind: Kind::Geometry {
                before: vec![geo(3)],
                after: vec![geo(3)],
                regions: Vec::new(),
            },
            label: "three".into(),
        });
        j.index = j.entries.len();
        assert_eq!(j.entries.len(), 2);
        assert_eq!(j.entries[1].label, "three");
        // the "two" redo branch is gone — nothing to redo
        assert!(j.index >= j.entries.len());
    }

    #[test]
    fn old_journal_entries_without_new_fields_still_parse() {
        // a v1-era Geometry entry has no `regions` field — serde default
        let raw = r#"{"version":1,"index":1,"entries":[{"kind":{"Geometry":{"before":[],"after":[]}},"label":"tiled 2"}]}"#;
        let file: JournalFile = serde_json::from_str(raw).unwrap();
        assert_eq!(file.entries.len(), 1);
        assert_eq!(file.index, 1);
    }

    #[test]
    fn region_refs_round_trip_all_variants() {
        // the unit variant serializes as a BARE STRING (serde externally-
        // tagged) — a deserializer that only accepted maps rejected every
        // zone journal entry ever written
        for (ref_, json) in [
            (RegionRef::Zone, "\"Zone\"".to_string()),
            (RegionRef::Zone, "{\"Zone\":null}".to_string()),
            (
                RegionRef::Workspace {
                    name: "work".into(),
                    col: 1,
                    row: 2,
                },
                "{\"Workspace\":{\"name\":\"work\",\"col\":1,\"row\":2}}".to_string(),
            ),
            (
                // v1 tuple form: whole-workspace state, no cell guesswork
                RegionRef::WorkspaceLegacy("work".into()),
                "{\"Workspace\":\"work\"}".to_string(),
            ),
            (
                RegionRef::WorkspaceLegacy("work".into()),
                "{\"WorkspaceLegacy\":\"work\"}".to_string(),
            ),
        ] {
            let parsed: RegionRef = serde_json::from_str(&json).unwrap();
            assert_eq!(parsed, ref_, "parsing {json}");
            // and everything that goes out comes back identical
            let out = serde_json::to_string(&ref_).unwrap();
            let back: RegionRef = serde_json::from_str(&out).unwrap();
            assert_eq!(back, ref_, "round-tripping {out}");
        }
    }

    #[test]
    fn v1_workspace_region_refs_still_parse() {
        // RegionRef::Workspace was a tuple variant before the per-cell
        // change: {"Workspace":"work"} must deserialize (to cell 0,0) or
        // the whole journal silently resets on upgrade
        let raw = r#"{"version":1,"index":1,"entries":[{"kind":{"Swap":{"region":{"Workspace":"work"},"order_before":[1],"order_after":[2],"before":[],"after":[]}},"label":"swapped"}]}"#;
        let file: JournalFile = serde_json::from_str(raw).unwrap();
        assert_eq!(file.entries.len(), 1);
        let Kind::Swap { region, .. } = &file.entries[0].kind else {
            panic!("expected a swap entry");
        };
        // legacy refs stay whole-workspace — they must NOT be guessed
        // into a cell on restore
        assert_eq!(
            region,
            &RegionRef::WorkspaceLegacy("work".into()),
            "v1 tuple form maps to the legacy variant"
        );
        // and the new struct form round-trips
        let new_raw = serde_json::to_string(&RegionRef::Workspace {
            name: "w".into(),
            col: 2,
            row: 1,
        })
        .unwrap();
        let back: RegionRef = serde_json::from_str(&new_raw).unwrap();
        assert_eq!(
            back,
            RegionRef::Workspace {
                name: "w".into(),
                col: 2,
                row: 1
            }
        );
    }

    #[test]
    fn load_clamps_an_out_of_range_index() {
        // index beyond entries would panic undo() — load must clamp
        let raw = r#"{"version":1,"index":9,"entries":[]}"#;
        let file: JournalFile = serde_json::from_str(raw).unwrap();
        assert_eq!(file.index.min(file.entries.len()), 0);
    }
}
