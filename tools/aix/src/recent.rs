use crate::memory_api;
use anyhow::Result;
use chrono::{DateTime, Utc};
use colored::Colorize;
use std::time::Instant;

pub fn run(limit: usize, project: Option<&str>) -> Result<()> {
    let started = Instant::now();
    let memories = memory_api::memory_recent(limit, project)?;
    let elapsed = started.elapsed();

    if memories.is_empty() {
        println!("{} no recent memories", "(empty)".dimmed());
        return Ok(());
    }

    let proj_part = project.map(|p| format!(" · {}", p.cyan())).unwrap_or_default();
    println!(
        "{} {} recent memories{} · {}",
        "🕘".dimmed(),
        memories.len().to_string().bold(),
        proj_part,
        format!("{}ms", elapsed.as_millis()).dimmed()
    );
    println!();

    for (i, m) in memories.iter().enumerate() {
        let id = m.get("id").and_then(|v| v.as_i64()).unwrap_or(0);
        let project_v = m.get("project").and_then(|v| v.as_str()).unwrap_or("?");
        let importance = m.get("importance").and_then(|v| v.as_i64()).unwrap_or(0);
        let mtype = m.get("memory_type").and_then(|v| v.as_str()).unwrap_or("?");
        let created = m.get("created_at").and_then(|v| v.as_str()).unwrap_or("");
        let content = m.get("content").and_then(|v| v.as_str()).unwrap_or("");
        let preview: String = content.lines().next().unwrap_or("").chars().take(150).collect();
        let stars = "★".repeat((importance.clamp(1, 5)) as usize);

        println!(
            "{} #{}  {}  {} · {} · {}",
            format!("[{}]", i + 1).bold(),
            id.to_string().cyan(),
            stars.yellow(),
            project_v.purple(),
            fmt_age(created).dimmed(),
            mtype.dimmed()
        );
        println!("    {preview}");
        println!();
    }
    Ok(())
}

fn fmt_age(iso: &str) -> String {
    let Ok(dt) = DateTime::parse_from_rfc3339(iso) else {
        return iso.to_string();
    };
    let delta = (Utc::now() - dt.with_timezone(&Utc)).num_seconds();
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
