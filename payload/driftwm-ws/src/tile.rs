use crate::Flags;
use crate::geometry::{
    self, CellGrid, Dir, MIN_PANE, Params, Rect, default_params, layout_panes_p, params_with_split,
};
use crate::ipc::{self, Ipc};
use crate::journal::{RegionDelta, RegionRef, TilingState};
use crate::state::{self, Output, State, Window};
use crate::store::{self};
use crate::watch;

/// A reserved empty slot in a region's seniority order — `split` creates
/// one (the focused pane's new half) and the next window that joins the
/// region fills it. Never a real window id: driftwm ids are small.
pub(crate) const EMPTY_SLOT: u64 = u64::MAX;

pub fn run(ipc: &mut Ipc, layout: &str, flags: &Flags) -> Result<String, String> {
    let state = state::fetch(ipc)?;
    let out = state.active_output().ok_or("no outputs present")?.clone();
    let (region, region_note, source) = pick_region_for_flags(&out, flags)?;
    let picked = pick_windows(&state, &region, flags)?;
    if picked.is_empty() {
        return Err(format!(
            "no tileable windows in {region_note} (widgets, stand-ins and tiling-ignored windows are skipped)"
        ));
    }
    let stored_order = source.as_ref().map(stored_order_for).unwrap_or_default();
    // captured BEFORE persisting: the layout-change check below compares
    // against the pre-tile layout, not the one this very command writes
    let layout_before = source.as_ref().and_then(stored_layout_for);
    // explicit tile is authoritative: CLI gap/ratio WIN over the region's
    // stored values; without them the stored values (or defaults) apply.
    // (effective_gap_ratio is stored-first — the right precedence for the
    // watcher, the wrong one here.)
    let stored = source.as_ref().map(|s| effective_gap_ratio(s, flags));
    let (gap, ratio) = (
        flags
            .gap
            .unwrap_or_else(|| stored.as_ref().map(|s| s.0).unwrap_or(12.0)),
        flags
            .ratio
            .unwrap_or_else(|| stored.as_ref().map(|s| s.1).unwrap_or(0.5)),
    );
    let tuning = flags.gap.is_some() || flags.ratio.is_some();
    let layout_changed = layout_before.as_deref() != Some(layout);
    // stored params serve only when the layout family is unchanged AND the
    // user didn't re-tune — otherwise the placement derives from the new
    // layout's FRESH defaults (computed here so the journal's after-state,
    // the placed geometry and the persisted params are all the same value;
    // a params=None placement used to journal None while the store got
    // defaults written after it)
    let reserved = stored_order.iter().filter(|&&id| id == EMPTY_SLOT).count();
    let fresh_params = if layout_changed || tuning {
        Some(geometry::default_params(
            layout,
            ratio,
            picked.len() + reserved,
        ))
    } else {
        None
    };
    let params = if layout_changed || tuning {
        fresh_params.clone()
    } else {
        source.as_ref().and_then(stored_params_for)
    };
    let flags = &flags_with(flags, gap, ratio);
    let before_state = source.as_ref().and_then(region_tiling);
    let placement = place(
        ipc,
        layout,
        &region,
        region_note.as_str(),
        &stored_order,
        &picked,
        flags,
        &[],
        params.as_ref(),
        Journal::Tile {
            region: source.as_ref().map(ref_of),
            before: before_state,
            label: String::new(),
        },
    )?;
    if let Some(s) = &source {
        // an explicit tile's gap/ratio are authoritative — force them into
        // the store (the watcher uses the fill-only-unset variant)
        persist_order_forced(
            s,
            &placement.order,
            layout,
            flags.eff_gap(),
            flags.eff_ratio(),
        );
        if let Some(fresh) = &fresh_params {
            // the family changed or the user re-tuned: persist the same
            // defaults the placement used, so later swap/resize/split
            // derive from what was placed
            persist_params(s, fresh);
        }
    }
    Ok(placement.message)
}

/// `tile auto` — the dynamic-tiling switch. SPATIAL region, two cases:
///
/// **No rule yet** → start dynamic tiling: place the default grid,
/// persist the rule, spawn a detached watcher. **Rule exists** → never
/// override it: only seat windows that aren't in the stored order yet
/// (reserved split slots fill first, newcomers append), and make sure a
/// watcher is alive (revive a dead one). This is what `mod+g` runs.
pub fn auto(ipc: &mut Ipc, flags: &Flags) -> Result<String, String> {
    if flags.region.as_deref() == Some("viewport") {
        return Err("--region viewport has no persistent region to watch — use `tile grid`".into());
    }
    let state = state::fetch(ipc)?;
    let out = state.active_output().ok_or("no outputs present")?.clone();
    let (region, region_note, source) = pick_region(&out)?;
    let rule = stored_layout_for(&source);
    let stored_order = stored_order_for(&source);
    let picked = pick_windows(&state, &region, flags)?;
    let unseated = picked
        .iter()
        .filter(|w| !stored_order.contains(&w.id))
        .count();
    let pid = watcher_pid(&source);
    let watcher_alive = watch::is_our_watcher(pid);

    let Some(layout) = rule else {
        if picked.is_empty() {
            return Err(format!(
                "no tileable windows in {region_note} — nothing to start dynamic tiling on"
            ));
        }
        let (gap, ratio) = effective_gap_ratio(&source, flags);
        let params =
            geometry::default_params("grid", ratio, picked.len() + reserved_count(&stored_order));
        let f = flags_with(flags, gap, ratio);
        let before = region_tiling(&source);
        let placement = place(
            ipc,
            "grid",
            &region,
            &region_note,
            &stored_order,
            &picked,
            &f,
            &[],
            Some(&params),
            Journal::Tile {
                region: Some(ref_of(&source)),
                before,
                label: "started dynamic tiling (grid)".into(),
            },
        )?;
        // an explicit start is authoritative — the CLI's gap/ratio ARE the
        // user's intent (same precedence as `tile grid`)
        persist_order_forced(&source, &placement.order, "grid", gap, ratio);
        persist_params(&source, &params);
        watch::settle(&source, "grid", &f, &placement);
        let pid = revive_watcher(&source)?;
        return Ok(format!(
            "started dynamic tiling (grid) over {region_note}; watcher pid {pid}"
        ));
    };

    // rule exists — refresh only when someone is actually unseated
    if unseated == 0 {
        if watcher_alive {
            return Ok(format!(
                "dynamic tiling already active over {region_note} — rule '{layout}', watcher pid {pid}"
            ));
        }
        let pid = revive_watcher(&source)?;
        return Ok(format!(
            "rule '{layout}' active over {region_note}; revived watcher pid {pid}"
        ));
    }
    let (gap, ratio) = effective_gap_ratio(&source, flags);
    let f = flags_with(flags, gap, ratio);
    let params = stored_params_for(&source);
    let before = region_tiling(&source);
    let placement = place(
        ipc,
        &layout,
        &region,
        &region_note,
        &stored_order,
        &picked,
        &f,
        &[],
        params.as_ref(),
        Journal::Tile {
            region: Some(ref_of(&source)),
            before,
            label: format!("refreshed tiling: seated {unseated} new window(s)"),
        },
    )?;
    watch::settle(&source, &layout, &f, &placement);
    if watcher_alive {
        Ok(format!(
            "refreshed {region_note}: seated {unseated} new window(s); watcher pid {pid} keeps watching"
        ))
    } else {
        let pid = revive_watcher(&source)?;
        Ok(format!(
            "refreshed {region_note}: seated {unseated} new window(s); revived watcher pid {pid}"
        ))
    }
}

/// Spawn a detached watcher for the region and record its pid. The child
/// claims (or finds its pid already claimed) and enters the retile loop.
fn revive_watcher(source: &RegionSource) -> Result<u32, String> {
    let pinned = match source {
        RegionSource::Zone => watch::Pinned::Zone,
        RegionSource::Workspace { name, col, row } => watch::Pinned::Cell {
            name: name.clone(),
            col: *col,
            row: *row,
        },
    };
    let pid = watch::spawn_detached(&pinned)?;
    claim_watcher(source, pid);
    Ok(pid)
}

fn reserved_count(order: &[u64]) -> usize {
    order.iter().filter(|&&id| id == EMPTY_SLOT).count()
}

/// `tile off` — turn tiling off in the camera's region. The watcher stops
/// and the rule clears; the region itself (zone outline, workspace box)
/// and the windows' current geometry stay. Journaled with `after: None`,
/// so undo brings the rule back (without a watcher — `tile auto` or
/// `mod+g` restarts one).
pub fn off(ipc: &mut Ipc, flags: &Flags) -> Result<String, String> {
    if flags.region.as_deref() == Some("viewport") {
        return Err("--region viewport has no persistent region to turn off".into());
    }
    let state = state::fetch(ipc)?;
    let out = state.active_output().ok_or("no outputs present")?.clone();
    let (_region, region_note, source) = pick_region(&out)?;
    let pid = watcher_pid(&source);
    let killed = watch::kill_watcher_if_ours(pid);
    if killed {
        // a dying watcher may still be mid-retile — its last store writes
        // must land BEFORE the rule is cleared, or they resurrect it
        watch::await_watcher_exit(pid, 2000);
    }
    let Some(before) = region_tiling(&source) else {
        return Err(format!("the region behind {region_note} vanished"));
    };
    if stored_layout_for(&source).is_none() {
        // nothing to turn off — but a recorded pid may still be a zombie
        return Ok(format!(
            "tiling is already off in {region_note}{}",
            if killed {
                "; stopped a stray watcher"
            } else {
                ""
            }
        ));
    }
    // kill BEFORE clearing: the watcher retiles from its in-memory state,
    // and a retile firing between clear and kill would re-tile windows
    // the user just freed
    clear_tiling_rule(&source);
    crate::journal::record(
        crate::journal::Kind::Geometry {
            before: Vec::new(),
            after: Vec::new(),
            regions: vec![crate::journal::RegionDelta {
                region: ref_of(&source),
                before: Some(before),
                after: None,
            }],
        },
        format!("turned tiling off in {region_note}"),
    );
    Ok(format!(
        "tiling off in {region_note} — windows stay where they are{}",
        if killed {
            "; watcher stopped"
        } else {
            "; no watcher was running"
        }
    ))
}

/// The tiling palette (`mod+ctrl+g`): a rofi dmenu over the camera
/// region's tiling choices — presets (which override the rule, watcher
/// keeps following), dynamic auto, and off. rofi sits behind
/// [`rofi_select`] so the frontend can swap later.
pub fn menu(ipc: &mut Ipc, list_only: bool) -> Result<String, String> {
    let state = state::fetch(ipc)?;
    let out = state.active_output().ok_or("no outputs present")?.clone();
    let (_region, region_note, source) = pick_region(&out)?;
    let rule = stored_layout_for(&source);
    let entries = menu_entries(rule.as_deref());
    if list_only {
        return Ok(entries.join("\n"));
    }
    let prompt = format!(
        "tiling {region_note} [{}]",
        rule.as_deref().unwrap_or("off")
    );
    let Some(selection) = rofi_select(&entries, &prompt)? else {
        return Ok("cancelled".into());
    };
    match menu_action(&selection) {
        Some(MenuAction::Auto) => auto(ipc, &Flags::default()),
        Some(MenuAction::Layout(layout)) => {
            run(ipc, layout, &Flags::default()).map(|m| format!("{m} (via the tiling menu)"))
        }
        Some(MenuAction::Off) => off(ipc, &Flags::default()),
        None => Err(format!("unknown choice '{selection}'")),
    }
}

