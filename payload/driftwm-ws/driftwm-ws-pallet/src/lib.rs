//! The command pallet's backend: a ranked candidate list for the Quickshell
//! GUI, plus the recents file. The GUI shells out per keystroke (~10ms —
//! a couple of small file reads) and owns no logic beyond rendering; every
//! ranking rule lives here where it can be unit-tested.
//!
//! The crate is store-free: the host (driftwm-ws) loads its own data and
//! hands over raw `WorkspaceRef` / `CustomCmd` records; everything about
//! turning them into ranked candidates lives here.
//!
//! Search is weighted intent matching, not an NLP model: verb prefixes
//! route the query at a result kind (`del x` → delete, `to x` → send,
//! `new x` → create, `tile x` → tiling presets), kind weights order the
//! bare-name case (jump above send above delete), subsequence matching
//! tolerates typos, and recent picks get a boost.

use serde::{Deserialize, Serialize};
use std::path::{Path, PathBuf};

/// One ranked thing the pallet can do. `argv` is what the GUI executes —
/// the GUI stays dumb. `color` rides along for workspace rows so the GUI
/// can draw the dot without a second lookup.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Candidate {
    pub id: String,
    pub label: String,
    pub subtitle: String,
    pub icon: String,
    pub kind: String,
    pub color: Option<String>,
    pub argv: Vec<String>,
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub recent: bool,
    /// The ranking score — the GUI may show it, tests assert on it.
    /// Not persisted with history entries.
    #[serde(default, skip_serializing)]
    pub score: f64,
}

/// A workspace as the host store holds it — just what candidate building
/// needs (name + dot color).
#[derive(Clone, Debug)]
pub struct WorkspaceRef {
    pub name: String,
    pub color: Option<String>,
}

/// One user-defined command (pallet-commands.json) as the host parses it.
#[derive(Clone, Debug)]
pub struct CustomCmd {
    pub id: Option<String>,
    pub label: String,
    pub subtitle: String,
    pub icon: String,
    pub kind: String,
    pub argv: Vec<String>,
}

/// What the query is asking for, from its leading verb token.
#[derive(Clone, Copy, Debug, PartialEq)]
enum Verb {
    None,
    Delete,
    Send,
    Create,
    Jump,
    Tile,
    MoveWorkspace,
    /// "workspace(s)" — interested in workspace results, no direction
    Workspace,
}

fn parse_verb(query: &str) -> (Verb, String) {
    let mut tokens = query.split_whitespace();
    let verb = match tokens.next() {
        Some(t) => match t.to_lowercase().as_str() {
            "del" | "delete" | "rm" | "remove" => Verb::Delete,
            "to" | "send" | "move" => Verb::Send,
            "new" | "create" | "mk" | "add" => Verb::Create,
            "go" | "jump" | "open" => Verb::Jump,
            "mv" => Verb::MoveWorkspace,
            "tile" | "tiling" | "layout" => Verb::Tile,
            "ws" | "workspace" | "workspaces" => Verb::Workspace,
            _ => {
                return (
                    Verb::None,
                    query.split_whitespace().collect::<Vec<_>>().join(" "),
                );
            }
        },
        None => return (Verb::None, String::new()),
    };
    (verb, tokens.collect::<Vec<_>>().join(" "))
}

/// How well `q` matches `haystack`: exact, prefix, word-prefix, fuzzy
/// subsequence — or not at all.
fn match_score(haystack: &str, q: &str) -> f64 {
    if q.is_empty() {
        return 0.0;
    }
    let hay = haystack.to_lowercase();
    let q = q.to_lowercase();
    if hay == q {
        return 1.0;
    }
    if hay.starts_with(&q) {
        return 0.85;
    }
    if hay.split_whitespace().any(|word| word.starts_with(&q)) {
        return 0.7;
    }
    // fuzzy subsequence: q's chars in order in hay
    let mut it = hay.chars().peekable();
    if q.chars().all(|qc| {
        for hc in it.by_ref() {
            if hc == qc {
                return true;
            }
        }
        false
    }) {
        return 0.45;
    }
    0.0
}

/// Per-kind weight when the query has NO verb — the bare-name ordering the
/// user asked for: jump first, commands next, tiling presets close, send
/// lower, create lower still, delete last.
fn base_weight(kind: &str) -> f64 {
    match kind {
        "workspace.jump" => 1.0,
        "command" => 0.9,
        "tile" => 0.85,
        "workspace.send" => 0.55,
        "workspace.move" => 0.45,
        "workspace.create" => 0.5,
        "workspace.delete" => 0.35,
        _ => 0.5,
    }
}

