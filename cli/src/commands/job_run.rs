//! `dotcli job-run [--mem <size>] [--procs <n>] [--priority <class>] -- <program> [args...]`:
//! run a program inside a Windows job object that caps its whole process tree.
//!
//! The tree also runs at BelowNormal priority by default. A heavy computation the program
//! starts then yields the CPU to the apps in use, and the PC stays responsive even at 100%
//! CPU; the same computation at Normal priority makes the desktop sluggish. dotcli lowers
//! its own priority before starting the program, and a process started by a BelowNormal
//! process inherits BelowNormal (Normal would not be inherited: it is the default), so
//! every descendant starts low. A process can raise its own priority again, as one that
//! must not fall behind (audio or video in real time) does. `--priority normal` leaves it as is.
//!
//! Windows has no out-of-memory killer: when the commit charge reaches the commit limit,
//! whichever process allocates next fails (dwm, the terminal, ...), not the one that is
//! running away. A job object moves the failure inside the tree: once the tree's processes
//! together reach `--procs`, or their committed memory reaches `--mem`, starting another
//! process or committing more memory fails in that tree only.
//!
//! dotcli puts itself into the job before starting the program, so every descendant is in
//! the job from its start (a child started first and assigned afterwards could start its
//! own children in between). Descendants that outlive the program stay in the job and keep
//! running, as they do without dotcli. A child started with CREATE_BREAKAWAY_FROM_JOB (such
//! as `dotcli detach`) may leave the job. When the limits cannot be applied, the program
//! still runs, without them, after a warning on stderr.

use std::io;
use std::process::Command;

/// Default cap on the committed memory of the whole tree.
pub const DEFAULT_MEM: &str = "16G";
/// Default cap on the number of processes alive in the tree at once.
pub const DEFAULT_PROCS: u32 = 300;
/// Default priority class of the tree.
pub const DEFAULT_PRIORITY: &str = "below-normal";

/// Runs `program` with `args` under the limits and returns its exit code (1 when it cannot
/// be started).
pub fn run(mem: &str, procs: u32, priority: &str, program: &str, args: &[String]) -> i32 {
    let mem_bytes = match parse_size(mem) {
        Some(b) => b,
        None => {
            eprintln!("dotcli job-run: invalid --mem {mem:?} (use a number with K, M or G, e.g. 16G)");
            return 2;
        }
    };
    let lower = match priority {
        "below-normal" => true,
        "normal" => false,
        _ => {
            eprintln!("dotcli job-run: invalid --priority {priority:?} (use below-normal or normal)");
            return 2;
        }
    };
    if let Err(e) = limit_self(mem_bytes, procs) {
        eprintln!("dotcli job-run: running {program} without limits: {e}");
    }
    if lower {
        if let Err(e) = lower_self_priority() {
            eprintln!("dotcli job-run: running {program} at the inherited priority: {e}");
        }
    }
    #[cfg(windows)]
    ignore_console_interrupts();
    match Command::new(program).args(args).status() {
        Ok(status) => status.code().unwrap_or(1),
        Err(e) => {
            eprintln!("dotcli job-run: {program}: {e}");
            1
        }
    }
}

/// Parses a byte count with an optional K, M or G suffix (powers of 1024).
fn parse_size(s: &str) -> Option<u64> {
    let s = s.trim();
    let (digits, shift) = match s.char_indices().last()? {
        (i, 'k' | 'K') => (&s[..i], 10),
        (i, 'm' | 'M') => (&s[..i], 20),
        (i, 'g' | 'G') => (&s[..i], 30),
        _ => (s, 0),
    };
    let n: u64 = digits.trim().parse().ok()?;
    n.checked_mul(1u64 << shift).filter(|&b| b > 0)
}

