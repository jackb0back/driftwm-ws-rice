use serde::{Deserialize, Serialize};
use std::path::{Path, PathBuf};

use crate::state::Pos;

/// v2: per-cell tiling state, gap/ratio sentinels (-1.0 = unset), zone
/// output binding. v1 files migrate on load (gap/ratio 0 meant "unset").
const VERSION: u32 = 2;

/// Sentinel for "gap/ratio never set here" — explicit zero is meaningful
/// (gapless tiling), so unset needs its own value. -1.0 is not a legal gap.
pub const UNSET: f64 = -1.0;

/// serde default for gap/ratio fields — `#[serde(default)]` would give
/// 0.0, which in v2 means an EXPLICIT gapless/zero ratio, not "unset".
fn unset_f64() -> f64 {
    UNSET
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Workspace {
    pub name: String,
    pub cx: f64,
    pub cy: f64,
    pub w: f64,
    pub h: f64,
    pub zoom: Option<f64>,
    /// Cell grid (D2): the box is `cols x rows` display-sized cells.
    /// Entries saved before this field default to 1x1 with the box as-is.
    #[serde(default)]
    pub cols: u32,
    #[serde(default)]
    pub rows: u32,
    /// The saved camera's cell — where `send` targets.
    #[serde(default)]
    pub cam_col: u32,
    #[serde(default)]
    pub cam_row: u32,
    /// Output the cells were sized for; `jump` refuses on name or size drift.
    #[serde(default)]
    pub output: String,
    #[serde(default)]
    pub output_size: Pos,
    /// M4: whether the daemon auto-tiles this workspace's windows.
    #[serde(default)]
    pub tiling: bool,
    /// Hex `#RRGGBB` — the workspace's outline/background color. Assigned
    /// from a palette at creation when omitted.
    #[serde(default)]
    pub color: Option<String>,
    /// LEGACY (v1): whole-workspace tiling state. Superseded by `cells`;
    /// still read when `cells` is empty so old stores keep working.
    #[serde(default)]
    pub order: Vec<u64>,
    #[serde(default)]
    pub layout: String,
    #[serde(default = "unset_f64")]
    pub gap: f64,
    #[serde(default = "unset_f64")]
    pub ratio: f64,
    #[serde(default)]
    pub params: Option<crate::geometry::Params>,
    /// Tiling state per sub-workspace cell (v2): seniority, layout and
    /// persistent params, keyed by (col, row).
    #[serde(default)]
    pub cells: Vec<CellTiling>,
}

/// One cell's tiling state. `gap`/`ratio` carry the [`UNSET`] sentinel.
/// `pid` is the cell watcher's process id (0 = no watcher) — runtime
/// state that rides in the record so `tile auto` can revive a dead
/// watcher and a watcher can detect it lost ownership. Defaulted for
/// older stores; no version bump (unknown fields are ignored by older
/// binaries).
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct CellTiling {
    pub col: u32,
    pub row: u32,
    #[serde(default)]
    pub order: Vec<u64>,
    #[serde(default)]
    pub layout: String,
    #[serde(default = "unset_f64")]
    pub gap: f64,
    #[serde(default = "unset_f64")]
    pub ratio: f64,
    #[serde(default)]
    pub params: Option<crate::geometry::Params>,
    #[serde(default)]
    pub pid: u32,
}

impl Workspace {
    /// The box as a rectangle (legacy entries: box == its single cell).
    pub fn rect(&self) -> crate::geometry::Rect {
        crate::geometry::Rect::new(self.cx, self.cy, self.w, self.h)
    }

    /// One cell's dimensions — derived from the STORED box (w/cols, h/rows),
    /// not re-derived from the display at use time: the box is the
    /// workspace's own geometry and the insets were baked in at
    /// save/resize. Re-deriving from the display made tiled panes drift
    /// away from the drawn outline (the "resize relative to the viewport"
    /// symptom).
    pub fn cell_size(&self) -> (f64, f64) {
        (
            self.w / self.cols.max(1) as f64,
            self.h / self.rows.max(1) as f64,
        )
    }

    /// The cell's tiling state, falling back to the legacy whole-workspace
    /// fields while no per-cell state exists at all (v1 stores).
    pub fn tiling_for(&self, col: u32, row: u32) -> CellTiling {
        if let Some(c) = self.cells.iter().find(|c| c.col == col && c.row == row) {
            return c.clone();
        }
        if self.cells.is_empty() {
            return CellTiling {
                col,
                row,
                order: self.order.clone(),
                layout: self.layout.clone(),
                gap: self.gap,
                ratio: self.ratio,
                params: self.params.clone(),
                pid: 0,
            };
        }
        CellTiling {
            col,
            row,
            order: Vec::new(),
            layout: String::new(),
            gap: UNSET,
            ratio: UNSET,
            params: None,
            pid: 0,
        }
    }

    /// Insert or replace the per-cell state for (col, row).
    pub fn set_cell_tiling(&mut self, ct: CellTiling) {
        if let Some(slot) = self
            .cells
            .iter_mut()
            .find(|c| c.col == ct.col && c.row == ct.row)
        {
            *slot = ct;
        } else {
            self.cells.push(ct);
        }
    }
}

/// The tiling zone: a display-sized rect where windows auto-tile, watched
/// by the `scratch on` process (pid — `scratch off` kills it after checking
/// it is really ours).
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Zone {
    pub cx: f64,
    pub cy: f64,
    pub w: f64,
    pub h: f64,
    pub pid: u32,
    pub layout: String,
    /// The output the zone was created on — tiling only targets it there.
    /// Empty on legacy zones (they match any output).
    #[serde(default)]
    pub output: String,
    /// The last placed pane rects — drawn as translucent previews.
    #[serde(default)]
    pub panes: Vec<[f64; 4]>,
    /// Placement seniority, same semantics as Workspace.order.
    #[serde(default)]
    pub order: Vec<u64>,
    /// Gap and master ratio the zone was created with ([`UNSET`] = the
    /// 12px/0.5 defaults) — swap and resize re-place with them.
    #[serde(default = "unset_f64")]
    pub gap: f64,
    #[serde(default = "unset_f64")]
    pub ratio: f64,
    /// Persistent layout params — split ratios / column weights `resize`
    /// edits and every pane re-derives from.
    #[serde(default)]
    pub params: Option<crate::geometry::Params>,
}

#[derive(Serialize, Deserialize)]
struct WorkspaceFile {
    version: u32,
    #[serde(default)]
    workspaces: Vec<Workspace>,
}

#[derive(Serialize, Deserialize)]
struct ZoneFile {
    version: u32,
    zone: Zone,
}

pub(crate) fn base_dir(xdg: &str, fallback: &str) -> PathBuf {
    std::env::var(xdg).map(PathBuf::from).unwrap_or_else(|_| {
        PathBuf::from(std::env::var("HOME").unwrap_or_else(|_| ".".into())).join(fallback)
    })
}

pub fn workspaces_path() -> PathBuf {
    base_dir("XDG_CONFIG_HOME", ".config")
        .join("driftwm-ws")
        .join("workspaces.json")
}

pub fn state_dir() -> PathBuf {
    base_dir("XDG_STATE_HOME", ".local/state").join("driftwm-ws")
}

pub fn zone_path() -> PathBuf {
    state_dir().join("zone.json")
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
pub struct Settings {
    /// The user's background shader — the base the generated box overlay
    /// composes with (D3). `None` until `boxes sync` runs.
    #[serde(default)]
    pub shader_path: Option<String>,
    /// Screen px reserved by bars (waybar, top bars) — driftwm's usable
    /// area isn't exposed over IPC (state/mod.rs computes it internally via
    /// non_exclusive_zone), so the user declares the insets instead.
    #[serde(default)]
    pub insets: Insets,
    /// Box outline style from `boxes sync --color/--width`, remembered so
    /// automatic regens (save/remove/zone) keep it.
    #[serde(default)]
    pub box_color: Option<String>,
    #[serde(default)]
    pub box_width: Option<f64>,
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Serialize, Deserialize)]
pub struct Insets {
    pub top: f64,
    pub bottom: f64,
    pub left: f64,
    pub right: f64,
}

impl Insets {
    pub fn horizontal(&self) -> f64 {
        self.left + self.right
    }

    pub fn vertical(&self) -> f64 {
        self.top + self.bottom
    }
}

pub fn settings_path() -> PathBuf {
    base_dir("XDG_CONFIG_HOME", ".config")
        .join("driftwm-ws")
        .join("settings.json")
}

/// The display size minus the declared bar insets — the size every
/// workspace cell, tiling zone, and fit-zoom is derived from.
pub fn effective_display(size: Pos) -> (f64, f64) {
    let insets = load_settings().insets;
    (
        (size.0 - insets.horizontal()).max(200.0),
        (size.1 - insets.vertical()).max(200.0),
    )
}

/// Where the overview toggle returns to: the camera/zoom captured when the
/// overview was entered, plus where the framing itself left the camera —
/// if the user navigated afterwards (hop/nav), the current camera no
/// longer matches the framing target and the return point is stale.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct OverviewReturn {
    pub camera: Pos,
    pub zoom: f64,
    pub framed_camera: Pos,
    pub framed_zoom: f64,
}