/// What a palette selection dispatches to.
enum MenuAction {
    Auto,
    Layout(&'static str),
    Off,
}

/// The palette's entries — pure so `--list` and tests can render them
/// without rofi. Order is the rofi display order.
fn menu_entries(rule: Option<&str>) -> Vec<String> {
    let mut out = vec![
        "auto — dynamic tiling, new windows split the focused pane".to_string(),
        "master — big pane + stack".to_string(),
        "grid — uniform rows of columns".to_string(),
        "columns — panes side by side (vstrip)".to_string(),
        "rows — panes stacked (hstrip)".to_string(),
        "bsp — binary space splits".to_string(),
        "spiral — shrinking quarters".to_string(),
    ];
    if rule.is_some() {
        out.push("turn tiling off here".to_string());
    }
    out
}

/// Map a palette selection to its action. Unknown selections (rofi frees
/// text entry) map to None.
fn menu_action(selection: &str) -> Option<MenuAction> {
    match selection {
        "auto — dynamic tiling, new windows split the focused pane" => Some(MenuAction::Auto),
        "master — big pane + stack" => Some(MenuAction::Layout("master")),
        "grid — uniform rows of columns" => Some(MenuAction::Layout("grid")),
        "columns — panes side by side (vstrip)" => Some(MenuAction::Layout("vstrip")),
        "rows — panes stacked (hstrip)" => Some(MenuAction::Layout("hstrip")),
        "bsp — binary space splits" => Some(MenuAction::Layout("bsp")),
        "spiral — shrinking quarters" => Some(MenuAction::Layout("spiral")),
        "turn tiling off here" => Some(MenuAction::Off),
        _ => None,
    }
}

/// One rofi dmenu selection. None = cancelled (esc, empty selection).
fn rofi_select(entries: &[String], prompt: &str) -> Result<Option<String>, String> {
    use std::io::Write as _;
    let mut child = std::process::Command::new("rofi")
        .args(["-dmenu", "-i", "-p", prompt])
        .stdin(std::process::Stdio::piped())
        .stdout(std::process::Stdio::piped())
        .stderr(std::process::Stdio::null())
        .spawn()
        .map_err(|e| format!("launching rofi: {e}"))?;
    child
        .stdin
        .take()
        .ok_or("rofi has no stdin")?
        .write_all(entries.join("\n").as_bytes())
        .map_err(|e| format!("feeding rofi: {e}"))?;
    let out = child
        .wait_with_output()
        .map_err(|e| format!("waiting for rofi: {e}"))?;
    let selection = String::from_utf8_lossy(&out.stdout).trim().to_string();
    Ok(if selection.is_empty() {
        None
    } else {
        Some(selection)
    })
}

/// The region to tile over. Default: the tiling zone, else the camera's
/// cell inside a saved workspace box (D2), else bare canvas refuses.
/// `--region viewport` forces a display-sized region centered on the
/// camera instead — never the zoom-dependent viewport, which handed
/// clients 2-4x oversized buffers (the zoom lag bug).
fn pick_region_for_flags(
    out: &Output,
    flags: &Flags,
) -> Result<(Rect, String, Option<RegionSource>), String> {
    match flags.region.as_deref() {
        Some("viewport") => {
            let (dw, dh) = store::effective_display(out.size);
            let region = Rect::new(out.camera.0, out.camera.1, dw, dh);
            // a workspace cell/zone still owns the order when one exists
            let source = pick_region(out).ok().map(|(_, _, s)| s);
            Ok((region, "the forced viewport region".to_string(), source))
        }
        Some(other) => Err(format!("unknown --region '{other}' (only 'viewport')")),
        None => {
            let (r, note, s) = pick_region(out)?;
            Ok((r, note, Some(s)))
        }
    }
}

/// The whole place → read-back → reflow → report flow, shared by the
/// one-shot `tile` command and the watcher's retiles. `layout_id` is the
/// region's name for the report; `params` (when the region has them)
/// override the layout's default split ratios/column weights.
#[allow(clippy::too_many_arguments)] // the flow genuinely needs all of these
pub(crate) struct Placement {
    pub message: String,
    pub panes: Vec<Rect>,
    pub order: Vec<u64>,
}

/// What a placement records when it completes. Swap/resize carry the
/// region tiling state they mutated so undo restores the store as well as
/// the geometry; an empty label takes the default "tiled N window(s)" one.
/// `None` folds a placement into a caller's own journal entry (nav's
/// move-batch). `Tile` snapshots the region's tiling state too, so undo
/// restores the arrangement, not just the pixels.
pub(crate) enum Journal {
    None,
    Tile {
        region: Option<RegionRef>,
        before: Option<TilingState>,
        label: String,
    },
    Swap {
        region: RegionRef,
        order_before: Vec<u64>,
        order_after: Vec<u64>,
        label: String,
    },
    Resize {
        region: RegionRef,
        params_before: Option<Params>,
        params_after: Option<Params>,
        label: String,
    },
    Split {
        region: RegionRef,
        layout_before: String,
        layout_after: String,
        order_before: Vec<u64>,
        order_after: Vec<u64>,
        params_before: Option<Params>,
        params_after: Option<Params>,
        label: String,
    },
}

#[allow(clippy::too_many_arguments)]
pub(crate) fn place(
    ipc: &mut Ipc,
    layout: &str,
    region: &Rect,
    layout_id: &str,
    stored_order: &[u64],
    picked: &[&Window],
    flags: &Flags,
    fixed: &[u64],
    params: Option<&Params>,
    journal: Journal,
) -> Result<Placement, String> {
    let region = *region;
    let order = resolve_order(stored_order, picked, &region);
    let panes = match params {
        Some(p) => geometry::layout_panes_p(layout, p, region, order.len(), flags.eff_gap())?,
        None => geometry::layout_panes(
            layout,
            region,
            order.len(),
            flags.eff_gap(),
            flags.eff_ratio(),
        )?,
    };
    let before: Vec<crate::journal::Geo> = picked
        .iter()
        .map(|w| crate::journal::Geo {
            id: w.id,
            x: w.position.0,
            y: w.position.1,
            w: w.size.0,
            h: w.size.1,
        })
        .collect();
    let by_id: std::collections::HashMap<u64, &Window> =
        picked.iter().map(|w| (w.id, *w)).collect();
    // order entries map to panes 1:1; reserved empty slots have no window
    // — their pane waits for the next member to fill it
    let ordered: Vec<Option<&Window>> = order.iter().map(|id| by_id.get(id).copied()).collect();

    // pass 1: place every window at its ideal pane. Count the moves: a
    // batch where driftwm refused EVERY move has no core effect and must
    // fail (per-window errors keep going; total failure reports).
    let mut moved = 0usize;
    let mut live_members = 0usize;
    for (w, pane) in ordered.iter().zip(&panes) {
        if let Some(w) = w {
            live_members += 1;
            match ipc.request(&ipc::move_req(w.id, (pane.cx, pane.cy))) {
                Ok(_) => moved += 1,
                Err(e) => eprintln!("driftwm-ws: move {} ({}): {e}", w.id, w.app_id),
            }
        }
    }
    if live_members > 0 && moved == 0 {
        return Err(
            "driftwm refused every move (are the windows pinned or grabbing?) — nothing was tiled"
                .into(),
        );
    }

    // pass 2: resize to the pane — except FIXED windows: their size is the
    // user's (or their client's) decision, never fought
    let mut actual: Vec<Option<(f64, f64)>> = Vec::with_capacity(panes.len());
    for (w, pane) in ordered.iter().zip(&panes) {
        if let Some(w) = w
            && !fixed.contains(&w.id)
            && let Err(e) = ipc.request(&ipc::resize_req(w.id, (pane.w, pane.h)))
        {
            eprintln!("driftwm-ws: resize {} ({}): {e}", w.id, w.app_id);
        }
        actual.push(None);
    }

    // settle BEFORE reading back: driftwm's resize reply echoes the request,
    // not the client's committed size, and a read right after the request
    // misses clamps entirely (and would race the next resize)
    let real: Vec<&Window> = ordered.iter().flatten().copied().collect();
    let ids: Vec<u64> = real.iter().map(|w| w.id).collect();
    wait_geometry_settled(ipc, &ids, 1500);

    for (slot, entry) in ordered.iter().zip(actual.iter_mut()) {
        *entry = match slot {
            // reserved slots have no client to read
            None => None,
            Some(w) => ipc
                .request(&ipc::resize_get_req(w.id))
                .ok()
                .map(|reply| ipc::parse_size(&reply)),
        };
    }

    // pass 3: when clients still clamped, reflow — clamped windows keep
    // their committed size, the rest share the remainder so the layout
    // stays tight
    let mut note = String::new();
    let mut final_panes = panes.clone();
    let clamped = clamped_count(&panes, &actual);
    if clamped > 0 && layout != "grid" {
        match reflow(layout, region, &panes, &actual, flags.eff_gap()) {
            Some(new_panes) => {
                for (w, pane) in ordered.iter().zip(&new_panes) {
                    if let Some(w) = w {
                        if let Err(e) = ipc.request(&ipc::move_req(w.id, (pane.cx, pane.cy))) {
                            eprintln!("driftwm-ws: reflow move {} ({}): {e}", w.id, w.app_id);
                        }
                        // the pin contract holds through reflow too
                        if !fixed.contains(&w.id)
                            && let Err(e) = ipc.request(&ipc::resize_req(w.id, (pane.w, pane.h)))
                        {
                            eprintln!("driftwm-ws: reflow resize {} ({}): {e}", w.id, w.app_id);
                        }
                    }
                }
                final_panes = new_panes;
                // overflow in EITHER sense — a pane outside the region, or
                // a committed client size its final pane can't hold (the
                // pane-bounds check alone missed clamped clients
                // overflowing their reflowed panes)
                let overflow = final_panes.iter().any(|p| {
                    p.left() < region.left() - 0.5
                        || p.right() > region.right() + 0.5
                        || p.bottom() < region.bottom() - 0.5
                        || p.top() > region.top() + 0.5
                }) || actual.iter().zip(&final_panes).any(|(a, p)| match a {
                    Some((w, h)) => *w > p.w + 1.0 || *h > p.h + 1.0,
                    None => false,
                });
                note = if overflow {
                    format!(
                        "; reflowed around {clamped} clamped client(s) — they overflow the region"
                    )
                } else {
                    format!("; reflowed around {clamped} clamped client(s)")
                };
            }
            None => {
                note = format!(
                    "; {clamped} clamped client(s) won't fit the layout — placed at their ideal panes, the clamped overflow"
                );
            }
        }
    } else if clamped > 0 {
        note =
            format!("; {clamped} clamped by their clients — grid has no reflow, gaps may remain");
    }
    if note.contains("reflowed") {
        // the reflow wrote new geometry — let it settle before journaling
        // the after-state, or redo would reapply transient sizes
        wait_geometry_settled(ipc, &ids, 1000);
    }

    // journal: the placement is one undoable operation — the after state is
    // what the clients actually committed (positions + sizes). A failed
    // read falls back to the window's before-geometry rather than 0.0
    // (a 0x0 restore would wreck redo).
    let after: Vec<crate::journal::Geo> = real
        .iter()
        .filter_map(|w| {
            let pos = ipc
                .request(&ipc::move_get_req(w.id))
                .ok()
                .and_then(|v| v.get("Position").cloned());
            let size = ipc
                .request(&ipc::resize_get_req(w.id))
                .ok()
                .and_then(|v| v.get("Size").cloned());
            if pos.is_none() && size.is_none() {
                return None; // both reads failed — nothing credible to record
            }
            let b = before.iter().find(|g| g.id == w.id);
            Some(crate::journal::Geo {
                id: w.id,
                x: pos
                    .as_ref()
                    .and_then(|p| p["x"].as_f64())
                    .or(b.map(|g| g.x))
                    .unwrap_or(0.0),
                y: pos
                    .as_ref()
                    .and_then(|p| p["y"].as_f64())
                    .or(b.map(|g| g.y))
                    .unwrap_or(0.0),
                w: size
                    .as_ref()
                    .and_then(|s| s["width"].as_f64())
                    .or(b.map(|g| g.w))
                    .unwrap_or(0.0),
                h: size
                    .as_ref()
                    .and_then(|s| s["height"].as_f64())
                    .or(b.map(|g| g.h))
                    .unwrap_or(0.0),
            })
        })
        .collect();
    let recorded = match journal {
        Journal::None => None,
        Journal::Tile {
            region,
            before: tiling_before,
            label,
        } => {
            let after_state = TilingState {
                order: order.clone(),
                layout: layout.to_string(),
                gap: flags.eff_gap(),
                ratio: flags.eff_ratio(),
                params: params.cloned(),
            };
            let regions = region
                .map(|r| {
                    vec![RegionDelta {
                        region: r,
                        before: tiling_before,
                        after: Some(after_state),
                    }]
                })
                .unwrap_or_default();
            Some((
                crate::journal::Kind::Geometry {
                    before,
                    after,
                    regions,
                },
                if label.is_empty() {
                    format!("tiled {} window(s) to '{layout}'", picked.len())
                } else {
                    label
                },
            ))
        }
        Journal::Swap {
            region,
            order_before,
            order_after,
            label,
        } => Some((
            crate::journal::Kind::Swap {
                region,
                order_before,
                order_after,
                before,
                after,
            },
            label,
        )),
        Journal::Resize {
            region,
            params_before,
            params_after,
            label,
        } => Some((
            crate::journal::Kind::Resize {
                region,
                params_before,
                params_after,
                before,
                after,
            },
            label,
        )),
        Journal::Split {
            region,
            layout_before,
            layout_after,
            order_before,
            order_after,
            params_before,
            params_after,
            label,
        } => Some((
            crate::journal::Kind::Split {
                region,
                layout_before,
                layout_after,
                order_before,
                order_after,
                params_before,
                params_after,
                before,
                after,
            },
            label,
        )),
    };
    if let Some((kind, label)) = recorded {
        crate::journal::record(kind, label);
    }

    Ok(Placement {
        message: format!(
            "tiled {} window(s) to '{layout}' over {layout_id}{note}",
            picked.len()
        ),
        panes: final_panes,
        order,
    })
}

/// The tiling region: SPATIAL — tile what you're looking at. The tiling
/// zone wins when the camera is inside it (it's the explicit "tile here"
/// construct), a workspace cell wins when the camera is in its box, and
/// on bare canvas an existing zone still captures (mod+n put one at the
/// camera). A zone no longer reaches across the canvas: with one open,
/// workspaces keep tiling their own cells.
pub(crate) fn pick_region(out: &Output) -> Result<(Rect, String, RegionSource), String> {
    region_for_point(out, (out.camera.0, out.camera.1), true)
}

/// The tiling region containing an arbitrary canvas POINT — `pick_region`
/// is the camera case; `fill` resolves by the FOCUSED WINDOW's position
/// instead: a window-centric action must not teleport the window to
/// whatever region the camera happens to be over.
///
/// `zone_fallback` keeps the camera-era rule that a bare-canvas point is
/// still captured by an existing zone (so mod+n → mod+g keeps working
/// after panning around unworked canvas). Window-based resolution MUST
/// pass false: a window pulled out of its zone onto bare canvas must grow
/// in place, never be recaptured by the zone it left.
pub(crate) fn region_for_point(
    out: &Output,
    point: (f64, f64),
    zone_fallback: bool,
) -> Result<(Rect, String, RegionSource), String> {
    let cam = point;
    let zone = store::load_zone().filter(|z| z.output.is_empty() || z.output == out.name);
    // the zone under the camera — the explicit "tile here now" construct,
    // and the winner when a zone overlaps a workspace
    if let Some(z) = &zone
        && Rect::new(z.cx, z.cy, z.w, z.h).contains_point(cam)
    {
        return Ok((
            Rect::new(z.cx, z.cy, z.w, z.h),
            "the tiling zone".to_string(),
            RegionSource::Zone,
        ));
    }
    for ws in store::load_workspaces() {
        if !ws.rect().contains_point(cam) {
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
        let (col, row) = grid.cell_containing(cam);
        return Ok((
            grid.cell_rect(col, row),
            format!("'{}' cell ({}, {})", ws.name, col, row),
            RegionSource::Workspace {
                name: ws.name.clone(),
                col,
                row,
            },
        ));
    }
    // bare canvas: with the camera as the point, an existing zone still
    // captures (the mod+n → mod+g flow keeps working after panning around
    // unworked canvas). Window-based resolution never takes this — see
    // `zone_fallback`.
    if zone_fallback && let Some(z) = &zone {
        return Ok((
            Rect::new(z.cx, z.cy, z.w, z.h),
            "the tiling zone".to_string(),
            RegionSource::Zone,
        ));
    }
    // never a zoom-dependent viewport: those sized panes in canvas px by
    // 1/zoom, handing clients 2-4x buffers when zoomed out (the lag bug)
    Err(
        "not inside a workspace or tiling zone — `mod+n` creates a tiling zone here, `workspace save` boxes this view"
            .into(),
    )
}

/// Where a region's placement order is persisted — per workspace CELL:
/// each sub-workspace owns its seniority, layout and params.
#[derive(Clone, Debug, PartialEq)]
pub(crate) enum RegionSource {
    Zone,
    Workspace { name: String, col: u32, row: u32 },
}

/// The region's whole tiling state, for journal snapshots. `None` when the
/// region has no store (forced viewport on bare canvas).
pub(crate) fn region_tiling(source: &RegionSource) -> Option<TilingState> {
    match source {
        RegionSource::Zone => store::load_zone().map(|z| TilingState {
            order: z.order,
            layout: z.layout,
            gap: z.gap,
            ratio: z.ratio,
            params: z.params,
        }),
        RegionSource::Workspace { name, col, row } => store::load_workspaces()
            .into_iter()
            .find(|w| w.name == *name)
            .map(|ws| {
                let ct = ws.tiling_for(*col, *row);
                TilingState {
                    order: ct.order,
                    layout: ct.layout,
                    gap: ct.gap,
                    ratio: ct.ratio,
                    params: ct.params,
                }
            }),
    }
}

pub(crate) fn stored_order_for(source: &RegionSource) -> Vec<u64> {
    match source {
        RegionSource::Zone => store::load_zone().map(|z| z.order).unwrap_or_default(),
        RegionSource::Workspace { name, col, row } => store::load_workspaces()
            .into_iter()
            .find(|w| w.name == *name)
            .map(|ws| ws.tiling_for(*col, *row).order)
            .unwrap_or_default(),
    }
}

/// The region's stored layout params, if any. Params of a different layout
/// family are stale (the layout changed under them) — ignored so the
/// caller derives defaults instead of feeding mismatched math.
pub(crate) fn stored_params_for(source: &RegionSource) -> Option<Params> {
    let (layout, params) = match source {
        RegionSource::Zone => {
            let z = store::load_zone()?;
            (z.layout, z.params)
        }
        RegionSource::Workspace { name, col, row } => {
            let ws = store::load_workspaces()
                .into_iter()
                .find(|w| w.name == *name)?;
            let ct = ws.tiling_for(*col, *row);
            (ct.layout, ct.params)
        }
    };
    params.filter(|p| params_family_matches(&layout, p))
}

fn params_family_matches(layout: &str, p: &Params) -> bool {
    matches!(
        (layout, p),
        ("master", Params::Master { .. })
            | ("vstrip" | "hstrip", Params::Linear { .. })
            | ("grid", Params::Grid { .. } | Params::Nest { .. })
            | ("bsp" | "spiral", Params::Tree { .. })
    )
}

/// The region's stored layout (zones always have one; workspace cells
/// after their first tile).
pub(crate) fn stored_layout_for(source: &RegionSource) -> Option<String> {
    match source {
        RegionSource::Zone => store::load_zone()
            .map(|z| z.layout)
            .filter(|l| !l.is_empty()),
        RegionSource::Workspace { name, col, row } => store::load_workspaces()
            .into_iter()
            .find(|w| w.name == *name)
            .map(|ws| ws.tiling_for(*col, *row).layout)
            .filter(|l| !l.is_empty()),
    }
}

/// The region's stored gap/ratio, with the CLI flags as fallback while the
/// region never recorded them ([`store::UNSET`] sentinel). The watcher
/// used to overwrite stored values with its startup flags every retile.
pub(crate) fn effective_gap_ratio(source: &RegionSource, flags: &Flags) -> (f64, f64) {
    let (g, r) = match source {
        RegionSource::Zone => store::load_zone()
            .map(|z| (z.gap, z.ratio))
            .unwrap_or((store::UNSET, store::UNSET)),
        RegionSource::Workspace { name, col, row } => store::load_workspaces()
            .into_iter()
            .find(|w| w.name == *name)
            .map(|ws| {
                let ct = ws.tiling_for(*col, *row);
                (ct.gap, ct.ratio)
            })
            .unwrap_or((store::UNSET, store::UNSET)),
    };
    (
        if g < 0.0 { flags.eff_gap() } else { g },
        if r < 0.0 { flags.eff_ratio() } else { r },
    )
}

/// Does the region STILL exist as this watcher's region? Identity, not
/// just existence: a workspace resized to fewer cells leaves the watched
/// cell outside the box (the old watcher kept tiling a rectangle that no
/// longer belongs to anything), and a deleted-and-recreated zone must not
/// let the old watcher adopt the new one.
pub(crate) fn source_exists(source: &RegionSource) -> bool {
    match source {
        RegionSource::Zone => store::load_zone().is_some_and(|z| {
            // pid 0 = a zone restored by undo (no watcher) — a standalone
            // `watch` may adopt it; a live pid that isn't ours is another
            // watcher's zone
            z.pid == 0 || z.pid == std::process::id()
        }),
        RegionSource::Workspace { name, col, row } => store::load_workspaces()
            .iter()
            .find(|w| w.name == *name)
            .is_some_and(|w| *col < w.cols.max(1) && *row < w.rows.max(1)),
    }
}

/// Persist a placement's seniority plus the layout it was placed with.
/// Gap/ratio only fill in while unset — the watcher must not clobber a
/// user-chosen `--gap 0` (or any explicit value) with its own flags.
/// Save errors are logged, not swallowed; a vanished region is skipped
/// WITHOUT saving (the store list may have failed to load — writing it
/// back empty would destroy the user's workspaces).
pub(crate) fn persist_order(
    source: &RegionSource,
    order: &[u64],
    layout: &str,
    gap: f64,
    ratio: f64,
) {
    persist_order_impl(source, order, layout, gap, ratio, false)
}

/// The explicit-`tile` variant: the CLI's gap/ratio ARE the user's intent,
/// so they overwrite stored values instead of only filling unset ones.
pub(crate) fn persist_order_forced(
    source: &RegionSource,
    order: &[u64],
    layout: &str,
    gap: f64,
    ratio: f64,
) {
    persist_order_impl(source, order, layout, gap, ratio, true)
}

fn persist_order_impl(
    source: &RegionSource,
    order: &[u64],
    layout: &str,
    gap: f64,
    ratio: f64,
    force: bool,
) {
    match source {
        RegionSource::Zone => {
            if let Some(mut z) = store::load_zone() {
                z.order = order.to_vec();
                z.layout = layout.to_string();
                if force || z.gap < 0.0 {
                    z.gap = gap;
                }
                if force || z.ratio < 0.0 {
                    z.ratio = ratio;
                }
                if let Err(e) = store::save_zone(&z) {
                    eprintln!("driftwm-ws: {e}");
                }
            }
        }
        RegionSource::Workspace { name, col, row } => {
            let mut wss = store::load_workspaces();
            let Some(ws) = wss.iter_mut().find(|w| w.name == *name) else {
                eprintln!("driftwm-ws: workspace '{name}' vanished — tiling state not saved");
                return;
            };
            let mut ct = ws.tiling_for(*col, *row);
            ct.order = order.to_vec();
            ct.layout = layout.to_string();
            if force || ct.gap < 0.0 {
                ct.gap = gap;
            }
            if force || ct.ratio < 0.0 {
                ct.ratio = ratio;
            }
            ws.set_cell_tiling(ct);
            if let Err(e) = store::save_workspaces(&wss) {
                eprintln!("driftwm-ws: {e}");
            }
        }
    }
}

pub(crate) fn persist_params(source: &RegionSource, params: &Params) {
    match source {
        RegionSource::Zone => {
            if let Some(mut z) = store::load_zone() {
                z.params = Some(params.clone());
                if let Err(e) = store::save_zone(&z) {
                    eprintln!("driftwm-ws: {e}");
                }
            }
        }
        RegionSource::Workspace { name, col, row } => {
            let mut wss = store::load_workspaces();
            let Some(ws) = wss.iter_mut().find(|w| w.name == *name) else {
                eprintln!("driftwm-ws: workspace '{name}' vanished — params not saved");
                return;
            };
            let mut ct = ws.tiling_for(*col, *row);
            ct.params = Some(params.clone());
            ws.set_cell_tiling(ct);
            if let Err(e) = store::save_workspaces(&wss) {
                eprintln!("driftwm-ws: {e}");
            }
        }
    }
}

pub(crate) fn ref_of(source: &RegionSource) -> RegionRef {
    match source {
        RegionSource::Zone => RegionRef::Zone,
        RegionSource::Workspace { name, col, row } => RegionRef::Workspace {
            name: name.clone(),
            col: *col,
            row: *row,
        },
    }
}

/// The watcher pid recorded for the region (0 = none). Zones have always
/// carried one; workspace cells got the field with the palette work.
pub(crate) fn watcher_pid(source: &RegionSource) -> u32 {
    match source {
        RegionSource::Zone => store::load_zone().map(|z| z.pid).unwrap_or(0),
        RegionSource::Workspace { name, col, row } => store::load_workspaces()
            .iter()
            .find(|w| w.name == *name)
            .map(|ws| ws.tiling_for(*col, *row).pid)
            .unwrap_or(0),
    }
}

/// Record `pid` as the region's watcher. The spawner writes the child's
/// pid BEFORE the child starts (so its own claim check passes and a
/// racing second spawn loses), and the child re-asserts it on startup.
pub(crate) fn claim_watcher(source: &RegionSource, pid: u32) {
    match source {
        RegionSource::Zone => {
            if let Some(mut z) = store::load_zone() {
                z.pid = pid;
                if let Err(e) = store::save_zone(&z) {
                    eprintln!("driftwm-ws: {e}");
                }
            }
        }
        RegionSource::Workspace { name, col, row } => {
            let mut wss = store::load_workspaces();
            if let Some(ws) = wss.iter_mut().find(|w| w.name == *name) {
                let mut ct = ws.tiling_for(*col, *row);
                ct.pid = pid;
                ws.set_cell_tiling(ct);
                if let Err(e) = store::save_workspaces(&wss) {
                    eprintln!("driftwm-ws: {e}");
                }
            }
        }
    }
}

/// Wipe the region's tiling RULE entirely — `tile off`. The region itself
/// (zone outline, workspace box) survives; gap/ratio survive too (they are
/// the user's tuning, not structure). pid drops to 0 so a still-alive
/// watcher sees it lost ownership and exits.
pub(crate) fn clear_tiling_rule(source: &RegionSource) {
    match source {
        RegionSource::Zone => {
            if let Some(mut z) = store::load_zone() {
                z.layout = String::new();
                z.order = Vec::new();
                z.params = None;
                z.panes = Vec::new();
                z.pid = 0;
                if let Err(e) = store::save_zone(&z) {
                    eprintln!("driftwm-ws: {e}");
                }
                let _ = crate::boxes::regen_if_active();
            }
        }
        RegionSource::Workspace { name, col, row } => {
            let mut wss = store::load_workspaces();
            if let Some(ws) = wss.iter_mut().find(|w| w.name == *name) {
                let mut ct = ws.tiling_for(*col, *row);
                ct.layout = String::new();
                ct.order = Vec::new();
                ct.params = None;
                ct.pid = 0;
                ws.set_cell_tiling(ct);
                if let Err(e) = store::save_workspaces(&wss) {
                    eprintln!("driftwm-ws: {e}");
                }
            }
        }
    }
}

/// The region's rect, derived from the store NOW — not a snapshot. Cells
/// move with their workspace; zones keep their frozen geometry but a
/// deleted record yields None (the watcher's cue to exit).
pub(crate) fn source_region(source: &RegionSource) -> Option<Rect> {
    match source {
        RegionSource::Zone => store::load_zone().map(|z| Rect::new(z.cx, z.cy, z.w, z.h)),
        RegionSource::Workspace { name, col, row } => {
            let ws = store::load_workspaces()
                .into_iter()
                .find(|w| w.name == *name)?;
            let (cw, ch) = ws.cell_size();
            let grid = CellGrid {
                cols: ws.cols,
                rows: ws.rows,
                cell_w: cw,
                cell_h: ch,
                cx: ws.cx,
                cy: ws.cy,
            };
            Some(grid.cell_rect(*col, *row))
        }
    }
}

/// Journal-undo helpers: write a swap/resize entry's order/params back
/// into the region's store. A region that no longer exists (zone deleted,
/// workspace removed) is skipped — its state died with it. Legacy refs
/// restore the whole-workspace fields they were written against.
pub(crate) fn restore_ref_order(r: &RegionRef, order: &[u64]) {
    match r {
        RegionRef::Zone => {
            if let Some(mut z) = store::load_zone() {
                z.order = order.to_vec();
                let _ = store::save_zone(&z);
            }
        }
        RegionRef::Workspace { name, col, row } => {
            let mut wss = store::load_workspaces();
            if let Some(ws) = wss.iter_mut().find(|w| w.name == *name) {
                let mut ct = ws.tiling_for(*col, *row);
                ct.order = order.to_vec();
                ws.set_cell_tiling(ct);
                let _ = store::save_workspaces(&wss);
            }
        }
        RegionRef::WorkspaceLegacy(name) => {
            let mut wss = store::load_workspaces();
            if let Some(ws) = wss.iter_mut().find(|w| w.name == *name) {
                ws.order = order.to_vec();
                let _ = store::save_workspaces(&wss);
            }
        }
    }
}

pub(crate) fn restore_ref_layout(r: &RegionRef, layout: &str) {
    match r {
        RegionRef::Zone => {
            if let Some(mut z) = store::load_zone() {
                z.layout = layout.to_string();
                let _ = store::save_zone(&z);
            }
        }
        RegionRef::Workspace { name, col, row } => {
            let mut wss = store::load_workspaces();
            if let Some(ws) = wss.iter_mut().find(|w| w.name == *name) {
                let mut ct = ws.tiling_for(*col, *row);
                ct.layout = layout.to_string();
                ws.set_cell_tiling(ct);
                let _ = store::save_workspaces(&wss);
            }
        }
        RegionRef::WorkspaceLegacy(name) => {
            let mut wss = store::load_workspaces();
            if let Some(ws) = wss.iter_mut().find(|w| w.name == *name) {
                ws.layout = layout.to_string();
                let _ = store::save_workspaces(&wss);
            }
        }
    }
}

pub(crate) fn restore_ref_params(r: &RegionRef, params: Option<&Params>) {
    match (r, params) {
        (RegionRef::Zone, Some(p)) => {
            if let Some(mut z) = store::load_zone() {
                z.params = Some(p.clone());
                let _ = store::save_zone(&z);
            }
        }
        (RegionRef::Workspace { name, col, row }, Some(p)) => {
            let mut wss = store::load_workspaces();
            if let Some(ws) = wss.iter_mut().find(|w| w.name == *name) {
                let mut ct = ws.tiling_for(*col, *row);
                ct.params = Some(p.clone());
                ws.set_cell_tiling(ct);
                let _ = store::save_workspaces(&wss);
            }
        }
        (RegionRef::WorkspaceLegacy(name), Some(p)) => {
            let mut wss = store::load_workspaces();
            if let Some(ws) = wss.iter_mut().find(|w| w.name == *name) {
                ws.params = Some(p.clone());
                let _ = store::save_workspaces(&wss);
            }
        }
        _ => {}
    }
}

/// Restore a region's WHOLE tiling state (undo/redo of tile/retile).
pub(crate) fn restore_ref_tiling(r: &RegionRef, state: &TilingState) {
    match r {
        RegionRef::Zone => {
            if let Some(mut z) = store::load_zone() {
                z.order = state.order.clone();
                z.layout = state.layout.clone();
                z.gap = state.gap;
                z.ratio = state.ratio;
                z.params = state.params.clone();
                let _ = store::save_zone(&z);
            }
        }
        RegionRef::Workspace { name, col, row } => {
            let mut wss = store::load_workspaces();
            if let Some(ws) = wss.iter_mut().find(|w| w.name == *name) {
                let mut ct = ws.tiling_for(*col, *row);
                ct.order = state.order.clone();
                ct.layout = state.layout.clone();
                ct.gap = state.gap;
                ct.ratio = state.ratio;
                ct.params = state.params.clone();
                ws.set_cell_tiling(ct);
                let _ = store::save_workspaces(&wss);
            }
        }
        RegionRef::WorkspaceLegacy(name) => {
            let mut wss = store::load_workspaces();
            if let Some(ws) = wss.iter_mut().find(|w| w.name == *name) {
                ws.order = state.order.clone();
                ws.layout = state.layout.clone();
                ws.gap = state.gap;
                ws.ratio = state.ratio;
                ws.params = state.params.clone();
                let _ = store::save_workspaces(&wss);
            }
        }
    }
}

/// Every member is gone — drop the seniority order (the layout survives so
/// the next window tiles the same way) and the zone's pane previews.
pub(crate) fn clear_region_tiling(source: &RegionSource) {
    match source {
        RegionSource::Zone => {
            if let Some(mut z) = store::load_zone() {
                z.order.clear();
                z.panes.clear();
                let _ = store::save_zone(&z);
                let _ = crate::boxes::regen_if_active();
            }
        }
        RegionSource::Workspace { name, col, row } => {
            let mut wss = store::load_workspaces();
            if let Some(ws) = wss.iter_mut().find(|w| w.name == *name) {
                let mut ct = ws.tiling_for(*col, *row);
                ct.order.clear();
                ws.set_cell_tiling(ct);
                let _ = store::save_workspaces(&wss);
            }
        }
    }
}

fn pick_windows<'a>(
    state: &'a State,
    region: &Rect,
    flags: &Flags,
) -> Result<Vec<&'a Window>, String> {
    if let Some(ids) = &flags.ids {
        // explicit ids still respect the "widgets, stand-ins and
        // tiling-ignored windows are never tiled" contract — silently
        // tiling a widget would fight driftwm
        let mut out: Vec<&Window> = Vec::new();
        let mut skipped: Vec<String> = Vec::new();
        for id in ids {
            match state.windows.iter().find(|w| w.id == *id) {
                None => return Err(format!("no window with id {id}")),
                Some(w) if w.is_widget || w.suspended || w.tiling_ignore => {
                    skipped.push(format!("{id} ({})", name_of(w)))
                }
                Some(w) => out.push(w),
            }
        }
        if out.is_empty() {
            return Err(format!(
                "all requested windows are widgets, stand-ins or tiling-ignored: {}",
                skipped.join(", ")
            ));
        }
        if !skipped.is_empty() {
            eprintln!(
                "driftwm-ws: skipping widget/stand-in window(s): {}",
                skipped.join(", ")
            );
        }
        return Ok(out);
    }
    Ok(state.tileable_in(region))
}

