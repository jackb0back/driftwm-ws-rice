use std::io::{BufRead, BufReader, Write};
use std::os::unix::net::UnixStream;
use std::path::{Path, PathBuf};
use std::time::Duration;

use serde_json::{Value, json};

/// A client for driftwm's IPC socket: one JSON request per line, one JSON
/// reply per line (`{"Ok": ..}` or `{"Err": ".."}`), several requests per
/// connection. See driftwm's docs/ipc.md for the wire protocol.
pub struct Ipc {
    writer: UnixStream,
    reader: BufReader<UnixStream>,
}

/// Per-request bounds so a hung socket can't block a keybind spawn forever.
const REQUEST_TIMEOUT: Duration = Duration::from_secs(10);

impl Ipc {
    pub fn connect() -> Result<Self, String> {
        Self::connect_at(&socket_path()?)
    }

    /// Connect to an explicit socket path — also the test seam.
    pub fn connect_at(path: &Path) -> Result<Self, String> {
        let stream = UnixStream::connect(path)
            .map_err(|e| format!("connect {}: {e} (is driftwm running?)", path.display()))?;
        stream
            .set_read_timeout(Some(REQUEST_TIMEOUT))
            .map_err(|e| format!("set read timeout: {e}"))?;
        stream
            .set_write_timeout(Some(REQUEST_TIMEOUT))
            .map_err(|e| format!("set write timeout: {e}"))?;
        let reader = BufReader::new(stream.try_clone().map_err(|e| format!("dup socket: {e}"))?);
        Ok(Self {
            writer: stream,
            reader,
        })
    }

    pub fn request(&mut self, req: &Value) -> Result<Value, String> {
        let mut line = serde_json::to_string(req).map_err(|e| e.to_string())?;
        line.push('\n');
        self.writer
            .write_all(line.as_bytes())
            .map_err(|e| format!("send: {e}"))?;
        self.writer.flush().map_err(|e| format!("flush: {e}"))?;

        let mut buf = String::new();
        self.reader
            .read_line(&mut buf)
            .map_err(|e| format!("read reply: {e}"))?;
        let reply: Value =
            serde_json::from_str(buf.trim()).map_err(|e| format!("parse reply: {e}"))?;
        match reply.get("Ok") {
            Some(ok) => Ok(ok.clone()),
            None => Err(reply
                .get("Err")
                .and_then(Value::as_str)
                .unwrap_or("unknown error")
                .to_string()),
        }
    }
}

/// Same discovery rules as driftwm's own client (`ipc/protocol.rs`):
/// `DRIFTWM_SOCKET` overrides, then `XDG_RUNTIME_DIR/driftwm/ipc-$WAYLAND_DISPLAY.sock`
/// with both variables required and non-empty — a silent `wayland-0` default
/// could target the wrong compositor instance, and an empty runtime dir
/// would build a relative path.
pub fn socket_path() -> Result<PathBuf, String> {
    if let Some(p) = std::env::var_os("DRIFTWM_SOCKET") {
        return Ok(PathBuf::from(p));
    }
    let runtime_dir = std::env::var_os("XDG_RUNTIME_DIR")
        .map(PathBuf::from)
        .filter(|p| !p.as_os_str().is_empty())
        .ok_or("XDG_RUNTIME_DIR is not set, so there is no IPC socket directory".to_string())?;
    let display = std::env::var("WAYLAND_DISPLAY")
        .map_err(|_| {
            "WAYLAND_DISPLAY is not set — are you in a driftwm session? (or set DRIFTWM_SOCKET)"
                .to_string()
        })
        .and_then(|d| {
            if d.is_empty() {
                Err("WAYLAND_DISPLAY is empty — set DRIFTWM_SOCKET to target a session".to_string())
            } else {
                Ok(d)
            }
        })?;
    Ok(runtime_dir
        .join("driftwm")
        .join(format!("ipc-{display}.sock")))
}

pub fn state_req() -> Value {
    json!("State")
}

/// The pointer in driftwm's global output layout (logical px, Y-down) and
/// the output it is on; `--json` reply `{"Cursor":{"x", "y", "output"}}`.
pub fn cursor_req() -> Value {
    json!("Cursor")
}