pub fn overview_path() -> PathBuf {
    state_dir().join("overview.json")
}

pub fn load_overview() -> Option<OverviewReturn> {
    std::fs::read_to_string(overview_path())
        .ok()
        .and_then(|raw| serde_json::from_str(&raw).ok())
}

pub fn save_overview(ret: &OverviewReturn) -> Result<(), String> {
    write_json(&overview_path(), ret)
}

pub fn clear_overview() {
    if let Err(e) = std::fs::remove_file(overview_path())
        && e.kind() != std::io::ErrorKind::NotFound
    {
        eprintln!("driftwm-ws: clear overview state: {e}");
    }
}

pub fn load_settings() -> Settings {
    std::fs::read_to_string(settings_path())
        .ok()
        .and_then(|raw| serde_json::from_str(&raw).ok())
        .unwrap_or_default()
}

pub fn save_settings(settings: &Settings) -> Result<(), String> {
    write_json(&settings_path(), settings)
}

/// One user-defined pallet command, from pallet-commands.json. `id` is
/// optional (derived from the label when absent); everything but label and
/// argv has a working default.
#[derive(serde::Deserialize)]
pub struct PalletCommand {
    pub id: Option<String>,
    pub label: String,
    #[serde(default)]
    pub subtitle: String,
    #[serde(default = "default_pallet_icon")]
    pub icon: String,
    #[serde(default = "default_pallet_kind")]
    pub kind: String,
    pub argv: Vec<String>,
}

