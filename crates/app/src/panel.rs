//! The panel beside Claude's window (`sidebar/`, macOS): an app of its own inside this one. It is
//! opened the way Finder would, not as a child process, so that macOS asks for Accessibility in the
//! panel's name. It quits by itself when it is turned off or this app quits.

use std::path::PathBuf;

/// The panel in this app's bundle; none on other systems and in a bare build.
pub fn bundled() -> Option<PathBuf> {
    let exe = std::env::current_exe().ok()?;
    let app = exe.parent()?.parent()?.join("Helpers/CCSwift Sidebar.app");
    (cfg!(target_os = "macos") && app.is_dir()).then_some(app)
}

pub fn open() -> std::io::Result<()> {
    let Some(app) = bundled() else { return Ok(()) };
    // `open` hands it to the system and returns; waiting for it here would hold up the window.
    let mut opening = std::process::Command::new("/usr/bin/open").arg("-g").arg(app).spawn()?;
    std::thread::spawn(move || opening.wait());
    Ok(())
}
