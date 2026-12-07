//! Token hygiene for T1 Claude — aggregate per-project usage from the JSONL
//! transcripts Claude Code writes to `~/.claude/projects/<slug>/<uuid>.jsonl`.
//!
//! Each assistant line carries a `usage` block:
//!   { "input_tokens", "output_tokens",
//!     "cache_creation_input_tokens", "cache_read_input_tokens" }
//! and a top-level `cwd` so we can attribute tokens to the session project.
//!
//! IMPORTANT (hygiene framing): on Claude Pro Max the subscription is flat —
//! cache_read has no per-token charge on that subscription. The honest "work" signal is
//! **output**. We surface all four but rank/colour by output so the big cache
//! number doesn't lie.
//!
//! Scope: T1 Claude only. opencode (T3/T5/T7) + Ollama (T4) are covered by the
//! `ai tokens` ccusage wrapper until their on-disk stores are located natively.

use anyhow::{Context, Result};
use colored::Colorize;
use serde_json::Value;
use std::collections::BTreeMap;
use std::fs;
use std::path::PathBuf;
use std::time::{SystemTime, UNIX_EPOCH};

#[derive(Default, Clone)]
struct Agg {
    input: u64,
    output: u64,
    cache_w: u64,
    cache_r: u64,
    files: usize,
}

impl Agg {
    fn add_usage(&mut self, u: &Value) {
        self.input += u.get("input_tokens").and_then(Value::as_u64).unwrap_or(0);
        self.output += u.get("output_tokens").and_then(Value::as_u64).unwrap_or(0);
        self.cache_w += u
            .get("cache_creation_input_tokens")
            .and_then(Value::as_u64)
            .unwrap_or(0);
        self.cache_r += u
            .get("cache_read_input_tokens")
            .and_then(Value::as_u64)
            .unwrap_or(0);
    }
    fn billable(&self) -> u64 {
        self.input + self.output + self.cache_w + self.cache_r
    }
    fn merge(&mut self, o: &Agg) {
        self.input += o.input;
        self.output += o.output;
        self.cache_w += o.cache_w;
        self.cache_r += o.cache_r;
        self.files += o.files;
    }
}

/// Per-session T1 token line for the exit summary. Best-effort: matches the
/// `.claude` project folder for `cwd` (slug = cwd with `/`→`-`), then sums the
/// `usage` of transcript lines whose `timestamp` falls at/after the session
/// start. Returns a preformatted `out X · in Y · cache_r Z ($0)` string, or
/// None if no claude tokens landed in the window.
///
/// CAVEAT: two concurrent `ai claude` in the SAME cwd can't be told apart
/// (Claude Code keys sessions by UUID, which the launcher never sees) — their
/// tokens merge. Single-session-per-dir (the common case) is exact.
pub fn session_summary_line(cwd: &str, since_unix: i64) -> Option<String> {
    let home = std::env::var("HOME").ok()?;
    let slug = cwd.replace('/', "-");
    let dir = PathBuf::from(&home).join(".claude/projects").join(&slug);
    if !dir.exists() {
        return None;
    }

    let mut agg = Agg::default();
    let mut saw = false;
    for entry in fs::read_dir(&dir).ok()? {
        let entry = match entry {
            Ok(e) => e,
            Err(_) => continue,
        };
        let path = entry.path();
        if path.extension().and_then(|e| e.to_str()) != Some("jsonl") {
            continue;
        }
        // mtime gate: a transcript untouched since session start can't hold its tokens.
        let mtime = entry
            .metadata()
            .and_then(|m| m.modified())
            .ok()
            .and_then(|t| t.duration_since(UNIX_EPOCH).ok())
            .map(|d| d.as_secs() as i64)
            .unwrap_or(0);
        if mtime < since_unix {
            continue;
        }
        let content = match fs::read_to_string(&path) {
            Ok(c) => c,
            Err(_) => continue,
        };
        for line in content.lines() {
            if !line.contains("\"usage\"") {
                continue;
            }
            let o: Value = match serde_json::from_str(line) {
                Ok(v) => v,
                Err(_) => continue,
            };
            // Filter to the session window by the line's own ISO timestamp.
            if let Some(ts) = o.get("timestamp").and_then(Value::as_str) {
                match chrono::DateTime::parse_from_rfc3339(ts) {
                    Ok(dt) if dt.timestamp() < since_unix => continue,
                    _ => {}
                }
            }
            if let Some(u) = o
                .get("message")
                .and_then(|m| m.get("usage"))
                .or_else(|| o.get("usage"))
            {
                agg.add_usage(u);
                saw = true;
            }
        }
    }

    if !saw {
        return None;
    }
    Some(format!(
        "out {} · in {} · cache_r {} ($0)",
        human(agg.output),
        human(agg.input),
        human(agg.cache_r)
    ))
}

