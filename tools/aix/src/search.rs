use anyhow::{Context, Result};
use chrono::{DateTime, Utc};
use colored::Colorize;
use serde_json::{json, Value};
use std::time::Instant;

pub fn run(query: &str, project: Option<&str>, limit: usize) -> Result<()> {
    // one source of truth for URL + key (no defaults for the key): memory_api.rs
    let base = crate::memory_api::api_url()?;
    let key = crate::memory_api::api_key()?;

    let mut body = json!({
        "q": query,
        "limit": limit,
    });
    if let Some(p) = project {
        body["project"] = json!(p);
    }

    let url = format!("{base}/memory/search");
    let started = Instant::now();
    let client = reqwest::blocking::Client::builder()
        .timeout(std::time::Duration::from_secs(10))
        .build()?;
    let resp = client
        .post(&url)
        .header("X-API-Key", &key)
        .json(&body)
        .send()
        .with_context(|| format!("POST {url}"))?;
    let status = resp.status();
    let elapsed = started.elapsed();

    if !status.is_success() {
        let text = resp.text().unwrap_or_default();
        anyhow::bail!("memory API {status}: {text}");
    }

    let data: Value = resp.json().context("decode JSON response")?;
    let results = data
        .get("results")
        .and_then(|v| v.as_array())
        .cloned()
        .unwrap_or_default();
    let count = results.len();

    if count == 0 {
        println!(
            "{} {} · {}ms",
            "🔍".dimmed(),
            format!("0 results for '{query}'").dimmed(),
            elapsed.as_millis()
        );
        return Ok(());
    }

    let proj_filter = project.map(|p| format!(" · project={}", p.cyan())).unwrap_or_default();
    println!(
        "{} {} results · memory search{} · {}",
        "🔍".dimmed(),
        count.to_string().bold(),
        proj_filter,
        format!("{}ms", elapsed.as_millis()).dimmed()
    );
    println!();

    for (i, r) in results.iter().enumerate() {
        let id = r.get("id").and_then(|v| v.as_i64()).unwrap_or(0);
        let project_v = r.get("project").and_then(|v| v.as_str()).unwrap_or("?");
        let importance = r.get("importance").and_then(|v| v.as_i64()).unwrap_or(0);
        let mtype = r.get("memory_type").and_then(|v| v.as_str()).unwrap_or("?");
        let created = r.get("created_at").and_then(|v| v.as_str()).unwrap_or("");
        let age = fmt_age(created);
        let content = r.get("content").and_then(|v| v.as_str()).unwrap_or("");
        let preview = preview_content(content, 200);

        let stars = "★".repeat(importance.clamp(1, 5) as usize);
        println!(
            "{} #{}  {}{}  {} · {} · {}",
            format!("[{}]", i + 1).bold(),
            id.to_string().cyan(),
            stars.yellow(),
            " ".repeat(5 - importance.clamp(1, 5) as usize),
            project_v.purple(),
            age.dimmed(),
            mtype.dimmed()
        );
        for line in preview.lines() {
            println!("    {}", line);
        }
        println!();
    }

    Ok(())
}

fn preview_content(content: &str, max_chars: usize) -> String {
    let single_line = content.lines().next().unwrap_or("").trim();
    if single_line.is_empty() {
        return String::from("(empty)");
    }
    if single_line.chars().count() > max_chars {
        let truncated: String = single_line.chars().take(max_chars).collect();
        format!("{truncated}…")
    } else {
        single_line.to_string()
    }
}

fn fmt_age(iso: &str) -> String {
    let parsed = DateTime::parse_from_rfc3339(iso).ok().map(|d| d.with_timezone(&Utc));
    let Some(dt) = parsed else {
        return iso.to_string();
    };
    let delta = (Utc::now() - dt).num_seconds();
    if delta < 60 {
        format!("{delta}s ago")
    } else if delta < 3600 {
        format!("{}m ago", delta / 60)
    } else if delta < 86400 {
        format!("{}h ago", delta / 3600)
    } else if delta < 86400 * 30 {
        format!("{}d ago", delta / 86400)
    } else {
        format!("{}mo ago", delta / (86400 * 30))
    }
}