/// Weight multiplier from a detected verb: results of that kind rank far
/// ahead, the rest drop back (but never vanish — "del home" still shows
/// the jump entry below the delete one).
fn verb_weight(kind: &str, verb: Verb) -> f64 {
    let matches = match verb {
        Verb::Delete => kind == "workspace.delete",
        Verb::Send => kind == "workspace.send",
        Verb::Create => kind == "workspace.create",
        Verb::Jump => kind == "workspace.jump",
        Verb::MoveWorkspace => kind == "workspace.move",
        Verb::Tile => kind == "tile",
        Verb::Workspace => kind.starts_with("workspace."),
        Verb::None => return base_weight(kind),
    };
    if matches {
        1.6
    } else {
        0.55
    }
}

/// The static command catalog: driftwm-ws verbs a human actually types.
/// Tiling presets mirror `tile menu`'s entries so both frontends offer the
/// same set. XR commands are gated on the xr-own ctl socket (bound while
/// the wall serves, unlinked on exit).
pub fn catalog() -> Vec<Candidate> {
    let xr_up = std::env::var_os("XDG_RUNTIME_DIR")
        .map(|d| {
            let mut p = PathBuf::from(d);
            p.push("xr-own.sock");
            p.exists()
        })
        .unwrap_or(false);
    catalog_with_xr(xr_up)
}

/// The catalog with the XR gate injected — the socket check is I/O, so
/// tests drive it with a flag instead.
fn catalog_with_xr(xr_up: bool) -> Vec<Candidate> {
    let cmd = |id: &str, label: &str, subtitle: &str, icon: &str, argv: &[&str]| Candidate {
        id: id.to_string(),
        label: label.to_string(),
        subtitle: subtitle.to_string(),
        icon: icon.to_string(),
        kind: "command".into(),
        color: None,
        argv: argv.iter().map(|s| s.to_string()).collect(),
        recent: false,
        score: 0.0,
    };
    let tile = |label: &str, subtitle: &str, icon: &str, argv: &[&str]| Candidate {
        kind: "tile".into(),
        ..cmd(&format!("tile.{}", argv[2]), label, subtitle, icon, argv)
    };
    let all = vec![
        cmd(
            "cmd.undo",
            "Undo",
            "step the journal back",
            "edit-undo-symbolic",
            &["driftwm-ws", "undo"],
        ),
        cmd(
            "cmd.redo",
            "Redo",
            "step the journal forward",
            "edit-redo-symbolic",
            &["driftwm-ws", "redo"],
        ),
        cmd(
            "cmd.overview",
            "Overview",
            "toggle the zoomed-out view",
            "view-grid-symbolic",
            &["driftwm-ws", "overview"],
        ),
        cmd(
            "cmd.scratchOn",
            "Tiling zone here",
            "create a tiling zone at the camera",
            "plus-square-symbolic",
            &["driftwm-ws", "scratch", "on"],
        ),
        cmd(
            "cmd.scratchOff",
            "Delete tiling zone",
            "windows stay where they are",
            "minus-square-symbolic",
            &["driftwm-ws", "scratch", "off"],
        ),
        cmd(
            "cmd.boxesSync",
            "Redraw outlines",
            "sync workspace box outlines",
            "selection-symbolic",
            &["driftwm-ws", "boxes", "sync"],
        ),
        cmd(
            "cmd.fill",
            "Fill region",
            "maximize the focused window into the current workspace cell, zone, or display",
            "view-fullscreen-symbolic",
            &["driftwm-ws", "fill"],
        ),
        cmd(
            "cmd.xrRecenter",
            "XR: recenter",
            "pin the panels to your current facing",
            "view-refresh-symbolic",
            &["xr-own-ctl", "recenter"],
        ),
        cmd(
            "cmd.xrCalibrate",
            "XR: calibrate level",
            "hold your head level — this pose becomes level",
            "object-straighten-symbolic",
            &["xr-own-ctl", "calibrate"],
        ),
        cmd(
            "cmd.xrFarther",
            "XR: wall farther",
            "panels 25 cm farther away",
            "zoom-out-symbolic",
            &["xr-own-ctl", "distance", "+0.25"],
        ),
        cmd(
            "cmd.xrCloser",
            "XR: wall closer",
            "panels 25 cm closer",
            "zoom-in-symbolic",
            &["xr-own-ctl", "distance", "-0.25"],
        ),
        cmd(
            "cmd.xrCurveTighter",
            "XR: curve tighter",
            "side panels angle in 5 degrees",
            "object-flip-horizontal-symbolic",
            &["xr-own-ctl", "curve", "+5"],
        ),
        cmd(
            "cmd.xrCurveFlatter",
            "XR: curve flatter",
            "side panels out 5 degrees",
            "object-flip-horizontal-symbolic",
            &["xr-own-ctl", "curve", "-5"],
        ),
        cmd(
            "cmd.xrRaise",
            "XR: raise wall",
            "row up 5 cm",
            "go-up-symbolic",
            &["xr-own-ctl", "height", "+0.05"],
        ),
        cmd(
            "cmd.xrLower",
            "XR: lower wall",
            "row down 5 cm",
            "go-down-symbolic",
            &["xr-own-ctl", "height", "-0.05"],
        ),
        cmd(
            "cmd.xrHide",
            "XR: hide wall",
            "backdrop only — glasses go dark",
            "view-conceal-symbolic",
            &["xr-own-ctl", "hide"],
        ),
        cmd(
            "cmd.xrShow",
            "XR: show wall",
            "panels back",
            "view-reveal-symbolic",
            &["xr-own-ctl", "show"],
        ),
        cmd(
            "cmd.xrTileVertical",
            "XR: tile vertical",
            "stack the three displays in a column",
            "object-rows-symbolic",
            &["xr-own-ctl", "layout", "vertical"],
        ),
        cmd(
            "cmd.xrTileHorizontal",
            "XR: tile horizontal",
            "three displays in a horizontal row",
            "object-columns-symbolic",
            &["xr-own-ctl", "layout", "horizontal"],
        ),
        tile(
            "Dynamic (auto)",
            "new windows split the focused pane",
            "object-rows-symbolic",
            &["driftwm-ws", "tile", "auto"],
        ),
        tile(
            "Tile: master",
            "big pane + stack",
            "view-left-stacked-symbolic",
            &["driftwm-ws", "tile", "master"],
        ),
        tile(
            "Tile: grid",
            "uniform rows of columns",
            "view-grid-symbolic",
            &["driftwm-ws", "tile", "grid"],
        ),
        tile(
            "Tile: columns",
            "panes side by side",
            "view-columns-symbolic",
            &["driftwm-ws", "tile", "vstrip"],
        ),
        tile(
            "Tile: rows",
            "panes stacked",
            "view-rows-symbolic",
            &["driftwm-ws", "tile", "hstrip"],
        ),
        tile(
            "Tile: bsp",
            "binary space splits",
            "four-quarters-symbolic",
            &["driftwm-ws", "tile", "bsp"],
        ),
        tile(
            "Tile: spiral",
            "shrinking quarters",
            "rotation-lock-symbolic",
            &["driftwm-ws", "tile", "spiral"],
        ),
        tile(
            "Tiling off here",
            "windows stay where they are",
            "window-unmaximize-symbolic",
            &["driftwm-ws", "tile", "off"],
        ),
    ];
    // XR commands only make sense while the wall is running. "XR: start
    // wall" stays visible: it is the way back in.
    let mut out = all;
    if !xr_up {
        out.retain(|c| !(c.id.starts_with("cmd.xr") && c.id != "cmd.xrStart"));
    }
    out
}

