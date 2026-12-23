"""Comment-preserving TOML edits + rice config merge (Python stdlib only).

driftwm's config is TOML. tomllib (stdlib) validates/reads it; writes are done
by patching only the touched assignments/table sections so comments and
unrelated user settings survive byte-for-byte.
"""
from __future__ import annotations

import json
import re
import tomllib
from dataclasses import dataclass, field


class ConfigError(RuntimeError):
    pass


def quote_str(value: str) -> str:
    # JSON string escapes are valid TOML basic-string escapes (no \/ in json).
    return json.dumps(str(value), ensure_ascii=False)


def quote_key(key: str) -> str:
    if re.fullmatch(r"[A-Za-z0-9_-]+", key):
        return key
    return quote_str(key)


def format_value(value) -> str:
    if isinstance(value, bool):
        return "true" if value else "false"
    if isinstance(value, (int, float)):
        return repr(value)
    if isinstance(value, str):
        return quote_str(value)
    if isinstance(value, (list, tuple)):
        return "[" + ", ".join(format_value(v) for v in value) + "]"
    if isinstance(value, dict):
        return "{ " + ", ".join(f"{quote_key(k)} = {format_value(v)}" for k, v in value.items()) + " }"
    raise ConfigError(f"unsupported TOML value: {value!r}")


def format_array_multiline(items: list[str], indent: str = "    ") -> str:
    if not items:
        return "[]"
    return "[\n" + "".join(f"{indent}{quote_str(item)},\n" for item in items) + "]"


# ---- textual scanning helpers ------------------------------------------------


def _strip_comment_and_track(line: str, state: dict) -> str:
    """Update quote/bracket state for a TOML line; return content w/o comment."""
    out = []
    i = 0
    quote = state.get("quote")
    depth = state.get("depth", 0)
    while i < len(line):
        c = line[i]
        if quote:
            if quote == '"""' or quote == "'''":
                if line.startswith(quote, i):
                    i += 3
                    quote = None
                    state["quote"] = None
                    continue
                out.append(c)
                i += 1
                continue
            if c == "\\" and quote == '"' and i + 1 < len(line):
                out.append(c)
                out.append(line[i + 1])
                i += 2
                continue
            if c == quote:
                quote = None
                state["quote"] = None
            out.append(c)
            i += 1
            continue
        if c == "#":
            break
        if c in ('"', "'"):
            if line.startswith(c * 3, i):
                quote = c * 3
                i += 3
            else:
                quote = c
                i += 1
            state["quote"] = quote
            out.append(c)
            continue
        if c in "[{":
            depth += 1
        elif c in "]}":
            depth = max(0, depth - 1)
        out.append(c)
        i += 1
    state["depth"] = depth
    return "".join(out)


def _line_continues(rest: str, state: dict) -> bool:
    if state.get("quote"):
        return True
    return state.get("depth", 0) > 0


HEADER_RE = re.compile(r"^\s*(\[\[?)\s*([^\]]+?)\s*(\]\]?)\s*(#.*)?$")
KEY_RE = re.compile(
    r"""^\s*("(?:[^"\\]|\\.)*"|'[^']*'|[A-Za-z0-9_-]+)\s*="""
)


def _unquote_key(raw: str) -> str:
    if raw.startswith('"'):
        try:
            return json.loads(raw)
        except Exception:
            return raw.strip('"')
    if raw.startswith("'"):
        return raw.strip("'")
    return raw


@dataclass
class Section:
    name: str  # table path text, as written (e.g. "effects", 'window_rules' for arrays)
    array: bool
    header_idx: int
    end_idx: int  # exclusive


def parse_sections(lines: list[str]) -> list[Section]:
    headers = []
    state = {"quote": None, "depth": 0}
    for idx, line in enumerate(lines):
        if not state.get("quote") and state.get("depth", 0) == 0:
            m = HEADER_RE.match(line)
            if m and (m.group(1) == "[[" and m.group(3) == "]]" or m.group(1) == "[" and m.group(3) == "]"):
                name = m.group(2).strip()
                headers.append((idx, name, m.group(1) == "[["))
        _strip_comment_and_track(line, state)
    sections = []
    for i, (idx, name, arr) in enumerate(headers):
        end = headers[i + 1][0] if i + 1 < len(headers) else len(lines)
        sections.append(Section(name, arr, idx, end))
    return sections