/// The region's tiling parameters for re-placement: the layout it was
/// tiled with plus gap/ratio ([`store::UNSET`] = the 12px/0.5 defaults).
/// Workspace cells refuse until their first `tile`.
fn region_params(source: &RegionSource) -> Result<(String, f64, f64), String> {
    let (layout, gap, ratio) = match source {
        RegionSource::Zone => {
            let Some(z) = store::load_zone() else {
                return Err("the tiling zone vanished".into());
            };
            (z.layout, z.gap, z.ratio)
        }
        RegionSource::Workspace { name, col, row } => {
            let ws = store::load_workspaces()
                .into_iter()
                .find(|w| w.name == *name)
                .ok_or_else(|| format!("workspace '{name}' vanished"))?;
            let ct = ws.tiling_for(*col, *row);
            (ct.layout, ct.gap, ct.ratio)
        }
    };
    if layout.is_empty() {
        return Err("this cell was never tiled — tile it first (mod+g)".into());
    }
    Ok((
        layout,
        if gap < 0.0 { 12.0 } else { gap },
        if ratio < 0.0 { 0.5 } else { ratio },
    ))
}

/// What `fill` targets.
#[derive(Clone, Copy, Debug, PartialEq)]
pub(crate) enum FillTarget {
    /// The camera's region: workspace cell, sub-workspace, tiling zone
    /// (display-sized fallback on bare canvas) — `mod+m`.
    Region,
    /// The entire workspace box — script-facing; deliberately NOT on a
    /// keybind (whole-workspace fills get messy with zoning and tiling).
    WholeBox,
    /// driftwm's own fit-window-snapped, outside a workspace only —
    /// `mod+shift+m`.
    Native,
}