/// Convert one user-defined command into a candidate. A missing id derives
/// from the label; an empty argv is skipped loudly — a tile that executes
/// nothing is a typo, not a feature.
fn custom_candidate(index: usize, c: &CustomCmd) -> Option<Candidate> {
    if c.argv.is_empty() {
        eprintln!(
            "driftwm-ws: pallet command #{} ('{}') has an empty argv — skipped",
            index, c.label
        );
        return None;
    }
    let id = c.id.clone().unwrap_or_else(|| {
        let slug: String = c
            .label
            .to_lowercase()
            .chars()
            .map(|ch| if ch.is_ascii_alphanumeric() { ch } else { '-' })
            .collect();
        format!("cmd.custom.{slug}")
    });
    Some(Candidate {
        id,
        label: c.label.clone(),
        subtitle: c.subtitle.clone(),
        icon: c.icon.clone(),
        kind: c.kind.clone(),
        color: None,
        argv: c.argv.clone(),
        recent: false,
        score: 0.0,
    })
}

/// Candidates for the user's own commands (pallet-commands.json), merged
/// in ahead of the built-in catalog: a config entry ranks with everything
/// else and, sharing a built-in's id, appears first.
pub fn custom_candidates(cmds: &[CustomCmd]) -> Vec<Candidate> {
    cmds.iter()
        .enumerate()
        .filter_map(|(i, c)| custom_candidate(i, c))
        .collect()
}

