use crate::db;
use anyhow::Result;
use chrono::Utc;
use colored::Colorize;
use std::path::Path;

struct ActiveSession {
    id: String,
    started_at: i64,
    tier: String,
    agent: String,
    cwd: String,
    tty: Option<String>,
    prompt: Option<String>,
    pid: Option<i64>,
}

pub fn run(watch: bool, json: bool) -> Result<()> {
    if json {
        return render_json();
    }
    if watch {
        loop {
            print!("\x1B[2J\x1B[H");
            render_once()?;
            std::thread::sleep(std::time::Duration::from_secs(2));
        }
    } else {
        render_once()
    }
}

fn render_json() -> Result<()> {
    sweep_dead(&db::open()?)?;
    let sessions = collect_active()?;
    let now = Utc::now().timestamp();
    let payload: Vec<serde_json::Value> = sessions
        .iter()
        .map(|s| {
            let alive = s.pid.map(|p| pid_alive(p as u32)).unwrap_or(true);
            serde_json::json!({
                "id": s.id,
                "tier": s.tier,
                "agent": s.agent,
                "cwd": s.cwd,
                "tty": s.tty,
                "prompt": s.prompt,
                "pid": s.pid,
                "started_at": s.started_at,
                "age_secs": now - s.started_at,
                "alive": alive,
            })
        })
        .collect();
    let out = serde_json::json!({
        "active_count": payload.len(),
        "timestamp": now,
        "sessions": payload,
    });
    println!("{}", serde_json::to_string(&out)?);
    Ok(())
}

fn render_once() -> Result<()> {
    sweep_dead(&db::open()?)?;
    let sessions = collect_active()?;
    let header_ts = Utc::now().format("%H:%M:%S").to_string();

    if sessions.is_empty() {
        println!(
            "{}  {}  ·  {}",
            "aix status".bold(),
            "no active sessions".dimmed(),
            header_ts.dimmed()
        );
        return Ok(());
    }

    println!(
        "{}  {} active session(s)  ·  {}",
        "aix status".bold(),
        sessions.len().to_string().cyan().bold(),
        header_ts.dimmed()
    );
    println!("{}", "─".repeat(80).dimmed());

    let mut by_tty: std::collections::BTreeMap<String, Vec<&ActiveSession>> =
        std::collections::BTreeMap::new();
    for s in &sessions {
        by_tty
            .entry(s.tty.clone().unwrap_or_else(|| "(no tty)".into()))
            .or_default()
            .push(s);
    }

    for (tty, list) in by_tty {
        println!("  {} {}", "tty".dimmed(), tty.cyan());
        for s in list {
            let age = fmt_age(Utc::now().timestamp() - s.started_at);
            let alive = s.pid.map(|p| pid_alive(p as u32)).unwrap_or(true);
            let icon = if alive { "⚡".bright_yellow() } else { "💤".dimmed() };
            let pid_part = s
                .pid
                .map(|p| format!(" pid={}", p))
                .unwrap_or_default()
                .dimmed();
            let prompt_part = s
                .prompt
                .as_deref()
                .filter(|p| !p.is_empty())
                .map(|p| {
                    let trimmed: String = p.chars().take(50).collect();
                    format!("  {} {}", "·".dimmed(), trimmed)
                })
                .unwrap_or_default();
            println!(
                "    {} {} {}  {}  {}{}{}",
                icon,
                s.tier.bold(),
                s.agent.purple(),
                age.dimmed(),
                shorten_cwd(&s.cwd),
                pid_part,
                prompt_part
            );
            let _ = &s.id;
        }
    }
    Ok(())
}

fn collect_active() -> Result<Vec<ActiveSession>> {
    let conn = db::open()?;
    let mut stmt = conn.prepare(
        "SELECT id, started_at, tier, agent, cwd, tty, prompt, pid
         FROM sessions WHERE status='active' ORDER BY tty, started_at DESC",
    )?;
    let rows = stmt
        .query_map([], |r| {
            Ok(ActiveSession {
                id: r.get(0)?,
                started_at: r.get(1)?,
                tier: r.get(2)?,
                agent: r.get(3)?,
                cwd: r.get(4)?,
                tty: r.get(5)?,
                prompt: r.get(6)?,
                pid: r.get(7)?,
            })
        })?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    Ok(rows)
}

fn sweep_dead(conn: &rusqlite::Connection) -> Result<()> {
    let now = Utc::now().timestamp();
    let mut stmt = conn.prepare("SELECT id, pid FROM sessions WHERE status='active' AND pid IS NOT NULL")?;
    let ids: Vec<(String, i64)> = stmt
        .query_map([], |r| Ok((r.get::<_, String>(0)?, r.get::<_, i64>(1)?)))?
        .collect::<rusqlite::Result<_>>()?;

    for (id, pid) in ids {
        if !pid_alive(pid as u32) {
            conn.execute(
                "UPDATE sessions SET status='completed', ended_at=?1 WHERE id=?2",
                (now, id),
            )?;
        }
    }
    Ok(())
}

fn pid_alive(pid: u32) -> bool {
    Path::new(&format!("/proc/{pid}")).exists()
}

fn fmt_age(secs: i64) -> String {
    if secs < 60 {
        format!("{secs}s")
    } else if secs < 3600 {
        format!("{}m", secs / 60)
    } else if secs < 86400 {
        format!("{}h{}m", secs / 3600, (secs % 3600) / 60)
    } else {
        format!("{}d", secs / 86400)
    }
}

fn shorten_cwd(cwd: &str) -> String {
    if let Ok(home) = std::env::var("HOME") {
        if let Some(rest) = cwd.strip_prefix(&home) {
            return format!("~{}", rest);
        }
    }
    cwd.to_string()
}