/// Creates a job with the limits and puts the current process into it.
#[cfg(windows)]
fn limit_self(mem_bytes: u64, procs: u32) -> io::Result<()> {
    use windows::Win32::System::JobObjects::{
        AssignProcessToJobObject, CreateJobObjectW, JOB_OBJECT_LIMIT_ACTIVE_PROCESS,
        JOB_OBJECT_LIMIT_BREAKAWAY_OK, JOB_OBJECT_LIMIT_JOB_MEMORY,
        JOBOBJECT_EXTENDED_LIMIT_INFORMATION, JobObjectExtendedLimitInformation,
        SetInformationJobObject,
    };
    use windows::Win32::System::Threading::GetCurrentProcess;
    use windows::core::PCWSTR;

    let mem = usize::try_from(mem_bytes)
        .map_err(|_| io::Error::new(io::ErrorKind::InvalidInput, "--mem is too large"))?;
    let mut info = JOBOBJECT_EXTENDED_LIMIT_INFORMATION::default();
    info.BasicLimitInformation.LimitFlags =
        JOB_OBJECT_LIMIT_ACTIVE_PROCESS | JOB_OBJECT_LIMIT_JOB_MEMORY | JOB_OBJECT_LIMIT_BREAKAWAY_OK;
    info.BasicLimitInformation.ActiveProcessLimit = procs;
    info.JobMemoryLimit = mem;
    // The job handle is left open for the life of dotcli; the job itself lives on while
    // any process is in it.
    unsafe {
        let job = CreateJobObjectW(None, PCWSTR::null()).map_err(io::Error::other)?;
        SetInformationJobObject(
            job,
            JobObjectExtendedLimitInformation,
            &info as *const _ as *const core::ffi::c_void,
            size_of::<JOBOBJECT_EXTENDED_LIMIT_INFORMATION>() as u32,
        )
        .map_err(io::Error::other)?;
        AssignProcessToJobObject(job, GetCurrentProcess()).map_err(io::Error::other)?;
    }
    Ok(())
}

#[cfg(not(windows))]
fn limit_self(_mem_bytes: u64, _procs: u32) -> io::Result<()> {
    Err(io::Error::new(io::ErrorKind::Unsupported, "job objects are Windows only"))
}

/// Puts the current process at BelowNormal priority, which the program started next inherits.
#[cfg(windows)]
fn lower_self_priority() -> io::Result<()> {
    use windows::Win32::System::Threading::{
        BELOW_NORMAL_PRIORITY_CLASS, GetCurrentProcess, SetPriorityClass,
    };
    unsafe { SetPriorityClass(GetCurrentProcess(), BELOW_NORMAL_PRIORITY_CLASS) }.map_err(io::Error::other)
}

#[cfg(not(windows))]
fn lower_self_priority() -> io::Result<()> {
    Err(io::Error::new(io::ErrorKind::Unsupported, "priority classes are Windows only"))
}

/// Keeps dotcli alive on Ctrl+C / Ctrl+Break, which the console sends to every process
/// attached to it: the program decides what they mean, and dotcli returns when it exits.
/// A handler is not inherited, unlike `SetConsoleCtrlHandler(None, true)`, which would
/// also make the program ignore Ctrl+C.
#[cfg(windows)]
fn ignore_console_interrupts() {
    use windows::Win32::System::Console::{CTRL_BREAK_EVENT, CTRL_C_EVENT, SetConsoleCtrlHandler};
    use windows::core::BOOL;

    unsafe extern "system" fn handler(ctrl_type: u32) -> BOOL {
        // Close, logoff and shutdown fall through to the default handler, which exits.
        BOOL::from(ctrl_type == CTRL_C_EVENT || ctrl_type == CTRL_BREAK_EVENT)
    }
    let _ = unsafe { SetConsoleCtrlHandler(Some(handler), true) };
}

#[cfg(test)]
mod tests {
    use super::parse_size;

    #[test]
    fn sizes_take_binary_suffixes() {
        assert_eq!(parse_size("16G"), Some(16 << 30));
        assert_eq!(parse_size("512m"), Some(512 << 20));
        assert_eq!(parse_size("64K"), Some(64 << 10));
        assert_eq!(parse_size("4096"), Some(4096));
        assert_eq!(parse_size(" 2 G "), Some(2 << 30));
    }

    #[test]
    fn invalid_sizes_are_rejected() {
        for s in ["", "G", "0", "0G", "-1G", "1.5G", "16T", "99999999999G"] {
            assert_eq!(parse_size(s), None, "{s:?}");
        }
    }
}