/// Workspace candidates: one jump / send / move / delete per saved
/// workspace.
pub fn workspace_candidates(workspaces: &[WorkspaceRef]) -> Vec<Candidate> {
    let mut out = Vec::new();
    for ws in workspaces {
        let name = ws.name.clone();
        let color = ws.color.clone();
        let name_ref = name.clone();
        let mk = |kind: &str, subtitle: &str, icon: &str, argv: Vec<String>| Candidate {
            id: format!("{kind}.{name_ref}"),
            label: name_ref.clone(),
            subtitle: subtitle.to_string(),
            icon: icon.to_string(),
            kind: kind.to_string(),
            color: color.clone(),
            argv,
            recent: false,
            score: 0.0,
        };
        out.push(mk(
            "workspace.jump",
            "jump to workspace",
            "signpost-symbolic",
            vec![
                "driftwm-ws".into(),
                "workspace".into(),
                "jump".into(),
                name.clone(),
            ],
        ));
        out.push(mk(
            "workspace.send",
            "send focused window here",
            "send-to-symbolic",
            vec![
                "driftwm-ws".into(),
                "workspace".into(),
                "send".into(),
                name.clone(),
                "--cluster".into(),
            ],
        ));
        out.push(mk(
            "workspace.move",
            "move this workspace to the camera",
            "move-symbolic",
            vec![
                "driftwm-ws".into(),
                "workspace".into(),
                "move".into(),
                name.clone(),
                "here".into(),
            ],
        ));
        out.push(mk(
            "workspace.delete",
            "delete this workspace",
            "user-trash-symbolic",
            vec![
                "driftwm-ws".into(),
                "workspace".into(),
                "remove".into(),
                name,
            ],
        ));
    }
    out
}

fn create_candidate(name: &str) -> Option<Candidate> {
    let name = name.trim();
    if name.is_empty() {
        return None;
    }
    Some(Candidate {
        id: "workspace.create".into(),
        label: name.to_string(),
        subtitle: "create workspace here".to_string(),
        icon: "bookmark-new-symbolic".to_string(),
        kind: "workspace.create".into(),
        color: None,
        argv: vec![
            "driftwm-ws".into(),
            "workspace".into(),
            "save".into(),
            name.to_string(),
        ],
        recent: false,
        score: 0.0,
    })
}

/// The ranked result list for a query. Empty query → the recents (the
/// GUI's "nothing typed yet" view). Non-empty → ranked matches; a create
/// suggestion rides along whenever the query has a name in it.
///
/// `sem` carries precomputed semantic scores (0.0..1.0, cosine between the
/// query embedding and the candidate's cached embedding) keyed by candidate
/// id — the host computes them against its warm model. The blend rules:
///   - a detected verb stays authoritative: verb-routed matches outrank
///     anything semantic can offer (intent beats vibes)
///   - on a bare query, semantic competes per candidate — a strong meaning
///     match outranks a weak fuzzy keyword hit, which is the point: the
///     catalog outgrew what substring matching ranks sensibly
///   - bare verbs browse their category with no semantic interference, and
///     the create-workspace suggestion never gets a semantic score (its
///     label IS the query — self-match artifact)
pub fn search(
    query: &str,
    history: Vec<Candidate>,
    workspace_cands: Vec<Candidate>,
    custom: Vec<Candidate>,
    sem: &std::collections::HashMap<String, f64>,
) -> Vec<Candidate> {
    rank_with_semantic(query, history, workspace_cands, custom, sem)
}

/// The ranking core — pure, so tests drive it with synthetic candidates.
/// `sem` empty = keyword-only behavior (identical to the original ranker).
pub fn rank_with_semantic(
    query: &str,
    history: Vec<Candidate>,
    workspace_cands: Vec<Candidate>,
    custom: Vec<Candidate>,
    sem: &std::collections::HashMap<String, f64>,
) -> Vec<Candidate> {
    const SEM_WEIGHT: f64 = 1.0;
    const SEM_FLOOR: f64 = 0.35;

    if query.trim().is_empty() {
        return history
            .into_iter()
            .take(3)
            .map(|mut c| {
                c.recent = true;
                c
            })
            .collect();
    }
    let (verb, rest) = parse_verb(query);
    let sem_live = !rest.is_empty(); // bare verbs browse categories — no semantics
    let mut out: Vec<Candidate> = custom;
    out.extend(catalog());
    out.extend(workspace_cands);
    // the create suggestion: with a create/workspace verb it uses the
    // stripped name; bare garbage text creates a workspace of the whole
    // query — the forgiving-launcher behavior
    let create_name = match verb {
        Verb::Create
        | Verb::Workspace
        | Verb::Jump
        | Verb::Send
        | Verb::Delete
        | Verb::MoveWorkspace => rest.clone(),
        Verb::Tile => String::new(),
        Verb::None => query.trim().to_string(),
    };
    if let Some(c) = create_candidate(&create_name) {
        out.push(c);
    }

    for c in &mut out {
        // workspaces match on their NAME; commands on label + subtitle
        let hay = if c.kind.starts_with("workspace.") {
            c.label.clone()
        } else {
            format!("{} {}", c.label, c.subtitle)
        };
        // a BARE verb (`tile`, `del`, `to` with nothing after it) browses
        // its whole category — the verb consumed the whole query, and
        // matching against the empty rest would filter everything out
        // (typing exactly "tile" used to show nothing at all)
        let m = if rest.is_empty() {
            let wanted = match verb {
                Verb::Tile => c.kind == "tile",
                Verb::Delete => c.kind == "workspace.delete",
                Verb::Send => c.kind == "workspace.send",
                Verb::Jump => c.kind == "workspace.jump",
                Verb::MoveWorkspace => c.kind == "workspace.move",
                Verb::Workspace => c.kind.starts_with("workspace."),
                // nothing to create until a name is typed
                Verb::Create | Verb::None => false,
            };
            if wanted { 1.0 } else { 0.0 }
        } else {
            match_score(&hay, &rest)
        };
        let kw = m * verb_weight(&c.kind, verb);
        // the semantic pass — the host only scores candidates it holds
        // embeddings for, so the dynamic create suggestion lands here at 0
        let sem_score = match sem.get(&c.id) {
            Some(&s) if sem_live && s >= SEM_FLOOR => SEM_WEIGHT * s,
            _ => 0.0,
        };
        if kw <= 0.0 && sem_score <= 0.0 {
            continue;
        }
        let recency = history
            .iter()
            .position(|h| h.id == c.id)
            .map(|i| 0.15 - i as f64 * 0.05)
            .unwrap_or(0.0);
        c.recent = recency > 0.0;
        // semantic fills gaps, keyword wins ties: max-blend
        c.score = kw.max(sem_score) + recency;
    }
    out.retain(|c| c.score > 0.0);
    out.sort_by(|a, b| {
        b.score
            .partial_cmp(&a.score)
            .unwrap_or(std::cmp::Ordering::Equal)
            .then(a.label.cmp(&b.label))
    });
    out.truncate(12);
    out
}

