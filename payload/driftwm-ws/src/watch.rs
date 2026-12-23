use crate::geometry::{self, Rect};
use crate::ipc::Ipc;
use crate::state::{self, Window};
use crate::{Flags, store, tile};

/// Standalone watch: capture the current region, tile it, hold it as a
/// tiling zone until killed.
pub fn run(flags: &Flags) -> Result<String, String> {
    let mut ipc = Ipc::connect()?;

    let state = state::fetch(&mut ipc)?;
    let out = state.active_output().ok_or("no outputs present")?.clone();
    let (region, _note, source) = tile::pick_region(&out)?;
    // ownership first: an existing zone belongs to its own watcher —
    // tiling here and only then exiting used to leave an extra retile
    // (and journal entry) behind
    if !tile::source_exists(&source) {
        return Err(
            "the region belongs to another watcher (or is gone) — delete it there first".into(),
        );
    }
    let initial: Vec<&Window> = state.members_in(&region);
    if initial.is_empty() {
        return Err("no tileable windows in the region — nothing to watch".into());
    }
    let order = tile::stored_order_for(&source);
    let (gap, ratio) = tile::effective_gap_ratio(&source, flags);
    let owned_flags = crate::tile::flags_with(flags, gap, ratio);
    let flags = &owned_flags;

    let first = tile::place(
        &mut ipc,
        &flags.layout,
        &region,
        "",
        &order,
        &initial,
        flags,
        &[],
        tile::stored_params_for(&source).as_ref(),
        tile::Journal::Tile {
            region: Some(tile::ref_of(&source)),
            before: tile::region_tiling(&source),
            label: String::new(),
        },
    )?;
    tile::persist_order(
        &source,
        &first.order,
        &flags.layout,
        flags.eff_gap(),
        flags.eff_ratio(),
    );
    // claim the region's watcher pid — an adopted pid-0 zone (restored by
    // undo) becomes ours; the loop's ownership check expects it
    tile::claim_watcher(&source, std::process::id());
    println!(
        "{}; watching — retiles when windows open or close inside it (ctrl-c stops)",
        first.message
    );

    run_loop(source, flags, first.order)
}

/// Is `pid` a live driftwm-ws process? The comm check keeps a recycled
/// pid from being mistaken for our watcher. Both spellings of our own
/// binary name count — cargo mangles the crate name's hyphen for test
/// harness binaries (`driftwm_ws-<hash>`).
pub fn is_our_watcher(pid: u32) -> bool {
    if pid == 0 {
        return false;
    }
    std::fs::read_to_string(format!("/proc/{pid}/comm"))
        .map(|comm| comm.starts_with("driftwm-ws") || comm.starts_with("driftwm_ws"))
        .unwrap_or(false)
}

/// Kill the watcher process recorded in a zone record — but only if the
/// pid is actually a driftwm-ws process. A stale zone file whose pid was
/// recycled by an unrelated process used to get signalled blindly.
/// Returns whether a watcher of ours was stopped.
pub fn kill_watcher_if_ours(pid: u32) -> bool {
    if !is_our_watcher(pid) {
        return false;
    }
    std::process::Command::new("kill")
        .arg(pid.to_string())
        .status()
        .map(|s| s.success())
        .unwrap_or(false)
}

/// Wait until a signalled watcher is actually gone (SIGTERM is
/// asynchronous). A dying watcher may still be mid-retile with store
/// writes in flight — `tile off` must not clear the rule until those
/// writes are done, or the dying watcher re-persists the rule it just
/// placed. Gives up after the timeout; the ownership check covers the
/// rest on the watcher's next tick (which won't come — it is dying).
pub fn await_watcher_exit(pid: u32, timeout_ms: u64) {
    let deadline = std::time::Instant::now() + std::time::Duration::from_millis(timeout_ms);
    while is_our_watcher(pid) && std::time::Instant::now() < deadline {
        std::thread::sleep(std::time::Duration::from_millis(50));
    }
}

/// A fixed region for a spawned watcher — resolved from the store, never
/// the camera: the spawned process must not depend on where the user was
/// looking when `tile auto` ran.
#[derive(Clone, Debug, PartialEq)]
pub(crate) enum Pinned {
    Zone,
    Cell { name: String, col: u32, row: u32 },
}

