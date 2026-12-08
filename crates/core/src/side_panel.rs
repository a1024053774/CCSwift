//! The panel beside Claude's window (`sidebar/`, macOS), as seen from here: whether it is folded,
//! which the panel and the app can both change, and the Claude Code mod that reports plan usage
//! with each answer (`mods/ccswift-usage`).

use crate::fsx;
use crate::paths::Paths;
use crate::retention::parse_version;
use anyhow::{bail, Context, Result};
use serde_json::{json, Map, Value};
use std::fs;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};

const MOD: &str = "ccswift-usage@ccswift";
const MARKETPLACE: &str = "ccswift";
const REPOSITORY: &str = "a1024053774/CCSwift";

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct Status {
    pub folded: bool,
    /// The usage mod is installed and on, in Claude Code's user settings.
    pub usage_mod: bool,
}

pub fn status(paths: &Paths) -> Status {
    Status {
        folded: own(paths).get("collapsed").and_then(Value::as_bool).unwrap_or(false),
        usage_mod: claude_settings(paths)["enabledPlugins"][MOD].as_bool().unwrap_or(false),
    }
}

/// Fold the panel to its narrow rail, or open it up. The panel watches the file.
pub fn set_folded(paths: &Paths, folded: bool) -> Result<()> {
    let mut own = own(paths);
    own.insert("collapsed".into(), json!(folded));
    fsx::create_private_dir_all(&paths.state_dir)?;
    fsx::atomic_write(&paths.side_panel(), &serde_json::to_vec(&own)?, None, false)?;
    Ok(())
}

/// Install or uninstall the usage mod, with Claude Code's own command. Sessions opened later follow.
pub fn set_usage_mod(paths: &Paths, on: bool) -> Result<()> {
    let claude = claude_code(paths).context("Claude Code was not found; open a Code session in Claude once")?;
    if !on {
        return plugin(&claude, &["uninstall", MOD]);
    }
    // One added by hand, say from a copy of the source, stays.
    if claude_settings(paths)["extraKnownMarketplaces"][MARKETPLACE].is_null() {
        plugin(&claude, &["marketplace", "add", REPOSITORY])?;
    }
    plugin(&claude, &["install", MOD])
}

fn own(paths: &Paths) -> Map<String, Value> {
    match fsx::read_json(&paths.side_panel(), 64 * 1024) {
        Ok(Value::Object(own)) => own,
        _ => Map::new(),
    }
}

fn claude_settings(paths: &Paths) -> Value {
    fsx::read_json(&paths.claude_settings, 4 * 1024 * 1024).unwrap_or_default()
}

fn plugin(claude: &Path, arguments: &[&str]) -> Result<()> {
    let out = Command::new(claude)
        .arg("plugin")
        .args(arguments)
        .stdin(Stdio::null())
        .output()
        .with_context(|| format!("running {}", claude.display()))?;
    if !out.status.success() {
        let said = [out.stderr, out.stdout].map(|s| String::from_utf8_lossy(&s).trim().to_string());
        bail!("claude plugin {}: {}", arguments[0], said.join("\n").trim());
    }
    Ok(())
}

/// The newest Claude Code that Desktop brought along
/// (`<user data>/claude-code/<version>/<build>/claude.app`), else one installed on its own.
fn claude_code(paths: &Paths) -> Option<PathBuf> {
    let inside = |dir: &Path| -> Vec<PathBuf> {
        fs::read_dir(dir).into_iter().flatten().flatten().map(|e| e.path()).filter(|p| p.is_dir()).collect()
    };
    let version = |dir: &Path| parse_version(dir.file_name()?.to_str()?);
    let mut versions: Vec<_> = inside(&paths.user_data.join("claude-code"))
        .into_iter()
        .filter_map(|dir| Some((version(&dir)?, dir)))
        .collect();
    versions.sort();
    let brought = versions.into_iter().rev().flat_map(|(_, dir)| {
        let mut builds = inside(&dir);
        builds.push(dir);
        builds.into_iter().map(|b| b.join("claude.app/Contents/MacOS/claude"))
    });
    let home = paths.claude_json.parent().map(|home| home.join(".local/bin/claude"));
    let own = ["/opt/homebrew/bin/claude", "/usr/local/bin/claude"].map(PathBuf::from);
    brought.chain(home).chain(own).find(|p| p.is_file())
}