// ---- recents -----------------------------------------------------------

/// The last-N file lives beside the other state; the GUI owns display,
/// this module owns the file. Entries carry the whole candidate so an
/// empty-query view can render them without a re-lookup.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
struct HistoryEntry {
    #[serde(flatten)]
    candidate: Candidate,
    ts: u64,
}

#[derive(Serialize, Deserialize)]
struct HistoryFile {
    version: u32,
    entries: Vec<HistoryEntry>,
}

/// The recents file under the host's state dir.
pub fn history_path(state_dir: &Path) -> PathBuf {
    state_dir.join("pallet-history.json")
}

/// The recents for the GUI's empty-query view.
pub fn load_history_from(path: &Path) -> Vec<Candidate> {
    match std::fs::read_to_string(path) {
        Ok(raw) => match serde_json::from_str::<HistoryFile>(&raw) {
            Ok(file) => file.entries.into_iter().map(|e| e.candidate).collect(),
            Err(e) => {
                eprintln!("driftwm-ws: pallet history unreadable, starting fresh: {e}");
                Vec::new()
            }
        },
        Err(_) => Vec::new(),
    }
}

/// Atomic write: tmp file + rename, so a crash mid-write never leaves a
/// torn history behind.
fn write_atomic(path: &Path, bytes: &[u8]) -> Result<(), String> {
    let tmp = path.with_extension("json.tmp");
    std::fs::write(&tmp, bytes).map_err(|e| format!("write {}: {e}", tmp.display()))?;
    std::fs::rename(&tmp, path).map_err(|e| format!("rename {}: {e}", path.display()))?;
    Ok(())
}

fn save_history(path: &Path, candidates: &[Candidate]) -> Result<(), String> {
    let entries: Vec<HistoryEntry> = candidates
        .iter()
        .map(|c| HistoryEntry {
            candidate: c.clone(),
            ts: std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .map(|d| d.as_secs())
                .unwrap_or(0),
        })
        .collect();
    let file = HistoryFile {
        version: 1,
        entries,
    };
    let raw = serde_json::to_string(&file).map_err(|e| format!("serialize history: {e}"))?;
    write_atomic(path, (raw + "\n").as_bytes())
}

