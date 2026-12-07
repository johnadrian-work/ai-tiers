use crate::db;
use anyhow::Result;
use chrono::{Local, TimeZone, Utc};
use colored::Colorize;
use rusqlite::params;

pub fn add(text: &str, tag: Option<&str>) -> Result<()> {
    let conn = db::open()?;
    let now = Utc::now().timestamp();
    conn.execute(
        "INSERT INTO todos (text, tag, status, created_at) VALUES (?1, ?2, 'open', ?3)",
        params![text, tag, now],
    )?;
    let id: i64 = conn.last_insert_rowid();
    println!(
        "  {} {}{} {}",
        "[ ]".dimmed(),
        "#".dimmed(),
        id.to_string().cyan(),
        text
    );
    if let Some(t) = tag {
        println!("       {} {}", "tag:".dimmed(), t.yellow());
    }
    Ok(())
}

pub fn list(all: bool) -> Result<()> {
    let conn = db::open()?;
    let sql = if all {
        "SELECT id, text, tag, status, created_at, completed_at FROM todos
         ORDER BY status='done', created_at"
    } else {
        "SELECT id, text, tag, status, created_at, completed_at FROM todos
         WHERE status='open' ORDER BY created_at"
    };
    let mut stmt = conn.prepare(sql)?;
    let rows: Vec<(i64, String, Option<String>, String, i64, Option<i64>)> = stmt
        .query_map([], |r| {
            Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?, r.get(4)?, r.get(5)?))
        })?
        .collect::<rusqlite::Result<_>>()?;

    if rows.is_empty() {
        println!(
            "{}",
            if all {
                "(no todos yet)".dimmed()
            } else {
                "(no open todos — inbox zero)".dimmed()
            }
        );
        return Ok(());
    }

    for (id, text, tag, status, created_at, completed_at) in rows {
        let mark = if status == "done" {
            "[x]".green()
        } else {
            "[ ]".dimmed()
        };
        let id_str = format!("#{id}").cyan();
        let date = fmt_date(created_at);
        let text_styled = if status == "done" {
            text.dimmed().strikethrough()
        } else {
            text.normal()
        };
        let tag_part = tag
            .as_deref()
            .map(|t| format!(" {}", format!("·{t}").yellow()))
            .unwrap_or_default();
        let done_part = completed_at
            .filter(|_| status == "done")
            .map(|c| format!("  {}", format!("✓ {}", fmt_date(c)).green().dimmed()))
            .unwrap_or_default();
        println!("  {mark} {id_str:<5}  {text_styled}{tag_part}    {}{done_part}", date.dimmed());
    }
    Ok(())
}

pub fn done(id: u32) -> Result<()> {
    let conn = db::open()?;
    let now = Utc::now().timestamp();
    let n = conn.execute(
        "UPDATE todos SET status='done', completed_at=?1 WHERE id=?2 AND status='open'",
        params![now, id as i64],
    )?;
    if n == 0 {
        anyhow::bail!("no open todo with id {id}");
    }
    let text: String = conn.query_row(
        "SELECT text FROM todos WHERE id=?1",
        params![id as i64],
        |r| r.get(0),
    )?;
    println!(
        "  {} {}{} {}",
        "[x]".green(),
        "#".dimmed(),
        id.to_string().cyan(),
        text.dimmed().strikethrough()
    );
    Ok(())
}

pub fn clear() -> Result<()> {
    let conn = db::open()?;
    let n = conn.execute("DELETE FROM todos WHERE status='done'", [])?;
    println!("{} {} completed todo(s)", "cleared".green(), n);
    Ok(())
}

fn fmt_date(ts: i64) -> String {
    Local
        .timestamp_opt(ts, 0)
        .single()
        .map(|dt| dt.format("%Y-%m-%d").to_string())
        .unwrap_or_else(|| ts.to_string())
}