#[cfg(all(test, unix))]
mod tests {
    use super::*;
    use std::os::unix::fs::PermissionsExt as _;

    struct Mac {
        tmp: tempfile::TempDir,
        paths: Paths,
    }

    impl Mac {
        fn new() -> Mac {
            let tmp = tempfile::tempdir().unwrap();
            let mut paths = Paths::new(tmp.path().join("Claude"), tmp.path().join("state"));
            paths.claude_json = tmp.path().join(".claude.json");
            paths.claude_settings = tmp.path().join("settings.json");
            Mac { tmp, paths }
        }

        /// A Claude Code that notes what it was asked, under its version.
        fn claude(&self, version: &str, exit: i32) {
            let dir = self.paths.user_data.join("claude-code").join(version).join("b1/claude.app/Contents/MacOS");
            fs::create_dir_all(&dir).unwrap();
            let asked = self.tmp.path().join("asked");
            let script = format!(
                "#!/bin/sh\necho \"{version} $*\" >> \"{}\"\necho no network >&2\nexit {exit}\n",
                asked.display()
            );
            fs::write(dir.join("claude"), script).unwrap();
            fs::set_permissions(dir.join("claude"), fs::Permissions::from_mode(0o755)).unwrap();
        }

        fn asked(&self) -> Vec<String> {
            let text = fs::read_to_string(self.tmp.path().join("asked")).unwrap_or_default();
            text.lines().map(str::to_string).collect()
        }
    }

    #[test]
    fn folding_keeps_what_else_the_panel_remembers() {
        let mac = Mac::new();
        assert!(!status(&mac.paths).folded);
        set_folded(&mac.paths, true).unwrap();
        assert!(status(&mac.paths).folded);
        fs::write(mac.paths.side_panel(), r#"{"width":412.5,"collapsed":true}"#).unwrap();
        set_folded(&mac.paths, false).unwrap();
        let kept: Value = serde_json::from_slice(&fs::read(mac.paths.side_panel()).unwrap()).unwrap();
        assert_eq!(kept, json!({ "width": 412.5, "collapsed": false }));
    }

    #[test]
    fn the_usage_mod_is_installed_with_the_newest_claude_code() {
        let mac = Mac::new();
        mac.claude("2.1.99", 0);
        mac.claude("2.1.335", 0);
        set_usage_mod(&mac.paths, true).unwrap();
        let add = "2.1.335 plugin marketplace add a1024053774/CCSwift";
        let install = "2.1.335 plugin install ccswift-usage@ccswift";
        assert_eq!(mac.asked(), [add, install]);
        // The marketplace is known by now, or was added by hand from somewhere else.
        let known = json!({
            "extraKnownMarketplaces": { "ccswift": { "source": { "source": "directory", "path": "/src" } } },
            "enabledPlugins": { "ccswift-usage@ccswift": true },
        });
        fs::write(&mac.paths.claude_settings, known.to_string()).unwrap();
        assert!(status(&mac.paths).usage_mod);
        set_usage_mod(&mac.paths, true).unwrap();
        set_usage_mod(&mac.paths, false).unwrap();
        assert_eq!(mac.asked()[2..], [install, "2.1.335 plugin uninstall ccswift-usage@ccswift"]);
    }

    #[test]
    fn a_mod_that_is_off_or_missing_is_not_installed_and_a_failure_is_told() {
        let mac = Mac::new();
        assert!(!status(&mac.paths).usage_mod);
        fs::write(&mac.paths.claude_settings, r#"{"enabledPlugins":{"ccswift-usage@ccswift":false}}"#).unwrap();
        assert!(!status(&mac.paths).usage_mod);
        mac.claude("2.1.335", 1);
        let error = format!("{:#}", set_usage_mod(&mac.paths, true).unwrap_err());
        assert!(error.contains("no network"), "{error}");
        assert_eq!(mac.asked().len(), 1, "nothing is installed once adding the source failed");
    }
}