/// `fill` — the focused window fills the camera's region (`mod+m`): the
/// workspace cell, sub-workspace, or tiling zone you're looking at, or the
/// ENTIRE workspace box with [`FillTarget::WholeBox`]. Bare canvas falls
/// back to a display-sized region at the camera, mirroring the old native
/// fit-window. Journaled, so undo restores the window's geometry.
///
/// A dynamically tiled region refuses: its watcher would immediately
/// re-tile the filled window (pinned, but the arrangement churns) — tiling
/// is the fill mechanism there.
pub fn fill(ipc: &mut Ipc, flags: &Flags, target: FillTarget) -> Result<String, String> {
    let state = state::fetch(ipc)?;
    let out = state.active_output().ok_or("no outputs present")?.clone();
    let focused = state.focused().ok_or("no focused window")?;
    if focused.is_widget || focused.suspended {
        return Err("the focused window can't be filled (widget or stand-in)".into());
    }
    if focused.mode != "Normal" {
        return Err(format!(
            "the focused window is in {} mode — exit it first",
            focused.mode.to_lowercase()
        ));
    }

    // fill is a WINDOW-centric action: the region is the one containing
    // the focused window, never the one under the camera. Camera-based
    // resolution made a window pulled OUT of a tiling zone teleport back
    // into it — or into whatever cell the camera happened to be over.
    let win_center = (focused.position.0, focused.position.1);

    if target == FillTarget::Native {
        // driftwm's own fit — but only OUTSIDE a workspace, and outside a
        // DYNAMICALLY TILED zone (inside those, mod+m or the tiling's own
        // resize is the move; a screen-fit there reads as a misfire)
        match region_for_point(&out, win_center, false) {
            Ok((_, _, RegionSource::Workspace { .. })) => {
                return Err(
                    "the focused window is inside a workspace — `mod+m` fills its cell or zone; the native screen-fit works outside".into(),
                );
            }
            Ok((_, _, RegionSource::Zone))
                if stored_layout_for(&RegionSource::Zone).is_some()
                    && watch::is_our_watcher(watcher_pid(&RegionSource::Zone)) =>
            {
                return Err(
                    "the focused window is in a dynamically tiled zone — resize within the tiling or turn tiling off there first".into(),
                );
            }
            _ => {}
        }
        return ipc
            .request(&ipc::action_req("fit-window-snapped"))
            .map(|_| "fit the focused window to the screen (driftwm's native fit)".to_string())
            .map_err(|e| format!("fit-window-snapped failed: {e}"));
    }
    let whole_box = target == FillTarget::WholeBox;

    // the region containing the WINDOW; `--region viewport` keeps its
    // explicit camera anchoring; bare canvas grows the window
    // display-sized WHERE IT IS — never teleported to the camera
    let (region, region_note, source) = if flags.region.as_deref() == Some("viewport") {
        pick_region_for_flags(&out, flags)?
    } else {
        match region_for_point(&out, win_center, false) {
            Ok((r, note, src)) => (r, note, Some(src)),
            Err(_) => {
                let (dw, dh) = store::effective_display(out.size);
                (
                    Rect::new(win_center.0, win_center.1, dw, dh),
                    "a display-sized region around the window".to_string(),
                    None,
                )
            }
        }
    };
    let (region, region_note) = match (&source, whole_box) {
        (Some(RegionSource::Workspace { name, .. }), true) => {
            let ws = store::load_workspaces()
                .into_iter()
                .find(|w| w.name == *name)
                .ok_or_else(|| format!("workspace '{name}' vanished"))?;
            (ws.rect(), format!("workspace '{name}'"))
        }
        // a zone already IS its whole box
        _ => (region, region_note),
    };

    if let Some(src) = &source
        && stored_layout_for(src).is_some()
        && watch::is_our_watcher(watcher_pid(src))
    {
        return Err(
            "the region is dynamically tiled — its watcher would immediately re-tile the window; turn tiling off here first (pallet → 'Tiling off here', or `driftwm-ws tile off`)".into(),
        );
    }

    let before = crate::journal::Geo {
        id: focused.id,
        x: focused.position.0,
        y: focused.position.1,
        w: focused.size.0,
        h: focused.size.1,
    };
    if let Err(e) = ipc.request(&ipc::move_req(focused.id, (region.cx, region.cy))) {
        return Err(format!("move failed: {e}"));
    }
    if let Err(e) = ipc.request(&ipc::resize_req(focused.id, (region.w, region.h))) {
        return Err(format!("resize failed: {e}"));
    }
    // settle BEFORE reading back: the reply echoes the request, not the
    // client's committed size
    wait_geometry_settled(ipc, &[focused.id], 1500);
    let pos = ipc
        .request(&ipc::move_get_req(focused.id))
        .ok()
        .and_then(|v| v.get("Position").cloned());
    let size = ipc
        .request(&ipc::resize_get_req(focused.id))
        .ok()
        .and_then(|v| v.get("Size").cloned());
    let after = crate::journal::Geo {
        id: focused.id,
        x: pos
            .as_ref()
            .and_then(|p| p["x"].as_f64())
            .unwrap_or(region.cx),
        y: pos
            .as_ref()
            .and_then(|p| p["y"].as_f64())
            .unwrap_or(region.cy),
        w: size
            .as_ref()
            .and_then(|s| s["width"].as_f64())
            .unwrap_or(region.w),
        h: size
            .as_ref()
            .and_then(|s| s["height"].as_f64())
            .unwrap_or(region.h),
    };
    let message = format!(
        "filled {} to {region_note} ({:.0}x{:.0})",
        focused.app_id, after.w, after.h
    );
    crate::journal::record(
        crate::journal::Kind::Geometry {
            before: vec![before],
            after: vec![after],
            regions: Vec::new(),
        },
        format!("filled {} to {region_note}", focused.app_id),
    );
    Ok(message)
}

