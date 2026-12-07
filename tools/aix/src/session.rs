use crate::db;
use anyhow::{anyhow, Result};
use chrono::Utc;
use colored::Colorize;

#[allow(clippy::too_many_arguments)]
pub fn start(
    id: &str,
    tier: &str,
    agent: &str,
    cwd: &str,
    tty: Option<&str>,
    prompt: Option<&str>,
    pid: Option<i64>,
    start_balance: Option<f64>,
) -> Result<()> {
    let conn = db::open()?;
    let now = Utc::now().timestamp();

    if let Some(t) = tty {
        let mut stmt = conn.prepare(
            "SELECT id, pid FROM sessions WHERE status='active' AND tty=?1",
        )?;
        let peers = stmt.query_map([t], |row| {
            Ok((row.get::<_, String>(0)?, row.get::<_, Option<i64>>(1)?))
        })?.collect::<rusqlite::Result<Vec<_>>>()?;
        for (old_id, old_pid) in peers {
            // A shared tty (including "unknown") is not a process identity.
            // Missing/invalid PIDs cannot prove that a session has ended.
            let same_process = old_pid.is_some_and(|p| p > 0 && Some(p) == pid);
            let dead = old_pid.is_some_and(|p| p > 0 && !std::path::Path::new(
                &format!("/proc/{p}")
            ).exists());
            if same_process || dead {
                conn.execute(
                    "UPDATE sessions SET status='completed', ended_at=?1 WHERE id=?2",
                    (now, old_id),
                )?;
            }
        }
    }

    conn.execute(
        "INSERT INTO sessions (id, started_at, tier, agent, cwd, tty, prompt, status, last_activity, pid, start_balance)
         VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, 'active', ?2, ?8, ?9)",
        (id, now, tier, agent, cwd, tty, prompt, pid, start_balance),
    )?;
    Ok(())
}

pub fn end(id: &str, status: &str) -> Result<()> {
    let conn = db::open()?;
    let now = Utc::now().timestamp();
    let updated = conn.execute(
        "UPDATE sessions SET status=?1, ended_at=?2, last_activity=?2 WHERE id=?3",
        (status, now, id),
    )?;
    if updated == 0 {
        anyhow::bail!("session id not found: {id}");
    }
    Ok(())
}

pub fn end_stale_tty(tty: &str) -> Result<usize> {
    let conn = db::open()?;
    let now = Utc::now().timestamp();
    let n = conn.execute(
        "UPDATE sessions SET status='completed', ended_at=?1 WHERE status='active' AND tty=?2",
        (now, tty),
    )?;
    Ok(n)
}

/// Close session AND print a rich summary block.
/// Captures end_balance (T3 OpenRouter snapshot, best-effort) so we can show $$ diff.
/// Goes to stderr so it doesn't pollute stdout if `ai` is piped.
pub fn end_with_summary(id: &str, status: &str) -> Result<()> {
    let conn = db::open()?;
    let now = Utc::now().timestamp();

    // Snapshot before UPDATE so we can compute diff.
    let row: Option<(i64, Option<i64>, String, String, String, Option<f64>)> = conn
        .query_row(
            "SELECT started_at, ended_at, tier, agent, cwd, start_balance FROM sessions WHERE id=?1",
            [id],
            |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?, r.get(4)?, r.get(5)?)),
        )
        .ok();

    let (started_at, _prev_end, tier, agent, cwd, start_bal) = match row {
        Some(r) => r,
        None => return Err(anyhow!("session id not found: {id}")),
    };

    // Best-effort fetch end_balance for OpenRouter cloud tiers (T3/T5/T7).
    let end_bal: Option<f64> = if tier.starts_with("T3") || tier.starts_with("T5") || tier.starts_with("T7") {
        fetch_balance().ok()
    } else {
        None
    };

    conn.execute(
        "UPDATE sessions SET status=?1, ended_at=?2, last_activity=?2, end_balance=?3 WHERE id=?4",
        (status, now, end_bal, id),
    )?;

    // --- Render summary ---
    let dur_sec = now - started_at;
    let dur_human = humanize(dur_sec);

    eprintln!();
    eprintln!("   {}  session ended", "▸".cyan());
    eprintln!("     {}        {} · {}", "tier".dimmed(), tier.bold(), agent);
    eprintln!("     {}    {}", "duration".dimmed(), dur_human.bold());

    // T1 Claude: best-effort per-session token line from `.claude` transcripts.
    if tier.starts_with("T1") {
        if let Some(line) = crate::tokens::session_summary_line(&cwd, started_at) {
            eprintln!("     {}      {}", "tokens".dimmed(), line.bold());
        }
    }

    eprintln!("     {}         {}", "cwd".dimmed(), cwd.dimmed());

    if let (Some(s), Some(e)) = (start_bal, end_bal) {
        let spent = s - e;
        let spent_str = format!("${:.4}", spent);
        let colored = if spent >= 1.0 {
            spent_str.red().bold()
        } else if spent >= 0.10 {
            spent_str.yellow().bold()
        } else {
            spent_str.green()
        };
        eprintln!(
            "     {}     {}  (balance: ${:.2} → ${:.2})",
            "API cost".dimmed(),
            colored,
            s,
            e
        );
    } else if tier.starts_with("T3") || tier.starts_with("T5") || tier.starts_with("T7") {
        eprintln!(
            "     {}     {} (start_balance not recorded — older session)",
            "API cost".dimmed(),
            "n/a".dimmed()
        );
    }
    eprintln!();

    Ok(())
}

fn fetch_balance() -> Result<f64> {
    let key = std::env::var("OPENROUTER_API_KEY")
        .map_err(|_| anyhow!("OPENROUTER_API_KEY not set"))?;
    let client = reqwest::blocking::Client::builder()
        .timeout(std::time::Duration::from_secs(3))
        .build()?;
    let v: serde_json::Value = client
        .get("https://openrouter.ai/api/v1/credits")
        .bearer_auth(&key)
        .send()?
        .error_for_status()?
        .json()?;
    let total = v["data"]["total_credits"].as_f64().ok_or_else(|| anyhow!("no total_credits"))?;
    let used = v["data"]["total_usage"].as_f64().ok_or_else(|| anyhow!("no total_usage"))?;
    Ok(total - used)
}

fn humanize(sec: i64) -> String {
    if sec < 0 {
        return "0s".to_string();
    }
    let h = sec / 3600;
    let m = (sec % 3600) / 60;
    let s = sec % 60;
    if h > 0 {
        format!("{h}h{m:02}m{s:02}s")
    } else if m > 0 {
        format!("{m}m{s:02}s")
    } else {
        format!("{s}s")
    }
}
