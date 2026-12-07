mod balance;
mod memory_api;
mod db;
mod doctor;
mod focus;
mod history;
mod note;
mod project;
mod recent;
mod remember;
mod search;
mod session;
mod status;
mod todo;
mod tokens;
mod watch;

use clap::{Parser, Subcommand};
use colored::Colorize;

const BANNER: &str = r#"
   █▀▀█ ▀░▀░▀▀█
   █▄▄█ ░▄▀░░█░
   █░░█ ▀░▀░▀▀▀  utility belt for `ai` launcher
"#;

#[derive(Parser)]
#[command(name = "aix", version, about = "ai-tiers utility belt — history, todo, search, status, notes, memory")]
struct Cli {
    #[command(subcommand)]
    command: Command,
}

#[derive(Subcommand)]
enum Command {
    /// Session history — record and replay across terminals
    History {
        #[command(subcommand)]
        action: HistoryAction,
    },
    /// Session lifecycle — invoked by `ai` launcher (internal use)
    Session {
        #[command(subcommand)]
        action: SessionAction,
    },
    /// Todo list — cross-session task tracker
    Todo {
        #[command(subcommand)]
        action: TodoAction,
    },
    /// Quick search in memory (HTTP API)
    #[command(visible_alias = "s")]
    Search {
        query: String,
        #[arg(short, long)]
        project: Option<String>,
        #[arg(short, long, default_value_t = 5)]
        limit: usize,
    },
    /// Status of active ai/agent sessions across terminals
    Status {
        /// Live refresh every 2s
        #[arg(short, long)]
        watch: bool,
        /// Output as JSON for piping into statusbars
        #[arg(short, long)]
        json: bool,
    },
    /// Recommend which terminal deserves your attention right now
    Focus,
    /// Health check: aix install, ai launcher, memory API, deps
    Doctor,
    /// OpenRouter credit balance (T3 cloud usage)
    Balance {
        /// Output as JSON for piping into statusbars
        #[arg(short, long)]
        json: bool,
    },
    /// T1 claude token usage from `.claude` transcripts (per-project hygiene)
    Tokens {
        /// Output as JSON for piping into statusbars
        #[arg(short, long)]
        json: bool,
        /// Window in days (0 = all time)
        #[arg(short, long, default_value_t = 30)]
        days: i64,
        /// Break down per project (ranked by output tokens)
        #[arg(short = 'p', long)]
        by_project: bool,
    },
    /// Quick info on current (or given) project: git, sessions, memories
    Project {
        #[arg(short, long)]
        path: Option<String>,
    },
    /// Watch a process (PID), notify when state changes / dies
    Watch {
        /// PID to watch (use `aix status` to list)
        pid: u32,
        /// Poll interval in seconds (default 3)
        #[arg(short, long, default_value_t = 3)]
        interval: u64,
        /// Send a notification on state change / death
        #[arg(short, long)]
        notify: bool,
        /// Memory API project for notify (default general)
        #[arg(short, long)]
        project: Option<String>,
    },
    /// Save a memory to the memory API (cross-device persistent knowledge)
    Remember {
        /// Content of the memory (≥40 chars per memory API)
        text: String,
        #[arg(short, long, default_value = "general")]
        project: String,
        #[arg(short, long, value_delimiter = ',')]
        tags: Vec<String>,
        /// Importance 4-10 (memory API requires ≥4)
        #[arg(short, long, default_value_t = 4)]
        importance: u8,
    },
    /// List recent memories
    Recent {
        #[arg(short, long, default_value_t = 5)]
        limit: usize,
        #[arg(short, long)]
        project: Option<String>,
    },
    /// Sticky notes — quick capture cross-device via the memory API
    Note {
        #[command(subcommand)]
        action: NoteAction,
    },
}

#[derive(Subcommand)]
enum NoteAction {
    /// Add a new sticky note
    Add {
        content: String,
        #[arg(short, long, default_value = "general")]
        project: String,
        #[arg(short, long, value_delimiter = ',')]
        tags: Vec<String>,
        /// Pin this note (highlights in list)
        #[arg(long)]
        pin: bool,
    },
    /// List notes (default: open). Use --status done|all for others
    List {
        #[arg(short, long, default_value = "open")]
        status: String,
        #[arg(short, long)]
        project: Option<String>,
    },
    /// Mark a note as done by id
    Done { id: i64 },
}

#[derive(Subcommand)]
enum HistoryAction {
    /// List recent sessions
    List {
        #[arg(short, long, default_value_t = 10)]
        last: usize,
    },
    /// Show the recorded row of a session: tier, agent, status, times, cwd (id prefix accepted)
    Show { id: String },
    /// Print resume hint (cd + ai tier) for a session
    Resume { id: String },
}