pub(crate) fn flags_with(flags: &Flags, gap: f64, ratio: f64) -> Flags {
    Flags {
        ids: flags.ids.clone(),
        gap: Some(gap),
        scope: flags.scope.clone(),
        cluster: flags.cluster,
        ratio: Some(ratio),
        region: flags.region.clone(),
        layout: flags.layout.clone(),
        window: flags.window,
        json: flags.json,
    }
}

/// A slot's display name — reserved slots name themselves.
fn b_name(w: Option<&&Window>, id: u64) -> String {
    match (w, id == EMPTY_SLOT) {
        (Some(w), false) => name_of(w),
        _ => "the reserved slot".into(),
    }
}

fn name_of(w: &Window) -> String {
    if w.app_id.is_empty() {
        format!("window {}", w.id)
    } else {
        w.app_id.clone()
    }
}

/// Push the final pane rects into the zone record (translucent previews)
/// and redraw the background outlines.
fn sync_zone_panes(source: &RegionSource, panes: &[Rect]) {
    if !matches!(source, RegionSource::Zone) {
        return;
    }
    if let Some(mut z) = store::load_zone() {
        z.panes = panes.iter().map(|r| [r.cx, r.cy, r.w, r.h]).collect();
        let _ = store::save_zone(&z);
        let _ = crate::boxes::regen_if_active();
    }
}