def assignment_span(lines: list[str], idx: int) -> tuple[int, int]:
    """end index (exclusive) of a key = value assignment starting at idx."""
    state = {"quote": None, "depth": 0}
    first = _strip_comment_and_track(lines[idx], state)
    if "=" not in first:
        return idx + 1, idx + 1
    # value part after '='
    value_part = first.split("=", 1)[1]
    # re-evaluate state on just value part
    state = {"quote": None, "depth": 0}
    _strip_comment_and_track(value_part, state)
    end = idx + 1
    while _line_continues("", state) and end < len(lines):
        _strip_comment_and_track(lines[end], state)
        end += 1
    return end, idx


def find_assignment(lines: list[str], start: int, end: int, key: str) -> tuple[int, int] | None:
    """Find key assignment inside lines[start:end]; returns (start, end) span."""
    i = start
    while i < end:
        line = lines[i]
        m = KEY_RE.match(line)
        if m and _unquote_key(m.group(1)) == key:
            val_end, _ = assignment_span(lines, i)
            return i, min(val_end, len(lines))
        i += 1
    return None


def find_section(sections: list[Section], name: str, array: bool = False) -> Section | None:
    for s in sections:
        if s.name == name and s.array == array:
            return s
    return None


def set_table_value(text: str, table: str | None, key: str, value_toml: str) -> str:
    """Set key in [table] (or top-level when table is None), preserving the rest."""
    lines = text.splitlines()
    sections = parse_sections(lines)
    want_array = False
    sec = find_section(sections, table, want_array) if table is not None else None
    if table is None:
        first_header = next((s.header_idx for s in sections if True), len(lines))
        start, end = 0, first_header
    elif sec is None:
        # append a fresh table at the end
        while lines and lines[-1] == "":
            lines.pop()
        if lines:
            lines.append("")
        lines.append(f"[{table}]")
        lines.append(f"{quote_key(key)} = {value_toml}")
        return "\n".join(lines) + "\n"
    else:
        start, end = sec.header_idx + 1, sec.end_idx
    span = find_assignment(lines, start, end, key)
    new_line = f"{quote_key(key)} = {value_toml}"
    if span:
        lines[span[0]:span[1]] = [new_line]
    else:
        # insert before trailing blank lines of the section
        ins = end
        while ins > start and lines[ins - 1].strip() == "":
            ins -= 1
        lines[ins:ins] = [new_line]
    result = "\n".join(lines)
    if not result.endswith("\n"):
        result += "\n"
    return result


def remove_table_blocks(text: str, table: str, array: bool = True) -> str:
    """Remove every [[window_rules]] block whose app_id matches? Not used here."""
    return text


def get_table_value(text: str, table: str | None, key: str, default=None):
    try:
        doc = tomllib.loads(text)
    except tomllib.TOMLDecodeError:
        return default
    if table is None:
        return doc.get(key, default)
    cur = doc.get(table)
    if isinstance(cur, dict):
        return cur.get(key, default)
    return default


# ---- validation --------------------------------------------------------------


def validate_toml(text: str) -> dict:
    try:
        return tomllib.loads(text)
    except tomllib.TOMLDecodeError as e:
        raise ConfigError(f"invalid TOML: {e}") from e


# ---- driftwm rice merge ------------------------------------------------------


@dataclass
class MergeResult:
    text: str
    conflicts: list[dict] = field(default_factory=list)
    notes: list[str] = field(default_factory=list)
    changed: bool = False


def _perf_effects(perf: dict | None) -> dict:
    perf = perf or {}
    return {
        "blur_radius": perf.get("blurRadius", 4),
        "blur_strength": perf.get("blurStrength", 0.9),
        "animate_blur_fps": perf.get("blurFps", 10),
    }