impl Pinned {
    fn source(&self) -> tile::RegionSource {
        match self {
            Pinned::Zone => tile::RegionSource::Zone,
            Pinned::Cell { name, col, row } => tile::RegionSource::Workspace {
                name: name.clone(),
                col: *col,
                row: *row,
            },
        }
    }
}

/// Split `--pinned zone | --pinned [workspace] <name> <col> <row>` out of
/// the watch args; the rest go to parse_flags. The `workspace` keyword
/// disambiguates a workspace literally named "zone".
pub(crate) fn split_pinned(args: &[String]) -> Result<(Option<Pinned>, Vec<String>), String> {
    let Some(i) = args.iter().position(|a| a == "--pinned") else {
        return Ok((None, args.to_vec()));
    };
    let name = args
        .get(i + 1)
        .ok_or("--pinned needs 'zone' or '<workspace> <col> <row>'")?;
    // (pinned, how many tokens after --pinned the spec consumed)
    let pinned = match name.as_str() {
        "zone" => (Pinned::Zone, 2),
        "workspace" => {
            let name = args
                .get(i + 2)
                .ok_or("--pinned workspace needs <name> <col> <row>")?;
            let col = args
                .get(i + 3)
                .ok_or("--pinned workspace needs <name> <col> <row>")?
                .parse::<u32>()
                .map_err(|_| "col must be a number")?;
            let row = args
                .get(i + 4)
                .ok_or("--pinned workspace needs <name> <col> <row>")?
                .parse::<u32>()
                .map_err(|_| "row must be a number")?;
            (
                Pinned::Cell {
                    name: name.clone(),
                    col,
                    row,
                },
                5,
            )
        }
        other => {
            let col = args
                .get(i + 2)
                .ok_or("--pinned needs '<workspace> <col> <row>'")?
                .parse::<u32>()
                .map_err(|_| "col must be a number")?;
            let row = args
                .get(i + 3)
                .ok_or("--pinned needs '<workspace> <col> <row>'")?
                .parse::<u32>()
                .map_err(|_| "row must be a number")?;
            (
                Pinned::Cell {
                    name: other.to_string(),
                    col,
                    row,
                },
                4,
            )
        }
    };
    let mut rest: Vec<String> = args[..i].to_vec();
    rest.extend_from_slice(&args[i + pinned.1..]);
    Ok((Some(pinned.0), rest))
}

/// Spawn a detached watcher child for a pinned region. stdout+stderr go
/// to a log under the state dir — keybind spawns discard stderr, and a
/// watcher that can't say why it died is undiagnosable. Returns the
/// child's pid: the caller records it immediately, so the child finds its
/// pid already claimed and a racing second spawn loses the claim.
pub(crate) fn spawn_detached(pinned: &Pinned) -> Result<u32, String> {
    let exe = std::env::current_exe().map_err(|e| format!("resolving our binary: {e}"))?;
    let mut cmd = std::process::Command::new(exe);
    cmd.args(["watch", "--pinned"]);
    match pinned {
        Pinned::Zone => cmd.arg("zone"),
        Pinned::Cell { name, col, row } => cmd.args([name, &col.to_string(), &row.to_string()]),
    };
    let log = watch_log_path(pinned);
    if let Some(dir) = log.parent() {
        let _ = std::fs::create_dir_all(dir);
    }
    let oversized = std::fs::metadata(&log)
        .map(|m| m.len() > 256 * 1024)
        .unwrap_or(false);
    let file = if oversized {
        std::fs::File::create(&log) // truncate a runaway log
    } else {
        std::fs::OpenOptions::new()
            .create(true)
            .append(true)
            .open(&log)
    }
    .map_err(|e| format!("opening {}: {e}", log.display()))?;
    let errs = file
        .try_clone()
        .map_err(|e| format!("sharing the watch log handle: {e}"))?;
    cmd.stdin(std::process::Stdio::null())
        .stdout(file)
        .stderr(errs);
    let child = cmd
        .spawn()
        .map_err(|e| format!("spawning the watcher: {e}"))?;
    Ok(child.id())
}

