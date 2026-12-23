use crate::geometry::Rect;
use crate::store;
use std::path::{Path, PathBuf};

/// One drawable box: a rect plus how the overlay paints it — a translucent
/// interior fill (workspace/zone background), a screen-constant edge
/// outline, and optional internal grid lines (sub-workspace boundaries).
/// All line widths in screen px; the shader divides by `u_zoom`.
#[derive(Clone, Copy, Debug)]
pub struct BoxSpec {
    pub rect: Rect,
    pub color: (f64, f64, f64),
    pub fill_alpha: f64,
    pub edge_alpha: f64,
    pub edge_px: f64,
    pub grid_cols: u32,
    pub grid_rows: u32,
    pub grid_alpha: f64,
}

impl BoxSpec {
    pub fn workspace(rect: Rect, color: (f64, f64, f64), cols: u32, rows: u32) -> Self {
        Self {
            rect,
            color,
            fill_alpha: 0.08,
            edge_alpha: 0.85,
            edge_px: 2.0,
            grid_cols: cols,
            grid_rows: rows,
            grid_alpha: 0.25,
        }
    }

    pub fn zone(rect: Rect) -> Self {
        Self {
            rect,
            color: ZONE_COLOR,
            fill_alpha: 0.10,
            edge_alpha: 0.9,
            edge_px: 2.5,
            grid_cols: 1,
            grid_rows: 1,
            grid_alpha: 0.25,
        }
    }

    pub fn pane(rect: Rect, color: (f64, f64, f64)) -> Self {
        Self {
            rect,
            color,
            fill_alpha: 0.10,
            edge_alpha: 0.0,
            edge_px: 0.0,
            grid_cols: 1,
            grid_rows: 1,
            grid_alpha: 0.0,
        }
    }
}

/// Accent color for tiling zones.
pub const ZONE_COLOR: (f64, f64, f64) = (0.35, 0.95, 0.80);

/// Default edge styling: the fallback color for boxes without their own
/// (legacy workspaces), and the target of `boxes sync --color/--width`.
#[derive(Clone, Copy, Debug)]
pub struct BoxStyle {
    pub rgb: (f64, f64, f64),
    pub px: f64,
}

impl Default for BoxStyle {
    fn default() -> Self {
        Self {
            rgb: (1.0, 1.0, 1.0),
            px: 2.0,
        }
    }
}

