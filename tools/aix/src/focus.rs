use crate::db;
use anyhow::Result;
use chrono::Utc;
use colored::Colorize;
use std::fs;
use std::path::Path;

struct Candidate {
    id: String,
    tier: String,
    agent: String,
    cwd: String,
    tty: Option<String>,
    prompt: Option<String>,
    pid: Option<i64>,
    started_at: i64,
    state: char,
    state_label: &'static str,
}

pub fn run() -> Result<()> {
    let conn = db::open()?;
    let mut stmt = conn.prepare(
        "SELECT id, tier, agent, cwd, tty, prompt, pid, started_at
         FROM sessions WHERE status='active' ORDER BY started_at DESC",
    )?;
    let raw: Vec<(String, String, String, String, Option<String>, Option<String>, Option<i64>, i64)> = stmt
        .query_map([], |r| {
            Ok((
                r.get(0)?,
                r.get(1)?,
                r.get(2)?,
                r.get(3)?,
                r.get(4)?,
                r.get(5)?,
                r.get(6)?,
                r.get(7)?,
            ))
        })?
        .collect::<rusqlite::Result<_>>()?;

    if raw.is_empty() {
        println!("{}", "(no active sessions — nothing to focus on)".dimmed());
        return Ok(());
    }

    let mut alive: Vec<Candidate> = Vec::new();
    for (id, tier, agent, cwd, tty, prompt, pid, started_at) in raw {
        let Some(p) = pid else { continue };
        let (st, label) = read_proc_state(p as u32);
        if st == '\0' {
            continue;
        }
        alive.push(Candidate {
            id,
            tier,
            agent,
            cwd,
            tty,
            prompt,
            pid,
            started_at,
            state: st,
            state_label: label,
        });
    }

    if alive.is_empty() {
        println!("{}", "(no alive sessions — all PIDs gone)".dimmed());
        return Ok(());
    }

    alive.sort_by_key(|c| (priority(c.state), -c.started_at));

    let top = &alive[0];
    let now = Utc::now().timestamp();
    let age = fmt_age(now - top.started_at);

    println!(
        "{}  go to {}",
        "▸".bright_cyan().bold(),
        top.tty
            .as_deref()
            .unwrap_or("(no tty)")
            .bright_yellow()
            .bold()
    );
    println!(
        "    {} {}  {} {}  {} {}  pid={}",
        top.tier.bold(),
        top.agent.purple(),
        "·".dimmed(),
        top.state_label.color(state_color(top.state)),
        "·".dimmed(),
        age.dimmed(),
        top.pid.unwrap_or(0)
    );
    println!("    {}", shorten_cwd(&top.cwd).dimmed());
    if let Some(p) = &top.prompt {
        let preview: String = p.chars().take(80).collect();
        println!("    {} {}", "prompt:".dimmed(), preview);
    }
    let _ = top.id.clone();

    if alive.len() > 1 {
        println!();
        let others = alive.len() - 1;
        let working_cnt = alive[1..].iter().filter(|c| matches!(c.state, 'R')).count();
        let sleeping_cnt = alive[1..].iter().filter(|c| matches!(c.state, 'S' | 'I')).count();
        println!(
            "    {} {} other active: {} working, {} sleeping",
            "·".dimmed(),
            others,
            working_cnt.to_string().green(),
            sleeping_cnt.to_string().yellow()
        );
    }

    Ok(())
}

fn read_proc_state(pid: u32) -> (char, &'static str) {
    let path = format!("/proc/{pid}/stat");
    if !Path::new(&path).exists() {
        return ('\0', "dead");
    }
    let Ok(content) = fs::read_to_string(&path) else {
        return ('\0', "dead");
    };
    let close = content.rfind(')');
    let tail = match close {
        Some(idx) => &content[idx + 1..],
        None => &content,
    };
    let parts: Vec<&str> = tail.split_whitespace().collect();
    let state_str = parts.first().copied().unwrap_or("?");
    let st = state_str.chars().next().unwrap_or('?');
    let label = match st {
        'R' => "working",
        'S' => "awaiting (sleep)",
        'I' => "idle",
        'D' => "disk-wait",
        'T' => "stopped",
        'Z' => "zombie",
        _ => "unknown",
    };
    (st, label)
}

fn priority(state: char) -> u8 {
    match state {
        'S' => 0,
        'I' => 1,
        'R' => 2,
        'D' => 3,
        _ => 4,
    }
}

fn state_color(state: char) -> &'static str {
    match state {
        'R' => "green",
        'S' => "yellow",
        'I' => "cyan",
        _ => "red",
    }
}

fn fmt_age(secs: i64) -> String {
    if secs < 60 {
        format!("{secs}s")
    } else if secs < 3600 {
        format!("{}m{}s", secs / 60, secs % 60)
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
