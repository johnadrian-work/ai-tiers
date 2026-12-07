use crate::{memory_api, db};
use anyhow::Result;
use chrono::{DateTime, Utc};
use colored::Colorize;
use std::path::PathBuf;
use std::process::Command;

pub fn run(path: Option<&str>) -> Result<()> {
    let cwd = match path {
        Some(p) => PathBuf::from(p),
        None => std::env::current_dir()?,
    };
    let cwd_str = cwd.to_string_lossy().to_string();
    let project_name = derive_project_name(&cwd);

    println!(
        "{} {}",
        "▸".bright_cyan().bold(),
        cwd_str.bold()
    );
    println!("   project name guess: {}", project_name.purple());
    println!();

    print_git_info(&cwd);
    println!();
    print_sessions_on_cwd(&cwd_str)?;
    println!();
    print_recent_memories(&project_name);

    Ok(())
}

fn derive_project_name(cwd: &std::path::Path) -> String {
    cwd.file_name()
        .and_then(|n| n.to_str())
        .map(String::from)
        .unwrap_or_else(|| "general".to_string())
}

fn print_git_info(cwd: &std::path::Path) {
    let branch = git_capture(cwd, &["rev-parse", "--abbrev-ref", "HEAD"]);
    if branch.is_none() {
        println!("   {} not a git repo", "✗".red());
        return;
    }
    let branch = branch.unwrap();
    let status = git_capture(cwd, &["status", "-s"]).unwrap_or_default();
    let ahead_behind = git_capture(cwd, &["rev-list", "--left-right", "--count", "@{u}...HEAD"])
        .unwrap_or_else(|| "0\t0".into());
    let parts: Vec<&str> = ahead_behind.split_whitespace().collect();
    let behind: i64 = parts.first().and_then(|s| s.parse().ok()).unwrap_or(0);
    let ahead: i64 = parts.get(1).and_then(|s| s.parse().ok()).unwrap_or(0);
    let dirty_count = status.lines().count();
    let last_commit = git_capture(cwd, &["log", "-1", "--pretty=%h %s"]).unwrap_or_default();

    let dirty_part = if dirty_count > 0 {
        format!(" · {} dirty", dirty_count.to_string().yellow())
    } else {
        String::new()
    };
    let ab_part = if ahead != 0 || behind != 0 {
        format!(" · ↑{ahead} ↓{behind}")
    } else {
        String::new()
    };

    println!("   {} {}", "git:".dimmed(), branch.bold());
    println!("        last: {}", last_commit.dimmed());
    println!("        status:{}{}",
        if dirty_count == 0 { " clean".green().to_string() } else { String::new() },
        format!("{}{}", dirty_part, ab_part)
    );
}

fn git_capture(cwd: &std::path::Path, args: &[&str]) -> Option<String> {
    let out = Command::new("git").current_dir(cwd).args(args).output().ok()?;
    if !out.status.success() {
        return None;
    }
    Some(String::from_utf8_lossy(&out.stdout).trim().to_string())
}

fn print_sessions_on_cwd(cwd_str: &str) -> Result<()> {
    let conn = db::open()?;
    let mut stmt = conn.prepare(
        "SELECT id, started_at, tier, agent, status FROM sessions
         WHERE cwd = ?1 OR cwd LIKE ?2 ESCAPE '\\'
         ORDER BY started_at DESC LIMIT 5",
    )?;
    let prefix = db::like_prefix(&format!("{cwd_str}/"));
    let rows: Vec<(String, i64, String, String, String)> = stmt
        .query_map(rusqlite::params![cwd_str, prefix], |r| {
            Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?, r.get(4)?))
        })?
        .collect::<rusqlite::Result<_>>()?;

    if rows.is_empty() {
        println!("   {} no ai sessions on this cwd yet", "·".dimmed());
        return Ok(());
    }
    println!("   {} recent ai sessions:", "·".dimmed());
    let now = Utc::now().timestamp();
    for (id, started, tier, agent, status) in rows.iter().take(5) {
        let age = fmt_age(now - started);
        let st_colored = match status.as_str() {
            "active" => status.yellow(),
            "completed" => status.green().dimmed(),
            _ => status.normal(),
        };
        let id_short = db::short_id(id);
        println!(
            "        {} {} {}  {} {}",
            id_short.cyan().dimmed(),
            tier.bold(),
            agent.purple(),
            st_colored,
            age.dimmed()
        );
    }
    Ok(())
}

fn print_recent_memories(project: &str) {
    let memories = match memory_api::memory_recent(3, Some(project)) {
        Ok(m) => m,
        Err(e) => {
            // an unreachable memory API or a bad key is not "no memories"
            println!("   {} memory API unavailable: {}", "·".dimmed(), e);
            return;
        }
    };
    if memories.is_empty() {
        println!(
            "   {} no recent memories for project '{}'",
            "·".dimmed(),
            project
        );
        return;
    }
    println!(
        "   {} recent memories ({}):",
        "·".dimmed(),
        project.purple()
    );
    for m in memories {
        let id = m.get("id").and_then(|v| v.as_i64()).unwrap_or(0);
        let importance = m.get("importance").and_then(|v| v.as_i64()).unwrap_or(0);
        let content = m.get("content").and_then(|v| v.as_str()).unwrap_or("");
        let created = m.get("created_at").and_then(|v| v.as_str()).unwrap_or("");
        let preview: String = content.lines().next().unwrap_or("").chars().take(100).collect();
        let stars = "★".repeat(importance.clamp(1, 5) as usize);
        println!(
            "        #{}  {}  {}",
            id.to_string().cyan().dimmed(),
            stars.yellow(),
            fmt_iso_age(created).dimmed()
        );
        println!("            {preview}");
    }
}

fn fmt_age(secs: i64) -> String {
    if secs < 60 { format!("{secs}s ago") }
    else if secs < 3600 { format!("{}m ago", secs / 60) }
    else if secs < 86400 { format!("{}h ago", secs / 3600) }
    else { format!("{}d ago", secs / 86400) }
}

fn fmt_iso_age(iso: &str) -> String {
    let Ok(dt) = DateTime::parse_from_rfc3339(iso) else { return iso.into() };
    fmt_age((Utc::now() - dt.with_timezone(&Utc)).num_seconds())
}