pub fn camera_req(to: (f64, f64)) -> Value {
    json!({ "Camera": [to.0, to.1] })
}

pub fn zoom_req(level: f64) -> Value {
    json!({ "Zoom": level })
}

/// Set zoom and return what driftwm actually applied — the setter clamps
/// (out to fit-all, in to native res) and its reply reports the applied
/// value. Waiting on the REQUESTED value used to spin the full timeout
/// whenever the clamp disagreed.
pub fn zoom_set(ipc: &mut Ipc, level: f64) -> Result<f64, String> {
    let reply = ipc.request(&zoom_req(level))?;
    Ok(reply.get("Zoom").and_then(Value::as_f64).unwrap_or(level))
}

/// driftwm's window-geometry requests are i32 on the wire (its
/// `ipc/protocol.rs` types `Move.to`/`Resize.to` as `(i32, i32)` — floats
/// are rejected outright), so canvas-point centers round to whole pixels
/// here, at the wire boundary only.
fn wire_px(v: f64) -> i32 {
    v.round() as i32
}

pub fn zoom_get_req() -> Value {
    json!({ "Zoom": null })
}

/// Wait until the zoom animation settles. Zooming is cursor-anchored, so
/// it pans the camera as a side effect — a camera request must land only
/// after the zoom has stopped moving, or the pan overwrites its target.
pub fn wait_zoom_settled(ipc: &mut Ipc, target: f64, timeout_ms: u64) -> f64 {
    use std::time::{Duration, Instant};
    let deadline = Instant::now() + Duration::from_millis(timeout_ms);
    let mut last = target;
    loop {
        if let Ok(v) = ipc.request(&zoom_get_req())
            && let Some(z) = v.get("Zoom").and_then(Value::as_f64)
        {
            last = z;
            if (z - target).abs() < 0.005 {
                break;
            }
        }
        if Instant::now() >= deadline {
            return last;
        }
        std::thread::sleep(Duration::from_millis(60));
    }
    // the zoom value converges before its cursor-anchored camera pan does —
    // hold until the camera stops moving too, or our camera request gets
    // overridden by the tail of the zoom's own pan
    wait_camera_settled(ipc, 800);
    last
}

/// Wait until the camera stops moving — two consecutive reads agreeing.
/// Returns the settled camera position.
pub fn wait_camera_settled(ipc: &mut Ipc, timeout_ms: u64) -> (f64, f64) {
    use std::time::{Duration, Instant};
    let deadline = Instant::now() + Duration::from_millis(timeout_ms);
    let read = |ipc: &mut Ipc| -> (f64, f64) {
        match ipc.request(&json!({ "Camera": null })) {
            Ok(v) => {
                let c = &v["Camera"];
                (
                    c["x"].as_f64().unwrap_or(0.0),
                    c["y"].as_f64().unwrap_or(0.0),
                )
            }
            Err(_) => (0.0, 0.0),
        }
    };
    let mut last = read(ipc);
    while Instant::now() < deadline {
        std::thread::sleep(Duration::from_millis(80));
        let cur = read(ipc);
        if (cur.0 - last.0).abs() < 0.5 && (cur.1 - last.1).abs() < 0.5 {
            return cur;
        }
        last = cur;
    }
    last
}

pub fn focus_req(id: u64) -> Value {
    json!({ "Focus": id })
}

pub fn move_req(id: u64, to: (f64, f64)) -> Value {
    json!({ "Move": { "window": id, "to": [wire_px(to.0), wire_px(to.1)] } })
}

pub fn resize_req(id: u64, to: (f64, f64)) -> Value {
    json!({ "Resize": { "window": id, "to": [wire_px(to.0), wire_px(to.1)] } })
}

pub fn move_get_req(id: u64) -> Value {
    json!({ "Move": { "window": id } })
}

pub fn resize_get_req(id: u64) -> Value {
    json!({ "Resize": { "window": id } })
}

pub fn bookmark_set_req(name: &str, to: (f64, f64)) -> Value {
    json!({ "Bookmark": { "name": name, "to": [to.0, to.1] } })
}

