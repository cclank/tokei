//! Year Wrapped exports. The webview supplies image bytes and page IDs only.
//! All paths are chosen here and exports never re-use a file or folder.
use serde::Deserialize;
use std::fs::{self, OpenOptions};
use std::io::{self, ErrorKind, Write};
use std::path::Path;
use tauri::ipc::{InvokeBody, Request};

const MAX_PNG: usize = 9 * 1024 * 1024;
const SLIDES: &[&str] = &[
    "cover", "tokens", "tools", "models", "rhythm", "days", "months", "projects",
    "achievements", "summary",
];

#[derive(Deserialize)]
struct Export {
    year: u16,
    format: String,
    pages: Vec<Page>,
}

#[derive(Deserialize)]
struct Page {
    slide: String,
    index: usize,
    size: usize,
}

/// Check all pages before creating anything in Downloads. Verify image bounds
/// before decoding, and never accept a file name from the request.
fn images<'a>(export: &Export, mut body: &'a [u8]) -> Result<Vec<(String, &'a [u8])>, &'static str> {
    let (shape, height) = match export.format.as_str() {
        "story" => ("9x16", 1920_u32),
        "feed" => ("4x5", 1350_u32),
        _ => return Err("Invalid receipt format"),
    };
    if !(1000..=9999).contains(&export.year) || !(1..=SLIDES.len()).contains(&export.pages.len()) {
        return Err("Invalid receipt set");
    }
    let mut result = Vec::new();
    for (position, page) in export.pages.iter().enumerate() {
        if page.index >= SLIDES.len()
            || (export.pages.len() > 1 && page.index != position)
            || !SLIDES.contains(&page.slide.as_str())
            || page.size > MAX_PNG
        {
            return Err("Invalid receipt page");
        }
        let png = body.get(..page.size).ok_or("Incomplete receipt image")?;
        if png.len() < 24
            || !png.starts_with(b"\x89PNG\r\n\x1a\n\0\0\0\rIHDR")
            || png[16..20] != 1080_u32.to_be_bytes()
            || png[20..24] != height.to_be_bytes()
            || !png.ends_with(b"\0\0\0\0IEND\xaeB\x60\x82")
            || tauri::image::Image::from_bytes(png).is_err()
        {
            return Err("Invalid receipt PNG");
        }
        let name = format!(
            "Tokei-Wrapped-{}-{:02}-{}-{shape}.png",
            export.year, page.index + 1, page.slide
        );
        result.push((name, png));
        body = &body[page.size..];
    }
    if !body.is_empty() {
        return Err("Unexpected receipt data");
    }
    Ok(result)
}

fn write_new(path: &Path, bytes: &[u8]) -> io::Result<()> {
    let mut file = OpenOptions::new().write(true).create_new(true).open(path)?;
    if let Err(err) = file.write_all(bytes).and_then(|_| file.sync_all()) {
        drop(file);
        let _ = fs::remove_file(path);
        return Err(err);
    }
    Ok(())
}

fn save(downloads: &Path, year: u16, files: &[(String, &[u8])]) -> io::Result<()> {
    for number in 1..=10_000 {
        let suffix = if number == 1 { String::new() } else { format!(" {number}") };
        if let [(name, bytes)] = files {
            let stem = name.trim_end_matches(".png");
            let path = downloads.join(format!("{stem}{suffix}.png"));
            match write_new(&path, bytes) {
                Err(err) if err.kind() == ErrorKind::AlreadyExists => continue,
                result => return result,
            }
        }

        let folder = downloads.join(format!("Tokei Wrapped {year}{suffix}"));
        match fs::create_dir(&folder) {
            Err(err) if err.kind() == ErrorKind::AlreadyExists => continue,
            result => result?,
        }
        for (index, (name, bytes)) in files.iter().enumerate() {
            if let Err(err) = write_new(&folder.join(name), bytes) {
                // Only remove our own files, never any concurrent additions.
                for (written, _) in &files[..index] {
                    let _ = fs::remove_file(folder.join(written));
                }
                let _ = fs::remove_dir(&folder);
                return Err(err);
            }
        }
        return Ok(());
    }
    Err(ErrorKind::AlreadyExists.into())
}

#[tauri::command]
pub async fn save_wrapped(
    window: tauri::WebviewWindow,
    request: Request<'_>,
) -> Result<(), String> {
    if window.label() != crate::panel::LABEL {
        return Err("Only the main window can export receipts".into());
    }
    let header = request.headers().get("x-tokei-receipts")
        .filter(|h| h.as_bytes().len() <= 2048)
        .ok_or("Missing receipt metadata")?;
    let export: Export = serde_json::from_slice(header.as_bytes()).map_err(|_| "Invalid receipt metadata")?;
    let body = match request.body() {
        InvokeBody::Raw(data) if data.len() <= MAX_PNG * SLIDES.len() => data.clone(),
        _ => return Err("Invalid receipt data".into()),
    };
    tauri::async_runtime::spawn_blocking(move || {
        let files = images(&export, &body)?;
        let downloads = dirs::download_dir().ok_or("Downloads unavailable")?;
        save(&downloads, export.year, &files).map_err(|err| err.to_string())
    })
    .await
    .map_err(|err| err.to_string())?
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn exports_do_not_replace_files_or_mix_sets_and_partial_sets_are_removed() {
        let mut id = [0; 16];
        getrandom::fill(&mut id).unwrap();
        let root = std::env::temp_dir().join(format!("wrapped-{:x}", u128::from_le_bytes(id)));
        fs::create_dir(&root).unwrap();
        let files = [("one.png".into(), &b"new"[..]), ("two.png".into(), &b"two"[..])];
        fs::write(root.join("one.png"), b"existing").unwrap();
        save(&root, 2026, &files[..1]).unwrap();
        assert_eq!(fs::read(root.join("one.png")).unwrap(), b"existing");
        assert_eq!(fs::read(root.join("one 2.png")).unwrap(), b"new");
        save(&root, 2026, &files).unwrap();
        save(&root, 2026, &files).unwrap();
        assert!(root.join("Tokei Wrapped 2026/one.png").is_file());
        assert!(root.join("Tokei Wrapped 2026 2/two.png").is_file());
        let duplicate = [files[0].clone(), files[0].clone()];
        assert!(save(&root, 2026, &duplicate).is_err());
        assert!(!root.join("Tokei Wrapped 2026 3").exists());
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn reject_paths_bad_sizes_and_non_png_data() {
        let mut export = Export {
            year: 2026,
            format: "story".into(),
            pages: vec![Page { slide: "../summary".into(), index: 0, size: 3 }],
        };
        assert_eq!(images(&export, b"bad").unwrap_err(), "Invalid receipt page");
        export.pages[0].slide = "summary".into();
        assert_eq!(images(&export, b"bad").unwrap_err(), "Invalid receipt PNG");
        export.pages[0].size = usize::MAX;
        assert_eq!(images(&export, b"bad").unwrap_err(), "Invalid receipt page");
    }
}
