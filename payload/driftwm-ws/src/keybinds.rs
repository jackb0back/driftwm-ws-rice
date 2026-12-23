//! `keybinds sync` — report and (with --apply) fill the driftwm-ws keymap in
//! the user's driftwm config.
//!
//! Same contract as `boxes sync --apply`: a line scan, not a TOML parser
//! (D4); the original config is backed up once to `config.toml.bak-driftwm-ws`
//! and never overwritten; driftwm watches the config, so the write itself is
//! the reload trigger. Existing bindings are NEVER overridden — a key bound
//! to something else is a conflict for the user to resolve, not an error to
//! paper over.

use crate::store;
use std::path::Path;

/// The driftwm-ws keymap: every binding the tool expects. The pallet
/// surfaces target the shipped standalone Quickshell config (`driftwm-ws`);
/// a config that wires them elsewhere shows up as a conflict, on purpose.
const KEYMAP: &[(&str, &str)] = &[
    ("mod+x", "spawn qs -c driftwm-ws ipc call pallet open"),
    (
        "mod+space",
        "spawn qs -c driftwm-ws ipc call pallet openFiles",
    ),
    (
        "mod+s",
        "spawn qs -c driftwm-ws ipc call pallet openWindows",
    ),
    (
        "mod+alt+g",
        "spawn qs -c driftwm-ws ipc call pallet openTiling",
    ),
    ("mod+g", "spawn driftwm-ws tile auto"),
    ("mod+m", "spawn driftwm-ws fill"),
    ("mod+shift+m", "spawn driftwm-ws fill native"),
    ("mod+j", "spawn driftwm-ws workspace jump next"),
    ("mod+ctrl+j", "spawn driftwm-ws workspace jump prev"),
    ("mod+o", "spawn driftwm-ws workspace send next --cluster"),
    ("mod+n", "spawn driftwm-ws scratch on"),
    ("mod+ctrl+n", "spawn driftwm-ws scratch off"),
    // mod+z (undo) is deliberately NOT in the keymap: driftwm's default
    // config binds it to zoom-reset, and on a config that doesn't spell the
    // binding out, inserting undo here would silently shadow that default.
    // Redo is uncontested; undo is the user's key to pick.
    ("mod+y", "spawn driftwm-ws redo"),
];

/// TOML allows bare keys (`XF86AudioStop`) and quoted keys (`"mod+x"`) —
/// normalize to the unquoted form for comparison.
fn normalize(key: &str) -> String {
    key.trim().trim_matches('"').to_string()
}

/// The value side of a binding line: strip the quotes and any trailing
/// comment (`key = "v" # note`). A `#` inside the quotes (a color, say)
/// is not a comment.
fn parse_value(v: &str) -> String {
    let v = v.trim();
    if let Some(rest) = v.strip_prefix('"')
        && let Some(end) = rest.find('"')
    {
        return rest[..end].to_string();
    }
    v.split('#').next().unwrap_or(v).trim().to_string()
}

/// Every `key = value` line under `[keybindings]` — comments, blank lines
/// and other sections skipped. Keys keep their quoting as written.
/// `[[array.of.tables]]` headers count as sections too (a `[[window_rules]]`
/// block after `[keybindings]` must not leak its keys into the keymap).
fn parse_bindings(raw: &str) -> Vec<(String, String)> {
    let mut section = String::new();
    let mut out = Vec::new();
    for line in raw.lines() {
        let trimmed = line.trim();
        if trimmed.starts_with('[') && trimmed.ends_with(']') {
            // `[name]` and `[[name]]` both — strip all brackets for the name
            section = trimmed
                .trim_start_matches('[')
                .trim_end_matches(']')
                .to_string();
            continue;
        }
        if section != "keybindings" || trimmed.is_empty() || trimmed.starts_with('#') {
            continue;
        }
        if let Some((k, v)) = trimmed.split_once('=') {
            out.push((k.trim().to_string(), parse_value(v)));
        }
    }
    out
}