/// The reflow note inside a placement's message, if any.
fn note_of(placement: &Placement) -> String {
    placement
        .message
        .split_once("; ")
        .map(|(_, note)| format!(" ({note})"))
        .unwrap_or_default()
}

/// `split <left|right|up|down>`: the focused pane halves and the half on
/// side `dir` becomes a RESERVED empty slot — the next window that joins
/// the region fills it (zones auto-adopt, so: split, open a window, it
/// lands in the reserved half). The focused window takes the opposite
/// half. Native where the layout family can express the split (master
/// rows, strips along their axis, the nested chain's last leaf, and the
/// master column's left/right split via a bsp conversion); other
/// directions refuse with the one that works.
#[allow(clippy::too_many_arguments)]
pub fn split(ipc: &mut Ipc, dir_arg: &str, flags: &Flags) -> Result<String, String> {
    let state = state::fetch(ipc)?;
    let out = state.active_output().ok_or("no outputs present")?.clone();
    let (region, region_note, source) = pick_region(&out)?;
    let picked = state.tileable_in(&region);
    if picked.is_empty() {
        return Err(format!(
            "no tileable windows in {region_note} — nothing to split"
        ));
    }
    let (layout, gap, ratio) = region_params(&source)?;
    let flags = flags_with(flags, gap, ratio);
    let dir = Dir::parse(dir_arg).ok_or("usage: driftwm-ws split <left|right|up|down>")?;

    let stored = stored_order_for(&source);
    let order = resolve_order(&stored, &picked, &region);
    let params = stored_params_for(&source)
        .unwrap_or_else(|| geometry::default_params(&layout, ratio, order.len()));
    let panes = geometry::layout_panes_p(&layout, &params, region, order.len(), gap)?;

    let focused = state
        .windows
        .iter()
        .find(|w| w.is_focused)
        .ok_or("no focused window — split halves the focused window's pane")?;
    let Some(fi) = order.iter().position(|&id| id == focused.id) else {
        return Err(format!("the focused window isn't tiled in {region_note}"));
    };

    let (new_layout, new_params, first_flipped) =
        geometry::params_with_split(&params, &layout, &panes, fi, dir, region, gap)?;
    let new_panes =
        geometry::layout_panes_p(&new_layout, &new_params, region, order.len() + 1, gap)?;
    // the two new halves must both clear the pane floor — a split that
    // produces 40px panes just sets up a cramped window for later
    for half in new_panes.iter().skip(fi).take(2) {
        if half.w < geometry::MIN_PANE || half.h < geometry::MIN_PANE {
            return Err(format!(
                "that would leave a pane under {:#.0}px — shrink the gap or tile a bigger region first",
                geometry::MIN_PANE
            ));
        }
    }

    // the reserved half sits on dir's side; WHICH sequence slot that is
    // depends on whether the layout's new split flips its children
    // (spiral alternates sides — the old code always assumed unflipped)
    let reserve_positive = matches!(dir, Dir::Right | Dir::Down);
    let mut new_order = order.clone();
    if reserve_positive == first_flipped {
        new_order.insert(fi, EMPTY_SLOT);
    } else {
        new_order.insert(fi + 1, EMPTY_SLOT);
    }

    // the store leads the geometry (the watcher judges against it)
    persist_order(&source, &new_order, &new_layout, gap, ratio);
    persist_params(&source, &new_params);
    let placed = place(
        ipc,
        &new_layout,
        &region,
        region_note.as_str(),
        &new_order,
        &picked,
        &flags,
        &[],
        Some(&new_params),
        Journal::Split {
            region: ref_of(&source),
            layout_before: layout.clone(),
            layout_after: new_layout.clone(),
            order_before: order.clone(),
            order_after: new_order.clone(),
            params_before: Some(params.clone()),
            params_after: Some(new_params.clone()),
            label: format!("split {} {}", name_of(focused), dir.name()),
        },
    )?;
    sync_zone_panes(&source, &placed.panes);
    let side = match dir {
        Dir::Left => "left",
        Dir::Right => "right",
        Dir::Up => "top",
        Dir::Down => "bottom",
    };
    Ok(format!(
        "split {} {} in {region_note} — the {side} half is reserved; the next window here fills it{}",
        name_of(focused),
        dir.name(),
        note_of(&placed)
    ))
}

/// `swap <left|right|up|down|<window-id>>`: the focused window exchanges
/// seniority slots with another member — the direct answer to the
/// placement order being seniority-based. Both windows take each other's
/// slot; a member the user (or their client) manually resized keeps its
/// committed size through the swap, and the layout reflows around it. The
/// swapped order persists, so retiles keep it.
pub fn swap(ipc: &mut Ipc, arg: &str, flags: &Flags) -> Result<String, String> {
    let state = state::fetch(ipc)?;
    let out = state.active_output().ok_or("no outputs present")?.clone();
    let (region, region_note, source) = pick_region(&out)?;
    let picked = state.tileable_in(&region);
    if picked.len() < 2 {
        return Err(format!(
            "need two tiled windows to swap — {region_note} has {}",
            picked.len()
        ));
    }
    let (layout, gap, ratio) = region_params(&source)?;
    let flags = flags_with(flags, gap, ratio);
    let stored = stored_order_for(&source);
    let order = resolve_order(&stored, &picked, &region);
    let params = stored_params_for(&source);
    let panes = geometry::layout_panes_p(
        &layout,
        params
            .as_ref()
            .unwrap_or(&geometry::default_params(&layout, ratio, order.len())),
        region,
        order.len(),
        gap,
    )?;

    let focused = state
        .windows
        .iter()
        .find(|w| w.is_focused)
        .ok_or("no focused window — swap moves the focused window")?;
    let Some(fi) = order.iter().position(|&id| id == focused.id) else {
        return Err(format!("the focused window isn't tiled in {region_note}"));
    };
    let pi = match arg.parse::<u64>() {
        Ok(id) => {
            let Some(pi) = order.iter().position(|&o| o == id) else {
                return Err(format!("window {id} isn't tiled in {region_note}"));
            };
            if pi == fi {
                return Err("a window can't swap with itself".into());
            }
            pi
        }
        Err(_) => {
            let dir =
                Dir::parse(arg).ok_or("usage: driftwm-ws swap <left|right|up|down|<window-id>>")?;
            geometry::pane_neighbor(&panes, fi, dir).ok_or_else(|| {
                format!(
                    "nothing tiled {} of {} — it's at the edge",
                    dir.name(),
                    name_of(focused)
                )
            })?
        }
    };
    let by_id: std::collections::HashMap<u64, &Window> =
        picked.iter().map(|w| (w.id, *w)).collect();
    let (a, b) = (by_id[&order[fi]], b_name(by_id.get(&order[pi]), order[pi]));

    let mut new_order = order.clone();
    new_order.swap(fi, pi);
    // members the user (or their client) resized keep their committed size
    // through the swap; the layout reflows around them
    let fixed: Vec<u64> = order
        .iter()
        .zip(&panes)
        .filter(|(id, pane)| match by_id.get(*id) {
            Some(w) => (w.size.0 - pane.w).abs() > 2.0 || (w.size.1 - pane.h).abs() > 2.0,
            None => false, // reserved slots have no size to preserve
        })
        .map(|(id, _)| *id)
        .collect();

    // the store leads the geometry: the watcher judges sizes against panes
    // derived from the STORED order — persisting the swap first makes this
    // command's own writes look pane-consistent to it instead of user
    // resizes (and a crash mid-place converges to the swap on the next
    // retile)
    persist_order(&source, &new_order, &layout, gap, ratio);
    let placed = place(
        ipc,
        &layout,
        &region,
        region_note.as_str(),
        &new_order,
        &picked,
        &flags,
        &fixed,
        params.as_ref(),
        Journal::Swap {
            region: ref_of(&source),
            order_before: order.clone(),
            order_after: new_order.clone(),
            label: format!("swapped {} ↔ {}", name_of(a), b),
        },
    )?;
    sync_zone_panes(&source, &placed.panes);
    Ok(format!(
        "swapped {} ↔ {} in {region_note}{}",
        name_of(a),
        b,
        note_of(&placed)
    ))
}

/// `resize <left|right|up|down> [px=60 | NN%]`: size the focused pane along
/// an axis — `right`/`down` grow it, `left`/`up` shrink it (i3's default
/// keybind model). The step is screen px, or `NN%` of the region's span
/// along the resize axis (so `10%` means the same fraction on any display).
/// The boundary that moves is the pane's right/bottom companion — or its
/// left/top one at the region edge — so the opposite arrow always undoes
/// the previous step. Panes are freeform now: ratios run 2–98% of the span
/// and the only hard floor is [`geometry::MIN_PANE`] (20px) — a client
/// whose own minimum size refuses the new geometry simply clamps, and the
/// reflow pass keeps the layout tight around it. The params persist, so a
/// resize survives retiles, and it starts from the committed arrangement,
/// so manual drags compose with it.
pub fn resize(ipc: &mut Ipc, dir_arg: &str, amount: &str, flags: &Flags) -> Result<String, String> {
    let state = state::fetch(ipc)?;
    let out = state.active_output().ok_or("no outputs present")?.clone();
    let (region, region_note, source) = pick_region(&out)?;
    let picked = state.tileable_in(&region);
    if picked.len() < 2 {
        return Err(format!(
            "need two tiled windows to resize a boundary — {region_note} has {}",
            picked.len()
        ));
    }
    let (layout, gap, ratio) = region_params(&source)?;
    let flags = flags_with(flags, gap, ratio);
    let dir =
        Dir::parse(dir_arg).ok_or("usage: driftwm-ws resize <left|right|up|down> [px|NN%]")?;
    let horizontal = matches!(dir, Dir::Left | Dir::Right);
    let px = parse_amount(amount, if horizontal { region.w } else { region.h })?;

    let stored = stored_order_for(&source);
    let order = resolve_order(&stored, &picked, &region);
    let by_id: std::collections::HashMap<u64, &Window> =
        picked.iter().map(|w| (w.id, *w)).collect();
    let focused = state
        .windows
        .iter()
        .find(|w| w.is_focused)
        .ok_or("no focused window — resize moves the focused window's boundary")?;
    let Some(fi) = order.iter().position(|&id| id == focused.id) else {
        return Err(format!("the focused window isn't tiled in {region_note}"));
    };

    // start from the committed arrangement so manual resizes compose; when
    // it's not representable (clamped clients), fall back to stored params
    let defaults = geometry::default_params(&layout, ratio, order.len());
    let panes0 = geometry::layout_panes_p(
        &layout,
        stored_params_for(&source).as_ref().unwrap_or(&defaults),
        region,
        order.len(),
        gap,
    )?;
    // reserved slots contribute their own pane to the round-trip
    let rects: Vec<Rect> = order
        .iter()
        .zip(&panes0)
        .map(|(id, pane)| match by_id.get(id) {
            Some(w) => w.rect(),
            None => *pane,
        })
        .collect();
    let candidate = geometry::params_from_panes(&layout, region, &rects, gap);
    let params = match geometry::layout_panes_p(&layout, &candidate, region, order.len(), gap) {
        Ok(derived) if geometry::panes_match(&derived, &rects, 8.0) => candidate,
        _ => stored_params_for(&source)
            .unwrap_or_else(|| geometry::default_params(&layout, ratio, order.len())),
    };
    let panes = geometry::layout_panes_p(&layout, &params, region, order.len(), gap)?;
    let new_params = geometry::adjust_boundary(&layout, &params, &panes, fi, dir, px, region, gap)?;
    let new_panes = geometry::layout_panes_p(&layout, &new_params, region, order.len(), gap)?;
    // reject a step that would squeeze a CHANGED pane under the floor —
    // already-small clamped panes must not veto unrelated resizes
    for (i, (before, after)) in panes.iter().zip(&new_panes).enumerate() {
        let changed = (before.w - after.w).abs() > 0.5 || (before.h - after.h).abs() > 0.5;
        if changed && (after.w < geometry::MIN_PANE || after.h < geometry::MIN_PANE) {
            let name = by_id
                .get(&order[i])
                .map(|w| name_of(w))
                .unwrap_or_else(|| "the reserved slot".to_string());
            return Err(format!(
                "that would leave {name} under {:#.0}px — refused",
                geometry::MIN_PANE
            ));
        }
    }

    // store leads geometry (same contract as swap): the watcher's
    // post-settle judgment sees sizes matching the persisted params
    persist_params(&source, &new_params);
    let placed = place(
        ipc,
        &layout,
        &region,
        region_note.as_str(),
        &order,
        &picked,
        &flags,
        &[],
        Some(&new_params),
        Journal::Resize {
            region: ref_of(&source),
            params_before: Some(params),
            params_after: Some(new_params.clone()),
            label: format!("resized {} {}px {}", name_of(focused), px, dir.name()),
        },
    )?;
    sync_zone_panes(&source, &placed.panes);
    Ok(format!(
        "resized {} {}px {}{}",
        name_of(focused),
        px,
        dir.name(),
        note_of(&placed)
    ))
}

