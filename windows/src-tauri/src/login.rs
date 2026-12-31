//! One-time login setup for the installed desktop app. Never "repair" an
//! external opt-out, and never register a development or portable executable.

use std::{fs, io, path::Path};

fn first_launch(dir: &Path, manual: bool, register: impl FnOnce()) -> io::Result<()> {
    let marker = dir.join("desktop-login-reviewed");
    if marker.try_exists()? {
        return Ok(());
    }
    fs::create_dir_all(dir)?;
    // Older releases used the OS as their only preference store. A missing
    // entry on an existing installation can be a deliberate opt-out.
    let existing = dir.join("windows-ui.json").try_exists()?
        || dir.join("windows-usage-preview.json").try_exists()?;
    fs::OpenOptions::new()
        .create_new(true)
        .write(true)
        .open(marker)?;
    if manual && !existing {
        register();
    }
    Ok(())
}

#[cfg(any(windows, target_os = "linux"))]
pub(crate) fn configure(app: &tauri::AppHandle, manual: bool) {
    use tauri_plugin_autostart::ManagerExt;

    if cfg!(any(test, debug_assertions)) {
        return;
    }
    let (Ok(exe), Ok(dir)) = (std::env::current_exe(), crate::store::tokei_dir()) else {
        return;
    };
    if !is_installed(&exe) {
        return;
    }
    // A denied or unavailable OS service is never a reason to retry silently.
    // The existing Settings and tray switches always read the actual OS state.
    let _ = first_launch(&dir, manual, || {
        if !matches!(app.autolaunch().is_enabled(), Ok(false)) {
            return;
        }
        #[cfg(windows)]
        enable_for_current_user(&exe);
        #[cfg(target_os = "linux")]
        {
            let _ = app.autolaunch().enable();
        }
    });
}

#[cfg(target_os = "linux")]
fn is_installed(exe: &Path) -> bool {
    exe == Path::new("/usr/bin/tokei-desktop")
}

#[cfg(windows)]
fn is_installed(exe: &Path) -> bool {
    let Some(local) = dirs::data_local_dir() else {
        return false;
    };
    exe.as_os_str()
        .eq_ignore_ascii_case(local.join("Tokei").join("tokei.exe").as_os_str())
}

#[cfg(windows)]
fn enable_for_current_user(exe: &Path) {
    use windows_registry::{CURRENT_USER, LOCAL_MACHINE};

    const RUN: &str = r"Software\Microsoft\Windows\CurrentVersion\Run";
    const APPROVED: &str =
        r"Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run";
    const FILE_NOT_FOUND: u32 = 0x80070002;
    // The plugin's explicit enable action may write the machine-wide key or
    // clear a Task Manager override. The default must do neither. Only inspect
    // Tokei's own values. Fail closed on access errors or an existing entry.
    for root in [CURRENT_USER, LOCAL_MACHINE] {
        for path in [RUN, APPROVED] {
            match root.open(path).and_then(|key| key.get_value("Tokei")) {
                Err(error) if error.code().0 as u32 == FILE_NOT_FOUND => {}
                _ => return,
            }
        }
    }
    if let Some(path) = exe.to_str() {
        let command = format!("\"{path}\" --autostart");
        let _ = CURRENT_USER
            .create(RUN)
            .and_then(|key| key.set_string("Tokei", command));
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn fresh_install_once_legacy_and_login_launch_untouched() {
        let root = std::env::temp_dir().join(format!("tokei-login-{}", std::process::id()));
        fs::create_dir(&root).unwrap();
        let mut calls = 0;
        let fresh = root.join("fresh");
        first_launch(&fresh, true, || calls += 1).unwrap();
        first_launch(&fresh, true, || calls += 1).unwrap();
        assert_eq!(calls, 1);
        let auto = root.join("auto");
        first_launch(&auto, false, || panic!("already a login launch")).unwrap();
        first_launch(&auto, true, || panic!("do not override later opt-out")).unwrap();
        for old_file in ["windows-ui.json", "windows-usage-preview.json"] {
            let dir = root.join(old_file);
            fs::create_dir(&dir).unwrap();
            fs::write(dir.join(old_file), b"{}").unwrap();
            first_launch(&dir, true, || panic!("legacy choice")).unwrap();
        }
        let blocked = root.join("file");
        fs::write(&blocked, b"").unwrap();
        assert!(first_launch(&blocked, true, || panic!("unreadable")).is_err());
        fs::remove_dir_all(root).unwrap();
    }

    #[cfg(target_os = "linux")]
    #[test]
    fn only_installed_deb() {
        assert!(is_installed(Path::new("/usr/bin/tokei-desktop")));
        assert!(!is_installed(Path::new("/tmp/tokei-desktop")));
    }

    #[cfg(windows)]
    #[test]
    fn only_installed_nsis() {
        let local = dirs::data_local_dir().unwrap();
        assert!(is_installed(&local.join("Tokei").join("tokei.exe")));
        assert!(!is_installed(&local.join("Downloads").join("tokei.exe")));
    }
}