/// Where the Quickshell surfaces are installed (install.sh's destination) —
/// reported when the pallet bindings are being wired without them.
fn quickshell_dir() -> std::path::PathBuf {
    store::base_dir("XDG_CONFIG_HOME", ".config")
        .join("quickshell")
        .join("driftwm-ws")
}

pub fn sync(apply: bool) -> Result<String, String> {
    let config = store::driftwm_config_path();
    let raw =
        std::fs::read_to_string(&config).map_err(|e| format!("read {}: {e}", config.display()))?;
    let existing = parse_bindings(&raw);

    let mut wired = Vec::new();
    let mut missing = Vec::new();
    let mut conflicts = Vec::new();
    for (key, value) in KEYMAP {
        match existing.iter().find(|(k, _)| normalize(k) == *key) {
            Some((_, v)) if v == *value => wired.push(*key),
            Some((_, v)) => conflicts.push((*key, v.clone())),
            None => missing.push((*key, *value)),
        }
    }

    let mut report = format!("keybinds sync — {}", config.display());
    if wired.is_empty() && missing.len() == KEYMAP.len() {
        return Err(format!(
            "{report}\n  no [keybindings] section found — add the block from the README ('Wiring into driftwm') manually"
        ));
    }
    report.push_str(&format!(
        "\n  wired ({}): {}",
        wired.len(),
        wired.join(", ")
    ));
    if !missing.is_empty() {
        let keys: Vec<&str> = missing.iter().map(|(k, _)| *k).collect();
        report.push_str(&format!(
            "\n  missing ({}): {}",
            missing.len(),
            keys.join(", ")
        ));
    }
    for (key, value) in &conflicts {
        report.push_str(&format!("\n  conflict: {key} = \"{value}\" (yours — kept)"));
    }

    if missing.is_empty() {
        report.push_str("\n  nothing to add");
        return Ok(report);
    }
    if !apply {
        report.push_str("\n  dry run — pass --apply to add the missing ones");
        return Ok(report);
    }

    // --apply: insert the missing lines at the END of the [keybindings]
    // section (before the next header, or at EOF), leaving every other byte
    // of the file alone.
    let backup = format!("{}.bak-driftwm-ws", config.display());
    // keep the ORIGINAL backup, like boxes sync --apply — overwriting it on
    // every apply would replace the user's pre-tool config with an
    // already-generated one
    if !Path::new(&backup).exists() {
        std::fs::copy(&config, &backup).map_err(|e| format!("backup to {backup}: {e}"))?;
    }

    let Some(out) = insert_bindings(&raw, &missing) else {
        return Err(format!(
            "{report}\n  no [keybindings] section found — add the block from the README ('Wiring into driftwm') manually"
        ));
    };
    store::write_atomic(Path::new(&config), out.as_bytes())
        .map_err(|e| format!("write {}: {e}", config.display()))?;

    let keys: Vec<&str> = missing.iter().map(|(k, _)| *k).collect();
    report.push_str(&format!(
        "\n  added {}: {} — driftwm reloads the config on write",
        keys.len(),
        keys.join(", ")
    ));
    const PALLET_KEYS: [&str; 3] = ["mod+x", "mod+s", "mod+alt+g"];
    let pallet_missing = missing.iter().any(|(k, _)| PALLET_KEYS.contains(k));
    if pallet_missing && !quickshell_dir().exists() {
        report.push_str(
            "\n  note: the Quickshell surfaces are not installed — the pallet keys will do nothing until `install.sh` copies quickshell/ (or point the bindings at your own config)",
        );
    }
    Ok(report)
}

