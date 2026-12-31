//! Turns names chosen by the sender into names that are safe to create.

use std::collections::{HashMap, HashSet};

use anyhow::{bail, ensure, Result};
use unicode_normalization::UnicodeNormalization;

use crate::proto::Entry;

const MAX_DEPTH: usize = 100;
/// Most systems allow 255 bytes. This leaves room for " (2)".
const MAX_NAME: usize = 240;

/// Characters that hide or reorder text, such as the one that makes `gpj.exe` look like a photo.
fn deceptive(c: char) -> bool {
    c.is_control()
        || matches!(c, '\u{200b}'..='\u{200f}' | '\u{2028}'..='\u{202e}' | '\u{2060}'..='\u{2069}' | '\u{feff}')
}

/// Makes text from another device safe to show, including in a terminal.
pub fn printable(text: &str) -> String {
    text.chars()
        .map(|c| if deceptive(c) { '\u{fffd}' } else { c })
        .collect()
}

/// One folder or file name. Names that could step outside the folder are an attack, not a
/// typo, so they are refused. Merely awkward ones are cleaned up.
fn clean(name: &str) -> Result<String> {
    if name.is_empty() || name == "." || name == ".." || name.contains(['/', '\0']) {
        bail!("the sender used a file name that isn't allowed");
    }
    let mut out: String = name
        .chars()
        .map(|c| match c {
            '\\' => '_',
            // Zero-width joiners are part of ordinary emoji and some scripts.
            '\u{200c}' | '\u{200d}' => c,
            c if deceptive(c) => '_',
            c if cfg!(windows) && matches!(c, '<' | '>' | ':' | '"' | '|' | '?' | '*') => '_',
            c => c,
        })
        .collect();
    if cfg!(windows) {
        out.truncate(out.trim_end_matches(['.', ' ']).len());
        let stem = out
            .split('.')
            .next()
            .unwrap_or("")
            .trim_end()
            .to_uppercase();
        let numbered = |p: &str| {
            stem.strip_prefix(p)
                .is_some_and(|n| n.chars().count() == 1 && n != "0")
        };
        if out.is_empty()
            || matches!(stem.as_str(), "CON" | "PRN" | "AUX" | "NUL")
            || numbered("COM")
            || numbered("LPT")
        {
            out.insert(0, '_');
        }
    }
    Ok(shorten(&out, MAX_NAME))
}

/// Cuts a name to fit while keeping its ending, so a photo stays a photo.
fn shorten(name: &str, max: usize) -> String {
    if name.len() <= max {
        return name.to_owned();
    }
    let (stem, ext) = split_ext(name);
    let (stem, ext) = if ext.len() < 20 {
        (stem, ext)
    } else {
        (name, "")
    };
    let mut end = max - ext.len();
    while !stem.is_char_boundary(end) {
        end -= 1;
    }
    format!("{}{ext}", &stem[..end])
}

/// `photo.jpg` becomes `photo` and `.jpg`. A leading dot doesn't count.
fn split_ext(name: &str) -> (&str, &str) {
    match name.rfind('.') {
        Some(i) if i > 0 => name.split_at(i),
        _ => (name, ""),
    }
}

/// `photo.jpg` becomes `photo (2).jpg`.
pub fn numbered(name: &str, n: u32) -> String {
    let (stem, ext) = split_ext(name);
    format!("{stem} ({n}){ext}")
}

/// Two names with the same key would be the same file on a Mac or on Windows.
pub fn key(name: &str) -> String {
    name.nfc().collect::<String>().to_lowercase()
}