fn default_pallet_icon() -> String {
    "application-x-executable-symbolic".into()
}

fn default_pallet_kind() -> String {
    "command".into()
}

/// Where the user's pallet commands live. JSON, not TOML, per D4's
/// no-TOML-parser rule — every other driftwm-ws data file is JSON too.
pub fn pallet_commands_path() -> PathBuf {
    base_dir("XDG_CONFIG_HOME", ".config")
        .join("driftwm-ws")
        .join("pallet-commands.json")
}

/// The user's custom pallet commands. Re-read on every search — the pallet
/// GUI shells out per keystroke, so edits to the file are live with no
/// reload of anything. A missing file is the normal default (silently
/// none); an unreadable one is shouted about, once per search.
pub fn load_pallet_commands() -> Vec<PalletCommand> {
    let Ok(raw) = std::fs::read_to_string(pallet_commands_path()) else {
        return Vec::new();
    };
    match serde_json::from_str(&raw) {
        Ok(v) => v,
        Err(e) => {
            eprintln!(
                "driftwm-ws: {} is unreadable ({e}) — custom pallet commands skipped this search",
                pallet_commands_path().display()
            );
            Vec::new()
        }
    }
}

/// Where the composed background shader lives.
pub fn generated_shader_path() -> PathBuf {
    base_dir("XDG_CONFIG_HOME", ".config")
        .join("driftwm-ws")
        .join("generated")
        .join("bg-boxes.glsl")
}

/// The user's driftwm config — the hot-reload trigger and the source of a
/// default shader path (regex-scanned only, per D4; no TOML parser).
pub fn driftwm_config_path() -> PathBuf {
    base_dir("XDG_CONFIG_HOME", ".config")
        .join("driftwm")
        .join("config.toml")
}

/// driftwm re-reads the shader on config reload, so regenerating the shader
/// file needs an mtime bump on the config to take effect.
pub fn touch(path: &PathBuf) -> Result<(), String> {
    let file = std::fs::OpenOptions::new()
        .append(true)
        .open(path)
        .map_err(|e| format!("touch {}: {e}", path.display()))?;
    file.set_times(std::fs::FileTimes::new().set_modified(std::time::SystemTime::now()))
        .map_err(|e| format!("touch {}: {e}", path.display()))
}