/// Insert `missing` at the END of the `[keybindings]` section — before the
/// next section header of ANY kind (`[x]` or `[[x]]` — an `[[window_rules]]`
/// block counts, or the insertion would land inside it), or at EOF when the
/// section is last. Everything outside the insertion point is copied
/// byte-for-byte.
fn insert_bindings(raw: &str, missing: &[(&str, &str)]) -> Option<String> {
    let mut out = String::with_capacity(raw.len() + missing.len() * 64);
    let mut in_section = false;
    let mut inserted = false;
    for line in raw.lines() {
        let trimmed = line.trim();
        if trimmed.starts_with('[') && trimmed.ends_with(']') {
            if in_section && !inserted {
                for (key, value) in missing {
                    out.push_str(&format!("\"{key}\" = \"{value}\"\n"));
                }
                inserted = true;
            }
            in_section = trimmed == "[keybindings]";
        }
        out.push_str(line);
        out.push('\n');
    }
    if in_section && !inserted {
        for (key, value) in missing {
            out.push_str(&format!("\"{key}\" = \"{value}\"\n"));
        }
        return Some(out);
    }
    if inserted {
        return Some(out);
    }
    None
}

#[cfg(test)]
mod tests {
    use super::*;

    const SAMPLE: &str = "\
top = 1

[keybindings]
XF86AudioStop = \"spawn playerctl stop\"
\"mod+m\" = \"spawn driftwm-ws fill\"
\"mod+z\" = \"zoom-reset\"
# a comment with an = sign
\"mod+g\" = \"spawn driftwm-ws tile auto\"

[background]
type = \"color\"
path = \"~/some.glsl\"
";

    #[test]
    fn parses_only_the_keybindings_section() {
        let bindings = parse_bindings(SAMPLE);
        assert_eq!(bindings.len(), 4); // top = 1 and [background] keys excluded
        assert!(
            bindings
                .iter()
                .any(|(k, v)| k == "\"mod+m\"" && v == "spawn driftwm-ws fill")
        );
        assert!(bindings.iter().any(|(k, _)| k == "XF86AudioStop"));
        // the comment line never becomes a binding
        assert!(!bindings.iter().any(|(k, _)| k.contains("comment")));
    }

    #[test]
    fn classifies_wired_missing_conflict() {
        let raw = SAMPLE;
        let existing = parse_bindings(raw);
        let mut wired = 0;
        let mut missing = Vec::new();
        let mut conflicts = Vec::new();
        for (key, value) in KEYMAP {
            match existing.iter().find(|(k, _)| normalize(k) == *key) {
                Some((_, v)) if v == *value => wired += 1,
                Some((_, v)) => conflicts.push((*key, v.clone())),
                None => missing.push(*key),
            }
        }
        assert_eq!(wired, 2); // mod+m, mod+g
        assert!(missing.contains(&"mod+x"));
        // mod+z = zoom-reset is unmanaged (deliberately not in the keymap),
        // so it's neither a conflict nor a miss — and redo is the only
        // undo-family binding the keymap manages
        assert!(conflicts.is_empty());
        assert!(KEYMAP.iter().all(|(k, _)| *k != "mod+z"));
        assert!(KEYMAP.iter().any(|(k, _)| *k == "mod+y"));
    }

    #[test]
    fn apply_inserts_at_the_end_of_the_section() {
        // mod+s is missing; everything else in the sample is wired or a conflict
        let missing = [(
            "mod+s",
            "spawn qs -c driftwm-ws ipc call pallet openWindows",
        )];
        let out = insert_bindings(SAMPLE, &missing).unwrap();
        // landed inside [keybindings], before [background]
        let at = out.find("\"mod+s\"").unwrap();
        let bg = out.find("[background]").unwrap();
        let section = out.find("[keybindings]").unwrap();
        assert!(section < at && at < bg);
        // everything else survived byte-for-byte
        for keep in [
            "top = 1",
            "XF86AudioStop",
            "zoom-reset",
            "# a comment with an = sign",
            "path = \"~/some.glsl\"",
        ] {
            assert!(out.contains(keep), "lost: {keep}");
        }
    }

