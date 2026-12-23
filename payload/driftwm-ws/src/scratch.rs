use crate::Flags;
use crate::geometry::Rect;
use crate::ipc::Ipc;
use crate::state;
use crate::store::{self, Zone};
use crate::{boxes, tile, watch};

/// How `scratch on` picks its participants.
enum Scope {
    /// every tileable window intersecting the new zone
    Visible,
    /// just the focused window
    Focused,
}

/// Create a tiling zone: a display-sized box at the current camera, the
/// picked windows tiled inside it, the zone outlined by the background
/// shader, and new windows joining the tiling until the zone is deleted.
/// Blocks as the zone's watcher until `scratch off` kills it.
pub fn on(ipc: &mut Ipc, flags: &Flags) -> Result<String, String> {
    if store::load_zone().is_some() {
        return Err("a tiling zone already exists — delete it first (mod+ctrl+n)".into());
    }
    let scope = match flags.scope.as_str() {
        "visible" => Scope::Visible,
        "focused" => Scope::Focused,
        other => return Err(format!("unknown --scope '{other}' (focused|visible)")),
    };

    let state = state::fetch(ipc)?;
    let out = state.active_output().ok_or("no outputs present")?.clone();
    // a fixed-size default viewport, at the current location
    let (dw, dh) = crate::store::effective_display(out.size);
    let zone = Rect::new(out.camera.0, out.camera.1, dw, dh);
    let picked = match scope {
        Scope::Visible => state.tileable_in(&zone),
        Scope::Focused => {
            let f = state
                .focused()
                .ok_or("--scope focused needs a focused window")?;
            if f.is_widget || f.suspended {
                return Err("the focused window can't be tiled into the zone".into());
            }
            if !zone.intersects(&f.rect()) {
                return Err("the focused window isn't inside the new zone's area".into());
            }
            vec![f]
        }
    };
    if picked.is_empty() {
        return Err("no tileable windows in view — nothing to tile into the zone".into());
    }
    // preflight the watcher's connection BEFORE any state changes: a zone
    // saved without a working socket would sit there inert, claiming to be
    // active
    drop(Ipc::connect()?);

    let zone_record = Zone {
        cx: zone.cx,
        cy: zone.cy,
        w: zone.w,
        h: zone.h,
        pid: std::process::id(),
        layout: flags.layout.clone(),
        output: out.name.clone(),
        panes: Vec::new(),
        order: Vec::new(),
        gap: flags.eff_gap(),
        ratio: flags.eff_ratio(),
        params: None,
    };
    // the zone state leads: a crash mid-tiling leaves a deletable zone
    // instead of moved windows with no record
    store::save_zone(&zone_record)?;
    let placed = match tile::place(
        ipc,
        &flags.layout,
        &zone,
        &format!("the tiling zone at ({:.0}, {:.0})", zone.cx, zone.cy),
        &[], // fresh zone: the order derives geometrically
        &picked,
        flags,
        &[],
        None,
        tile::Journal::Tile {
            region: Some(crate::journal::RegionRef::Zone),
            before: None,
            label: String::new(),
        },
    ) {
        Ok(p) => p,
        Err(e) => {
            store::clear_zone();
            return Err(e);
        }
    };

    let zone_record = Zone {
        panes: placed
            .panes
            .iter()
            .map(|r| [r.cx, r.cy, r.w, r.h])
            .collect(),
        order: placed.order.clone(),
        ..zone_record
    };
    crate::journal::record(
        crate::journal::Kind::ZoneCreate {
            zone: Box::new(zone_record.clone()),
        },
        "created the tiling zone".into(),
    );
    store::save_zone(&zone_record)?;
    let _ = boxes::regen_if_active(); // draws the zone outline

    println!(
        "{}; zone active at ({:.0}, {:.0}) — new windows here auto-tile, mod+ctrl+n deletes it",
        placed.message, zone.cx, zone.cy
    );
    // become the zone's watcher: retile on membership changes until killed
    watch::run_loop(tile::RegionSource::Zone, flags, placed.order)
}

/// Delete the tiling zone: the outline disappears, the watcher stops, and
/// the windows stay where the tiling put them. Journaled, so undo can
/// bring the zone (geometry + outline) back.
pub fn off() -> Result<String, String> {
    let zone = store::load_zone().ok_or("no tiling zone — see `scratch on`")?;
    let watcher_was_ours = watch::kill_watcher_if_ours(zone.pid);
    crate::journal::record(
        crate::journal::Kind::ZoneDelete {
            zone: Box::new(zone.clone()),
        },
        format!(
            "deleted the tiling zone at ({:.0}, {:.0})",
            zone.cx, zone.cy
        ),
    );
    store::clear_zone();
    let _ = boxes::regen_if_active(); // the outline goes away
    Ok(format!(
        "deleted the tiling zone at ({:.0}, {:.0}) — windows stay where they are{}",
        zone.cx,
        zone.cy,
        if watcher_was_ours {
            ", watcher stopped"
        } else {
            " (watcher was not running)"
        }
    ))
}

pub fn status() -> Result<String, String> {
    match store::load_zone() {
        None => Ok("no tiling zone — create one with `scratch on`".into()),
        Some(z) => Ok(format!(
            "tiling zone at ({:.0}, {:.0}), {:.0}x{:.0}, layout '{}' on '{}' — watcher pid {}",
            z.cx,
            z.cy,
            z.w,
            z.h,
            z.layout,
            if z.output.is_empty() { "?" } else { &z.output },
            z.pid
        )),
    }
}