/// Load the workspace store, loudly reporting an unreadable file: the next
/// save replaces it, which is a data loss the user should hear about.
pub fn load_workspaces() -> Vec<Workspace> {
    match std::fs::read_to_string(workspaces_path()) {
        Ok(raw) => match parse_workspaces(&raw) {
            Some(list) => list,
            None => {
                // a future version, a torn write, or hand-editing: say so
                // instead of quietly treating the store as empty — the next
                // save replaces it, which is a data loss the user should
                // hear about
                eprintln!(
                    "driftwm-ws: {} is unreadable — continuing with an empty store (the next save replaces it)",
                    workspaces_path().display()
                );
                Vec::new()
            }
        },
        Err(_) => Vec::new(), // no store yet — normal
    }
}

/// Accepts both the versioned envelope and the unversioned scaffold format.
/// v1 files get their gap/ratio migrated (0 meant "unset" there; -1.0 is
/// the sentinel now so explicit 0 — gapless — can persist).
pub fn parse_workspaces(raw: &str) -> Option<Vec<Workspace>> {
    if newer_version(raw) {
        return None;
    }
    let legacy = !raw.trim_start().starts_with('{') || file_version(raw) < Some(VERSION as u64);
    let mut list = if let Ok(file) = serde_json::from_str::<WorkspaceFile>(raw) {
        file.workspaces
    } else {
        serde_json::from_str::<Vec<Workspace>>(raw).ok()?
    };
    for ws in &mut list {
        if ws.cols == 0 || ws.rows == 0 {
            ws.cols = 1;
            ws.rows = 1;
        }
        if legacy && ws.gap == 0.0 {
            ws.gap = UNSET;
        }
        if legacy && ws.ratio == 0.0 {
            ws.ratio = UNSET;
        }
        // v1 order/layout on a multi-cell box: keep it as the fallback
        // state (tiling_for serves it while `cells` is empty)
    }
    Some(list)
}

fn file_version(raw: &str) -> Option<u64> {
    serde_json::from_str::<serde_json::Value>(raw)
        .ok()?
        .get("version")
        .and_then(|v| v.as_u64())
}

/// A store from a NEWER binary: refuse to interpret (and later overwrite)
/// a schema we don't know, rather than silently downgrading it. Compared
/// as u64 — an `as u32` truncation let a huge version number wrap around
/// and pose as an old one.
fn newer_version(raw: &str) -> bool {
    match file_version(raw) {
        Some(v) if v > VERSION as u64 => {
            eprintln!(
                "driftwm-ws: store version {v} is newer than this build (v{VERSION}) — refusing to read it"
            );
            true
        }
        _ => false,
    }
}

/// Refuse early when the store on disk is from a newer binary — callers
/// with external side effects (bookmark export) run this BEFORE them.
pub fn ensure_workspaces_writable() -> Result<(), String> {
    let path = workspaces_path();
    if let Ok(raw) = std::fs::read_to_string(&path)
        && newer_version(&raw)
    {
        return Err(format!(
            "{} was written by a newer driftwm-ws — upgrade first (this build refuses to touch it)",
            path.display()
        ));
    }
    Ok(())
}

pub fn save_workspaces(workspaces: &[Workspace]) -> Result<(), String> {
    let path = workspaces_path();
    // refuse to replace a store written by a NEWER binary — loading it
    // yields an empty list, and saving that back would destroy the file
    if let Ok(raw) = std::fs::read_to_string(&path)
        && newer_version(&raw)
    {
        return Err(format!(
            "refusing to overwrite {} (written by a newer driftwm-ws) — upgrade first",
            path.display()
        ));
    }
    write_json(
        &path,
        &WorkspaceFile {
            version: VERSION,
            workspaces: workspaces.to_vec(),
        },
    )
}

pub fn load_zone() -> Option<Zone> {
    let raw = std::fs::read_to_string(zone_path()).ok()?;
    match parse_zone(&raw) {
        Some(z) => Some(z),
        None => {
            eprintln!(
                "driftwm-ws: {} is unreadable — ignoring the tiling zone",
                zone_path().display()
            );
            None
        }
    }
}

