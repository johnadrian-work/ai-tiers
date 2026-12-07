use crate::db;
use anyhow::Result;
use chrono::{DateTime, Local, TimeZone};
use colored::Colorize;
use rusqlite::params;

struct Session {
    id: String,
    started_at: i64,
    ended_at: Option<i64>,
    tier: String,
    agent: String,
    cwd: String,
    tty: Option<String>,
    prompt: Option<String>,
    status: String,
}

pub fn list(last: usize) -> Result<()> {
    let conn = db::open()?;
    let mut stmt = conn.prepare(
        "SELECT id, started_at, ended_at, tier, agent, cwd, tty, prompt, status
         FROM sessions ORDER BY started_at DESC LIMIT ?1",
    )?;
    let rows: Vec<Session> = stmt
        .query_map(params![last as i64], |r| {
            Ok(Session {
                id: r.get(0)?,
                started_at: r.get(1)?,
                ended_at: r.get(2)?,
                tier: r.get(3)?,
                agent: r.get(4)?,
                cwd: r.get(5)?,
                tty: r.get(6)?,
                prompt: r.get(7)?,
                status: r.get(8)?,
            })
        })?
        .collect::<rusqlite::Result<_>>()?;

    if rows.is_empty() {
        println!("{}", "(no sessions yet)".dimmed());
        return Ok(());
    }

    println!(
        "{:<24} {:<11} {:<5} {:<10} {:<10} {}",
        "id".bold(),
        "started".bold(),
        "tier".bold(),
        "agent".bold(),
        "status".bold(),
        "cwd / prompt".bold()
    );
    println!("{}", "─".repeat(110).dimmed());

    for s in rows {
        let started = fmt_relative(s.started_at);
        let status_colored = match s.status.as_str() {
            "active" => s.status.yellow(),
            "completed" => s.status.green(),
            "killed" | "errored" => s.status.red(),
            _ => s.status.normal(),
        };
        let cwd_short = shorten_cwd(&s.cwd);
        let prompt_short = s.prompt.as_deref().unwrap_or("").chars().take(40).collect::<String>();
        let id_short = db::short_id(&s.id);
        println!(
            "{:<24} {:<11} {:<5} {:<10} {:<19} {} {}",
            id_short.cyan(),
            started,
            s.tier,
            s.agent.purple(),
            status_colored,
            cwd_short.dimmed(),
            if prompt_short.is_empty() { String::new() } else { format!("{} {}", "·".dimmed(), prompt_short) }
        );
        let _ = s.ended_at;
        let _ = s.tty;
    }
    Ok(())
}

pub fn show(id: &str) -> Result<()> {
    let conn = db::open()?;
    let row = conn.query_row(
        "SELECT id, started_at, ended_at, tier, agent, cwd, tty, prompt, status
         FROM sessions WHERE id=?1 OR id LIKE ?2 ESCAPE '\\' LIMIT 1",
        params![id, db::like_prefix(id)],
        |r| {
            Ok(Session {
                id: r.get(0)?,
                started_at: r.get(1)?,
                ended_at: r.get(2)?,
                tier: r.get(3)?,
                agent: r.get(4)?,
                cwd: r.get(5)?,
                tty: r.get(6)?,
                prompt: r.get(7)?,
                status: r.get(8)?,
            })
        },
    );

    match row {
        Ok(s) => {
            println!("{}  {}", "session".bold(), s.id.cyan());
            println!("  {}      {}", "tier".dimmed(), s.tier);
            println!("  {}     {}", "agent".dimmed(), s.agent.purple());
            println!("  {}    {}", "status".dimmed(), color_status(&s.status));
            println!("  {}   {}", "started".dimmed(), fmt_abs(s.started_at));
            if let Some(e) = s.ended_at {
                let dur = e - s.started_at;
                println!("  {}     {} ({}s)", "ended".dimmed(), fmt_abs(e), dur);
            }
            println!("  {}       {}", "cwd".dimmed(), s.cwd);
            if let Some(t) = s.tty {
                println!("  {}       {}", "tty".dimmed(), t);
            }
            if let Some(p) = s.prompt {
                println!("  {}    {}", "prompt".dimmed(), p);
            }
        }
        Err(rusqlite::Error::QueryReturnedNoRows) => {
            anyhow::bail!("no session matches '{id}'");
        }
        Err(e) => return Err(e.into()),
    }
    Ok(())
}

pub fn resume(id: &str) -> Result<()> {
    let conn = db::open()?;
    let (tier, cwd): (String, String) = conn.query_row(
        "SELECT tier, cwd FROM sessions WHERE id=?1 OR id LIKE ?2 ESCAPE '\\' LIMIT 1",
        params![id, db::like_prefix(id)],
        |r| Ok((r.get(0)?, r.get(1)?)),
    )?;
    println!("# resume hint — run in your shell:");
    println!("cd {} && ai {}", shell_quote(&cwd), tier_to_alias(&tier));
    Ok(())
}

/// Tier recorded by `bin/ai` (record_session) → the `ai` argument that launches it again.
fn tier_to_alias(tier: &str) -> &str {
    match tier {
        "T1" => "claude",
        "T2" => "antigravity",
        "T2g" => "gemini",
        "T3" => "deepseek",
        "T3+" => "deepseek-pro",
        "T4" => "qwen",
        "T4+" => "qwen-power",
        "T5" => "chatgpt",
        "T5+" => "chatgpt-pro",
        "T7" => "mistral",
        "T8" => "codex",
        "T9" => "qwen-code",
        _ => "claude",
    }
}

fn shell_quote(s: &str) -> String {
    if s.chars().all(|c| c.is_alphanumeric() || matches!(c, '/' | '_' | '-' | '.')) {
        s.to_string()
    } else {
        format!("'{}'", s.replace('\'', r#"'\''"#))
    }
}

fn fmt_relative(ts: i64) -> String {
    let now = chrono::Utc::now().timestamp();
    let delta = now - ts;
    if delta < 60 {
        format!("{}s ago", delta)
    } else if delta < 3600 {
        format!("{}m ago", delta / 60)
    } else if delta < 86400 {
        format!("{}h ago", delta / 3600)
    } else {
        format!("{}d ago", delta / 86400)
    }
}

fn fmt_abs(ts: i64) -> String {
    Local
        .timestamp_opt(ts, 0)
        .single()
        .map(|dt: DateTime<Local>| dt.format("%Y-%m-%d %H:%M:%S").to_string())
        .unwrap_or_else(|| ts.to_string())
}

fn shorten_cwd(cwd: &str) -> String {
    if let Ok(home) = std::env::var("HOME") {
        if let Some(rest) = cwd.strip_prefix(&home) {
            return format!("~{}", rest);
        }
    }
    cwd.to_string()
}

fn color_status(s: &str) -> colored::ColoredString {
    match s {
        "active" => s.yellow(),
        "completed" => s.green(),
        "killed" | "errored" => s.red(),
        _ => s.normal(),
    }
}

#[cfg(test)]
mod tests {
    use super::tier_to_alias;

    #[test]
    fn every_tier_bin_ai_records_resumes_its_own_agent() {
        for (tier, alias) in [
            ("T1", "claude"), ("T2", "antigravity"), ("T2g", "gemini"), ("T3", "deepseek"),
            ("T3+", "deepseek-pro"), ("T4", "qwen"), ("T4+", "qwen-power"), ("T5", "chatgpt"),
            ("T5+", "chatgpt-pro"), ("T7", "mistral"), ("T8", "codex"), ("T9", "qwen-code"),
        ] {
            assert_eq!(tier_to_alias(tier), alias, "{tier}");
        }
    }
}
