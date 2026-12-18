//! `dotcli kill-image <image>...`: end every process whose executable file name matches one
//! of the given names (case-insensitive, e.g. `Discord.exe`) and wait until they are gone.
//!
//! The generated launchers with `kill_first` call it before starting their program, so an
//! instance left running (for example one that relaunched itself outside its launcher)
//! cannot keep the new one stuck on files it holds. TerminateProcess returns before the
//! process is gone, so this waits on each process handle; files and locks are released by
//! then. Exits 0 when no matching process remains (also when none was running), 1 when
//! some survive the deadline (e.g. elevated processes this user cannot open).

use std::time::{Duration, Instant};

/// How long to keep ending and waiting before giving up.
const DEADLINE: Duration = Duration::from_secs(10);

pub fn run(images: &[String]) -> i32 {
    match kill_and_wait(images, DEADLINE) {
        Ok(()) => 0,
        Err(e) => {
            eprintln!("dotcli kill-image: {e}");
            1
        }
    }
}

/// Whether `exe` (a process's executable file name) is one of `images`.
fn matches(exe: &str, images: &[String]) -> bool {
    images.iter().any(|i| i.eq_ignore_ascii_case(exe))
}

#[cfg(windows)]
fn kill_and_wait(images: &[String], deadline: Duration) -> Result<(), String> {
    use windows::Win32::Foundation::{CloseHandle, HANDLE};
    use windows::Win32::System::Threading::{
        OpenProcess, PROCESS_SYNCHRONIZE, PROCESS_TERMINATE, TerminateProcess,
        WaitForSingleObject,
    };

    let own = std::process::id();
    let end = Instant::now() + deadline;
    loop {
        // Listed again each round: a launcher may start a new child while its old
        // children are being ended.
        let targets: Vec<(u32, String)> = list_processes()?
            .into_iter()
            .filter(|(pid, exe)| *pid != own && matches(exe, images))
            .collect();
        if targets.is_empty() {
            return Ok(());
        }
        let now = Instant::now();
        if now >= end {
            let left: Vec<String> = targets
                .iter()
                .map(|(pid, exe)| format!("{exe} (PID {pid})"))
                .collect();
            return Err(format!("still running after {deadline:?}: {}", left.join(", ")));
        }
        let mut handles: Vec<HANDLE> = Vec::new();
        for (pid, _) in &targets {
            // A process that cannot be opened (already gone, or elevated) is checked
            // again in the next round and reported at the deadline.
            if let Ok(h) = unsafe { OpenProcess(PROCESS_TERMINATE | PROCESS_SYNCHRONIZE, false, *pid) } {
                // Fails when the process is already exiting; the wait below covers it.
                let _ = unsafe { TerminateProcess(h, 1) };
                handles.push(h);
            }
        }
        for h in handles {
            let left = end.saturating_duration_since(Instant::now());
            unsafe {
                WaitForSingleObject(h, left.as_millis().min(u32::MAX as u128) as u32);
                let _ = CloseHandle(h);
            }
        }
        // A round that could open nothing would spin until the deadline without pausing.
        std::thread::sleep(Duration::from_millis(50));
    }
}

/// (PID, executable file name) of every running process.
#[cfg(windows)]
fn list_processes() -> Result<Vec<(u32, String)>, String> {
    use windows::Win32::Foundation::CloseHandle;
    use windows::Win32::System::Diagnostics::ToolHelp::{
        CreateToolhelp32Snapshot, PROCESSENTRY32W, Process32FirstW, Process32NextW,
        TH32CS_SNAPPROCESS,
    };

    let snap = unsafe { CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0) }
        .map_err(|e| format!("process snapshot: {e}"))?;
    let mut entry = PROCESSENTRY32W {
        dwSize: std::mem::size_of::<PROCESSENTRY32W>() as u32,
        ..Default::default()
    };
    let mut out = Vec::new();
    let mut ok = unsafe { Process32FirstW(snap, &mut entry) }.is_ok();
    while ok {
        let len = entry.szExeFile.iter().position(|&c| c == 0).unwrap_or(entry.szExeFile.len());
        out.push((entry.th32ProcessID, String::from_utf16_lossy(&entry.szExeFile[..len])));
        ok = unsafe { Process32NextW(snap, &mut entry) }.is_ok();
    }
    let _ = unsafe { CloseHandle(snap) };
    Ok(out)
}

#[cfg(not(windows))]
fn kill_and_wait(_images: &[String], _deadline: Duration) -> Result<(), String> {
    // TODO: implement with /proc or `pkill` if a non-Windows launcher ever needs kill_first.
    Err("only supported on Windows".into())
}

#[cfg(all(test, windows))]
mod tests {
    use super::{kill_and_wait, matches};
    use std::process::{Command, Stdio};
    use std::time::Duration;

    #[test]
    fn image_names_match_case_insensitively_and_whole() {
        let images = vec!["Discord.exe".to_string()];
        assert!(matches("discord.EXE", &images));
        assert!(!matches("discord-portable.exe", &images));
        assert!(!matches("Discord", &images));
    }

    #[test]
    fn no_matching_process_is_success() {
        let images = vec!["dotcli-kill-image-no-such-process.exe".to_string()];
        assert_eq!(kill_and_wait(&images, Duration::from_secs(1)), Ok(()));
    }

    /// Ends a real process by a copied executable's unique name and returns only after it
    /// is gone.
    #[test]
    fn ends_matching_process_and_waits_for_exit() {
        let dir = std::env::temp_dir().join(format!("dotcli-kill-image-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let name = format!("dotcli-kill-image-test-{}.exe", std::process::id());
        let exe = dir.join(&name);
        let ping = std::path::Path::new(&std::env::var("SystemRoot").unwrap())
            .join(r"System32\PING.EXE");
        std::fs::copy(&ping, &exe).unwrap();
        let mut child = Command::new(&exe)
            .args(["-n", "60", "127.0.0.1"])
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .spawn()
            .unwrap();
        assert_eq!(kill_and_wait(&[name], Duration::from_secs(10)), Ok(()));
        assert!(
            child.try_wait().unwrap().is_some(),
            "the process must have exited when kill_and_wait returns"
        );
        let _ = std::fs::remove_dir_all(&dir);
    }
}
