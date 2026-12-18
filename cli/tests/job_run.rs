//! `dotcli job-run` caps the process tree it starts.
#![cfg(windows)]

use std::path::PathBuf;
use std::process::Command;

struct TempDir(PathBuf);
impl TempDir {
    fn new(name: &str) -> Self {
        let nanos = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let p = std::env::temp_dir().join(format!(
            "dotcli-job-run-{name}-{}-{nanos}",
            std::process::id()
        ));
        std::fs::create_dir_all(&p).unwrap();
        TempDir(p)
    }
}
impl Drop for TempDir {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.0);
    }
}

fn job_run(args: &[&str]) -> Command {
    let mut cmd = Command::new(env!("CARGO_BIN_EXE_dotcli"));
    cmd.arg("job-run").args(args);
    cmd
}

/// A script that starts itself again, the shape of a runaway process chain. It stops by
/// itself at depth `GUARD`, so that the test ends even if the limit did not apply.
const GUARD: usize = 40;

#[test]
fn process_limit_stops_a_self_starting_chain() {
    let dir = TempDir::new("chain");
    let script = dir.0.join("chain.cmd");
    let log = dir.0.join("depth.log");
    std::fs::write(
        &script,
        format!(
            // The redirection goes first: `echo 1>>f` would redirect handle 1.
            "@echo off\r\nset /a DEPTH+=1\r\n>>\"%~dp0depth.log\" echo %DEPTH%\r\nif %DEPTH% GEQ {GUARD} exit /b 0\r\n\"%ComSpec%\" /d /c \"%~f0\"\r\n"
        ),
    )
    .unwrap();

    let status = job_run(&["--procs", "6", "--", "cmd.exe", "/d", "/c"])
        .arg(&script)
        .env_remove("DEPTH")
        .status()
        .unwrap();

    let depth = std::fs::read_to_string(&log).unwrap().lines().count();
    assert!(status.code().is_some(), "job-run should exit with a code");
    // dotcli and the first cmd count toward the 6, so the chain stops after a few levels.
    assert!((1..GUARD).contains(&depth), "chain reached depth {depth}");
}

#[test]
fn exit_code_is_the_programs() {
    let status = job_run(&["--", "cmd.exe", "/d", "/c", "exit 7"])
        .status()
        .unwrap();
    assert_eq!(status.code(), Some(7));
}

/// The priority class of a grandchild (cmd starts powershell), as powershell prints it.
/// dotcli itself starts at Normal, so the result does not depend on the priority the
/// tests run at (a test run from a BelowNormal shell would pass BelowNormal down).
fn grandchild_priority(args: &[&str]) -> String {
    use std::os::windows::process::CommandExt;
    const NORMAL_PRIORITY_CLASS: u32 = 0x0000_0020;
    let out = job_run(args)
        .args(["--", "cmd.exe", "/d", "/c", "powershell.exe", "-NoProfile", "-Command",
               "(Get-Process -Id $PID).PriorityClass"])
        .creation_flags(NORMAL_PRIORITY_CLASS)
        .output()
        .unwrap();
    assert!(out.status.success(), "{}", String::from_utf8_lossy(&out.stderr));
    String::from_utf8_lossy(&out.stdout).trim().to_string()
}

#[test]
fn the_tree_runs_below_normal_by_default() {
    assert_eq!(grandchild_priority(&[]), "BelowNormal");
}

#[test]
fn priority_normal_leaves_the_inherited_priority() {
    assert_eq!(grandchild_priority(&["--priority", "normal"]), "Normal");
}

#[test]
fn invalid_priority_fails_before_running() {
    let out = job_run(&["--priority", "idle", "--", "cmd.exe", "/d", "/c", "echo ran"])
        .output()
        .unwrap();
    assert_eq!(out.status.code(), Some(2));
    assert!(out.stdout.is_empty(), "the program must not run");
}

#[test]
fn invalid_memory_size_fails_before_running() {
    let out = job_run(&["--mem", "lots", "--", "cmd.exe", "/d", "/c", "echo ran"])
        .output()
        .unwrap();
    assert_eq!(out.status.code(), Some(2));
    assert!(out.stdout.is_empty(), "the program must not run");
}