pub fn parse_zone(raw: &str) -> Option<Zone> {
    if newer_version(raw) {
        return None;
    }
    let legacy = file_version(raw) < Some(VERSION as u64);
    let mut zone = serde_json::from_str::<ZoneFile>(raw).ok()?.zone;
    if legacy {
        if zone.gap == 0.0 {
            zone.gap = UNSET;
        }
        if zone.ratio == 0.0 {
            zone.ratio = UNSET;
        }
    }
    Some(zone)
}

pub fn save_zone(zone: &Zone) -> Result<(), String> {
    let path = zone_path();
    if let Ok(raw) = std::fs::read_to_string(&path)
        && newer_version(&raw)
    {
        return Err(format!(
            "refusing to overwrite {} (written by a newer driftwm-ws) — upgrade first",
            path.display()
        ));
    }
    write_json(
        &path,
        &ZoneFile {
            version: VERSION,
            zone: zone.clone(),
        },
    )
}

pub fn clear_zone() {
    if let Err(e) = std::fs::remove_file(zone_path())
        && e.kind() != std::io::ErrorKind::NotFound
    {
        eprintln!("driftwm-ws: remove zone state: {e}");
    }
}

fn write_json<T: Serialize>(path: &Path, value: &T) -> Result<(), String> {
    if let Some(parent) = path.parent() {
        std::fs::create_dir_all(parent).map_err(|e| format!("create {}: {e}", parent.display()))?;
    }
    let raw = serde_json::to_string_pretty(value).map_err(|e| e.to_string())?;
    write_atomic(path, (raw + "\n").as_bytes())
}

