use crate::memory_api;
use anyhow::Result;
use colored::Colorize;

pub fn run(content: &str, project: Option<&str>, tags: Vec<String>, importance: u8) -> Result<()> {
    if content.chars().count() < 40 {
        anyhow::bail!(
            "content must be ≥40 chars (memory API requirement). Got {} chars: '{}'",
            content.chars().count(),
            content
        );
    }
    let imp = importance.clamp(1, 10);
    if imp < 4 {
        eprintln!(
            "{} importance {} → bumped to 4 (memory API requires ≥4)",
            "⚠".yellow(),
            imp
        );
    }
    let imp = imp.max(4);
    let id = memory_api::memory_add(content, project, &tags, imp)?;
    println!(
        "{} saved memory  {} {}  ★{}  {}",
        "✓".green(),
        "#".dimmed(),
        id.to_string().cyan(),
        imp,
        project.unwrap_or("general").purple()
    );
    if !tags.is_empty() {
        println!("    {} {}", "tags:".dimmed(), tags.join(", ").yellow());
    }
    Ok(())
}