/// Where a spawned watcher's output lands.
fn watch_log_path(pinned: &Pinned) -> std::path::PathBuf {
    let mut path = store::state_dir();
    path.push(match pinned {
        Pinned::Zone => "watch-zone.log".to_string(),
        Pinned::Cell { name, col, row } => {
            let safe: String = name
                .chars()
                .map(|c| {
                    if c.is_alphanumeric() || c == '-' || c == '_' {
                        c
                    } else {
                        '_'
                    }
                })
                .collect();
            format!("watch-{safe}-{col}-{row}.log")
        }
    });
    path
}

/// The spawned/revived watcher entry point: watch a FIXED region resolved
/// from the store, never the camera. Claims the region's watcher pid (a
/// region another live watcher of ours already claimed → quiet exit),
/// requires an existing tiling rule, and enters the shared retile loop.
/// No initial placement — the spawner (`tile auto`) seats windows before
/// spawning, so the loop's own triggers take it from there.
pub fn run_pinned(pinned: &Pinned, flags: &Flags) -> Result<String, String> {
    let source = pinned.source();
    let stored_pid = tile::watcher_pid(&source);
    let mine = std::process::id();
    if stored_pid != mine && is_our_watcher(stored_pid) {
        // another live watcher owns this region — nothing to do
        return Ok(String::new());
    }
    if stored_pid != mine {
        tile::claim_watcher(&source, mine);
    }
    let region =
        tile::source_region(&source).ok_or("the region is gone — watcher exiting".to_string())?;
    let layout = tile::stored_layout_for(&source)
        .ok_or("the region has no tiling rule — `tile auto` starts one".to_string())?;
    let (gap, ratio) = tile::effective_gap_ratio(&source, flags);
    let owned = tile::flags_with(flags, gap, ratio);
    let order = tile::stored_order_for(&source);
    println!(
        "watching the pinned region ({:.0}, {:.0}) {:.0}x{:.0} — layout '{layout}' (ctrl-c stops)",
        region.cx, region.cy, region.w, region.h
    );
    run_loop(source, &owned, order)
}

/// Per-tick ownership check: the watcher exits when its region is gone
/// (deleted zone, removed or shrunk workspace), its rule was cleared
/// (`tile off` drops the pid to 0), or another watcher claimed the
/// region's pid. Ok = keep watching; Err = the exit reason.
pub(crate) fn watch_still_owned(source: &tile::RegionSource) -> Result<(), String> {
    let mine = std::process::id();
    match source {
        tile::RegionSource::Zone => {
            let Some(z) = store::load_zone() else {
                return Err("the tiling zone was deleted — watcher exiting".into());
            };
            if z.pid == mine {
                return Ok(());
            }
            Err(if z.pid == 0 {
                "the zone's tiling rule was cleared — watcher exiting".into()
            } else {
                "another watcher claimed the zone — watcher exiting".into()
            })
        }
        tile::RegionSource::Workspace { name, col, row } => {
            let Some(ws) = store::load_workspaces()
                .into_iter()
                .find(|w| w.name == *name)
            else {
                return Err(format!("workspace '{name}' was removed — watcher exiting"));
            };
            if *col >= ws.cols.max(1) || *row >= ws.rows.max(1) {
                return Err(format!(
                    "cell ({col}, {row}) is outside '{name}' — watcher exiting"
                ));
            }
            let pid = ws.tiling_for(*col, *row).pid;
            if pid == mine {
                return Ok(());
            }
            Err(if pid == 0 {
                "the cell's tiling rule was cleared — watcher exiting".into()
            } else {
                "another watcher claimed the cell — watcher exiting".into()
            })
        }
    }
}

