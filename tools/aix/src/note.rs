use crate::memory_api;
use anyhow::Result;
use chrono::{DateTime, Utc};
use colored::Colorize;
use serde_json::Value;

pub fn add(content: &str, project: Option<&str>, tags: Vec<String>, pinned: bool) -> Result<()> {
    let id = memory_api::note_add(content, project, &tags, pinned)?;
    let pin = if pinned { " 📌".yellow().to_string() } else { String::new() };
    println!(
        "{} added note  {} {}{}  {}",
        "✓".green(),
        "#".dimmed(),
        id.to_string().cyan(),
        pin,
        project.unwrap_or("general").purple()
    );
    if !tags.is_empty() {
        println!("    {} {}", "tags:".dimmed(), tags.join(", ").yellow());
    }
    println!("    {}", content);
    Ok(())
}

pub fn list(status: &str, project: Option<&str>) -> Result<()> {
    let notes = memory_api::notes_list(status, project)?;
    if notes.is_empty() {
        println!("{}", format!("(no {status} notes)").dimmed());
        return Ok(());
    }
    let proj_part = project.map(|p| format!(" · {}", p.cyan())).unwrap_or_default();
    println!(
        "{} {} note(s){} · status={}",
        "📝".dimmed(),
        notes.len().to_string().bold(),
        proj_part,
        status.yellow()
    );
    println!();
    for n in notes {
        let id = n.get("id").and_then(|v| v.as_i64()).unwrap_or(0);
        let content = n.get("content").and_then(|v| v.as_str()).unwrap_or("");
        let proj = n.get("project").and_then(|v| v.as_str()).unwrap_or("?");
        let st = n.get("status").and_then(|v| v.as_str()).unwrap_or("open");
        let pinned = n.get("pinned").and_then(|v| v.as_bool()).unwrap_or(false);
        let created = n.get("created_at").and_then(|v| v.as_str()).unwrap_or("");
        let tags = n
            .get("tags")
            .and_then(|v| v.as_array())
            .map(|a| a.iter().filter_map(|x| x.as_str()).collect::<Vec<_>>())
            .unwrap_or_default();

        let mark = match st {
            "done" | "resolved" => "[✓]".green(),
            _ => "[ ]".dimmed(),
        };
        let pin = if pinned { " 📌".yellow().to_string() } else { String::new() };
        let preview: String = content.lines().next().unwrap_or("").chars().take(120).collect();
        let id_str = format!("#{id}").cyan();
        let tag_part = if tags.is_empty() {
            String::new()
        } else {
            format!("  {}", tags.iter().map(|t| format!("·{t}")).collect::<Vec<_>>().join(" ").yellow())
        };
        println!(
            "  {} {:<6}{}  {}  {} {}{}",
            mark,
            id_str,
            pin,
            preview,
            proj.purple().dimmed(),
            fmt_age(created).dimmed(),
            tag_part
        );
        let _ = Value::Null;
    }
    Ok(())
}

pub fn done(id: i64) -> Result<()> {
    memory_api::note_resolve(id, "done")?;
    println!("{} note #{} marked done", "✓".green(), id.to_string().cyan());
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
    } else {
        format!("{}d ago", delta / 86400)
    }
}