#[derive(Subcommand)]
enum SessionAction {
    /// Mark a new session as active (called pre-exec by `ai` launcher)
    Start {
        #[arg(long)]
        id: String,
        #[arg(long)]
        tier: String,
        #[arg(long)]
        agent: String,
        #[arg(long)]
        cwd: String,
        #[arg(long)]
        tty: Option<String>,
        #[arg(long)]
        prompt: Option<String>,
        #[arg(long)]
        pid: Option<i64>,
        /// OpenRouter balance snapshot at start (for T3 cost diff at end)
        #[arg(long)]
        start_balance: Option<f64>,
    },
    /// Mark a session as ended (called by `ai` launcher trap on EXIT)
    End {
        id: String,
        #[arg(short, long, default_value = "completed")]
        status: String,
        /// Print a rich end-of-session summary block to stderr
        #[arg(long)]
        summary: bool,
    },
    /// Mark all active sessions on a given tty as completed
    EndStaleTty {
        #[arg(long)]
        tty: String,
    },
}

#[derive(Subcommand)]
enum TodoAction {
    /// Add a new open todo
    Add {
        text: String,
        #[arg(short, long)]
        tag: Option<String>,
    },
    /// List todos (default: only open). Use --all to include completed
    List {
        #[arg(short, long)]
        all: bool,
    },
    /// Mark a todo as done by id
    Done { id: u32 },
    /// Permanently delete all completed todos
    Clear,
}

fn print_banner() {
    println!("{}", BANNER.bright_cyan());
    println!("   {}  {}", "version".dimmed(), env!("CARGO_PKG_VERSION").bold());
    println!();
    println!("   {} commands:", "▸".cyan());
    println!("     {}             quick memory search (alias)", "s <query>".bold());
    println!("     {}             save memory to the memory API", "remember <text>".bold());
    println!("     {}                  recent memories", "recent".bold());
    println!("     {}     sticky notes via the memory API", "note add|list|done".bold());
    println!("     {}     persistent task tracker", "todo add|list|done|clear".bold());
    println!("     {}  ai launcher invocation log", "history list|show|resume".bold());
    println!("     {}   cross-terminal session monitor", "status [--watch|--json]".bold());
    println!("     {}                   smart switch hint (which tty to focus on)", "focus".bold());
    println!("     {}    watch a PID, notify on state change", "watch <pid> [--notify]".bold());
    println!("     {}                  health check (memory API, ai, deps, db)", "doctor".bold());
    println!("     {}             git + sessions + memories for cwd", "project [--path P]".bold());
    println!("     {}                OpenRouter T3 credit balance", "balance [--json]".bold());
    println!("     {}      T1 claude token usage per project", "tokens [-p|--days N]".bold());
    println!();
    println!("   {} run {} for full subcommand details", "▸".cyan(), "aix --help".bold());
    println!();
}

fn main() -> anyhow::Result<()> {
    let args: Vec<String> = std::env::args().collect();
    if args.len() == 1 {
        print_banner();
        return Ok(());
    }
    let cli = Cli::parse();
    match cli.command {
        Command::History { action } => match action {
            HistoryAction::List { last } => history::list(last)?,
            HistoryAction::Show { id } => history::show(&id)?,
            HistoryAction::Resume { id } => history::resume(&id)?,
        },
        Command::Session { action } => match action {
            SessionAction::Start { id, tier, agent, cwd, tty, prompt, pid, start_balance } => {
                session::start(
                    &id, &tier, &agent, &cwd,
                    tty.as_deref(), prompt.as_deref(), pid, start_balance,
                )?;
            }
            SessionAction::End { id, status, summary } => {
                if summary {
                    session::end_with_summary(&id, &status)?;
                } else {
                    session::end(&id, &status)?;
                }
            }
            SessionAction::EndStaleTty { tty } => {
                let n = session::end_stale_tty(&tty)?;
                if n > 0 {
                    eprintln!("# aix: ended {n} stale session(s) on {tty}");
                }
            }
        },
        Command::Todo { action } => match action {
            TodoAction::Add { text, tag } => todo::add(&text, tag.as_deref())?,
            TodoAction::List { all } => todo::list(all)?,
            TodoAction::Done { id } => todo::done(id)?,
            TodoAction::Clear => todo::clear()?,
        },
        Command::Search { query, project, limit } => {
            search::run(&query, project.as_deref(), limit)?;
        }
        Command::Status { watch, json } => status::run(watch, json)?,
        Command::Focus => focus::run()?,
        Command::Doctor => doctor::run()?,
        Command::Balance { json } => balance::run(json)?,
        Command::Tokens { json, days, by_project } => tokens::run(json, days, by_project)?,
        Command::Project { path } => project::run(path.as_deref())?,
        Command::Watch { pid, interval, notify, project } => {
            watch::run(pid, interval, notify, project.as_deref())?;
        }
        Command::Remember { text, project, tags, importance } => {
            remember::run(&text, Some(&project), tags, importance)?;
        }
        Command::Recent { limit, project } => recent::run(limit, project.as_deref())?,
        Command::Note { action } => match action {
            NoteAction::Add { content, project, tags, pin } => {
                note::add(&content, Some(&project), tags, pin)?;
            }
            NoteAction::List { status, project } => note::list(&status, project.as_deref())?,
            NoteAction::Done { id } => note::done(id)?,
        },
    }
    Ok(())
}