/// Parse `#RRGGBB` into a 0..1 rgb triple.
pub fn parse_hex(s: &str) -> Result<(f64, f64, f64), String> {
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

/// Compose the user's background shader with a box-outline overlay (D3).
///
/// The base source is emitted verbatim except for one mechanical rename:
/// its `main` becomes `ws_user_main`, which the appended overlay calls to
/// get the base color before drawing box edges over it. GLSL ES 1.0 has no
/// array initializers, so boxes unroll into per-box `const` scalars.
///
/// Shader-canvas coordinates are top-left origin, Y-down; driftwm's canvas
/// is center-based, Y-up — box centers negate their Y, sizes are unchanged.
pub fn compose(base: &str, specs: &[BoxSpec]) -> Result<String, String> {
    let main_at = main_positions(base);
    match main_at.len() {
        1 => {}
        0 => return Err("shader has no `void main(` — the overlay can't compose it".into()),
        n => {
            return Err(format!(
                "shader has {n} `void main(` definitions — ambiguous, refusing to compose"
            ));
        }
    }
    let at = main_at[0];
    let mut out = String::with_capacity(base.len() + 2048);
    out.push_str(&base[..at]);
    out.push_str("void ws_user_main");
    out.push_str(&base[at + "void main".len()..]);

    let has = |needle: &str| declares(base, needle);
    let mut overlay = String::new();
    if !has("varying vec2 v_coords") {
        overlay.push_str("varying vec2 v_coords;\n");
    }
    if !has("uniform vec2 size") {
        overlay.push_str("uniform vec2 size;\n");
    }
    if !has("uniform vec2 u_camera") {
        overlay.push_str("uniform vec2 u_camera;\n");
    }
    // Always ensured, for two reasons: the overlay needs it for
    // screen-constant line width, and a shader that declares u_zoom renders
    // live even under cache_shader (baked-cache tiles would repeat boxes).
    if !has("uniform float u_zoom") {
        overlay.push_str("uniform float u_zoom;\n");
    }
    if !has("uniform float u_time") {
        overlay.push_str("uniform float u_time;\n");
    }

    overlay.push_str("\n// driftwm-ws box overlay (generated — do not edit)\n");

    // Per-box constants, then a chained mixing block per box in main().
    // Everything unrolls — GLSL ES 1.0 has no array initializers.
    for (i, s) in specs.iter().enumerate() {
        overlay.push_str(&format!(
            "const float WS_C{i}X = {:.3};\n\
             const float WS_C{i}Y = {:.3};\n\
             const float WS_HW{i} = {:.3};\n\
             const float WS_HH{i} = {:.3};\n\
             const float WS_CW{i} = {:.3};\n\
             const float WS_CH{i} = {:.3};\n\
             const vec3 WS_COL{i} = vec3({:.3}, {:.3}, {:.3});\n\
             const float WS_FA{i} = {:.3};\n\
             const float WS_EA{i} = {:.3};\n\
             const float WS_EP{i} = {:.3};\n\
             const float WS_GA{i} = {:.3};\n",
            s.rect.cx,
            -s.rect.cy,
            s.rect.w / 2.0,
            s.rect.h / 2.0,
            s.rect.w / s.grid_cols.max(1) as f64,
            s.rect.h / s.grid_rows.max(1) as f64,
            s.color.0,
            s.color.1,
            s.color.2,
            s.fill_alpha,
            s.edge_alpha,
            s.edge_px,
            s.grid_alpha,
        ));
    }

    overlay.push_str(
        "\nvoid main() {\n    ws_user_main();\n    vec2 ws_p = v_coords * size + u_camera;\n    \
         float ws_aa = 1.0 / u_zoom;\n    vec3 col = gl_FragColor.rgb;\n",
    );
    for i in 0..specs.len() {
        overlay.push_str(&format!(
            "    {{\n        float dx = abs(ws_p.x - WS_C{i}X) - WS_HW{i};\n\
             \x20        float dy = abs(ws_p.y - WS_C{i}Y) - WS_HH{i};\n\
             \x20        float sd = max(dx, dy);\n\
             \x20        float inside = 1.0 - smoothstep(-ws_aa, ws_aa, sd);\n\
             \x20        col = mix(col, WS_COL{i}, inside * WS_FA{i});\n\
             \x20        float mx = mod(ws_p.x - (WS_C{i}X - WS_HW{i}), WS_CW{i});\n\
             \x20        float dvx = min(mx, WS_CW{i} - mx);\n\
             \x20        float my = mod(ws_p.y - (WS_C{i}Y - WS_HH{i}), WS_CH{i});\n\
             \x20        float dvy = min(my, WS_CH{i} - my);\n\
             \x20        float dg = min(dvx, dvy);\n\
             \x20        float gl = (1.0 - smoothstep(WS_EP{i} * 0.25 / u_zoom - ws_aa, \
             WS_EP{i} * 0.25 / u_zoom + ws_aa, dg)) * inside * WS_GA{i};\n\
             \x20        col = mix(col, WS_COL{i}, gl);\n\
             \x20        float d = abs(sd);\n\
             \x20        float edge = 1.0 - smoothstep(WS_EP{i} * 0.5 / u_zoom - ws_aa, \
             WS_EP{i} * 0.5 / u_zoom + ws_aa, d);\n\
             \x20        col = mix(col, WS_COL{i}, edge * WS_EA{i});\n    }}\n"
        ));
    }
    overlay.push_str("    gl_FragColor = vec4(col, gl_FragColor.a);\n}\n");

    out.push_str(&overlay);
    Ok(out)
}

/// Positions of `void main(` outside comments — allowing whitespace before
/// the paren, since that's the whole mechanical anchor of the rename. A
/// `void main` mention inside a comment used to count as a second main
/// and make the composer refuse (or rename the wrong one).
fn main_positions(source: &str) -> Vec<usize> {
    find_outside_comments(source, "void main")
        .into_iter()
        .filter(|&at| {
            let rest = source[at + "void main".len()..].trim_start().chars().next();
            rest == Some('(')
        })
        .collect()
}

/// A per-byte mask marking GLSL line/block comments, so declaration scans
/// don't match text inside them.
fn comment_mask(source: &str) -> Vec<bool> {
    let b = source.as_bytes();
    let mut mask = vec![false; b.len()];
    let mut i = 0;
    let mut in_block = false;
    let mut in_line = false;
    while i < b.len() {
        if in_block {
            mask[i] = true;
            if b[i] == b'*' && i + 1 < b.len() && b[i + 1] == b'/' {
                mask[i + 1] = true;
                i += 2;
                in_block = false;
                continue;
            }
            i += 1;
            continue;
        }
        if in_line {
            mask[i] = true;
            if b[i] == b'\n' {
                in_line = false;
            }
            i += 1;
            continue;
        }
        if b[i] == b'/' && i + 1 < b.len() {
            if b[i + 1] == b'*' {
                mask[i] = true;
                mask[i + 1] = true;
                i += 2;
                in_block = true;
                continue;
            }
            if b[i + 1] == b'/' {
                mask[i] = true;
                mask[i + 1] = true;
                i += 2;
                in_line = true;
                continue;
            }
        }
        i += 1;
    }
    mask
}

fn find_outside_comments(source: &str, needle: &str) -> Vec<usize> {
    let mask = comment_mask(source);
    let mut found = Vec::new();
    let mut from = 0;
    while let Some(rel) = source[from..].find(needle) {
        let at = from + rel;
        if !mask.get(at).copied().unwrap_or(false) {
            found.push(at);
        }
        from = at + needle.len().max(1);
    }
    found
}

/// Does `source` DECLARE `decl` outside comments — with the declaration
/// followed by a non-identifier char, so `uniform vec2 size` doesn't match
/// a hypothetical `uniform vec2 size2` and suppress the needed declaration?
fn declares(source: &str, decl: &str) -> bool {
    find_outside_comments(source, decl).into_iter().any(|at| {
        let after = at + decl.len();
        match source[after..].chars().next() {
            Some(c) => !(c.is_ascii_alphanumeric() || c == '_'),
            None => true,
        }
    })
}

/// `boxes sync [path]`: compose the base shader with box outlines for every
/// saved workspace and write the generated shader. Base resolution order:
/// explicit argument → remembered path → the driftwm config's shader →
/// driftwm's bundled dot grid. `color`/`width` are independent overrides —
/// an unspecified half keeps its REMEMBERED value (a `--color`-only re-sync
/// used to reset the width back to 2px); anything explicitly passed is
/// remembered for later regens.
pub fn sync(
    explicit: Option<String>,
    apply: bool,
    color: Option<(f64, f64, f64)>,
    width: Option<f64>,
) -> Result<String, String> {
    let base_path = resolve_base(explicit.clone())?;
    let base = std::fs::read_to_string(&base_path)
        .map_err(|e| format!("read {}: {e}", base_path.display()))?;
    let stored = stored_style();
    let style = BoxStyle {
        rgb: color.unwrap_or(stored.rgb),
        px: width.unwrap_or(stored.px),
    };
    let specs = outline_specs(style);
    let composed = compose(&base, &specs)?;

    let generated = store::generated_shader_path();
    write_generated(&generated, &composed)?;

    let mut settings = store::load_settings();
    let remembered = match &explicit {
        Some(p) => {
            settings.shader_path = Some(p.clone());
            store::save_settings(&settings)?;
            p.clone()
        }
        None => {
            let resolved = base_path.to_string_lossy().to_string();
            if settings.shader_path.is_none() {
                // Persist the discovery too — save/remove regen reads it.
                settings.shader_path = Some(resolved.clone());
                store::save_settings(&settings)?;
            }
            resolved
        }
    };
    // remember explicitly requested style halves so automatic regens
    // (save/remove/zone changes) keep them; a plain re-sync leaves both
    let style_changed = color.is_some() || width.is_some();
    if let Some(c) = color {
        settings.box_color = Some(format!(
            "#{:02x}{:02x}{:02x}",
            (c.0 * 255.0).round() as u8,
            (c.1 * 255.0).round() as u8,
            (c.2 * 255.0).round() as u8
        ));
    }
    if let Some(w) = width {
        settings.box_width = Some(w);
    }
    if style_changed {
        store::save_settings(&settings)?;
    }

    let config = store::driftwm_config_path();
    let gen_str = generated.to_string_lossy().to_string();
    let points_at_gen = config.exists() && background_path(&config)?.as_deref() == Some(&*gen_str);

    let applied = if apply {
        if !config.exists() {
            return Err(format!(
                "--apply but no driftwm config at {} — create one first",
                config.display()
            ));
        }
        set_background_path(&config, &gen_str)?;
        true
    } else if points_at_gen {
        store::touch(&config)?;
        true
    } else {
        false
    };

    let n = specs.len();
    let tail = if applied {
        "config reloaded — boxes are live"
    } else {
        "point [background] path at the generated file (or re-run with --apply) and reload"
    };
    Ok(format!(
        "composed {n} box(es) over {} → {} — base remembered as '{remembered}'; {tail}",
        base_path.display(),
        generated.display()
    ))
}

/// Regenerate the composed shader when the config already points at it —
/// called from workspace save/remove so boxes follow the store. Returns
/// whether it regenerated.
pub fn regen_if_active() -> Result<bool, String> {
    let config = store::driftwm_config_path();
    let generated = store::generated_shader_path();
    if !config.exists()
        || background_path(&config)?.as_deref() != Some(&*generated.to_string_lossy())
    {
        return Ok(false);
    }
    let Some(base_path) = store::load_settings().shader_path else {
        return Ok(false);
    };
    let base = std::fs::read_to_string(&base_path)
        .map_err(|e| format!("read base shader {base_path}: {e}"))?;
    let specs = outline_specs(stored_style());
    let composed = compose(&base, &specs)?;
    write_generated(&generated, &composed)?;
    store::touch(&config)?;
    Ok(true)
}

/// The remembered outline style — `boxes sync --color/--width` persisted
/// into settings; automatic regens use it instead of silently reverting
/// to the white/2px defaults.
fn stored_style() -> BoxStyle {
    let settings = store::load_settings();
    BoxStyle {
        rgb: settings
            .box_color
            .as_deref()
            .and_then(|c| parse_hex(c).ok())
            .unwrap_or(BoxStyle::default().rgb),
        px: settings
            .box_width
            .filter(|w| w.is_finite() && *w > 0.0)
            .unwrap_or(BoxStyle::default().px),
    }
}

/// Every outline the background draws: saved workspaces, plus the tiling
/// zone while one exists.
/// Every drawable spec: saved workspaces (colored fill + edge + grid
/// lines), the tiling zone while it exists, and the zone's pane previews.
fn outline_specs(default_style: BoxStyle) -> Vec<BoxSpec> {
    let mut specs = Vec::new();
    for ws in store::load_workspaces() {
        let color = ws
            .color
            .as_deref()
            .and_then(|c| parse_hex(c).ok())
            .unwrap_or(default_style.rgb);
        let mut spec = BoxSpec::workspace(ws.rect(), color, ws.cols, ws.rows);
        spec.edge_px = default_style.px;
        specs.push(spec);
    }
    if let Some(z) = store::load_zone() {
        let zone = Rect::new(z.cx, z.cy, z.w, z.h);
        specs.push(BoxSpec::zone(zone));
        for p in &z.panes {
            specs.push(BoxSpec::pane(Rect::new(p[0], p[1], p[2], p[3]), ZONE_COLOR));
        }
    }
    specs
}

fn write_generated(path: &Path, content: &str) -> Result<(), String> {
    if let Some(parent) = path.parent() {
        std::fs::create_dir_all(parent).map_err(|e| format!("create {}: {e}", parent.display()))?;
    }
    // atomic rename: driftwm's config watcher must never read a half-
    // written shader
    store::write_atomic(path, content.as_bytes())
}

fn resolve_base(explicit: Option<String>) -> Result<PathBuf, String> {
    if let Some(p) = explicit {
        return Ok(PathBuf::from(expand_tilde(&p)));
    }
    if let Some(p) = store::load_settings().shader_path {
        return Ok(PathBuf::from(p));
    }
    let config = store::driftwm_config_path();
    if config.exists()
        && let Some((_, path)) = background(&config)?
        && !path.is_empty()
    {
        return Ok(PathBuf::from(path));
    }
    for candidate in [
        "/usr/local/share/driftwm/wallpapers/dot_grid.glsl",
        "/usr/share/driftwm/wallpapers/dot_grid.glsl",
    ] {
        if Path::new(candidate).exists() {
            return Ok(PathBuf::from(candidate));
        }
    }
    Err("no base shader found — pass one: driftwm-ws boxes sync ~/shaders/my_bg.glsl".to_string())
}

/// (`type`, `path`) of the `[background]` section — a line scan, not a TOML
/// parser (D4).
fn background(config: &Path) -> Result<Option<(String, String)>, String> {
    let raw =
        std::fs::read_to_string(config).map_err(|e| format!("read {}: {e}", config.display()))?;
    let mut section = String::new();
    let mut bg_type = String::new();
    let mut bg_path = String::new();
    for line in raw.lines() {
        let trimmed = line.trim();
        if trimmed.starts_with('[') && trimmed.ends_with(']') {
            section = trimmed[1..trimmed.len() - 1].to_string();
            continue;
        }
        if section != "background" {
            continue;
        }
        if let Some(v) = key_value(trimmed, "type") {
            bg_type = v;
        }
        if let Some(v) = key_value(trimmed, "path") {
            bg_path = expand_tilde(&v);
        }
    }
    Ok(Some((bg_type, bg_path)).filter(|(_, p)| !p.is_empty()))
}

fn background_path(config: &Path) -> Result<Option<String>, String> {
    Ok(background(config)?.map(|(_, path)| path))
}

fn key_value(line: &str, key: &str) -> Option<String> {
    let (k, v) = line.split_once('=')?;
    if k.trim() == key {
        Some(v.trim().trim_matches('"').to_string())
    } else {
        None
    }
}

fn expand_tilde(path: &str) -> String {
    if let Some(rest) = path.strip_prefix("~/")
        && let Ok(home) = std::env::var("HOME")
    {
        return PathBuf::from(home).join(rest).to_string_lossy().to_string();
    }
    path.to_string()
}

/// Repoint `[background] path` at the generated shader, backing up the
/// config first. driftwm watches the config file, so the write itself is
/// the reload trigger.
fn set_background_path(config: &Path, generated: &str) -> Result<(), String> {
    let raw =
        std::fs::read_to_string(config).map_err(|e| format!("read {}: {e}", config.display()))?;
    let backup = format!("{}.bak-driftwm-ws", config.display());
    // keep the ORIGINAL backup — overwriting it on every --apply would
    // replace the user's pre-tool config with an already-generated one
    if !Path::new(&backup).exists() {
        std::fs::copy(config, &backup).map_err(|e| format!("backup to {backup}: {e}"))?;
    }

    let mut out = String::with_capacity(raw.len() + 64);
    let mut in_background = false;
    let mut replaced = false;
    for line in raw.lines() {
        let trimmed = line.trim();
        if trimmed.starts_with('[') && trimmed.ends_with(']') {
            in_background = trimmed == "[background]";
        }
        if in_background && !replaced && key_value(trimmed, "path").is_some() {
            out.push_str(&format!("path = \"{generated}\"\n"));
            replaced = true;
        } else {
            out.push_str(line);
        }
        out.push('\n');
    }
    if !replaced {
        return Err(format!(
            "no `path =` line found under [background] in {} — set it manually",
            config.display()
        ));
    }
    store::write_atomic(Path::new(config), out.as_bytes())
        .map_err(|e| format!("write {}: {e}", config.display()))
}

#[cfg(test)]
mod tests {
    use super::*;

    const SIMPLE: &str = "precision mediump float;\n\nvoid main() {\n    gl_FragColor = vec4(0.5, 0.5, 0.5, 1.0);\n}\n";

    #[test]
    fn renames_main_and_appends_overlay() {
        let out = compose(SIMPLE, &[]).unwrap();
        assert!(out.contains("void ws_user_main()"));
        assert_eq!(out.matches("void main()").count(), 1);
        assert!(out.contains("float ws_aa = 1.0 / u_zoom;"));
        assert!(out.starts_with("precision mediump float;"));
    }

    #[test]
    fn box_constants_negate_y_and_halve_size() {
        let rects = [BoxSpec {
            rect: Rect::new(100.0, 50.0, 200.0, 100.0),
            color: (1.0, 1.0, 1.0),
            fill_alpha: 0.08,
            edge_alpha: 0.85,
            edge_px: 2.0,
            grid_cols: 1,
            grid_rows: 1,
            grid_alpha: 0.25,
        }];
        let out = compose(SIMPLE, &rects).unwrap();
        assert!(out.contains("WS_C0X = 100.000;"));
        assert!(out.contains("WS_C0Y = -50.000;"));
        assert!(out.contains("WS_HW0 = 100.000;"));
        assert!(out.contains("WS_HH0 = 50.000;"));
        // grid lines: cell size = box / grid dims
        assert!(out.contains("WS_CW0 = 200.000;"));
        assert!(out.contains("WS_CH0 = 100.000;"));
    }

    #[test]
    fn declares_only_what_the_base_lacks() {
        let base = "uniform float u_time;\nvoid main() { gl_FragColor = vec4(1.0); }";
        let out = compose(base, &[]).unwrap();
        assert_eq!(out.matches("uniform float u_time").count(), 1);
        // u_zoom is always ensured: screen-constant lines plus live rendering
        assert_eq!(out.matches("uniform float u_zoom").count(), 1);
    }

    #[test]
    fn keeps_the_base_declarations_unduplicated() {
        let base = "varying vec2 v_coords;\nuniform vec2 size;\nuniform vec2 u_camera;\nvoid main() { vec2 c = v_coords * size + u_camera; gl_FragColor = vec4(c, 1.0); }";
        let out = compose(base, &[]).unwrap();
        assert_eq!(out.matches("varying vec2 v_coords").count(), 1);
        assert_eq!(out.matches("uniform vec2 size").count(), 1);
        assert_eq!(out.matches("uniform vec2 u_camera").count(), 1);
    }

    #[test]
    fn refuses_missing_or_ambiguous_main() {
        assert!(compose("no main here", &[]).is_err());
        assert!(compose("void main() {} void main() {}", &[]).is_err());
        // a mention inside a comment with no paren doesn't count as a main
        let ok = compose("// void main\nvoid main() {}", &[]).unwrap();
        assert_eq!(ok.matches("void ws_user_main").count(), 1);
        // nor does a commented-out second main make the composer refuse
        let ok = compose("void main() {}\n// void main() { old }\n", &[]).unwrap();
        assert_eq!(ok.matches("void ws_user_main").count(), 1);
        // a commented-out declaration must not suppress ours
        let base = "// uniform float u_zoom\nvoid main() { gl_FragColor = vec4(1.0); }";
        let out = compose(base, &[]).unwrap();
        // count actual declarations (with the semicolon) — the commented
        // mention stays in the source verbatim
        assert_eq!(out.matches("uniform float u_zoom;").count(), 1);
    }

    #[test]
    fn empty_box_list_composes_harmlessly() {
        let out = compose(SIMPLE, &[]).unwrap();
        assert!(out.contains("ws_aa"));
        assert!(!out.contains("WS_C0X"));
    }

    /// The overlay must declare the variable the final assignment uses — a
    /// rename drift here produced `col' undeclared` on a live compositor.
    #[test]
    fn overlay_color_variable_is_declared_and_used_consistently() {
        let out = compose(SIMPLE, &[]).unwrap();
        assert!(
            out.contains("vec3 col = gl_FragColor.rgb;"),
            "missing declaration"
        );
        assert!(
            out.contains("vec4(col, gl_FragColor.a)"),
            "final write mismatched"
        );
        assert!(
            !out.contains("ws_col"),
            "stale variable name leaked into the overlay"
        );
    }

    /// GLSL ES 1.0 has no implicit int→float conversion — every generated
    /// float literal must carry a decimal point or the shader won't compile.
    #[test]
    fn every_const_float_is_a_float_literal() {
        let rects = [BoxSpec {
            rect: Rect::new(-2758.0, -2993.0, 1920.0, 1200.0),
            color: (1.0, 1.0, 1.0),
            fill_alpha: 0.08,
            edge_alpha: 0.85,
            edge_px: 2.0,
            grid_cols: 1,
            grid_rows: 1,
            grid_alpha: 0.25,
        }];
        let out = compose(SIMPLE, &rects).unwrap();
        for line in out.lines() {
            let trimmed = line.trim();
            if let Some(init) = trimmed
                .strip_prefix("const float")
                .and_then(|l| l.split('=').nth(1))
            {
                let value = init.trim_end_matches(';').trim();
                assert!(
                    value.contains('.'),
                    "'{value}' in '{trimmed}' is not a float literal"
                );
            }
        }
    }
}
