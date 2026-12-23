//! The semantic pass for the command pallet: scores candidates by the
//! cosine between the query embedding and their cached embedding.
//!
//! The model stays warm in `seeker-serve` (127.0.0.1:8377):
//!   - the QUERY is embedded fresh on every search — one ~15ms HTTP call
//!   - CANDIDATE embeddings are cached on disk keyed by candidate id and a
//!     fingerprint of their text; catalogs change rarely, so after the
//!     first run every search is cache hits plus a single query embed
//! Any failure (serve down, bad reply, timeout) degrades to keyword-only
//! ranking — the pallet must never hang or break because the model is off.

use crate::pallet::Candidate;
use crate::store;
use std::collections::HashMap;
use std::path::PathBuf;

const SERVE_URL: &str = "http://127.0.0.1:8377/embed";
/// below this cosine a candidate is noise, not a hit
pub const SEM_FLOOR: f64 = 0.35;

#[derive(serde::Serialize, serde::Deserialize)]
struct CacheEntry {
    text_hash: u64,
    vec: Vec<f64>,
}

#[derive(serde::Serialize, serde::Deserialize, Default)]
struct CacheFile {
    version: u32,
    entries: HashMap<String, CacheEntry>,
}

fn cache_path() -> PathBuf {
    store::state_dir().join("pallet-embed-cache.json")
}

/// The text a candidate is embedded from: label + subtitle carries the
/// searchable meaning ("XR: wall farther — panels 25 cm farther away").
fn candidate_text(c: &Candidate) -> String {
    format!("{} {}", c.label, c.subtitle)
}

fn fingerprint(text: &str) -> u64 {
    use std::hash::{Hash, Hasher};
    let mut h = std::collections::hash_map::DefaultHasher::new();
    text.hash(&mut h);
    h.finish()
}

/// Cosine of two vectors. bge embeddings arrive normalized, so this is a
/// dot product — computed defensively anyway.
fn cosine(a: &[f64], b: &[f64]) -> f64 {
    if a.len() != b.len() || a.is_empty() {
        return 0.0;
    }
    let dot: f64 = a.iter().zip(b).map(|(x, y)| x * y).sum();
    let na: f64 = a.iter().map(|x| x * x).sum::<f64>().sqrt();
    let nb: f64 = b.iter().map(|x| x * x).sum::<f64>().sqrt();
    if na == 0.0 || nb == 0.0 {
        0.0
    } else {
        dot / (na * nb)
    }
}

/// Batch-embed texts via seeker-serve. Returns vectors in input order, or
/// None on any failure (connection refused, timeout, bad JSON). The batch
/// timeout is generous: a cold cache embeds the whole catalog in one call
/// and the box may be busy — this is a one-time cost, then it's cached.
fn embed_batch(texts: &[String], timeout_ms: u64) -> Option<Vec<Vec<f64>>> {
    if texts.is_empty() {
        return Some(Vec::new());
    }
    let body = serde_json::to_string(&serde_json::json!({ "texts": texts })).ok()?;
    let resp = ureq::post(SERVE_URL)
        .timeout(std::time::Duration::from_millis(timeout_ms))
        .send_string(&body)
        .ok()?;
    let parsed: serde_json::Value = serde_json::from_str(&resp.into_string().ok()?).ok()?;
    let arr = parsed.get("embeddings")?.as_array()?;
    let vecs: Vec<Vec<f64>> = arr
        .iter()
        .map(|v| {
            v.as_array()
                .map(|a| a.iter().filter_map(|x| x.as_f64()).collect())
                .unwrap_or_default()
        })
        .collect();
    if vecs.len() != texts.len() {
        return None;
    }
    Some(vecs)
}

/// Semantic scores for the candidates: id → cosine(query, candidate),
/// already floored (below SEM_FLOOR everything maps to 0.0 — noise).
/// Empty map on any failure = keyword-only ranking, by design.
pub fn scores(query: &str, candidates: &[Candidate]) -> HashMap<String, f64> {
    let query = query.trim();
    if query.is_empty() || candidates.is_empty() {
        return HashMap::new();
    }

    let mut cache: CacheFile = std::fs::read_to_string(cache_path())
        .ok()
        .and_then(|raw| serde_json::from_str(&raw).ok())
        .unwrap_or_default();
    if cache.version == 0 {
        cache.version = 1;
    }

    // the query embeds fresh every search; candidates only when missing or
    // changed (need carries their indices into the candidates slice)
    let query_text = query.to_string();
    let mut need: Vec<(usize, &Candidate)> = Vec::new();
    for (i, c) in candidates.iter().enumerate() {
        let text = candidate_text(c);
        let fp = fingerprint(&text);
        match cache.entries.get(&c.id) {
            Some(e) if e.text_hash == fp && e.vec.len() == 384 => {}
            _ => need.push((i, c)),
        }
    }

    if !need.is_empty() {
        let batch: Vec<String> = need.iter().map(|(_, c)| candidate_text(c)).collect();
        let Some(vecs) = embed_batch(&batch, 10_000) else {
            return HashMap::new(); // serve down — keyword-only, quietly
        };
        for ((_, c), v) in need.into_iter().zip(vecs) {
            let text = candidate_text(c);
            cache.entries.insert(
                c.id.clone(),
                CacheEntry {
                    text_hash: fingerprint(&text),
                    vec: v,
                },
            );
        }
        // prune ids that fell out of the candidate set (old XR entries,
        // deleted custom commands) and persist atomically
        let live: std::collections::HashSet<&str> =
            candidates.iter().map(|c| c.id.as_str()).collect();
        cache.entries.retain(|id, _| live.contains(id.as_str()));
        let raw = serde_json::to_string(&cache).unwrap_or_default();
        let tmp = cache_path().with_extension("json.tmp");
        if std::fs::write(&tmp, raw).is_ok() {
            let _ = std::fs::rename(&tmp, cache_path());
        }
    }

    let Some(qvec) = embed_batch(&[query_text], 2_000) else {
        return HashMap::new();
    };
    let Some(qvec) = qvec.first() else {
        return HashMap::new();
    };

    let mut out = HashMap::new();
    for c in candidates {
        let Some(entry) = cache.entries.get(&c.id) else {
            continue;
        };
        let cos = cosine(qvec, &entry.vec);
        out.insert(c.id.clone(), if cos >= SEM_FLOOR { cos } else { 0.0 });
    }
    out
}