/// A resize step: screen px, or `NN%` of the region's span along the
/// resize axis. The percent form scales across displays — `10%` of a
/// 4K column is twice `10%` of a 1080p one.
fn parse_amount(amount: &str, span: f64) -> Result<f64, String> {
    let amount = amount.trim();
    if let Some(pct) = amount.strip_suffix('%') {
        let p: f64 = pct
            .trim()
            .parse()
            .map_err(|_| format!("bad percent step '{amount}' — use e.g. 10%"))?;
        if !p.is_finite() || p <= 0.0 || p > 100.0 {
            return Err(format!("percent step must be 0–100, got '{amount}'"));
        }
        Ok(p / 100.0 * span)
    } else {
        let px: f64 = amount
            .parse()
            .map_err(|_| format!("bad step '{amount}' — use px (60) or a percent (10%)"))?;
        if !px.is_finite() || px <= 0.0 {
            return Err("resize step must be a positive number".into());
        }
        Ok(px)
    }
}

/// bspwm-style adoption: the newcomer's slot goes adjacent to `anchor`'s
/// and the anchor's pane halves along its longer axis — the newcomer
/// takes the half on `dir`'s side (right/below for wide frames, above/
/// below for tall ones). Returns the (possibly family-changed) layout,
/// the new seniority order and the split params — `None` when the layout
/// can't express the split (the caller then appends instead), the anchor
/// isn't tiled, a reserved slot awaits the newcomer, or the anchor pane
/// is too small to halve.
pub(crate) fn adopt_newcomer(
    layout: &str,
    params: Option<&Params>,
    order: &[u64],
    newcomer: u64,
    anchor: u64,
    region: Rect,
    gap: f64,
) -> Option<(String, Vec<u64>, Params)> {
    if order.contains(&newcomer)
        || newcomer == anchor
        || !order.contains(&anchor)
        || order.contains(&EMPTY_SLOT)
    {
        return None;
    }
    let fi = order.iter().position(|&id| id == anchor)?;
    let n = order.len().max(1);
    let defaults = default_params(layout, 0.5, n);
    let panes = layout_panes_p(layout, params.unwrap_or(&defaults), region, n, gap).ok()?;
    let pane = panes.get(fi)?;
    // bspwm's rule: cut perpendicular to the longer side
    let dir = if pane.w >= pane.h {
        Dir::Right
    } else {
        Dir::Down
    };
    let along = if matches!(dir, Dir::Left | Dir::Right) {
        pane.w
    } else {
        pane.h
    };
    if (along - gap) / 2.0 < MIN_PANE {
        return None; // too small to halve — append instead
    }
    let (new_layout, new_params, flipped) = params_with_split(
        params.unwrap_or(&defaults),
        layout,
        &panes,
        fi,
        dir,
        region,
        gap,
    )
    .ok()?;
    if flipped {
        return None; // spiral's flipped halves would seat the newcomer on the wrong side
    }
    let mut new_order = order.to_vec();
    let insert_at = match dir {
        Dir::Right | Dir::Down => fi + 1,
        _ => fi,
    };
    new_order.insert(insert_at, newcomer);
    Some((new_layout, new_order, new_params))
}

/// How many windows committed a size different from their ideal pane
/// (beyond a 1px rounding allowance).
fn clamped_count(panes: &[Rect], actual: &[Option<(f64, f64)>]) -> usize {
    actual
        .iter()
        .zip(panes)
        .filter(|(a, p)| match a {
            Some((w, h)) => (w - p.w).abs() > 1.0 || (h - p.h).abs() > 1.0,
            None => false,
        })
        .count()
}

/// Poll windows' geometry until it stops changing — the client has
/// committed the last resize. Driftwm refuses a resize while a previous
/// one is still settling ("under an interactive move or resize"), so
/// back-to-back resizes must wait this out. Timeout is the ceiling, not
/// the goal.
pub(crate) fn wait_geometry_settled(ipc: &mut Ipc, ids: &[u64], timeout_ms: u64) {
    use std::time::{Duration, Instant};
    let deadline = Instant::now() + Duration::from_millis(timeout_ms);
    let read = |ipc: &mut Ipc| -> Vec<(f64, f64)> {
        ids.iter()
            .map(|&id| {
                ipc.request(&ipc::resize_get_req(id))
                    .map(|v| ipc::parse_size(&v))
                    .unwrap_or((0.0, 0.0))
            })
            .collect()
    };
    let mut last = read(ipc);
    while Instant::now() < deadline {
        std::thread::sleep(Duration::from_millis(80));
        let cur = read(ipc);
        if cur == last {
            return;
        }
        last = cur;
    }
}