/// Get one bookmark by name — `{"Bookmark": {"x": .., "y": ..}}` or `null`.
pub fn bookmark_get_req(name: &str) -> Value {
    json!({ "Bookmark": { "name": name } })
}

pub fn bookmark_delete_req(name: &str) -> Value {
    json!({ "Bookmark": { "name": name, "delete": true } })
}

pub fn action_req(spec: &str) -> Value {
    json!({ "Action": spec })
}

/// Wait until the camera stops moving — two consecutive reads agreeing.
/// Used after driftwm's own focus/pan actions so a follow-up camera write
/// lands on settled state.
/// The `Size` reply echoes a resize request rather than settled state;
/// callers read back actual geometry with a bare resize request.
pub fn parse_size(reply: &Value) -> (f64, f64) {
    let s = reply.get("Size");
    let w = s
        .and_then(|s| s.get("width"))
        .and_then(Value::as_f64)
        .unwrap_or(0.0);
    let h = s
        .and_then(|s| s.get("height"))
        .and_then(Value::as_f64)
        .unwrap_or(0.0);
    (w, h)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::{BufRead, BufWriter, Write};
    use std::os::unix::net::UnixListener;

    /// A std-only mock server speaking the line protocol — the wire test
    /// the plan's M0 called for, without needing a live compositor.
    fn spawn_server(path: &Path, replies: Vec<Value>) {
        let listener = UnixListener::bind(path).unwrap();
        std::thread::spawn(move || {
            let mut replies = replies.into_iter();
            while let Ok((stream, _)) = listener.accept() {
                let mut reader = BufReader::new(stream.try_clone().unwrap());
                let mut writer = BufWriter::new(stream);
                let mut line = String::new();
                // one queued reply per request on this connection
                loop {
                    line.clear();
                    match reader.read_line(&mut line) {
                        Ok(0) | Err(_) => break,
                        Ok(_) => {}
                    }
                    let Some(reply) = replies.next() else { break };
                    writeln!(writer, "{reply}").unwrap();
                    writer.flush().unwrap();
                }
            }
        });
    }

    #[test]
    fn request_parses_ok_and_err_replies() {
        let dir = std::env::temp_dir().join(format!("driftwm-ws-test-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("wire.sock");
        let _ = std::fs::remove_file(&path);
        spawn_server(
            &path,
            vec![
                serde_json::json!({"Ok": {"Zoom": 0.5}}),
                serde_json::json!({"Err": "window is pinned"}),
            ],
        );
        let mut ipc = Ipc::connect_at(&path).unwrap();
        let ok = ipc.request(&zoom_req(0.9)).unwrap();
        assert_eq!(ok.get("Zoom").and_then(Value::as_f64), Some(0.5));
        let err = ipc.request(&zoom_req(0.9)).unwrap_err();
        assert_eq!(err, "window is pinned");
        let _ = std::fs::remove_file(&path);
        let _ = std::fs::remove_dir(&dir);
    }

    #[test]
    fn bookmark_requests_match_the_wire_docs() {
        // driftwm/docs/ipc.md: get names one, set carries `to`, delete
        // carries `delete`. (Listing is driftwm's own `msg bookmark`.)
        assert_eq!(
            bookmark_get_req("home"),
            serde_json::json!({"Bookmark": {"name": "home"}})
        );
        assert_eq!(
            bookmark_set_req("home", (500.0, 300.0)),
            serde_json::json!({"Bookmark": {"name": "home", "to": [500.0, 300.0]}})
        );
        assert_eq!(
            bookmark_delete_req("home"),
            serde_json::json!({"Bookmark": {"name": "home", "delete": true}})
        );
    }

    #[test]
    fn socket_path_requires_session_env() {
        // no DRIFTWM_SOCKET here; without session env vars discovery fails
        // loudly instead of inventing a wayland-0 path
        if std::env::var_os("DRIFTWM_SOCKET").is_some() {
            return; // an explicit override wins; the rules below don't apply
        }
        if std::env::var_os("XDG_RUNTIME_DIR").is_none() {
            assert!(socket_path().is_err());
        }
    }
}