fn claude_projects_dir() -> Result<PathBuf> {
    let home = std::env::var("HOME").context("HOME not set")?;
    Ok(PathBuf::from(home).join(".claude/projects"))
}

/// `~/.claude/projects/<slug>` encodes the cwd with `/` → `-`, so a dash in the slug is either a path
/// separator or part of a name. The home prefix is the only part we can tell apart: strip it and keep
/// the rest whole. Taking the last dash-separated piece showed `ai-tiers` as `tiers` and merged
/// `foo-web` with `bar-web` (0.13.1).
fn slug_to_label(slug: &str, home: &str) -> String {
    let home_slug = home.replace('/', "-");
    let rest = slug.strip_prefix(&home_slug).unwrap_or(slug).trim_start_matches('-');
    if rest.is_empty() { "~".to_string() } else { rest.to_string() }
}

pub fn run(json_out: bool, days: i64, by_project: bool) -> Result<()> {
    let root = claude_projects_dir()?;
    if !root.exists() {
        anyhow::bail!("no Claude transcripts at {} — is Claude Code installed?", root.display());
    }

    let now = SystemTime::now().duration_since(UNIX_EPOCH)?.as_secs() as i64;
    let cutoff = if days > 0 { now - days * 86_400 } else { 0 };

    let mut per_project: BTreeMap<String, Agg> = BTreeMap::new();
    let mut total = Agg::default();
    let home = std::env::var("HOME").unwrap_or_default();

    for proj in fs::read_dir(&root)? {
        let proj = proj?;
        if !proj.file_type()?.is_dir() {
            continue;
        }
        let slug = proj.file_name().to_string_lossy().into_owned();
        let label = slug_to_label(&slug, &home);

        for entry in fs::read_dir(proj.path())? {
            let entry = entry?;
            let path = entry.path();
            if path.extension().and_then(|e| e.to_str()) != Some("jsonl") {
                continue;
            }
            // Cheap mtime gate before reading the file.
            let mtime = entry
                .metadata()
                .and_then(|m| m.modified())
                .ok()
                .and_then(|t| t.duration_since(UNIX_EPOCH).ok())
                .map(|d| d.as_secs() as i64)
                .unwrap_or(0);
            if mtime < cutoff {
                continue;
            }

            let content = match fs::read_to_string(&path) {
                Ok(c) => c,
                Err(_) => continue, // skip unreadable / binary
            };
            let mut file_agg = Agg::default();
            let mut saw = false;
            for line in content.lines() {
                if !line.contains("\"usage\"") {
                    continue;
                }
                let o: Value = match serde_json::from_str(line) {
                    Ok(v) => v,
                    Err(_) => continue,
                };
                // mtime only selects files; each event must belong to the window.
                // Undated/malformed events cannot establish membership in a bounded window.
                if days > 0 {
                    let timestamp = o.get("timestamp").and_then(Value::as_str)
                        .and_then(|ts| chrono::DateTime::parse_from_rfc3339(ts).ok());
                    if !timestamp.is_some_and(|dt| dt.timestamp() >= cutoff) {
                        continue;
                    }
                }
                // usage lives at message.usage (assistant turns) or top-level usage
                let usage = o
                    .get("message")
                    .and_then(|m| m.get("usage"))
                    .or_else(|| o.get("usage"));
                if let Some(u) = usage {
                    file_agg.add_usage(u);
                    saw = true;
                }
            }
            if saw {
                file_agg.files = 1;
                total.merge(&file_agg);
                per_project.entry(label.clone()).or_default().merge(&file_agg);
            }
        }
    }

    if json_out {
        emit_json(&total, &per_project, days);
        return Ok(());
    }
    render(&total, &per_project, days, by_project);
    Ok(())
}