/// Works out a safe path for every entry. The result depends only on the list, so an
/// interrupted transfer gets the same paths again.
pub fn safe_paths(entries: &[Entry]) -> Result<Vec<Vec<String>>> {
    // Every folder that exists, by its original path, and the names used inside each folder.
    let mut folders: HashMap<Vec<String>, Vec<String>> = HashMap::from([(vec![], vec![])]);
    let mut used: HashMap<Vec<String>, HashSet<String>> = HashMap::new();
    let mut out = Vec::with_capacity(entries.len());

    for entry in entries {
        ensure!(
            (1..=MAX_DEPTH).contains(&entry.path.len()),
            "the folders are nested too deeply"
        );
        let (name, parent) = entry.path.split_last().expect("checked above");
        // Folders must be listed before what is in them. A file can't act as a folder.
        let Some(parent) = folders.get(parent).cloned() else {
            bail!("the list of files doesn't add up");
        };
        let name = clean(name)?;
        let taken = used.entry(parent.clone()).or_default();
        let mut unique = name.clone();
        let mut n = 2;
        while !taken.insert(key(&unique)) {
            ensure!(n < 10_000, "too many files with the same name");
            unique = numbered(&name, n);
            n += 1;
        }
        let mut path = parent;
        path.push(unique);
        if entry.file.is_none() && folders.insert(entry.path.clone(), path.clone()).is_some() {
            bail!("the list of files doesn't add up");
        }
        out.push(path);
    }
    Ok(out)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::proto::FileInfo;
    use proptest::prelude::*;

    fn entry(path: &[&str], file: bool) -> Entry {
        Entry {
            path: path.iter().map(|s| s.to_string()).collect(),
            file: file.then_some(FileInfo {
                size: 1,
                modified: 0,
            }),
        }
    }

    #[test]
    fn refuses_names_that_escape() {
        for bad in ["..", ".", "", "a/b", "/etc/passwd", "../x", "a\0b"] {
            assert!(safe_paths(&[entry(&[bad], true)]).is_err(), "{bad:?}");
            assert!(safe_paths(&[entry(&["d"], false), entry(&["d", bad], true)]).is_err());
        }
        assert_eq!(clean("..\\..\\x").unwrap(), ".._.._x");
    }

    #[test]
    fn a_file_cannot_be_used_as_a_folder() {
        assert!(safe_paths(&[entry(&["a"], true), entry(&["a", "b"], true)]).is_err());
        assert!(safe_paths(&[entry(&["missing", "b"], true)]).is_err());
    }

    #[test]
    fn names_that_differ_only_by_case_stay_separate() {
        let got = safe_paths(&[
            entry(&["Makefile"], true),
            entry(&["makefile"], true),
            entry(&["é.txt"], true),
            entry(&["e\u{301}.TXT"], true),
        ])
        .unwrap();
        assert_eq!(got[1], ["makefile (2)"]);
        assert_eq!(got[3], ["e\u{301} (2).TXT"]);
    }

    #[test]
    fn hidden_direction_marks_are_removed() {
        assert_eq!(clean("photo\u{202e}gpj.exe").unwrap(), "photo_gpj.exe");
        assert_eq!(printable("\u{1b}[2Jhi"), "\u{fffd}[2Jhi");
        assert_eq!(clean("👨\u{200d}👩.png").unwrap(), "👨\u{200d}👩.png");
    }

    #[test]
    fn long_names_keep_their_ending() {
        let got = clean(&format!("{}.jpeg", "é".repeat(300))).unwrap();
        assert!(got.len() <= MAX_NAME && got.ends_with("é.jpeg"));
    }

    proptest! {
        #[test]
        fn paths_are_always_safe_and_unique(
            paths in prop::collection::vec(
                (prop::collection::vec("[aAbB./\\\\\u{202e}é]{0,3}", 0..4), any::<bool>()), 0..12)
        ) {
            let entries: Vec<_> = paths.iter()
                .map(|(p, f)| entry(&p.iter().map(String::as_str).collect::<Vec<_>>(), *f))
                .collect();
            if let Ok(safe) = safe_paths(&entries) {
                let mut seen = HashSet::new();
                for path in &safe {
                    prop_assert!(!path.is_empty());
                    for part in path {
                        prop_assert!(!part.is_empty() && part != "." && part != "..");
                        prop_assert!(!part.contains(['/', '\\', '\0']));
                    }
                    prop_assert!(seen.insert(path.iter().map(|p| key(p)).collect::<Vec<_>>()));
                }
            }
        }
    }
}