/// Placement seniority: the stored order's survivors keep their slots,
/// newcomers fill reserved empty slots first and append at the end, and
/// members whose windows died or left the region drop. A region with no
/// stored order derives it geometrically — leftmost-topmost becomes the
/// master (Y is UP: topmost is the larger y).
pub(crate) fn resolve_order(stored: &[u64], picked: &[&Window], region: &Rect) -> Vec<u64> {
    let live: std::collections::HashSet<u64> = picked.iter().map(|w| w.id).collect();
    let in_region = |id: u64| -> bool {
        picked
            .iter()
            .find(|w| w.id == id)
            .map(|w| region.intersects(&w.rect()))
            .unwrap_or(false)
    };
    let mut order: Vec<u64> = stored
        .iter()
        .copied()
        .filter(|id| *id == EMPTY_SLOT || (live.contains(id) && in_region(*id)))
        .collect();
    for w in picked {
        if !order.contains(&w.id) {
            // a newcomer's first claim is a reserved slot, if one exists
            match order.iter().position(|&o| o == EMPTY_SLOT) {
                Some(h) => order[h] = w.id,
                None => order.push(w.id),
            }
        }
    }
    if stored.is_empty() {
        let mut sorted = picked.to_vec();
        sorted.sort_by(|a, b| {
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
        order = sorted.iter().map(|w| w.id).collect();
    }
    order
}

/// Recompute panes around clamped clients. Grid is unsupported (2D
/// redistribution needs containers — a later milestone).
pub(crate) fn reflow(
    layout: &str,
    region: Rect,
    panes: &[Rect],
    actual: &[Option<(f64, f64)>],
    gap: f64,
) -> Option<Vec<Rect>> {
    match layout {
        "vstrip" | "hstrip" => {
            let vertical = layout == "vstrip";
            let region_len = if vertical { region.w } else { region.h };
            let clamped: Vec<Option<f64>> = actual
                .iter()
                .zip(panes)
                .map(|(a, p)| {
                    a.map(|(w, h)| if vertical { w } else { h })
                        .filter(|l| (l - if vertical { p.w } else { p.h }).abs() > 1.0)
                })
                .collect();
            // the committed sizes alone overflow the region — no
            // arrangement fits; the caller keeps the ideal panes and
            // the clamped client(s) overflow them
            let lengths = geometry::stack_redistribute(region_len, gap, &clamped)?;
            Some(
                lengths
                    .iter()
                    .enumerate()
                    .map(|(i, l)| stack_pane(region, gap, &lengths[..i], *l, vertical))
                    .collect(),
            )
        }
        "master" => {
            if panes.len() < 2 {
                // one window: nothing to redistribute — the clamped report
                // stands on its own
                return None;
            }
            let (m_ideal, r_ideal) = (panes[0].w, panes[1].w);
            let m_actual = actual[0]
                .map(|(w, _)| w)
                .filter(|w| (w - m_ideal).abs() > 1.0);
            let r_actual = actual[1..]
                .iter()
                .filter_map(|a| a.map(|(w, _)| w))
                .find(|w| (w - r_ideal).abs() > 1.0);
            let (m_col, r_col) =
                match geometry::master_width_reflow(region.w, gap, m_actual, r_actual) {
                    Some((mc, rc)) => (mc, rc),
                    // the committed widths can't share the region — overlap is
                    // worse than stacking everything at its true size
                    None => return None,
                };

            // right column: redistribute heights around clamped clients
            let r_clamped: Vec<Option<f64>> = actual[1..]
                .iter()
                .zip(panes[1..].iter())
                .map(|(a, p)| a.map(|(_, h)| h).filter(|h| (h - p.h).abs() > 1.0))
                .collect();
            // the heights redistribution can also fail (clamped clients
            // taller than the region allows) — that must give up (None),
            // not skip the fallback via `?`
            let heights = geometry::stack_redistribute(region.h, gap, &r_clamped)?;

            let master =
                Rect::new(region.left() + m_col / 2.0, region.cy, m_col, region.h).shrunk(gap);
            let rcx = region.right() - r_col / 2.0;
            let mut panes_out = vec![master];
            let mut cursor = region.top() - gap / 2.0;
            for h in &heights {
                panes_out.push(Rect::new(rcx, cursor - h / 2.0, r_col - gap, *h));
                cursor -= gap + h;
            }
            Some(panes_out)
        }
        _ => None,
    }
}

/// `vertical` (a vstrip) advances along X; hstrip stacks down the Y axis.
/// Panes keep the ideal layout's gap/2 inset from the region's edges.
/// The i-th pane of a stacked axis with per-pane (post-shrink) lengths.
fn stack_pane(region: Rect, gap: f64, before: &[f64], len: f64, vertical: bool) -> Rect {
    if vertical {
        let along_x = region.left() + gap / 2.0 + before.iter().map(|l| l + gap).sum::<f64>();
        Rect::new(along_x + len / 2.0, region.cy, len, region.h - gap)
    } else {
        let top = region.top() - gap / 2.0 - before.iter().map(|l| l + gap).sum::<f64>();
        Rect::new(region.cx, top - len / 2.0, region.w - gap, len)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::geometry::Rect;
    use crate::state::Pos;
    use crate::tile;

    fn win(id: u64, x: f64, y: f64) -> Window {
        Window {
            id,
            position: Pos(x, y),
            size: Pos(100.0, 100.0),
            app_id: String::new(),
            title: String::new(),
            is_focused: false,
            is_widget: false,
            tiling_ignore: false,
            suspended: false,
            mode: "Normal".into(),
        }
    }

    /// The live regression: master + 7 right-column windows where two
    /// clients committed ~full-height sizes. The heights redistribution
    /// can't hold them; the committed stack must take over and every pane
    /// must stay non-overlapping.
    #[test]
    fn reflow_unfeasible_yields_none_so_the_ideal_panes_survive() {
        // the live regression: master + 7 right-column windows where two
        // clients committed ~full-height sizes. No arrangement fits them —
        // reflow must give up (None) so the caller keeps the ideal panes
        // and the layout's shape, instead of collapsing everything into a
        // committed column.
        let region = Rect::new(0.0, 0.0, 1920.0, 1160.0);
        let panes = geometry::layout_panes("master", region, 8, 12.0, 0.5).unwrap();
        let mut actual: Vec<Option<(f64, f64)>> = vec![None; 8];
        actual[1] = Some((948.0, 1116.0)); // obsidian: committed ~full height
        actual[2] = Some((948.0, 270.0)); // code-oss: clamped
        assert_eq!(reflow("master", region, &panes, &actual, 12.0), None);
    }

    #[test]
    fn resolve_order_derives_leftmost_topmost_first() {
        let region = Rect::new(0.0, 0.0, 1000.0, 1000.0);
        // same x: the TOP window (larger y — Y is up) wins the master slot
        let w1 = win(1, 0.0, -100.0);
        let w2 = win(2, 0.0, 100.0);
        let picked = vec![&w1, &w2];
        let order = resolve_order(&[], &picked, &region);
        assert_eq!(order, vec![2, 1], "topmost (larger y) must come first");
        // different x: leftmost wins
        let w3 = win(3, 100.0, 0.0);
        let w4 = win(4, -100.0, 0.0);
        let picked = vec![&w3, &w4];
        let order = resolve_order(&[], &picked, &region);
        assert_eq!(order, vec![4, 3]);
    }

    #[test]
    fn params_family_mismatch_is_ignored() {
        // a Params::Master left over from a master era must not feed bsp
        assert!(!params_family_matches(
            "bsp",
            &Params::Master {
                frac: 0.5,
                rows: vec![0.5]
            }
        ));
        assert!(params_family_matches(
            "bsp",
            &Params::Tree { splits: vec![0.5] }
        ));
    }

    #[test]
    fn resize_steps_parse_px_and_percent() {
        let close = |a: f64, b: f64| assert!((a - b).abs() < 1e-9, "{a} != {b}");
        let region_w = 1920.0;
        close(parse_amount("60", region_w).unwrap(), 60.0);
        // percent resolves against the region's axis span
        close(parse_amount("10%", region_w).unwrap(), 192.0);
        close(parse_amount("2.5%", region_w).unwrap(), 48.0);
        close(parse_amount(" 10% ", region_w).unwrap(), 192.0);
        // refuse nonsense loudly
        for bad in ["0", "-5", "150%", "nan%", "abc", ""] {
            assert!(parse_amount(bad, region_w).is_err(), "{bad} should refuse");
        }
    }

    #[test]
    fn adopt_newcomer_splits_the_anchor_pane() {
        let region = Rect::new(0.0, 0.0, 400.0, 200.0);
        let order = vec![1u64, 2, 3, 4];
        // 2x2 nest: pane 0 is 200x100 — wide frame → side-by-side split
        let (layout, new_order, new_params) =
            tile::adopt_newcomer("grid", None, &order, 9, 1, region, 0.0).unwrap();
        assert_eq!(layout, "grid");
        // the newcomer sits right after the anchor
        assert_eq!(new_order, vec![1, 9, 2, 3, 4]);
        // derived: anchor and newcomer each half of the old pane 0; the
        // bottom row is untouched
        let derived = geometry::layout_panes_p("grid", &new_params, region, 5, 0.0).unwrap();
        assert_eq!(derived.len(), 5);
        assert!((derived[0].w - 100.0).abs() < 1e-9, "{}", derived[0].w);
        assert!((derived[1].w - 100.0).abs() < 1e-9, "{}", derived[1].w);
        assert!((derived[2].w - 200.0).abs() < 1e-9, "{}", derived[2].w);
        assert!((derived[4].w - 200.0).abs() < 1e-9, "{}", derived[4].w);
    }

    #[test]
    fn adopt_newcomer_falls_back_when_the_layout_cannot_express_it() {
        let region = Rect::new(0.0, 0.0, 400.0, 200.0);
        // bsp chain: only the LAST leaf can split — an earlier anchor
        // falls back to append (None)
        let order = vec![1u64, 2, 3];
        assert!(tile::adopt_newcomer("bsp", None, &order, 9, 1, region, 0.0).is_none());
        // the last leaf CAN adopt
        let (layout, new_order, _) =
            tile::adopt_newcomer("bsp", None, &order, 9, 3, region, 0.0).unwrap();
        assert_eq!(layout, "bsp");
        assert_eq!(new_order, vec![1, 2, 3, 9]);
        // a reserved slot waits for the newcomer — no adoption split
        assert!(tile::adopt_newcomer("grid", None, &[1, u64::MAX, 2], 9, 1, region, 0.0).is_none());
        // newcomer already seated → nothing to do
        assert!(tile::adopt_newcomer("grid", None, &[1, 9], 9, 1, region, 0.0).is_none());
        // anchor not tiled → None
        assert!(tile::adopt_newcomer("grid", None, &[1, 2], 9, 7, region, 0.0).is_none());
    }

    #[test]
    fn adopt_newcomer_stacks_tall_frames() {
        // a TALL anchor frame splits up/down instead of side-by-side —
        // the nest wraps the pane in a stacked sub-container
        let region = Rect::new(0.0, 0.0, 100.0, 400.0);
        let order = vec![1u64, 2];
        let (layout, new_order, new_params) =
            tile::adopt_newcomer("grid", None, &order, 9, 1, region, 0.0).unwrap();
        assert_eq!(layout, "grid");
        assert_eq!(new_order, vec![1, 9, 2]);
        let derived = geometry::layout_panes_p("grid", &new_params, region, 3, 0.0).unwrap();
        assert_eq!(derived.len(), 3);
        // the anchor keeps the top half, newcomer below it
        assert!((derived[0].h - 200.0).abs() < 1e-9, "{}", derived[0].h);
        assert!((derived[1].h - 200.0).abs() < 1e-9, "{}", derived[1].h);
        assert!((derived[0].w - 50.0).abs() < 1e-9, "{}", derived[0].w);
        // …and flat layouts that can't express the wrap fall back to
        // appending (vstrip has no sub-containers)
        assert!(tile::adopt_newcomer("vstrip", None, &order, 9, 1, region, 0.0).is_none());
    }

    #[test]
    fn menu_entries_and_actions_roundtrip() {
        // with a rule: presets + auto + off
        let entries = menu_entries(Some("master"));
        assert!(entries.iter().any(|e| e.starts_with("auto ")));
        assert!(entries.contains(&"turn tiling off here".to_string()));
        // every entry maps to an action
        for e in &entries {
            assert!(menu_action(e).is_some(), "no action for entry '{e}'");
        }
        // without a rule there's nothing to turn off
        let entries = menu_entries(None);
        assert!(!entries.contains(&"turn tiling off here".to_string()));
        // the preset entries dispatch to all six layouts
        let layouts: std::collections::HashSet<&str> = entries
            .iter()
            .filter_map(|e| match menu_action(e) {
                Some(MenuAction::Layout(l)) => Some(l),
                _ => None,
            })
            .collect();
        assert_eq!(
            layouts,
            ["master", "grid", "vstrip", "hstrip", "bsp", "spiral"]
                .into_iter()
                .collect()
        );
        // rofi free-text input maps to None (not a crash)
        assert!(menu_action("rm -rf /").is_none());
        assert!(menu_action("").is_none());
    }

    #[test]
    fn pick_windows_filters_widgets_from_explicit_ids() {
        let mut widget = win(5, 0.0, 0.0);
        widget.is_widget = true;
        let normal = win(6, 100.0, 0.0);
        let state = State {
            camera: Pos(0.0, 0.0),
            zoom: 1.0,
            windows: vec![widget, normal],
            outputs: Vec::new(),
        };
        let region = Rect::new(0.0, 0.0, 1000.0, 1000.0);
        let flags = Flags {
            ids: Some(vec![5, 6]),
            ..Flags::default()
        };
        let picked = pick_windows(&state, &region, &flags).unwrap();
        assert_eq!(picked.iter().map(|w| w.id).collect::<Vec<_>>(), vec![6]);
    }

    #[test]
    fn tiling_ignored_windows_are_never_picked() {
        let mut ignored = win(7, 0.0, 0.0);
        ignored.tiling_ignore = true;
        let normal = win(8, 100.0, 0.0);
        let state = State {
            camera: Pos(0.0, 0.0),
            zoom: 1.0,
            windows: vec![ignored, normal],
            outputs: Vec::new(),
        };
        let region = Rect::new(0.0, 0.0, 1000.0, 1000.0);
        // region picks
        assert_eq!(
            state
                .tileable_in(&region)
                .iter()
                .map(|w| w.id)
                .collect::<Vec<_>>(),
            vec![8]
        );
        // explicit ids report the skip like widgets do
        let flags = Flags {
            ids: Some(vec![7, 8]),
            ..Flags::default()
        };
        let picked = pick_windows(&state, &region, &flags).unwrap();
        assert_eq!(picked.iter().map(|w| w.id).collect::<Vec<_>>(), vec![8]);
        // every-window-ignored is the all-skipped error
        let flags = Flags {
            ids: Some(vec![7]),
            ..Flags::default()
        };
        assert!(
            pick_windows(&state, &region, &flags)
                .unwrap_err()
                .contains("tiling-ignored")
        );
    }
}