/// Write via a pid-suffixed temp file and rename — a crash or concurrent
/// reader never sees a torn/partial store (the old truncate-in-place write
/// could leave an empty JSON file that parsed as "no workspaces").
pub fn write_atomic(path: &Path, bytes: &[u8]) -> Result<(), String> {
    let tmp = path.with_extension(format!("tmp-{}", std::process::id()));
    std::fs::write(&tmp, bytes).map_err(|e| format!("write {}: {e}", tmp.display()))?;
    std::fs::rename(&tmp, path).map_err(|e| {
        let _ = std::fs::remove_file(&tmp);
        format!("rename {}: {e}", path.display())
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn cell_tiling_pid_defaults_for_older_stores() {
        // pre-palette stores have no pid field on per-cell state — the
        // default is "no watcher", not a parse error
        let ct: CellTiling = serde_json::from_str(
            r#"{"col":1,"row":0,"order":[7],"layout":"grid","gap":12.0,"ratio":0.5}"#,
        )
        .unwrap();
        assert_eq!(ct.pid, 0);
        // and a written record round-trips its pid
        let ct: CellTiling = serde_json::from_str(r#"{"col":0,"row":1,"pid":4242}"#).unwrap();
        assert_eq!(ct.pid, 4242);
        assert_eq!(ct.order, Vec::<u64>::new());
    }

    #[test]
    fn versioned_workspace_envelope_roundtrips() {
        let ws = Workspace {
            name: "work".into(),
            cx: 10.0,
            cy: 20.0,
            w: 1920.0,
            h: 1200.0,
            zoom: Some(1.0),
            cols: 2,
            rows: 1,
            cam_col: 1,
            cam_row: 0,
            output: "eDP-1".into(),
            output_size: Pos(1920.0, 1200.0),
            tiling: false,
            color: Some("#4FC3F7".into()),
            order: Vec::new(),
            layout: String::new(),
            gap: 0.0,
            ratio: 0.0,
            params: None,
            cells: Vec::new(),
        };
        let raw = serde_json::to_string(&WorkspaceFile {
            version: VERSION,
            workspaces: vec![ws.clone()],
        })
        .unwrap();
        assert_eq!(parse_workspaces(&raw).unwrap(), vec![ws]);
    }

    #[test]
    fn legacy_workspaces_get_a_unit_cell_grid() {
        let raw = r#"[{"name":"old","cx":0.0,"cy":0.0,"w":1920.0,"h":1200.0,"zoom":null}]"#;
        let parsed = parse_workspaces(raw).unwrap();
        assert_eq!(parsed.len(), 1);
        assert_eq!(parsed[0].name, "old");
        assert_eq!((parsed[0].cols, parsed[0].rows), (1, 1));
        assert!(!parsed[0].tiling);
        // v1 gap/ratio 0 meant "unset" — migrate to the sentinel so explicit
        // zeros (gapless) can persist under v2
        assert_eq!(parsed[0].gap, UNSET);
        assert_eq!(parsed[0].ratio, UNSET);
    }

    #[test]
    fn v2_keeps_explicit_zero_gap() {
        let raw = format!(
            r#"{{"version":{VERSION},"workspaces":[{{"name":"g0","cx":0.0,"cy":0.0,"w":100.0,"h":100.0,"gap":0.0,"ratio":0.7}}]}}"#
        );
        let parsed = parse_workspaces(&raw).unwrap();
        assert_eq!(parsed[0].gap, 0.0, "explicit gapless must survive v2");
        assert_eq!(parsed[0].ratio, 0.7);
    }

    #[test]
    fn omitted_v2_gap_fields_mean_unset_not_zero() {
        // serde's plain default is 0.0 — which v2 reads as an EXPLICIT
        // gapless — so a v2 record without the fields must deserialize
        // to the UNSET sentinel instead
        let raw = format!(
            r#"{{"version":{VERSION},"workspaces":[{{"name":"nogap","cx":0.0,"cy":0.0,"w":100.0,"h":100.0}}]}}"#
        );
        let parsed = parse_workspaces(&raw).unwrap();
        assert_eq!(parsed[0].gap, UNSET);
        assert_eq!(parsed[0].ratio, UNSET);
        let zraw = format!(
            r#"{{"version":{VERSION},"zone":{{"cx":0.0,"cy":0.0,"w":1.0,"h":1.0,"pid":0,"layout":"master"}}}}"#
        );
        let z = parse_zone(&zraw).unwrap();
        assert_eq!(z.gap, UNSET);
        assert_eq!(z.ratio, UNSET);
    }

    #[test]
    fn newer_store_versions_are_refused() {
        let raw = r#"{"version":99,"workspaces":[]}"#;
        assert!(parse_workspaces(raw).is_none());
        let zraw = r#"{"version":99,"zone":{"cx":0.0,"cy":0.0,"w":1.0,"h":1.0,"pid":0,"layout":"master"}}"#;
        assert!(parse_zone(zraw).is_none());
    }

    #[test]
    fn per_cell_tiling_falls_back_to_legacy_fields() {
        let mut ws = Workspace {
            name: "w".into(),
            cx: 0.0,
            cy: 0.0,
            w: 100.0,
            h: 100.0,
            zoom: None,
            cols: 2,
            rows: 1,
            cam_col: 0,
            cam_row: 0,
            output: String::new(),
            output_size: Pos(0.0, 0.0),
            tiling: false,
            color: None,
            order: vec![7],
            layout: "master".into(),
            gap: UNSET,
            ratio: UNSET,
            params: None,
            cells: Vec::new(),
        };
        // no per-cell state yet: the legacy whole-workspace fields serve
        assert_eq!(ws.tiling_for(1, 0).order, vec![7]);
        // first per-cell write takes over that cell only
        ws.set_cell_tiling(CellTiling {
            col: 0,
            row: 0,
            order: vec![9],
            layout: "grid".into(),
            gap: UNSET,
            ratio: UNSET,
            params: None,
            pid: 0,
        });
        assert_eq!(ws.tiling_for(0, 0).order, vec![9]);
        assert_eq!(ws.tiling_for(0, 0).layout, "grid");
        // a cell without its own state, in a store that HAS per-cell state:
        // fresh, not the legacy mirror (that belonged to another cell)
        assert!(ws.tiling_for(1, 0).layout.is_empty());
    }

    #[test]
    fn versioned_zone_envelope_roundtrips() {
        let zone = Zone {
            cx: 1.0,
            cy: 2.0,
            w: 1920.0,
            h: 1200.0,
            pid: 7,
            layout: "master".into(),
            output: "eDP-1".into(),
            panes: Vec::new(),
            order: Vec::new(),
            gap: 0.0,
            ratio: 0.0,
            params: None,
        };
        let raw = serde_json::to_string(&ZoneFile {
            version: VERSION,
            zone: zone.clone(),
        })
        .unwrap();
        assert_eq!(parse_zone(&raw).unwrap(), zone);
    }

    #[test]
    fn parse_zone_rejects_garbage() {
        assert!(serde_json::from_str::<ZoneFile>("not json").is_err());
    }

    #[test]
    fn garbage_fails_cleanly() {
        assert!(parse_workspaces("not json").is_none());
        assert!(parse_zone("42").is_none());
    }
}