    #[test]
    fn apply_at_eof_when_keybindings_is_last() {
        let raw = "[keybindings]\n\"mod+m\" = \"spawn driftwm-ws fill\"\n";
        let existing = parse_bindings(raw);
        assert!(
            existing
                .iter()
                .any(|(k, v)| normalize(k) == "mod+m" && v == "spawn driftwm-ws fill")
        );
        // mod+x is missing and the section runs to EOF — the insertion goes
        // after the last line
        let missing = [("mod+x", "spawn qs -c driftwm-ws ipc call pallet open")];
        let out = insert_bindings(raw, &missing).unwrap();
        assert!(out.find("mod+x").unwrap() > out.find("mod+m").unwrap());
    }

    #[test]
    fn no_keybindings_section_is_none() {
        assert!(insert_bindings("top = 1\n", &[("mod+x", "spawn x")]).is_none());
    }

    /// The real corruption: [keybindings] followed by an [[array]] header —
    /// the insertion must land BEFORE [[window_rules]], never inside it.
    #[test]
    fn array_of_tables_header_ends_the_keybindings_section() {
        let raw = "[keybindings]\n\"mod+m\" = \"spawn driftwm-ws fill\"\n\n[[window_rules]]\napp_id = \"google-chrome\"\nopacity = 0.99\n";
        let missing = [("mod+y", "spawn driftwm-ws redo")];
        let out = insert_bindings(raw, &missing).unwrap();
        let at = out.find("\"mod+y\"").unwrap();
        let rules = out.find("[[window_rules]]").unwrap();
        let section = out.find("[keybindings]").unwrap();
        assert!(
            section < at && at < rules,
            "mod+y landed outside [keybindings]: {out}"
        );
        // the window rule block is untouched and mod+y is not inside it
        assert!(out[rules..].contains("opacity = 0.99"));
        assert!(!out[rules..].contains("mod+y"));
    }

    #[test]
    fn parse_skips_keys_under_array_of_tables_headers() {
        // keys under [[window_rules]] must never count as keybindings — this
        // is what made the mis-inserted mod+y look "wired" on the next sync
        let raw = "[keybindings]\n\"mod+m\" = \"spawn driftwm-ws fill\"\n\n[[window_rules]]\napp_id = \"google-chrome\"\n\"mod+y\" = \"spawn driftwm-ws redo\"\n";
        let bindings = parse_bindings(raw);
        assert_eq!(bindings.len(), 1);
        assert!(bindings.iter().any(|(k, _)| normalize(k) == "mod+m"));
        assert!(!bindings.iter().any(|(k, _)| normalize(k) == "mod+y"));
        assert!(!bindings.iter().any(|(k, _)| normalize(k) == "app_id"));
    }

    #[test]
    fn single_bracket_headers_also_end_the_section() {
        let raw = "[keybindings]\n\"mod+m\" = \"spawn x\"\n[background]\ntype = \"color\"\n";
        let missing = [("mod+y", "spawn y")];
        let out = insert_bindings(raw, &missing).unwrap();
        let at = out.find("\"mod+y\"").unwrap();
        let bg = out.find("[background]").unwrap();
        assert!(at < bg);
    }

    #[test]
    fn normalize_strips_quotes_and_whitespace() {
        assert_eq!(normalize("\"mod+x\""), "mod+x");
        assert_eq!(normalize("mod+x"), "mod+x");
        assert_eq!(normalize(" \"mod+x\" "), "mod+x");
    }

    #[test]
    fn values_strip_trailing_comments_but_keep_inner_hashes() {
        assert_eq!(parse_value("\"spawn x\" # why not"), "spawn x");
        assert_eq!(parse_value("driftwm-ws fill # bare"), "driftwm-ws fill");
        assert_eq!(parse_value("\"color #ff5588\""), "color #ff5588");
        assert_eq!(parse_value("\"spawn x\""), "spawn x");
    }
}
