use anyhow::{anyhow, Result};
use colored::Colorize;
use serde::Deserialize;

#[derive(Deserialize)]
struct CreditsResp {
    data: CreditsData,
}

#[derive(Deserialize)]
struct CreditsData {
    total_credits: f64,
    total_usage: f64,
}

pub fn run(json_out: bool) -> Result<()> {
    let key = std::env::var("OPENROUTER_API_KEY")
        .map_err(|_| anyhow!("Set OPENROUTER_API_KEY in the environment"))?;

    let client = reqwest::blocking::Client::builder()
        .timeout(std::time::Duration::from_secs(5))
        .build()?;

    let resp: CreditsResp = client
        .get("https://openrouter.ai/api/v1/credits")
        .bearer_auth(&key)
        .send()?
        .error_for_status()?
        .json()?;

    let total = resp.data.total_credits;
    let used = resp.data.total_usage;
    let remaining = total - used;
    let pct_used = if total > 0.0 { used / total * 100.0 } else { 0.0 };

    if json_out {
        println!(
            "{{\"total_credits\":{:.4},\"total_usage\":{:.4},\"remaining\":{:.4},\"pct_used\":{:.2}}}",
            total, used, remaining, pct_used
        );
        return Ok(());
    }

    let remaining_str = format!("${:.2}", remaining);
    let colored_remaining = if remaining < 5.0 {
        remaining_str.red().bold()
    } else if remaining < 20.0 {
        remaining_str.yellow().bold()
    } else {
        remaining_str.green().bold()
    };

    println!();
    println!("   {}  OpenRouter (T3 cloud)", "▸".cyan());
    println!("     {}      {}", "remaining".dimmed(), colored_remaining);
    println!("     {}         ${:.2}", "used".dimmed(), used);
    println!("     {}        ${:.2}  ({:.1}% used)", "total".dimmed(), total, pct_used);
    println!();
    Ok(())
}
