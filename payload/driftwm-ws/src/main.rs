mod boxes;
mod geometry;
mod ipc;
mod journal;
mod keybinds;
mod nav;
mod scratch;
mod semantic;
mod state;
mod store;
mod tile;
mod watch;
mod workspace;

use driftwm_ws_pallet as pallet;

pub struct Flags {
    ids: Option<Vec<u64>>,
    /// None = not passed on the CLI — commands then fall back to the
    /// region's stored gap/ratio (an explicit `tile --gap 0` must stay
    /// distinguishable from "no opinion", which used to reset gapless
    /// cells to 12px)
    gap: Option<f64>,
    scope: String,
    cluster: bool,
    ratio: Option<f64>,
    region: Option<String>,
    layout: String,
    window: bool,
    /// JSON output for the GUI-facing verbs (workspace list, pallet).
    json: bool,
}

impl Default for Flags {
    fn default() -> Self {
        Self {
            ids: None,
            gap: None,
            scope: "visible".into(),
            cluster: false,
            ratio: None,
            region: None,
            layout: "master".into(),
            window: false,
            json: false,
        }
    }
}

impl Flags {
    /// The gap to place with: the CLI value, else the 12px default.
    pub fn eff_gap(&self) -> f64 {
        self.gap.unwrap_or(12.0)
    }

    /// The ratio to place with: the CLI value, else the 0.5 default.
    pub fn eff_ratio(&self) -> f64 {
        self.ratio.unwrap_or(0.5)
    }
}

const USAGE: &str = "usage: driftwm-ws <command> ...