/// The retile loop every tiling zone shares. Three triggers:
///
/// 1. **membership** — a window opens inside the region or a member
///    closes: re-place the layout;
/// 2. **dynamic resize** — a member the user manually resized (its size
///    changed and then settled): when the committed arrangement is
///    representable, bake it into the region's params (so retiles keep
///    it); otherwise pin the settled size and reflow around it;
/// 3. **store edits** — swap/resize commands rewrite the region's tiling
///    state in the store; the order/params re-read every tick keeps the
///    watcher's next retile consistent with them.
///
/// Membership is CENTER-SCOPED: only windows centered inside the watched
/// region participate (a window filled into an adjacent cell overlaps the
/// watched region's edge by a rounding pixel — rect-intersection membership
/// made the watcher yank such a window into its layout; centers partition,
/// so a window can only ever belong to one watched region). The watcher
/// once compared against every window on the canvas, which pulled
/// unrelated windows (even on other outputs) into the zone on its first
/// tick. Pans and position changes are deliberately ignored — reacting to
/// them means fighting the user mid-drag.
pub fn run_loop(
    source: tile::RegionSource,
    flags: &Flags,
    mut order: Vec<u64>,
) -> Result<String, String> {
    let mut ipc = Ipc::connect()?;
    // the region's rect is re-derived EVERY tick: workspace cells move
    // with their workspace, and a zone deleted mid-watch ends the loop
    let region = tile::source_region(&source)
        .ok_or("the watched region is gone — watcher exiting".to_string())?;
    let mut last_geo: std::collections::HashMap<u64, (f64, f64)> = state::fetch(&mut ipc)?
        .members_in(&region)
        .iter()
        .map(|w| (w.id, (w.size.0, w.size.1)))
        .collect();
    let mut consecutive_errors = 0u32;
    // the region member that had focus on the last stable tick — the
    // anchor for bspwm-style adoption of the next newcomer
    let mut last_focus: Option<u64> = None;

    loop {
        std::thread::sleep(std::time::Duration::from_millis(300));

        // the watcher dies with its region, its rule, or its ownership —
        // a deleted zone, a removed/shrunk workspace, `tile off` (pid 0)
        // or a rival claimant must not keep writing forever
        if let Err(reason) = watch_still_owned(&source) {
            return Ok(reason);
        }
        let region = match tile::source_region(&source) {
            Some(r) => r,
            None => return Ok("the watched region is gone — watcher exiting".into()),
        };

        let state = match state::fetch(&mut ipc) {
            Ok(s) => {
                consecutive_errors = 0;
                s
            }
            Err(e) => {
                consecutive_errors += 1;
                eprintln!("driftwm-ws: watch: {e}");
                if consecutive_errors >= 3 {
                    // the socket may have died with a compositor restart —
                    // reconnect instead of retrying a dead fd forever
                    if let Ok(fresh) = Ipc::connect() {
                        ipc = fresh;
                        // the compositor may have restarted: ids and sizes
                        // can belong to a different session now — drop the
                        // resize baseline and let the order re-sync from
                        // the store on the next tick
                        last_geo.clear();
                        eprintln!("driftwm-ws: watch: reconnected to driftwm");
                    }
                    consecutive_errors = 0;
                }
                continue;
            }
        };

        // the region's tiling state lives in the store; commands edit it
        // between our ticks
        let stored = tile::stored_order_for(&source);
        if !stored.is_empty() {
            order = stored;
        }
        let params = tile::stored_params_for(&source);
        let layout = tile::stored_layout_for(&source).unwrap_or_else(|| flags.layout.clone());
        let (gap, ratio) = tile::effective_gap_ratio(&source, flags);
        let owned_flags = crate::tile::flags_with(flags, gap, ratio);
        let flags = &owned_flags;

        // CENTER-SCOPED members only — this is the watcher's membership
        // universe (see the module comment)
        let live: Vec<&Window> = state.members_in(&region);

        let mut next = live.iter().map(|w| w.id).collect::<Vec<_>>();
        next.sort();
        // reserved slots aren't members — they don't affect membership
        let mut prev: Vec<u64> = order
            .iter()
            .copied()
            .filter(|id| *id != tile::EMPTY_SLOT)
            .collect();
        prev.sort();
        let membership_changed = next != prev;

        // remember which member had focus — the anchor a future newcomer
        // will split (a new window takes focus itself, so this must be
        // recorded on ticks BEFORE it appears)
        if !membership_changed
            && let Some(f) = state.windows.iter().find(|w| w.is_focused)
            && live.iter().any(|w| w.id == f.id)
        {
            last_focus = Some(f.id);
        }

        if live.is_empty() {
            // every member left or closed: drop the seniority order (the
            // layout survives for the next window) instead of retile-
            // journaling an empty placement every tick — that loop used to
            // flush the whole undo history through the 64-entry cap
            if !prev.is_empty() {
                tile::clear_region_tiling(&source);
                order.clear();
                last_geo.clear();
                println!("driftwm-ws: watch: no members left in the region — order cleared");
            }
            continue;
        }

        let resized: Vec<u64> = live
            .iter()
            .filter(|w| {
                last_geo
                    .get(&w.id)
                    .map(|(lw, lh)| (w.size.0 - lw).abs() > 2.0 || (w.size.1 - lh).abs() > 2.0)
                    .unwrap_or(false)
            })
            .map(|w| w.id)
            .collect();

        if !membership_changed && resized.is_empty() {
            continue;
        }

        let mut picked = live;
        picked.sort_by(|a, b| {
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

        if membership_changed {
            let ids: Vec<u64> = picked.iter().map(|w| w.id).collect();
            tile::wait_geometry_settled(&mut ipc, &ids, 1200);
            let before_state = tile::region_tiling(&source);

            // bspwm-style adoption: each newcomer splits the pane of the
            // window that had focus before it appeared, instead of
            // appending at the end. Reserved split slots still fill
            // first (resolve_order handles those), and layouts that
            // can't express the split fall back to appending.
            let newcomers: Vec<u64> = picked
                .iter()
                .map(|w| w.id)
                .filter(|id| !prev.contains(id))
                .collect();
            let mut place_layout = layout.clone();
            let mut place_order = order.clone();
            let mut place_params = params.clone();
            let mut adopted_any = false;
            if let Some(anchor) = last_focus
                && picked.iter().any(|w| w.id == anchor)
            {
                for &newcomer in &newcomers {
                    match tile::adopt_newcomer(
                        &place_layout,
                        place_params.as_ref(),
                        &place_order,
                        newcomer,
                        anchor,
                        region,
                        flags.eff_gap(),
                    ) {
                        Some((new_layout, new_order, new_params)) => {
                            place_layout = new_layout;
                            place_order = new_order;
                            place_params = Some(new_params);
                            adopted_any = true;
                        }
                        None => break, // remaining newcomers append
                    }
                }
            }

            match tile::place(
                &mut ipc,
                &place_layout,
                &region,
                "",
                &place_order,
                &picked,
                flags,
                &[],
                place_params.as_ref(),
                tile::Journal::Tile {
                    region: Some(tile::ref_of(&source)),
                    before: before_state,
                    label: String::new(),
                },
            ) {
                Ok(placement) => {
                    order = placement.order.clone();
                    if adopted_any && let Some(p) = &place_params {
                        tile::persist_params(&source, p);
                    }
                    settle(&source, &place_layout, flags, &placement);
                    // baseline POST-placement geometry: the pre-placement
                    // snapshot misses newcomers entirely, and their manual
                    // resizes would go unnoticed
                    last_geo = refresh_baseline(&mut ipc, &region, &state);
                }
                Err(e) => eprintln!("driftwm-ws: watch retile: {e}"),
            }
            continue;
        }

        // dynamic resize: wait the writes out FIRST — a command's place or
        // an undo batch is still moving windows, and judging mid-flight
        // pins transient sizes. Then judge on settled geometry.
        tile::wait_geometry_settled(&mut ipc, &resized, 2000);
        let settled = match state::fetch(&mut ipc) {
            Ok(s) => s,
            Err(e) => {
                eprintln!("driftwm-ws: watch: {e}");
                continue;
            }
        };
        let live: Vec<&Window> = settled.members_in(&region);
        let mut next_now = live.iter().map(|w| w.id).collect::<Vec<_>>();
        next_now.sort();
        if next_now != prev {
            continue; // membership changed mid-settle — the next tick re-tiles
        }

        // candidates are members whose settled size deviates from the pane
        // their slot derives from the region's params. Sizes that MATCH the
        // derived panes are the layout's own doing — commands (swap/resize)
        // and undo batches write pane-sized geometry — and a bulk deviation
        // (every member off its pane at once, an undo restore) is not a
        // user resize either. (Known limit: with several members, a user
        // resizing every window simultaneously is still treated as a
        // restore — telling those apart needs the M4 daemon's write
        // attribution.)
        let by_id: std::collections::HashMap<u64, &Window> =
            live.iter().map(|w| (w.id, *w)).collect();
        let defaults = geometry::default_params(&layout, flags.eff_ratio(), order.len());
        let derived = geometry::layout_panes_p(
            &layout,
            params.as_ref().unwrap_or(&defaults),
            region,
            order.len(),
            flags.eff_gap(),
        )
        .ok();
        let deviates = |w: &Window| match (derived.as_ref(), order.iter().position(|&o| o == w.id))
        {
            (Some(p), Some(i)) => {
                (w.size.0 - p[i].w).abs() > 2.0 || (w.size.1 - p[i].h).abs() > 2.0
            }
            _ => true,
        };
        let candidates: Vec<u64> = resized
            .iter()
            .copied()
            .filter(|id| by_id.get(id).is_some_and(|w| deviates(w)))
            .collect();
        // the bulk-deviation check only makes sense with >1 member: a lone
        // window resizing IS a user resize, not an undo restore
        if candidates.is_empty() || (candidates.len() == live.len() && live.len() > 1) {
            last_geo = snapshot(&settled, &region);
            continue;
        }

        // the user's settled sizes become the layout's params when the
        // arrangement is representable — retiles then keep them instead of
        // reverting to the old split
        let mut picked = live;
        picked.sort_by(|a, b| {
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
        let rects: Vec<Rect> = order
            .iter()
            .filter_map(|id| by_id.get(id).map(|w| w.rect()))
            .collect();
        let candidate = geometry::params_from_panes(&layout, region, &rects, flags.eff_gap());
        let representable =
            geometry::layout_panes_p(&layout, &candidate, region, rects.len(), flags.eff_gap())
                .map(|d| geometry::panes_match(&d, &rects, 8.0))
                .unwrap_or(false);
        let holey = order.contains(&tile::EMPTY_SLOT);
        if representable && !holey && !rects.is_empty() {
            let before_state = tile::region_tiling(&source);
            match tile::place(
                &mut ipc,
                &layout,
                &region,
                "",
                &order,
                &picked,
                flags,
                &[],
                Some(&candidate),
                tile::Journal::Tile {
                    region: Some(tile::ref_of(&source)),
                    before: before_state,
                    label: String::new(),
                },
            ) {
                Ok(placement) => {
                    tile::persist_params(&source, &candidate);
                    order = placement.order.clone();
                    settle(&source, &layout, flags, &placement);
                    last_geo = refresh_baseline(&mut ipc, &region, &settled);
                }
                Err(e) => eprintln!("driftwm-ws: watch retile: {e}"),
            }
            continue;
        }

        // unrepresentable (client clamps, fallback stacks) — the old
        // contract: pin the settled sizes, reflow the rest around them
        let before_state = tile::region_tiling(&source);
        match tile::place(
            &mut ipc,
            &layout,
            &region,
            "",
            &order,
            &picked,
            flags,
            &candidates,
            params.as_ref(),
            tile::Journal::Tile {
                region: Some(tile::ref_of(&source)),
                before: before_state,
                label: String::new(),
            },
        ) {
            Ok(placement) => {
                order = placement.order.clone();
                settle(&source, &layout, flags, &placement);
                last_geo = refresh_baseline(&mut ipc, &region, &settled);
            }
            Err(e) => eprintln!("driftwm-ws: watch retile: {e}"),
        }
    }
}

/// Members' committed sizes — the baseline the resize trigger diffs against.
fn snapshot(state: &state::State, region: &Rect) -> std::collections::HashMap<u64, (f64, f64)> {
    state
        .members_in(region)
        .iter()
        .map(|w| (w.id, (w.size.0, w.size.1)))
        .collect()
}

/// Post-placement baseline: re-fetch so the snapshot reflects where the
/// placement actually landed (including newcomers), falling back to the
/// caller's state if the fetch fails.
fn refresh_baseline(
    ipc: &mut Ipc,
    region: &Rect,
    fallback: &state::State,
) -> std::collections::HashMap<u64, (f64, f64)> {
    match state::fetch(ipc) {
        Ok(fresh) => snapshot(&fresh, region),
        Err(_) => snapshot(fallback, region),
    }
}

/// Post-placement bookkeeping shared by all triggers (and by `tile auto`).
/// Persists order and layout while PRESERVING the region's stored gap/ratio
/// (only filling them while unset), and updates the zone's pane previews —
/// only for zone sources: a workspace watcher used to overwrite the real
/// zone's previews with unrelated panes.
pub(crate) fn settle(
    source: &tile::RegionSource,
    layout: &str,
    flags: &Flags,
    placement: &tile::Placement,
) {
    tile::persist_order(
        source,
        &placement.order,
        layout,
        flags.eff_gap(),
        flags.eff_ratio(),
    );
    if matches!(source, tile::RegionSource::Zone)
        && let Some(mut z) = store::load_zone()
    {
        z.panes = placement
            .panes
            .iter()
            .map(|r| [r.cx, r.cy, r.w, r.h])
            .collect();
        let _ = store::save_zone(&z);
        let _ = crate::boxes::regen_if_active();
    }
    println!("{}", placement.message);
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::process::{Command, Stdio};

    #[test]
    fn split_pinned_parses_zone_and_cells() {
        let a = |s: &[&str]| s.iter().map(|s| s.to_string()).collect::<Vec<_>>();
        let (pinned, rest) = split_pinned(&a(&["--pinned", "zone"])).unwrap();
        assert_eq!(pinned, Some(Pinned::Zone));
        assert!(rest.is_empty());

        // bare form
        let (pinned, rest) =
            split_pinned(&a(&["--gap", "2", "--pinned", "test2", "1", "0"])).unwrap();
        assert_eq!(
            pinned,
            Some(Pinned::Cell {
                name: "test2".into(),
                col: 1,
                row: 0
            })
        );
        assert_eq!(rest, a(&["--gap", "2"]));

        // the `workspace` keyword disambiguates a workspace named "zone"
        let (pinned, _) = split_pinned(&a(&["--pinned", "workspace", "zone", "0", "1"])).unwrap();
        assert_eq!(
            pinned,
            Some(Pinned::Cell {
                name: "zone".into(),
                col: 0,
                row: 1
            })
        );

        // no --pinned: args pass through untouched
        let (pinned, rest) = split_pinned(&a(&["--layout", "grid"])).unwrap();
        assert!(pinned.is_none());
        assert_eq!(rest, a(&["--layout", "grid"]));

        // malformed
        assert!(split_pinned(&a(&["--pinned"])).is_err());
        assert!(split_pinned(&a(&["--pinned", "test2", "x", "0"])).is_err());
        assert!(split_pinned(&a(&["--pinned", "test2", "0"])).is_err());
    }

    #[test]
    fn is_our_watcher_checks_the_comm() {
        // this test process IS a driftwm-ws binary
        assert!(is_our_watcher(std::process::id()));
        // pid 0 is never a watcher
        assert!(!is_our_watcher(0));
        // an unrelated live process isn't ours
        let mut sleeper = Command::new("sleep")
            .arg("5")
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .spawn()
            .expect("spawn sleep");
        assert!(!is_our_watcher(sleeper.id()));
        sleeper.kill().expect("kill sleep");
        let _ = sleeper.wait();
        // a dead pid isn't a watcher either
        assert!(!is_our_watcher(sleeper.id()));
    }

    #[test]
    fn pinned_source_roundtrips() {
        assert_eq!(Pinned::Zone.source(), tile::RegionSource::Zone);
        assert_eq!(
            Pinned::Cell {
                name: "ws2".into(),
                col: 3,
                row: 1
            }
            .source(),
            tile::RegionSource::Workspace {
                name: "ws2".into(),
                col: 3,
                row: 1
            }
        );
    }
}
