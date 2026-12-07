use crate::memory_api;
use anyhow::Result;
use colored::Colorize;
use std::fs;
use std::path::Path;
use std::time::{Duration, Instant};

pub fn run(pid: u32, interval_secs: u64, notify: bool, project: Option<&str>) -> Result<()> {
    let started = Instant::now();
    println!(
        "{} watching pid={}  poll={}s  notify={}",
        "▸".cyan(),
        pid.to_string().bold(),
        interval_secs,
        if notify { "notification".green() } else { "off".dimmed() }
    );

    if !proc_exists(pid) {
        println!("{} pid {pid} does not exist", "✗".red());
        return Ok(());
    }

    let initial_state = read_state(pid);
    println!(
        "  initial state: {} ({})",
        format!("{}", initial_state.0).bold(),
        initial_state.1
    );
    println!("  press Ctrl+C to stop");
    println!();

    let mut last_state = initial_state.0;
    let mut last_announce = Instant::now();
    let announce_interval = Duration::from_secs(60);

    loop {
        std::thread::sleep(Duration::from_secs(interval_secs));

        if !proc_exists(pid) {
            let msg = format!(
                "pid {pid} ended after {}s",
                started.elapsed().as_secs()
            );
            println!("{} {}", "●".red(), msg);
            if notify {
                send_notify(&format!("aix watch: {msg}"), project, true)?;
            }
            return Ok(());
        }

        let (state, label) = read_state(pid);
        if state != last_state {
            let line = format!(
                "{} state {} → {} ({})",
                "●".yellow(),
                last_state,
                state,
                label
            );
            println!("{line}");
            if notify
                && matches!(state, 'S' | 'I' | 'T')
                && !matches!(last_state, 'S' | 'I' | 'T')
            {
                send_notify(
                    &format!("aix watch: pid {pid} now {label} (was {})", state_label(last_state)),
                    project,
                    false,
                )?;
            }
            last_state = state;
            last_announce = Instant::now();
        } else if last_announce.elapsed() >= announce_interval {
            println!(
                "  {} still {} ({}) — {}s elapsed",
                "·".dimmed(),
                state,
                label,
                started.elapsed().as_secs()
            );
            last_announce = Instant::now();
        }
    }
}

fn proc_exists(pid: u32) -> bool {
    Path::new(&format!("/proc/{pid}")).exists()
}

fn read_state(pid: u32) -> (char, &'static str) {
    let path = format!("/proc/{pid}/stat");
    let Ok(content) = fs::read_to_string(&path) else {
        return ('?', "unknown");
    };
    let tail = match content.rfind(')') {
        Some(i) => &content[i + 1..],
        None => &content,
    };
    let s = tail
        .split_whitespace()
        .next()
        .and_then(|x| x.chars().next())
        .unwrap_or('?');
    (s, state_label(s))
}

fn state_label(s: char) -> &'static str {
    match s {
        'R' => "running",
        'S' => "sleeping",
        'I' => "idle",
        'D' => "disk-wait",
        'T' => "stopped",
        'Z' => "zombie",
        _ => "unknown",
    }
}

fn send_notify(message: &str, project: Option<&str>, urgent: bool) -> Result<()> {
    if let Err(e) = memory_api::notify(message, project, urgent) {
        eprintln!("{} notify failed: {}", "⚠".yellow(), e);
    }
    Ok(())
}
