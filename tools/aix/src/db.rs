use anyhow::{Context, Result};
use rusqlite::Connection;
use std::path::PathBuf;

pub fn db_path() -> Result<PathBuf> {
    let home = std::env::var("HOME").context("HOME not set")?;
    let dir = PathBuf::from(home).join(".local/share/ai-tiers");
    std::fs::create_dir_all(&dir).context("create ai-tiers data dir")?;
    Ok(dir.join("history.db"))
}

pub fn open() -> Result<Connection> {
    let path = db_path()?;
    let conn = Connection::open(&path).with_context(|| format!("open {}", path.display()))?;
    conn.pragma_update(None, "journal_mode", "WAL")?;
    conn.pragma_update(None, "foreign_keys", "ON")?;
    init_schema(&conn)?;
    migrate(&conn)?;
    Ok(conn)
}

fn init_schema(conn: &Connection) -> Result<()> {
    conn.execute_batch(
        r#"
        CREATE TABLE IF NOT EXISTS sessions (
            id            TEXT PRIMARY KEY,
            started_at    INTEGER NOT NULL,
            ended_at      INTEGER,
            tier          TEXT NOT NULL,
            agent         TEXT NOT NULL,
            cwd           TEXT NOT NULL,
            tty           TEXT,
            prompt        TEXT,
            status        TEXT NOT NULL DEFAULT 'active',
            last_activity INTEGER NOT NULL
        );

        CREATE INDEX IF NOT EXISTS idx_sessions_started ON sessions(started_at DESC);
        CREATE INDEX IF NOT EXISTS idx_sessions_status_tty ON sessions(status, tty);
        CREATE INDEX IF NOT EXISTS idx_sessions_status_activity ON sessions(status, last_activity);

        CREATE TABLE IF NOT EXISTS todos (
            id           INTEGER PRIMARY KEY AUTOINCREMENT,
            text         TEXT NOT NULL,
            tag          TEXT,
            status       TEXT NOT NULL DEFAULT 'open',
            created_at   INTEGER NOT NULL,
            completed_at INTEGER
        );

        CREATE INDEX IF NOT EXISTS idx_todos_status ON todos(status, created_at);
        "#,
    )?;
    Ok(())
}

fn migrate(conn: &Connection) -> Result<()> {
    let version: i64 = conn
        .query_row("SELECT user_version FROM pragma_user_version", [], |r| r.get(0))
        .unwrap_or(0);

    if version < 2 {
        let _ = conn.execute("ALTER TABLE sessions ADD COLUMN pid INTEGER", []);
        conn.pragma_update(None, "user_version", 2)?;
    }
    if version < 3 {
        let _ = conn.execute("ALTER TABLE sessions ADD COLUMN start_balance REAL", []);
        let _ = conn.execute("ALTER TABLE sessions ADD COLUMN end_balance REAL", []);
        conn.pragma_update(None, "user_version", 3)?;
    }
    Ok(())
}

/// `<text>%` for `LIKE ?  ESCAPE '\'`, with the wildcards inside the text escaped. Session ids are
/// `<epoch>_<pid>_<rand>` and paths hold `_` too: unescaped, `_` matched any character (0.13.1).
pub fn like_prefix(text: &str) -> String {
    let mut out = String::with_capacity(text.len() + 1);
    for c in text.chars() {
        if matches!(c, '\\' | '%' | '_') {
            out.push('\\');
        }
        out.push(c);
    }
    out.push('%');
    out
}

/// First 22 characters of a session id for the list views. By characters, not bytes: a byte slice
/// panicked on an id with a multi-byte character across byte 22 (0.13.1).
pub fn short_id(id: &str) -> String {
    id.chars().take(22).collect()
}

#[cfg(test)]
mod tests {
    use super::{like_prefix, short_id};
    use rusqlite::Connection;

    #[test]
    fn like_prefix_escapes_wildcards() {
        assert_eq!(like_prefix("ab_c"), "ab\\_c%");
        assert_eq!(like_prefix("50%/x\\y"), "50\\%/x\\\\y%");
    }

    #[test]
    fn underscore_in_a_prefix_matches_only_itself() {
        let conn = Connection::open_in_memory().unwrap();
        conn.execute_batch("CREATE TABLE s (id TEXT); INSERT INTO s VALUES ('abXcd'), ('ab_cd');").unwrap();
        let hits: Vec<String> = conn
            .prepare("SELECT id FROM s WHERE id LIKE ?1 ESCAPE '\\'")
            .unwrap()
            .query_map([like_prefix("ab_c")], |r| r.get(0))
            .unwrap()
            .collect::<rusqlite::Result<_>>()
            .unwrap();
        assert_eq!(hits, vec!["ab_cd".to_string()]);
    }

    #[test]
    fn short_id_cuts_on_characters() {
        assert_eq!(short_id("aaaaaaaaaaaaaaaaaaaaaéøλβ-long"), "aaaaaaaaaaaaaaaaaaaaaé");
        assert_eq!(short_id("short"), "short");
    }
}
