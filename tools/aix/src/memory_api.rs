fn configured_value(primary: &str, deprecated: &str) -> Option<String> {
    std::env::var(primary).ok().filter(|value| !value.is_empty())
        .or_else(|| std::env::var(deprecated).ok().filter(|value| !value.is_empty()))
}

use anyhow::{Context, Result};
use serde_json::{json, Value};

pub fn optional_api_url() -> Option<String> {
    configured_value("AI_MEMORY_API_URL", "CUGET_API_URL")
        .map(|url| url.trim_end_matches('/').to_string())
}

pub fn api_url() -> Result<String> {
    optional_api_url().ok_or_else(|| anyhow::anyhow!("AI_MEMORY_API_URL is not set"))
}

/// No default: the key is a secret and must not live in the repo or the binary.
/// Set it in the environment or an optional configured env_file.
pub fn api_key() -> Result<String> {
    configured_value("AI_MEMORY_API_KEY", "CUGET_API_KEY")
        .ok_or_else(|| anyhow::anyhow!("Set AI_MEMORY_API_KEY in the environment"))
}

pub fn device() -> String {
    std::env::var("AIX_DEVICE").unwrap_or_else(|_| {
        hostname::get()
            .ok()
            .and_then(|h| h.to_str().map(String::from))
            .unwrap_or_else(|| "aix-cli".to_string())
    })
}

fn client() -> Result<reqwest::blocking::Client> {
    let c = reqwest::blocking::Client::builder()
        .timeout(std::time::Duration::from_secs(10))
        .build()?;
    Ok(c)
}

/// GET with the key in the `X-API-Key` header, never in the URL: reqwest and anyhow print the URL on a
/// network error, and a key in the query string landed in the terminal (0.13.1). A non-2xx answer is an
/// error, not an empty list: a 401 used to read as "no recent memories".
fn get_json(url: &str) -> Result<Value> {
    let resp = client()?
        .get(url)
        .header("X-API-Key", api_key()?)
        .send()
        .with_context(|| format!("GET {url}"))?;
    let status = resp.status();
    if !status.is_success() {
        anyhow::bail!("memory API {status}: {}", resp.text().unwrap_or_default());
    }
    resp.json().with_context(|| format!("decode {url}"))
}

pub fn memory_add(
    content: &str,
    project: Option<&str>,
    tags: &[String],
    importance: u8,
) -> Result<i64> {
    let url = format!("{}/memory/add", api_url()?);
    let body = json!({
        "content": content,
        "tags": tags,
        "project": project.unwrap_or("general"),
        "source": device(),
        "importance": importance,
        "api_key": api_key()?,
    });
    let resp = client()?
        .post(&url)
        .json(&body)
        .send()
        .with_context(|| format!("POST {url}"))?;
    let status = resp.status();
    let v: Value = resp.json().context("decode /memory/add response")?;
    if !status.is_success() {
        anyhow::bail!("memory API {status}: {}", v);
    }
    if v.get("ok").and_then(|x| x.as_bool()) == Some(false) {
        let reason = v.get("reason").and_then(|x| x.as_str()).unwrap_or("unknown");
        let detail = v.get("detail").and_then(|x| x.as_str()).unwrap_or("");
        anyhow::bail!("memory rejected ({reason}): {detail}");
    }
    Ok(v.get("id").and_then(|x| x.as_i64()).unwrap_or(0))
}

pub fn memory_recent(limit: usize, project: Option<&str>) -> Result<Vec<Value>> {
    let mut url = format!("{}/memory/recent?limit={}", api_url()?, limit);
    if let Some(p) = project {
        url.push_str(&format!("&project={}", urlencoding::encode(p)));
    }
    let v = get_json(&url)?;
    Ok(v.get("results")
        .and_then(|x| x.as_array())
        .cloned()
        .unwrap_or_default())
}

pub fn note_add(content: &str, project: Option<&str>, tags: &[String], pinned: bool) -> Result<i64> {
    let url = format!("{}/notes/add", api_url()?);
    let body = json!({
        "content": content,
        "project": project.unwrap_or("general"),
        "category": "idea",
        "tags": tags,
        "pinned": pinned,
        "source": device(),
        "api_key": api_key()?,
    });
    let resp = client()?
        .post(&url)
        .json(&body)
        .send()
        .with_context(|| format!("POST {url}"))?;
    let status = resp.status();
    let v: Value = resp.json().context("decode /notes/add")?;
    if !status.is_success() {
        anyhow::bail!("memory API {status}: {}", v);
    }
    let id = v
        .get("note")
        .and_then(|n| n.get("id"))
        .and_then(|x| x.as_i64())
        .or_else(|| v.get("id").and_then(|x| x.as_i64()))
        .unwrap_or(0);
    Ok(id)
}

pub fn notes_list(status: &str, project: Option<&str>) -> Result<Vec<Value>> {
    let mut url = format!("{}/notes/list?status={}", api_url()?, urlencoding::encode(status));
    if let Some(p) = project {
        url.push_str(&format!("&project={}", urlencoding::encode(p)));
    }
    let v = get_json(&url)?;
    Ok(v.get("notes")
        .or_else(|| v.get("results"))
        .and_then(|x| x.as_array())
        .cloned()
        .unwrap_or_default())
}

pub fn notify(message: &str, project: Option<&str>, urgent: bool) -> Result<()> {
    let url = format!("{}/sprint/notify", api_url()?);
    let body = json!({
        "message": message,
        "project": project.unwrap_or("general"),
        "urgent": urgent,
        "api_key": api_key()?,
    });
    let resp = client()?
        .post(&url)
        .json(&body)
        .send()
        .with_context(|| format!("POST {url}"))?;
    if !resp.status().is_success() {
        anyhow::bail!("notify failed {}: {}", resp.status(), resp.text().unwrap_or_default());
    }
    Ok(())
}

pub fn note_resolve(note_id: i64, status: &str) -> Result<()> {
    let url = format!("{}/notes/resolve", api_url()?);
    let body = json!({
        "note_id": note_id,
        "status": status,
        "api_key": api_key()?,
    });
    let resp = client()?
        .post(&url)
        .json(&body)
        .send()
        .with_context(|| format!("POST {url}"))?;
    if !resp.status().is_success() {
        anyhow::bail!("memory API {}: {}", resp.status(), resp.text().unwrap_or_default());
    }
    Ok(())
}