/// Record a pick (the candidate JSON the GUI executed) as the most recent,
/// deduped by id, capped at 50.
pub fn history_add(path: &Path, candidate: Candidate) -> Result<String, String> {
    let mut cands = load_history_from(path);
    cands.retain(|c| c.id != candidate.id);
    cands.insert(0, candidate);
    cands.truncate(50);
    save_history(path, &cands)?;
    Ok("recorded".into())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn c(id: &str, kind: &str, label: &str) -> Candidate {
        Candidate {
            id: id.into(),
            label: label.into(),
            subtitle: String::new(),
            icon: String::new(),
            kind: kind.into(),
            color: None,
            argv: vec!["driftwm-ws".into()],
            recent: false,
            score: 0.0,
        }
    }

    fn fake_workspaces() -> Vec<Candidate> {
        workspace_candidates(&[
            WorkspaceRef {
                name: "home".into(),
                color: None,
            },
            WorkspaceRef {
                name: "test2".into(),
                color: Some("#FF0000".into()),
            },
        ])
    }

    fn kinds(results: &[Candidate]) -> Vec<&str> {
        results.iter().map(|c| c.kind.as_str()).collect()
    }

    #[test]
    fn verbs_route_the_query() {
        assert_eq!(parse_verb("del home").0, Verb::Delete);
        assert_eq!(parse_verb("to home").0, Verb::Send);
        assert_eq!(parse_verb("new foo bar").0, Verb::Create);
        assert_eq!(parse_verb("new foo bar").1, "foo bar");
        assert_eq!(parse_verb("tile grid").0, Verb::Tile);
        assert_eq!(parse_verb("home").0, Verb::None);
        assert_eq!(parse_verb("home").1, "home");
        assert_eq!(parse_verb("  ").1, "");
    }

    #[test]
    fn match_scores_order_exact_over_fuzzy() {
        assert!(match_score("home", "home") > match_score("home", "hom"));
        assert!(match_score("home", "hom") > match_score("home", "hm"));
        assert_eq!(match_score("home", "xyz"), 0.0);
        assert!(match_score("Tile: grid — uniform rows of columns", "grid") > 0.5);
    }

    #[test]
    fn bare_workspace_name_jumps_first() {
        let results = rank("home", Vec::new(), fake_workspaces());
        assert_eq!(kinds(&results)[0], "workspace.jump", "{results:?}");
        // the full bare-name ordering: jump above send above delete
        let send = kinds(&results).iter().position(|k| *k == "workspace.send");
        let del = kinds(&results)
            .iter()
            .position(|k| *k == "workspace.delete");
        assert!(send.unwrap() > 0);
        assert!(del.unwrap() > send.unwrap());
    }

    #[test]
    fn verb_prefixes_rerank() {
        let results = rank("del home", Vec::new(), fake_workspaces());
        assert_eq!(kinds(&results)[0], "workspace.delete", "{results:?}");
        // the jump entry still shows, just below
        assert!(kinds(&results).contains(&"workspace.jump"));

        let results = rank("to home", Vec::new(), fake_workspaces());
        assert_eq!(kinds(&results)[0], "workspace.send", "{results:?}");

        let results = rank("jump home", Vec::new(), fake_workspaces());
        assert_eq!(kinds(&results)[0], "workspace.jump", "{results:?}");
    }

    #[test]
    fn search_creates_from_the_query() {
        // "new foo bar" -> create with the stripped name
        let results = rank("new foo bar", Vec::new(), Vec::new());
        assert_eq!(kinds(&results)[0], "workspace.create", "{results:?}");
        assert_eq!(results[0].label, "foo bar");
        assert_eq!(
            results[0].argv,
            vec!["driftwm-ws", "workspace", "save", "foo bar"]
        );
        // "workspace foo" also suggests creating
        let results = rank("workspace foo", Vec::new(), Vec::new());
        assert_eq!(kinds(&results)[0], "workspace.create");
        // bare garbage -> create suggestion of the whole query, ranked first
        let results = rank("zzz qux", Vec::new(), Vec::new());
        assert_eq!(kinds(&results)[0], "workspace.create");
        assert_eq!(results[0].label, "zzz qux");
        // but a real workspace still beats create for an exact name
        let results = rank("home", Vec::new(), fake_workspaces());
        assert_ne!(kinds(&results)[0], "workspace.create");
    }

    #[test]
    fn tiling_queries_hit_the_presets() {
        let results = rank("tile grid", Vec::new(), Vec::new());
        assert_eq!(kinds(&results)[0], "tile", "{results:?}");
        assert_eq!(results[0].argv[2], "grid");
        // bare layout name finds its preset
        let results = rank("spiral", Vec::new(), Vec::new());
        assert_eq!(kinds(&results)[0], "tile");
        assert_eq!(results[0].argv[2], "spiral");
        // fuzzy: "grd" still reaches grid
        let results = rank("grd", Vec::new(), Vec::new());
        assert!(results
            .iter()
            .any(|c| c.kind == "tile" && c.argv[2] == "grid"));
    }

    #[test]
    fn a_bare_verb_browses_its_category() {
        // "tile" alone shows every preset (it used to show NOTHING — the
        // verb consumed the query and the empty rest matched nothing)
        let results = rank("tile", Vec::new(), fake_workspaces());
        let tiles = results.iter().filter(|c| c.kind == "tile").count();
        assert_eq!(tiles, 8, "{results:?}");
        assert!(results.iter().all(|c| c.kind == "tile"));
        // "del" alone shows the delete actions
        let results = rank("del", Vec::new(), fake_workspaces());
        assert!(results.iter().all(|c| c.kind == "workspace.delete"));
        assert_eq!(results.len(), 2); // one per workspace
                                      // "to" alone shows the send actions
        let results = rank("to", Vec::new(), fake_workspaces());
        assert!(results.iter().all(|c| c.kind == "workspace.send"));
        // "workspace" alone shows every workspace verb
        let results = rank("workspace", Vec::new(), fake_workspaces());
        assert!(results.iter().all(|c| c.kind.starts_with("workspace.")));
        // "new" alone has no name yet — nothing sensible to show
        let results = rank("new", Vec::new(), fake_workspaces());
        assert!(results.is_empty());
        // a bare verb still narrows once a word follows
        let results = rank("tile grid", Vec::new(), Vec::new());
        assert_eq!(results[0].argv[2], "grid");
    }

    #[test]
    fn recents_boost_and_the_empty_query_shows_them() {
        let history = vec![
            c("cmd.undo", "command", "Undo"),
            c("tile.grid", "tile", "Tile: grid"),
        ];
        // empty query -> the recents verbatim, flagged
        let results = rank("", history.clone(), fake_workspaces());
        assert_eq!(results.len(), 2);
        assert!(results.iter().all(|c| c.recent));
        assert_eq!(results[0].id, "cmd.undo");
        // a recent flag rides on matching entries too
        let results = rank("undo", history, Vec::new());
        assert_eq!(results[0].id, "cmd.undo");
        assert!(results[0].recent);
    }

    #[test]
    fn move_verb_routes_to_the_workspace_move() {
        // "mv X" moves the WORKSPACE to the camera (send is for windows)
        let results = rank("mv home", Vec::new(), fake_workspaces());
        assert_eq!(kinds(&results)[0], "workspace.move", "{results:?}");
        // the move candidate is present and addresses the right workspace
        let mv = results.iter().find(|c| c.kind == "workspace.move").unwrap();
        assert_eq!(mv.id, "workspace.move.home");
        // a bare "mv" browses the move category only
        let results = rank("mv", Vec::new(), fake_workspaces());
        assert!(results.iter().all(|c| c.kind == "workspace.move"));
        // bare-name ordering still ends at delete, with move just above it
        let results = rank("home", Vec::new(), fake_workspaces());
        let kinds = kinds(&results);
        let mv = kinds.iter().position(|k| *k == "workspace.move");
        let del = kinds.iter().position(|k| *k == "workspace.delete");
        assert!(mv.unwrap() < del.unwrap());
    }

    #[test]
    fn workspace_candidates_carry_all_four_verbs_and_the_color() {
        let cands = fake_workspaces();
        for kind in [
            "workspace.jump",
            "workspace.send",
            "workspace.move",
            "workspace.delete",
        ] {
            assert!(cands.iter().any(|c| c.kind == kind), "missing {kind}");
        }
        let jump = cands
            .iter()
            .find(|c| c.kind == "workspace.jump" && c.label == "test2")
            .unwrap();
        assert_eq!(jump.color.as_deref(), Some("#FF0000"));
    }

    #[test]
    fn custom_candidates_skip_empty_argv_and_derive_ids() {
        let cmds = vec![
            CustomCmd {
                id: None,
                label: "My Tool".into(),
                subtitle: "runs it".into(),
                icon: "star".into(),
                kind: "command".into(),
                argv: vec!["mytool".into()],
            },
            CustomCmd {
                id: Some("kept".into()),
                label: "Broken".into(),
                subtitle: String::new(),
                icon: String::new(),
                kind: "command".into(),
                argv: Vec::new(),
            },
        ];
        let cands = custom_candidates(&cmds);
        assert_eq!(cands.len(), 1);
        assert_eq!(cands[0].id, "cmd.custom.my-tool");
    }

    #[test]
    fn xr_commands_gate_on_the_socket_flag() {
        let with_xr = catalog_with_xr(true);
        assert!(with_xr.iter().any(|c| c.id == "cmd.xrRecenter"));
        let without = catalog_with_xr(false);
        assert!(!without.iter().any(|c| c.id == "cmd.xrRecenter"));
        assert!(without.iter().any(|c| c.kind == "tile"));
    }

    #[test]
    fn history_roundtrips_dedupes_and_caps() {
        let path = std::env::temp_dir().join(format!(
            "driftwm-ws-pallet-test-{}-{}",
            std::process::id(),
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .subsec_nanos()
        ));
        let a = c("cmd.undo", "command", "Undo");
        let b = c("tile.grid", "tile", "Tile: grid");
        history_add(&path, a.clone()).unwrap();
        history_add(&path, b.clone()).unwrap();
        history_add(&path, a.clone()).unwrap(); // dedupe: a moves to front
        let loaded = load_history_from(&path);
        assert_eq!(loaded[0].id, "cmd.undo");
        assert_eq!(loaded[1].id, "tile.grid");
        assert_eq!(loaded.len(), 2);
        for i in 0..60 {
            history_add(&path, c(&format!("x{i}"), "command", &format!("X{i}"))).unwrap();
        }
        assert_eq!(load_history_from(&path).len(), 50);
        let _ = std::fs::remove_file(&path);
    }

    #[test]
    fn history_survives_the_score_and_recent_fields() {
        // entries persist without score/recent; they deserialize back clean
        let path = std::env::temp_dir().join(format!(
            "driftwm-ws-pallet-serde-{}-{}",
            std::process::id(),
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .subsec_nanos()
        ));
        let mut a = c("cmd.undo", "command", "Undo");
        a.score = 9.5;
        a.recent = true;
        history_add(&path, a).unwrap();
        let loaded = load_history_from(&path);
        // score is transient (never persisted); the recent flag persists —
        // a pick that was recent stays marked
        assert_eq!(loaded[0].score, 0.0);
        assert!(loaded[0].recent);
        assert_eq!(loaded[0].id, "cmd.undo");
        let _ = std::fs::remove_file(&path);
    }

    /// The `rank` shim the tests use — same shape as the original module's.
    fn rank(
        query: &str,
        history: Vec<Candidate>,
        workspace_cands: Vec<Candidate>,
    ) -> Vec<Candidate> {
        rank_with_semantic(query, history, workspace_cands, Vec::new(), &Default::default())
    }

    fn rank_sem(
        query: &str,
        history: Vec<Candidate>,
        workspace_cands: Vec<Candidate>,
        sem: &[(&str, f64)],
    ) -> Vec<Candidate> {
        let map: std::collections::HashMap<String, f64> = sem
            .iter()
            .map(|(id, s)| (id.to_string(), *s))
            .collect();
        rank_with_semantic(query, history, workspace_cands, Vec::new(), &map)
    }

    #[test]
    fn semantic_fills_the_gaps_keyword_scoring_leaves() {
        // "make the wall lower" shares no word with "XR: raise wall —
        // row up 5 cm"... actually "wall" IS shared — use a truly disjoint
        // phrasing: a high semantic score must rescue a keyword-zero
        // candidate into the list
        let sem = [("cmd.xrLower", 0.72)];
        let results = rank_sem("bring the row down a bit", Vec::new(), Vec::new(), &sem);
        assert!(
            results.iter().any(|c| c.id == "cmd.xrLower"),
            "semantic rescue failed: {results:?}"
        );
        // and it must not resurrect everything — floor keeps noise out
        let sem = [("cmd.undo", 0.2)];
        let results = rank_sem("bring the row down a bit", Vec::new(), Vec::new(), &sem);
        assert!(!results.iter().any(|c| c.id == "cmd.undo"), "{results:?}");
    }

    #[test]
    fn verb_routing_beats_a_hot_semantic_score() {
        let sem = [("cmd.undo", 0.95), ("workspace.delete.home", 0.6)];
        let results = rank_sem("del home", Vec::new(), fake_workspaces(), &sem);
        assert_eq!(kinds(&results)[0], "workspace.delete", "{results:?}");
        // the hot-but-unrelated undo still shows (semantic pass), below
        assert!(results.iter().position(|c| c.id == "cmd.undo").unwrap() > 0);
    }

    #[test]
    fn the_obvious_typing_stays_obvious() {
        // typing "undo": the Undo command matches by keyword AND holds the
        // hottest realistic cosine — Redo is related but cooler. The blend
        // must not let a *related* candidate steal an *exact* intent.
        let sem = [("cmd.undo", 0.8), ("cmd.redo", 0.7)];
        let results = rank_sem("undo", Vec::new(), Vec::new(), &sem);
        assert_eq!(results[0].id, "cmd.undo", "{results:?}");
        // redo still shows, second — related is useful too
        assert_eq!(results[1].id, "cmd.redo", "{results:?}");
    }

    #[test]
    fn a_hot_semantic_can_take_the_top_when_keyword_evidence_is_weak() {
        // nothing in the catalog says "bring the row down a bit" — that is
        // exactly the mess the user wants fixed — so the semantic pass owns
        // the ranking here
        let sem = [("cmd.xrLower", 0.95), ("cmd.undo", 0.4)];
        let results = rank_sem("bring the row down a bit", Vec::new(), Vec::new(), &sem);
        assert_eq!(results[0].id, "cmd.xrLower", "{results:?}");
    }

    #[test]
    fn bare_verbs_browse_without_semantic_interference() {
        let sem = [("cmd.undo", 0.9), ("workspace.delete.home", 0.9)];
        let results = rank_sem("tile", Vec::new(), fake_workspaces(), &sem);
        assert!(results.iter().all(|c| c.kind == "tile"), "{results:?}");
    }

    #[test]
    fn empty_semantic_map_is_the_original_ranker() {
        let results = rank_sem("del home", Vec::new(), fake_workspaces(), &[]);
        assert_eq!(kinds(&results)[0], "workspace.delete");
        // and the no-sem shim matches it
        assert_eq!(rank("del home", Vec::new(), fake_workspaces()), results);
    }
}
