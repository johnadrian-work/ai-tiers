use crate::{memory_api, db};
use anyhow::Result;
use colored::Colorize;
use std::path::Path;
use std::process::Command;
use std::time::Instant;
use std::sync::atomic::{AtomicBool, Ordering};
static FAILED: AtomicBool = AtomicBool::new(false);

pub fn run() -> Result<()> {
    println!("{} aix doctor", "▸".bright_cyan().bold());
    println!();

    check_aix_binary();
    check_ai_launcher();
    check_rust_toolchain();
    check_sqlite_db();
    check_memory_api();
    check_memory_api_key();
    check_dependencies();

    println!();
    println!("{} done", "▸".bright_cyan());
    if FAILED.load(Ordering::Relaxed) { anyhow::bail!("Required doctor checks failed"); }
    Ok(())
}

fn check_aix_binary() {
    let exp = format!("{}/.local/bin/aix", home());
    let installed = Path::new(&exp).exists();
    let me = std::env::current_exe()
        .ok()
        .and_then(|p| p.to_str().map(String::from))
        .unwrap_or_else(|| "?".into());
    print_check(
        installed,
        "aix installed",
        &format!("{} (running from: {})", exp.dimmed(), me.dimmed()),
    );
}

fn check_ai_launcher() {
    let path = format!("{}/.local/bin/ai", home());
    let ok = Path::new(&path).exists();
    let detail = if ok {
        match std::fs::read_link(&path) {
            Ok(target) => format!("→ {}", target.display()),
            Err(_) => "(not a symlink)".to_string(),
        }
    } else {
        "missing".to_string()
    };
    print_check(ok, "ai launcher symlink", &detail);
}

fn check_rust_toolchain() {
    let cargo = Command::new("cargo").arg("--version").output();
    let ok = matches!(&cargo, Ok(o) if o.status.success());
    let detail = cargo
        .ok()
        .and_then(|o| String::from_utf8(o.stdout).ok())
        .map(|s| s.trim().to_string())
        .unwrap_or_else(|| "not found".to_string());
    print_check(ok, "rust toolchain", &detail);
}

fn check_sqlite_db() {
    let path = db::db_path().ok();
    let exists = path.as_ref().map(|p| p.exists()).unwrap_or(false);
    let detail = match (&path, exists) {
        (Some(p), true) => {
            let size = std::fs::metadata(p).map(|m| m.len()).unwrap_or(0);
            format!("{} ({} bytes)", p.display().to_string().dimmed(), size)
        }
        (Some(p), false) => format!("{} (not yet created)", p.display().to_string().dimmed()),
        _ => "path unknown".into(),
    };
    let mut conn_ok = false;
    let mut conn_detail = detail.clone();
    if let Ok(conn) = db::open() {
        if let Ok(n) = conn.query_row::<i64, _, _>("SELECT COUNT(*) FROM sessions", [], |r| r.get(0)) {
            let todos: i64 = conn
                .query_row("SELECT COUNT(*) FROM todos", [], |r| r.get(0))
                .unwrap_or(0);
            conn_detail = format!("{} · {} sessions · {} todos", conn_detail, n, todos);
            conn_ok = true;
        }
    }
    print_check(conn_ok, "sqlite db", &conn_detail);
}

fn check_memory_api() {
    if memory_api::optional_api_url().is_none() { println!("  SKIP memory API: AI_MEMORY_API_URL is not configured"); return; }
    let url = format!("{}/health", memory_api::optional_api_url().unwrap());
    let started = Instant::now();
    let client = match reqwest::blocking::Client::builder()
        .timeout(std::time::Duration::from_secs(3))
        .build()
    {
        Ok(c) => c,
        Err(_) => {
            print_check(false, "memory API", "client build failed");
            return;
        }
    };
    let resp = client.get(&url).send();
    let elapsed = started.elapsed();
    match resp {
        Ok(r) if r.status().is_success() => {
            print_check(
                true,
                "memory API",
                &format!("{} · {}ms", url.dimmed(), elapsed.as_millis()),
            );
        }
        Ok(r) => print_check(false, "memory API", &format!("HTTP {} from {}", r.status(), url)),
        Err(e) => print_check(false, "memory API", &format!("{e} ({url})")),
    }
}

/// The key has no default since 0.13.0 (it was hardcoded in the binary): say so before a write fails.
fn check_memory_api_key() {
    if memory_api::optional_api_url().is_none() { return; }
    let set = memory_api::api_key().is_ok();
    let detail = if set { "Memory API key configured" } else { "Set AI_MEMORY_API_KEY in the environment" };
    print_check(set, "memory API key", detail);
}

fn check_dependencies() {
    for (name, opt_required) in [
        ("claude", true),
        ("agy", true),
        ("opencode", true),
        ("git", true),
        ("curl", false),
        ("python3", false),
    ] {
        let exists = which(name);
        if !opt_required && !exists {
            continue;
        }
        let detail = if exists {
            String::from("in PATH")
        } else {
            String::from("not in PATH")
        };
        print_check(exists, &format!("dep: {name}"), &detail);
    }
}

fn print_check(ok: bool, name: &str, detail: &str) {
    if !ok { FAILED.store(true, Ordering::Relaxed); }
    let icon = if ok { "●".green() } else { "●".red() };
    println!("  {icon} {:<26}  {}", name.bold(), detail);
}

fn home() -> String {
    std::env::var("HOME").unwrap_or_else(|_| "/".into())
}

fn which(cmd: &str) -> bool {
    Command::new("sh")
        .arg("-c")
        .arg(format!("command -v {cmd} >/dev/null 2>&1"))
        .status()
        .map(|s| s.success())
        .unwrap_or(false)
}