fn emit_json(total: &Agg, per: &BTreeMap<String, Agg>, days: i64) {
    let proj_json: Vec<String> = per
        .iter()
        .map(|(k, a)| {
            format!(
                "{{\"project\":{:?},\"input\":{},\"output\":{},\"cache_w\":{},\"cache_r\":{},\"total\":{},\"files\":{}}}",
                k, a.input, a.output, a.cache_w, a.cache_r, a.billable(), a.files
            )
        })
        .collect();
    println!(
        "{{\"window_days\":{},\"total\":{{\"input\":{},\"output\":{},\"cache_w\":{},\"cache_r\":{},\"total\":{},\"files\":{}}},\"projects\":[{}]}}",
        days,
        total.input,
        total.output,
        total.cache_w,
        total.cache_r,
        total.billable(),
        total.files,
        proj_json.join(",")
    );
}

fn human(n: u64) -> String {
    if n >= 1_000_000_000 {
        format!("{:.1}B", n as f64 / 1e9)
    } else if n >= 1_000_000 {
        format!("{:.1}M", n as f64 / 1e6)
    } else if n >= 1_000 {
        format!("{:.1}K", n as f64 / 1e3)
    } else {
        n.to_string()
    }
}

fn render(total: &Agg, per: &BTreeMap<String, Agg>, days: i64, by_project: bool) {
    let window = if days > 0 {
        format!("last {days}d")
    } else {
        "all time".to_string()
    };

    println!();
    println!("   {}  T1 claude token usage  {}", "▸".cyan(), format!("({window})").dimmed());
    println!();

    if by_project && !per.is_empty() {
        // Rank by output — the real "work" signal, not cache_read.
        let mut rows: Vec<(&String, &Agg)> = per.iter().collect();
        rows.sort_by(|a, b| b.1.output.cmp(&a.1.output));
        println!(
            "     {:<20} {:>9} {:>9} {:>9}",
            "project".dimmed(),
            "output".dimmed(),
            "input".dimmed(),
            "cache_r".dimmed()
        );
        for (label, a) in rows {
            println!(
                "     {:<20} {:>9} {:>9} {:>9}",
                label.bold(),
                human(a.output).green(),
                human(a.input),
                human(a.cache_r).dimmed()
            );
        }
        println!();
    }

    println!("     {}     {}", "output  ".dimmed(), human(total.output).green().bold());
    println!("     {}     {}", "input   ".dimmed(), human(total.input).bold());
    println!("     {}     {}", "cache_w ".dimmed(), human(total.cache_w));
    println!(
        "     {}     {}  {}",
        "cache_r ".dimmed(),
        human(total.cache_r).dimmed(),
        "($0 on Pro Max)".dimmed()
    );
    println!(
        "     {}     {}  {}",
        "TOTAL   ".dimmed(),
        human(total.billable()).bold(),
        format!("· {} transcripts", total.files).dimmed()
    );
    println!();
    println!(
        "   {} cloud tiers (T3/T5/T7) + global: {}",
        "▸".cyan(),
        "ai tokens".bold()
    );
    println!();
}

#[cfg(test)]
mod tests {
    use super::slug_to_label;

    #[test]
    fn label_keeps_dashes_of_the_project_name() {
        assert_eq!(slug_to_label("-tmp-user-ai-tiers", "/tmp/user"), "ai-tiers");
        assert_eq!(slug_to_label("-tmp-user-foo-web", "/tmp/user"), "foo-web");
        assert_eq!(slug_to_label("-tmp-user", "/tmp/user"), "~");
        assert_eq!(slug_to_label("-srv-app", "/tmp/user"), "srv-app");
    }
}