def apply_performance_fields(text: str, perf: dict | None, home: str,
                             apply_background: bool = True) -> str:
    """Set driftwm [effects] and [background] performance fields in place."""
    perf = perf or {}
    for k, v in _perf_effects(perf).items():
        text = set_table_value(text, "effects", k, format_value(v))
    if apply_background:
        text = set_table_value(text, "background", "type", format_value("shader"))
        text = set_table_value(text, "background", "path",
                               format_value(f"{home}/.config/driftwm-ws/generated/bg-boxes.glsl"))
        text = set_table_value(text, "background", "animate_fps",
                               format_value(int(perf.get("shaderAnimateFps", 30))))
    return text


def apply_background_fps(text: str, shader_fps: int) -> str:
    return set_table_value(text, "background", "animate_fps", format_value(int(shader_fps)))


def _normalize_autostart(entry: str) -> str:
    return " ".join(str(entry).split()).rstrip("&").strip()


def merge_config(
    existing_text: str,
    fragment_text: str,
    *,
    home: str,
    perf: dict | None = None,
    apply_performance: bool = True,
    apply_background: bool = True,
    keybindings: bool = True,
    autostart: bool = True,
    blur_window_rules: bool = True,
    overwrite_conflicts=False,
    previous_shipped_keys: dict | None = None,
    previous_shipped_effects: dict | None = None,
    previous_shipped_background: dict | None = None,
) -> MergeResult:
    """Merge the shipped rice fragment into a user's driftwm config.

    Only rice-owned keys are touched. Conflicting keybindings are reported and
    left alone unless listed in overwrite_conflicts (list of keys, or True for all).
    """
    existing_doc = validate_toml(existing_text)
    frag_doc = validate_toml(fragment_text)
    text = existing_text
    conflicts: list[dict] = []
    notes: list[str] = []

    def want_overwrite(key: str) -> bool:
        if overwrite_conflicts is True:
            return True
        if isinstance(overwrite_conflicts, (list, tuple, set)):
            return key in overwrite_conflicts
        return False

    # autostart: add rice entries not already present (normalized dedupe)
    if autostart:
        frag_auto = frag_doc.get("autostart", [])
        existing_auto = existing_doc.get("autostart", [])
        if isinstance(existing_auto, list) and isinstance(frag_auto, list):
            have = {_normalize_autostart(x) for x in existing_auto}
            merged = list(existing_auto)
            added = []
            for entry in frag_auto:
                norm = _normalize_autostart(entry)
                if norm and norm not in have:
                    merged.append(entry)
                    have.add(norm)
                    added.append(entry)
            if added:
                text = set_table_value(text, None, "autostart", format_array_multiline(merged))
                notes.append(f"autostart: added {len(added)} entr{'y' if len(added) == 1 else 'ies'}")
        elif not existing_auto:
            text = set_table_value(text, None, "autostart", format_array_multiline(frag_auto))
            notes.append("autostart: created from rice defaults")

    # keybindings
    if keybindings:
        frag_keys = frag_doc.get("keybindings", {})
        cur_doc = validate_toml(text)
        existing_keys = cur_doc.get("keybindings", {})
        prev = previous_shipped_keys or {}
        for key, cmd in frag_keys.items():
            if key not in existing_keys:
                text = set_table_value(text, "keybindings", key, format_value(cmd))
                continue
            cur = existing_keys[key]
            if cur == cmd:
                continue
            # 3-way: if the user's value is an older shipped default, advance it
            if key in prev and cur == prev[key]:
                text = set_table_value(text, "keybindings", key, format_value(cmd))
                notes.append(f"keybinding {key}: updated shipped default")
                continue
            if want_overwrite(key):
                text = set_table_value(text, "keybindings", key, format_value(cmd))
                notes.append(f"keybinding {key}: overwritten by request")
                continue
            conflicts.append({
                "type": "keybinding",
                "key": key,
                "existing": cur,
                "shipped": cmd,
            })
        if frag_keys:
            notes.append("keybindings: rice bindings merged (conflicts left untouched)")

    # blur window rules
    if blur_window_rules:
        frag_rules = frag_doc.get("window_rules", [])
        cur_doc = validate_toml(text)
        cur_rules = cur_doc.get("window_rules", [])
        existing_by_app: dict[str, list[dict]] = {}
        for r in cur_rules if isinstance(cur_rules, list) else []:
            if isinstance(r, dict) and isinstance(r.get("app_id"), str):
                existing_by_app.setdefault(r["app_id"], []).append(r)
        additions = []
        for rule in frag_rules if isinstance(frag_rules, list) else []:
            app = rule.get("app_id")
            if not isinstance(app, str):
                continue
            have = existing_by_app.get(app)
            if have:
                if any(r.get("blur") is True for r in have):
                    continue
                conflicts.append({
                    "type": "window_rule",
                    "app_id": app,
                    "existing": have[0],
                    "shipped": rule,
                })
                continue
            additions.append(rule)
        if additions:
            if not text.endswith("\n"):
                text += "\n"
            for rule in additions:
                block = ["[[window_rules]]"]
                for k, v in rule.items():
                    block.append(f"{quote_key(k)} = {format_value(v)}")
                text += "\n" + "\n".join(block) + "\n"
            notes.append(f"window_rules: added {len(additions)} blur rule(s)")

    # performance effects/background
    if apply_performance:
        cur_doc = validate_toml(text)
        cur_effects = cur_doc.get("effects") if isinstance(cur_doc.get("effects"), dict) else {}
        prev_eff = previous_shipped_effects if isinstance(previous_shipped_effects, dict) else None
        for k, v in _perf_effects(perf).items():
            if k not in cur_effects:
                text = set_table_value(text, "effects", k, format_value(v))
            elif cur_effects[k] == v:
                continue
            elif prev_eff is not None and k in prev_eff and cur_effects[k] == prev_eff[k]:
                text = set_table_value(text, "effects", k, format_value(v))
                notes.append(f"effects.{k}: updated shipped default")
            elif prev_eff is not None:
                # user customized this field; keep their value on update
                notes.append(f"effects.{k}: kept user value {cur_effects[k]!r}")
            else:
                text = set_table_value(text, "effects", k, format_value(v))
        if apply_background:
            cur_doc = validate_toml(text)
            cur_bg = cur_doc.get("background") if isinstance(cur_doc.get("background"), dict) else {}
            prev_bg = previous_shipped_background if isinstance(previous_shipped_background, dict) else None
            desired_bg = {
                "type": "shader",
                "path": f"{home}/.config/driftwm-ws/generated/bg-boxes.glsl",
                "animate_fps": int((perf or {}).get("shaderAnimateFps", 30)),
            }
            for k, v in desired_bg.items():
                if k not in cur_bg:
                    text = set_table_value(text, "background", k, format_value(v))
                elif cur_bg[k] == v:
                    continue
                elif prev_bg is not None and k in prev_bg and cur_bg[k] == prev_bg[k]:
                    text = set_table_value(text, "background", k, format_value(v))
                    notes.append(f"background.{k}: updated shipped default")
                elif prev_bg is not None:
                    notes.append(f"background.{k}: kept user value {cur_bg[k]!r}")
                else:
                    text = set_table_value(text, "background", k, format_value(v))
        notes.append("effects/background: performance fields applied")

    text = text.rstrip("\n") + "\n"
    try:
        validate_toml(text)
    except ConfigError:
        raise
    return MergeResult(text=text, conflicts=conflicts, notes=notes, changed=(text != existing_text))


def render_template(template_text: str, home: str) -> str:
    out = template_text.replace("{{HOME}}", home).replace("${HOME}", home)
    validate_toml(out)
    return out


def replace_config(template_text: str, home: str, perf: dict | None = None) -> str:
    text = render_template(template_text, home)
    text = apply_performance_fields(text, perf, home, apply_background=True)
    validate_toml(text)
    return text.rstrip("\n") + "\n"