commands:
  workspace save [name]    save the active viewport as a workspace box
                           (auto-names wsN when omitted). A cols:rows token
                           in the name fixes the grid instead of deriving it
                           from the zoom — `2:2`, or `proj 2:3` names it
                           'proj'; cells stay display-sized, so 2:2 is a
                           2x2-display box
  workspace jump <name|next|prev> [=name escapes cycling]
                           frame a workspace (next/prev cycle by name)
  workspace list           list saved workspaces
  workspace list --json    the same list as JSON (GUI-facing: name, dot
                           color, box, cells, output)
  workspace remove <name>  delete a workspace (and its exported bookmark)
  workspace rename <old> <new>
                           rename a workspace, its bookmark and outline;
                           live cell watchers are stopped (they address the
                           workspace by name) — `tile auto` restarts tiling
  workspace color <name> <#RRGGBB|none>
                           set the workspace's dot/outline color; `none`
                           returns it to the automatic palette rotation
  workspace resize <name> <cols>x<rows>
                           change a workspace's cell grid
  workspace move <name> here | <x> <y>
                           reposition a workspace box — and every window
                           inside it — so its center lands at the camera
                           ('here') or an explicit canvas point; the
                           arrangement inside survives, undo moves it back
  workspace send <name|next|prev> [--cluster] [--id N]
                           move the focused window (or its cluster) into a
                           workspace's saved camera cell; `=name` addresses
                           a workspace literally (even one named next/prev);
                           `--id` sends that window without changing focus
  boxes sync [shader] [--apply] [--color #RRGGBB] [--width 2]
                           compose box outlines over the background shader
  tile <layout> [--ids 3,5] [--gap 12] [--ratio 0.5] [--region viewport]
                           tile windows over the camera's cell inside a
                           workspace box, or over the tiling zone.
                           --region viewport forces a display-sized region
                           centered on the camera instead.
                           layouts: master bsp spiral grid vstrip hstrip
  tile auto [--gap 12] [--ratio 0.5]
                           start dynamic tiling over the camera's region:
                           a region with a rule is only refreshed (un-tiled
                           windows get seated, nothing overridden) and its
                           watcher is (re)started; a ruleless region starts
                           a grid watcher
  tile off                 turn tiling off in the camera's region: the
                           watcher stops and the rule clears — windows stay
                           where they are, the zone/box stays, and undo
                           brings the rule back
  tile menu [--list]       rofi palette over the camera's region: pick a
                           tiling preset, dynamic auto, or turn tiling off
                           (--list prints the entries instead)
  pallet search <query>    the command pallet's ranked results as JSON:
                           commands, workspace verbs (jump/send/delete/
                           create) and tiling presets — verb prefixes
                           (del/to/new/tile) route the query, recents
                           boost. GUI-facing
  pallet history           the recent picks as JSON (the empty-query view)
  pallet history add       record a pick: candidate JSON on stdin
  workspace list --json    the workspace list as JSON (name, dot color,
                           box, cells, output) — GUI-facing
  split <left|right|up|down>
                           halve the focused pane and reserve the far half —
                           the next window opened here fills it
  swap <left|right|up|down|<window-id>>
                           exchange the focused window's tiling slot with a
                           neighbor's — both take each other's slot (a
                           manually resized pane keeps its size); the
                           arrangement survives retiles
  resize <left|right|up|down> [px=60 | NN%]
                           size the focused pane: right/down grow it, left/up
                           shrink it (undoing the last step) — everything
                           re-tiles and the split persists. Steps are px or a
                           percent of the region (10%); panes may run from ~2%
                           to 98% of the span (clients still enforce their own
                           minimum sizes)
  fill [workspace|native]  the focused window fills the camera's region: the
                           workspace cell / sub-workspace or tiling zone you
                           are in (bare canvas: a display-sized region at the
                           camera). `fill workspace` spans the whole
                           workspace box. Dynamically tiled regions refuse —
                           their watcher would re-tile the window.
                           `fill native` is driftwm's own fit-window-snapped,
                           outside a workspace only (mod+shift+m)
  keybinds sync [--apply]  report the driftwm-ws keymap against the driftwm
                           config: wired / missing / conflicts. --apply adds
                           the missing ones at the end of [keybindings]
                           (backing the config up first); existing bindings
                           are never overridden
  scratch on [--scope focused|visible] [--layout master|grid|vstrip|hstrip]
                           create a tiling zone at the camera: display-sized,
                           outlined in the background, visible windows tiled
                           inside; new windows here split the focused pane
                           (bspwm-style adoption)
  scratch off              delete the zone (windows stay where they are)
  scratch status           show the active zone
  watch [--pinned zone | --pinned [workspace] <name> <col> <row>]
       [--layout master] [--gap 12] [--ratio 0.5]
                           hold a region as a tiling zone: retiles when
                           windows open or close inside it, until killed.
                           --pinned watches a fixed store region instead of
                           the camera's — the spawned-watcher interface
                           `tile auto` uses (a fresh watcher claims the
                           region's pid; an already-claimed one exits)
  undo | redo              step the mutation journal back or forward
  overview [--full]        toggle a zoomed-out view (the workspace box when
                           inside one, else everything); --full always frames
  nav <up|down|left|right>
                           focus the nearest window in the direction and
                           center its sub-workspace
  hop <up|down|left|right>
                           move the camera to the neighboring sub-workspace
  back [up|down|left|right]
                           mouse-back navigation: toward the nearest screen
                           edge (or the given direction) — step to the next
                           sub-workspace, else focus the nearest window that
                           way; with the pointer near the middle, center the
                           focused (sub)workspace instead (like mod+c)
  move <up|down|left|right>
                           send the focused window to the neighboring
                           sub-workspace (both cells re-tile)
  center [--window]        center the current sub-workspace (--window: the
                           focused window, native)
  insets [top|bottom|left|right <px>]...
                           show or set the screen px reserved by bars — the
                           size every cell, zone and fit-zoom derives from

Coordinates are canvas points, center-based, Y-up — the same convention as
every driftwm msg coordinate. Wire details: driftwm's docs/ipc.md.
";

fn main() {
    // every command here can be a keybind spawn — stderr goes nowhere, so
    // crashes and refusals must surface where the user is: a desktop toast
    // (repeated presses replace the same bubble instead of stacking)
    let default_hook = std::panic::take_hook();
    std::panic::set_hook(Box::new(move |info| {
        notify(&format!("crashed: {info}"));
        default_hook(info);
    }));

    let args: Vec<String> = std::env::args().skip(1).collect();
    if args.is_empty() {
        eprint!("{USAGE}");
        std::process::exit(2);
    }
    if args[0] == "--help" || args[0] == "-h" || args[0] == "help" {
        print!("{USAGE}");
        return;
    }

    match dispatch(&args) {
        Ok(msg) => println!("{msg}"),
        Err(e) => {
            eprintln!("driftwm-ws: {e}");
            notify(&e);
            std::process::exit(1);
        }
    }
}

/// A desktop notification over the FreeDesktop D-Bus API. gdbus directly —
/// this machine's notify-send binary crashes on a libnotify symbol before
/// sending anything. Best-effort: no daemon or no gdbus just skips.
fn notify(msg: &str) {
    let _ = std::process::Command::new("gdbus")
        .args([
            "call",
            "--session",
            "--dest",
            "org.freedesktop.Notifications",
            "--object-path",
            "/org/freedesktop/Notifications",
            "--method",
            "org.freedesktop.Notifications.Notify",
            "driftwm-ws",
            "777001",
            "",
            "driftwm-ws",
            msg,
            "[]",
            "{}",
            "2500",
        ])
        .stdout(std::process::Stdio::null())
        .stderr(std::process::Stdio::null())
        .spawn();
}

fn dispatch(args: &[String]) -> Result<String, String> {
    match args[0].as_str() {
        "workspace" => {
            let cmd = args
                .get(1)
                .ok_or("workspace needs a subcommand: save|jump|list|remove|send")?;
            match cmd.as_str() {
                "save" => {
                    let name = args.get(2).map(String::as_str).unwrap_or("");
                    workspace::save(&mut ipc::Ipc::connect()?, name)
                }
                "jump" => {
                    let raw = args
                        .get(2)
                        .ok_or("usage: workspace jump <name|next|prev>")?;
                    // `=name` addresses a workspace literally — including
                    // ones named next/prev, which otherwise always cycle
                    match raw.strip_prefix('=') {
                        Some(exact) => workspace::jump(&mut ipc::Ipc::connect()?, exact),
                        None => match raw.as_str() {
                            "next" => workspace::cycle(&mut ipc::Ipc::connect()?, 1),
                            "prev" => workspace::cycle(&mut ipc::Ipc::connect()?, -1),
                            _ => workspace::jump(&mut ipc::Ipc::connect()?, raw),
                        },
                    }
                }
                "list" if args[2..].iter().any(|a| a == "--json") => workspace::list_json(),
                "list" => workspace::list(),
                "remove" => {
                    let name = args.get(2).ok_or("usage: workspace remove <name>")?;
                    workspace::remove(&mut ipc::Ipc::connect()?, name)
                }
                "rename" => {
                    let old = args.get(2).ok_or("usage: workspace rename <old> <new>")?;
                    let new = args.get(3).ok_or("usage: workspace rename <old> <new>")?;
                    workspace::rename(&mut ipc::Ipc::connect()?, old, new)
                }
                "color" => {
                    let name = args
                        .get(2)
                        .ok_or("usage: workspace color <name> <#RRGGBB|none>")?;
                    let color = args
                        .get(3)
                        .ok_or("usage: workspace color <name> <#RRGGBB|none>")?;
                    workspace::set_color(name, Some(color.as_str()))
                }
                "move" => {
                    let name = args
                        .get(2)
                        .ok_or("usage: workspace move <name> here | <x> <y>")?;
                    let target = match args.get(3).map(String::as_str) {
                        Some("here") | None => None,
                        Some(x) => {
                            let y = args
                                .get(4)
                                .ok_or("usage: workspace move <name> here | <x> <y>")?;
                            Some((
                                x.parse::<f64>().map_err(|_| "x must be a number")?,
                                y.parse::<f64>().map_err(|_| "y must be a number")?,
                            ))
                        }
                    };
                    if args.get(3).is_none() {
                        return Err("usage: workspace move <name> here | <x> <y>".into());
                    }
                    workspace::move_to(&mut ipc::Ipc::connect()?, name, target)
                }
                "resize" => {
                    let name = args
                        .get(2)
                        .ok_or("usage: workspace resize <name> <cols>x<rows>")?;
                    let dims = args
                        .get(3)
                        .ok_or("usage: workspace resize <name> <cols>x<rows>")?;
                    let (c, r) = dims.split_once('x').ok_or("size must look like 2x2")?;
                    workspace::resize(
                        name,
                        c.parse().map_err(|_| "cols must be a number")?,
                        r.parse().map_err(|_| "rows must be a number")?,
                    )
                }
                "send" => {
                    let raw = args
                        .get(2)
                        .ok_or("usage: workspace send <name> [--cluster] [--id N]")?;
                    // the `=name` escape is resolved INSIDE send — it owns
                    // the next/prev cycling interpretation
                    let flags = parse_flags(&args[3..])?;
                    workspace::send(
                        &mut ipc::Ipc::connect()?,
                        raw,
                        flags.cluster,
                        flags.eff_gap(),
                        flags.ids.as_ref().and_then(|ids| ids.first().copied()),
                    )
                }
                other => Err(format!(
                    "unknown workspace subcommand '{other}' (save|jump|list|remove|rename|color|send)"
                )),
            }
        }
        "tile" => {
            let sub = args
                .get(1)
                .map(String::as_str)
                .ok_or("tile needs a layout or subcommand: auto off menu master grid vstrip hstrip bsp spiral")?;
            match sub {
                "auto" => tile::auto(&mut ipc::Ipc::connect()?, &parse_flags(&args[2..])?),
                "off" => tile::off(&mut ipc::Ipc::connect()?, &parse_flags(&args[2..])?),
                "menu" => {
                    let rest: Vec<String> = args[2..]
                        .iter()
                        .filter(|a| a.as_str() != "--list")
                        .cloned()
                        .collect();
                    let list_only = rest.len() != args[2..].len();
                    tile::menu(&mut ipc::Ipc::connect()?, list_only)
                }
                layout => {
                    if !geometry::LAYOUTS.contains(&layout) {
                        return Err(format!(
                            "unknown tile layout or subcommand '{layout}' (auto off menu master grid vstrip hstrip bsp spiral)"
                        ));
                    }
                    tile::run(&mut ipc::Ipc::connect()?, layout, &parse_flags(&args[2..])?)
                }
            }
        }
        "split" => {
            let dir = args
                .get(1)
                .ok_or("usage: driftwm-ws split <left|right|up|down>")?;
            let flags = parse_flags(args.get(2..).unwrap_or(&[]))?;
            tile::split(&mut ipc::Ipc::connect()?, dir, &flags)
        }
        "swap" => {
            let arg = args
                .get(1)
                .ok_or("usage: driftwm-ws swap <left|right|up|down|<window-id>>")?;
            let flags = parse_flags(&args[2..])?;
            tile::swap(&mut ipc::Ipc::connect()?, arg, &flags)
        }
        "resize" => {
            let dir = args
                .get(1)
                .ok_or("usage: driftwm-ws resize <left|right|up|down> [px|NN%]")?;
            let amount = args.get(2).cloned().unwrap_or_else(|| "60".into());
            let flags = parse_flags(args.get(3..).unwrap_or(&[]))?;
            tile::resize(&mut ipc::Ipc::connect()?, dir, &amount, &flags)
        }
        "watch" => {
            let (pinned, rest) = watch::split_pinned(&args[1..])?;
            let flags = parse_flags(&rest)?;
            match pinned {
                Some(p) => watch::run_pinned(&p, &flags).map(|_| String::new()),
                None => watch::run(&flags).map(|_| String::new()),
            }
        }
        "fill" => {
            let target = match args.get(1).map(String::as_str) {
                None | Some("--help") => tile::FillTarget::Region,
                Some("workspace") | Some("box") => tile::FillTarget::WholeBox,
                Some("native") => tile::FillTarget::Native,
                Some(other) => {
                    return Err(format!(
                        "unknown fill target '{other}' (nothing, workspace, native)"
                    ));
                }
            };
            let rest: Vec<String> = match target {
                tile::FillTarget::Region => args[1..].to_vec(),
                _ => vec![],
            };
            let flags = parse_flags(&rest)?;
            tile::fill(&mut ipc::Ipc::connect()?, &flags, target)
        }
        "scratch" => {
            let cmd = args
                .get(1)
                .ok_or("scratch needs a subcommand: on|off|status")?;
            let flags = parse_flags(&args[2..])?;
            match cmd.as_str() {
                "on" => scratch::on(&mut ipc::Ipc::connect()?, &flags),
                "off" => scratch::off(),
                "status" => scratch::status(),
                other => Err(format!(
                    "unknown scratch subcommand '{other}' (on|off|status)"
                )),
            }
        }
        "undo" => journal::undo(&mut ipc::Ipc::connect()?),
        "redo" => journal::redo(&mut ipc::Ipc::connect()?),
        "keybinds" => {
            let cmd = args.get(1).ok_or("keybinds needs a subcommand: sync")?;
            match cmd.as_str() {
                "sync" => {
                    let apply = args[2..].iter().any(|a| a == "--apply");
                    keybinds::sync(apply)
                }
                other => Err(format!("unknown keybinds subcommand '{other}' (sync)")),
            }
        }
        "pallet" => {
            let cmd = args
                .get(1)
                .ok_or("pallet needs a subcommand: search|history")?;
            match cmd.as_str() {
                "search" => {
                    let query = args[2..].join(" ");
                    let hist_path = pallet::history_path(&store::state_dir());
                    let history = pallet::load_history_from(&hist_path);
                    let workspaces: Vec<pallet::WorkspaceRef> = store::load_workspaces()
                        .into_iter()
                        .map(|ws| pallet::WorkspaceRef {
                            name: ws.name,
                            color: ws.color,
                        })
                        .collect();
                    let custom: Vec<pallet::CustomCmd> = store::load_pallet_commands()
                        .into_iter()
                        .map(|c| pallet::CustomCmd {
                            id: c.id,
                            label: c.label,
                            subtitle: c.subtitle,
                            icon: c.icon,
                            kind: c.kind,
                            argv: c.argv,
                        })
                        .collect();
                    // the semantic pass: cosine scores against the query —
                    // empty on any failure (serve down), which degrades to
                    // keyword-only ranking
                    let custom_cands = pallet::custom_candidates(&custom);
                    let ws_cands = pallet::workspace_candidates(&workspaces);
                    let mut all = custom_cands.clone();
                    all.extend(ws_cands.clone());
                    all.extend(pallet::catalog());
                    let sem = semantic::scores(&query, &all);
                    let results = pallet::search(&query, history, ws_cands, custom_cands, &sem);
                    serde_json::to_string(&results).map_err(|e| format!("serialize results: {e}"))
                }
                "history" => match args.get(2).map(String::as_str) {
                    None => {
                        let history = pallet::load_history_from(
                            &store::state_dir().join("pallet-history.json"),
                        );
                        serde_json::to_string(&history)
                            .map_err(|e| format!("serialize history: {e}"))
                    }
                    Some("add") => {
                        // the candidate JSON arrives on stdin — no argv
                        // quoting for the GUI to get wrong
                        use std::io::Read as _;
                        let mut raw = String::new();
                        std::io::stdin()
                            .read_to_string(&mut raw)
                            .map_err(|e| format!("reading candidate: {e}"))?;
                        let candidate: pallet::Candidate = serde_json::from_str(raw.trim())
                            .map_err(|e| format!("bad candidate JSON: {e}"))?;
                        pallet::history_add(&pallet::history_path(&store::state_dir()), candidate)
                    }
                    Some(other) => Err(format!(
                        "unknown pallet history subcommand '{other}' (add|nothing)"
                    )),
                },
                other => Err(format!(
                    "unknown pallet subcommand '{other}' (search|history)"
                )),
            }
        }
        "overview" => {
            if args[1..].iter().any(|a| a != "--full") {
                return Err("usage: driftwm-ws overview [--full]".into());
            }
            let full = args.iter().any(|a| a == "--full");
            nav::overview(&mut ipc::Ipc::connect()?, full)
        }
        "nav" => {
            let dir = args
                .get(1)
                .ok_or("nav needs a direction: up|down|left|right")?;
            nav::nav(&mut ipc::Ipc::connect()?, dir)
        }
        "hop" => {
            let dir = args
                .get(1)
                .ok_or("hop needs a direction: up|down|left|right")?;
            nav::hop(&mut ipc::Ipc::connect()?, dir)
        }
        "back" => {
            if args.len() > 2 {
                return Err("usage: driftwm-ws back [up|down|left|right]".into());
            }
            nav::back(&mut ipc::Ipc::connect()?, args.get(1).map(String::as_str))
        }
        "move" => {
            let dir = args
                .get(1)
                .ok_or("move needs a direction: up|down|left|right")?;
            let flags = parse_flags(&args[2..])?;
            nav::move_win(&mut ipc::Ipc::connect()?, dir, &flags)
        }
        "center" => {
            let flags = parse_flags(&args[1..])?;
            nav::center(&mut ipc::Ipc::connect()?, flags.window)
        }
        "insets" => {
            let mut settings = store::load_settings();
            let previous_insets = settings.insets;
            let rest = &args[1..]; // skip the `insets` command word itself
            if rest.is_empty() {
                return Ok(format!(
                    "insets — top {:.0}, bottom {:.0}, left {:.0}, right {:.0}\nset with: insets top 32 | insets bottom 0 | ...",
                    settings.insets.top,
                    settings.insets.bottom,
                    settings.insets.left,
                    settings.insets.right
                ));
            }
            if !rest.len().is_multiple_of(2) {
                return Err("each side needs a value: insets top 32 bottom 0".into());
            }
            let mut i = 0;
            while i + 1 < rest.len() {
                let side = rest[i].as_str();
                let val: f64 = rest[i + 1]
                    .parse()
                    .map_err(|_| "inset values are numbers (screen px)")?;
                if !val.is_finite() || val < 0.0 {
                    return Err("inset values must be finite and non-negative".into());
                }
                match side {
                    "top" => settings.insets.top = val,
                    "bottom" => settings.insets.bottom = val,
                    "left" => settings.insets.left = val,
                    "right" => settings.insets.right = val,
                    other => return Err(format!("unknown side '{other}' (top|bottom|left|right)")),
                }
                i += 2;
            }
            store::save_settings(&settings)?;
            crate::journal::record(
                crate::journal::Kind::Insets {
                    before: previous_insets,
                    after: settings.insets,
                },
                "updated bar insets".into(),
            );
            Ok(format!(
                "insets — top {:.0}, bottom {:.0}, left {:.0}, right {:.0}",
                settings.insets.top,
                settings.insets.bottom,
                settings.insets.left,
                settings.insets.right
            ))
        }
        "boxes" => {
            let cmd = args.get(1).ok_or("boxes needs a subcommand: sync")?;
            match cmd.as_str() {
                "sync" => {
                    let mut path = None;
                    let mut apply = false;
                    let mut color: Option<(f64, f64, f64)> = None;
                    let mut width: Option<f64> = None;
                    let mut rest = &args[2..];
                    if let Some(first) = rest.first()
                        && !first.starts_with("--")
                    {
                        path = Some(first.clone());
                        rest = &rest[1..];
                    }
                    let mut i = 0;
                    while i < rest.len() {
                        match rest[i].as_str() {
                            "--apply" => apply = true,
                            "--color" => {
                                i += 1;
                                color =
                                    Some(parse_hex(rest.get(i).ok_or("--color needs a value")?)?);
                            }
                            "--width" => {
                                i += 1;
                                let w: f64 = rest
                                    .get(i)
                                    .ok_or("--width needs a value")?
                                    .parse()
                                    .map_err(|_| "--width needs a number")?;
                                if !w.is_finite() || w <= 0.0 {
                                    // a non-finite width writes `nan` into
                                    // GLSL consts — the shader won't compile
                                    return Err("--width must be a positive number".into());
                                }
                                width = Some(w);
                            }
                            other => return Err(format!("unknown flag '{other}'")),
                        }
                        i += 1;
                    }
                    boxes::sync(path, apply, color, width)
                }
                other => Err(format!("unknown boxes subcommand '{other}' (sync)")),
            }
        }
        other => Err(format!("unknown command '{other}'")),
    }
}

fn parse_hex(s: &str) -> Result<(f64, f64, f64), String> {
    let raw = s.trim_start_matches('#');
    let hex = |r: &str| u8::from_str_radix(r, 16).map_err(|_| format!("bad color '{s}'"));
    match raw.len() {
        6 => {
            let (r, rest) = raw.split_at(2);
            let (g, b) = rest.split_at(2);
            Ok((
                hex(r)? as f64 / 255.0,
                hex(g)? as f64 / 255.0,
                hex(b)? as f64 / 255.0,
            ))
        }
        _ => Err(format!("bad color '{s}' — expected #RRGGBB")),
    }
}

fn parse_flags(args: &[String]) -> Result<Flags, String> {
    let mut flags = Flags::default();
    let mut i = 0;
    while i < args.len() {
        match args[i].as_str() {
            "--id" => {
                // a single window id — the minimap's "send this window"
                // path, where the focused window may be a different one
                i += 1;
                let id: u64 = args
                    .get(i)
                    .ok_or("--id needs a window id")?
                    .parse()
                    .map_err(|_| "--id needs a window id")?;
                flags.ids = Some(vec![id]);
            }
            "--ids" => {
                i += 1;
                let raw = args
                    .get(i)
                    .ok_or("--ids needs a comma-separated list of window ids")?;
                let parsed: Vec<u64> = raw
                    .split(',')
                    .map(|s| s.trim().parse::<u64>())
                    .collect::<Result<Vec<_>, _>>()
                    .map_err(|_| format!("bad id list '{raw}'"))?;
                if parsed.is_empty() {
                    return Err("--ids needs at least one window id".into());
                }
                flags.ids = Some(parsed);
            }
            "--gap" => {
                i += 1;
                let g: f64 = args
                    .get(i)
                    .ok_or("--gap needs a value")?
                    .parse()
                    .map_err(|_| "--gap needs a number")?;
                if !g.is_finite() || g < 0.0 {
                    // NaN/inf once serialized as null and took the whole
                    // store down with it; negative gaps EXPAND panes
                    return Err("--gap must be a finite, non-negative number".into());
                }
                flags.gap = Some(g);
            }
            "--scope" => {
                i += 1;
                flags.scope = args.get(i).ok_or("--scope needs a value")?.clone();
            }
            "--cluster" => {
                flags.cluster = true;
            }
            "--ratio" => {
                i += 1;
                let r: f64 = args
                    .get(i)
                    .ok_or("--ratio needs a value")?
                    .parse()
                    .map_err(|_| "--ratio needs a number")?;
                if !r.is_finite() || !((geometry::MIN_RATIO)..=(geometry::MAX_RATIO)).contains(&r) {
                    // NaN survives clamping and poisons every pane center
                    // with NaN; the freeform bounds only keep the math sane
                    return Err(format!(
                        "--ratio must be between {} and {}",
                        geometry::MIN_RATIO,
                        geometry::MAX_RATIO
                    ));
                }
                flags.ratio = Some(r);
            }
            "--region" => {
                i += 1;
                flags.region = Some(args.get(i).ok_or("--region needs a value")?.clone());
            }
            "--layout" => {
                i += 1;
                flags.layout = args.get(i).ok_or("--layout needs a value")?.clone();
            }
            "--window" => {
                flags.window = true;
            }
            "--json" => {
                flags.json = true;
            }
            other => return Err(format!("unknown flag '{other}'")),
        }
        i += 1;
    }
    Ok(flags)
}
