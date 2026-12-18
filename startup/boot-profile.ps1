# One-shot profile of a Windows startup: what ran, when, and what it cost.
#
#   pwsh -File startup\boot-profile.ps1 -Mode Arm          Prepares the next startup (asks for administrator rights).
#   pwsh -File startup\boot-profile.ps1 -Mode ArmNoTrace   The same without the trace (no administrator rights needed).
#   pwsh -File startup\boot-profile.ps1 -Mode Cancel       Undoes Arm without restarting.
#
# The trace (Arm) records everything from the start of boot but is heavy: with GeneralProfile, CPU, DiskIO and FileIO
# it reached 30 GB in 7 minutes and dropped events because the disk could not keep up, which left it unusable.
# ArmNoTrace keeps the samples, the process list and Windows' own boot records, which cost little.
#
# After Arm, restart the PC. startup/manager.ps1 sees logs/boot-profile.armed at logon and runs -Mode Collect
# once, which writes logs/boot-profile-<time>/:
#   samples.jsonl          every 2 s for 3 minutes: total CPU and I/O, the top processes by each, new processes
#   processes.csv          every process at the end, with its start time, CPU time and I/O
#   boot.etl               Windows Performance Recorder trace from the start of boot (open in WPA or use xperf)
#   boot-summary.xml       `xperf -a boot`: the time of each boot phase
#   diagnostics.txt        Windows' own records of slow startups (Diagnostics-Performance)
#   collect.log            what this script did
#
# The trace slows the startup it records a little, so compare shares between steps rather than absolute times.
param(
    [ValidateSet('Arm', 'ArmNoTrace', 'Cancel', 'Collect')][string]$Mode = 'Arm',
    [int]$Seconds = 180,
    [int]$IntervalSeconds = 2
)

. "$PSScriptRoot\..\pwsh\aliases.ps1"
. "$PSScriptRoot\popup.ps1"

$Logs = [IO.Path]::GetFullPath("$PSScriptRoot\..\logs")
$Marker = "$Logs\boot-profile.armed"
$Keep = 3 # A trace can reach gigabytes, so only the newest few runs are kept.

if ($Mode -in 'Arm', 'Cancel' -and !(isadmin)) {
    elevate "-NoExit -File `"$PSCommandPath`" -Mode $Mode"
}

if ($Mode -eq 'Cancel') {
    wpr -cancelboot
    rm $Marker -ea 0
    wh "Canceled: the next startup is not recorded."
    return
}

if ($Mode -eq 'ArmNoTrace') {
    mkd $Logs
    sc $Marker 'notrace'
    wh "Armed without the trace: restart the PC. The result goes to $Logs\boot-profile-<time>\ about 4 minutes after logon." -Fo Green
    return
}

if ($Mode -eq 'Arm') {
    mkd $Logs
    wpr -addboot GeneralProfile -addboot CPU -addboot DiskIO -addboot FileIO -filemode
    if ($LASTEXITCODE -ne 0) { throw "wpr -addboot failed with exit code $LASTEXITCODE" }
    sc $Marker (Get-Date -Format o)
    wh "Armed: restart the PC. The result goes to $Logs\boot-profile-<time>\ about 4 minutes after logon." -Fo Green
    return
}

# --- Collect ---

# One system call returns the CPU time and I/O of every process without opening any of them. The usual
# performance-counter class (Win32_PerfRawData_PerfProc_Process) took 8 seconds per call here.
Add-Type @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;

public class ProcSample {
    public long Pid, ParentPid, CreateTime, Cpu100ns, ReadBytes, WriteBytes, OtherBytes;
    public string Name;
}

public static class ProcSnapshot {
    [DllImport("ntdll.dll")]
    static extern int NtQuerySystemInformation(int infoClass, IntPtr buffer, int length, out int returned);

    public static List<ProcSample> Take() {
        int size = 4 * 1024 * 1024;
        while (true) {
            IntPtr buffer = Marshal.AllocHGlobal(size);
            try {
                int returned;
                int status = NtQuerySystemInformation(5, buffer, size, out returned); // SystemProcessInformation
                if (status == unchecked((int)0xC0000004)) { size *= 2; continue; }    // STATUS_INFO_LENGTH_MISMATCH
                if (status != 0) throw new InvalidOperationException("NtQuerySystemInformation: " + status);
                return Parse(buffer);
            } finally {
                Marshal.FreeHGlobal(buffer);
            }
        }
    }

    // Offsets of SYSTEM_PROCESS_INFORMATION on x64.
    static List<ProcSample> Parse(IntPtr p) {
        var list = new List<ProcSample>();
        while (true) {
            int next = Marshal.ReadInt32(p, 0x00);
            int nameBytes = Marshal.ReadInt16(p, 0x38) & 0xFFFF;
            IntPtr namePtr = Marshal.ReadIntPtr(p, 0x40);
            list.Add(new ProcSample {
                CreateTime = Marshal.ReadInt64(p, 0x20),
                Cpu100ns = Marshal.ReadInt64(p, 0x28) + Marshal.ReadInt64(p, 0x30),
                Name = namePtr == IntPtr.Zero ? "Idle" : Marshal.PtrToStringUni(namePtr, nameBytes / 2),
                Pid = Marshal.ReadInt64(p, 0x50),
                ParentPid = Marshal.ReadInt64(p, 0x58),
                ReadBytes = Marshal.ReadInt64(p, 0xE8),
                WriteBytes = Marshal.ReadInt64(p, 0xF0),
                OtherBytes = Marshal.ReadInt64(p, 0xF8),
            });
            if (next == 0) return list;
            p = IntPtr.Add(p, next);
        }
    }
}
'@

$Stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$Dir = "$Logs\boot-profile-$Stamp"
mkd $Dir

function Write-Step([string]$Message) {
    ac "$Dir\collect.log" "[$((Get-Date).ToString('HH:mm:ss.fff'))] $Message" -Enc UTF8
}

function Get-Key($p) { "$($p.Pid)/$($p.CreateTime)" }

function Invoke-Sampling {
    $cpus = [Environment]::ProcessorCount
    $prev = @{}
    foreach ($p in [ProcSnapshot]::Take()) { $prev[(Get-Key $p)] = $p }
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $last = 0.0
    $path = "$Dir\samples.jsonl"
    for ($i = 1; $i * $IntervalSeconds -le $Seconds; $i++) {
        $wait = $i * $IntervalSeconds * 1000 - $clock.ElapsedMilliseconds
        if ($wait -gt 0) { sleep -Milliseconds $wait }
        $now = $clock.Elapsed.TotalSeconds
        $span = $now - $last
        $last = $now
        $cur = @{}
        $rows = [Collections.Generic.List[object]]::new()
        $new = [Collections.Generic.List[object]]::new()
        foreach ($p in [ProcSnapshot]::Take()) {
            $key = Get-Key $p
            $cur[$key] = $p
            $old = $prev[$key]
            if ($old) {
                $cpu = $p.Cpu100ns - $old.Cpu100ns
                $io = ($p.ReadBytes - $old.ReadBytes) + ($p.WriteBytes - $old.WriteBytes)
            } else {
                $cpu = $p.Cpu100ns
                $io = $p.ReadBytes + $p.WriteBytes
                $new.Add(@($p.Name, $p.Pid, $p.ParentPid))
            }
            if ($p.Pid -ne 0) { $rows.Add([pscustomobject]@{ n = $p.Name; p = $p.Pid; c = $cpu; i = $io }) }
        }
        $prev = $cur
        $toCpu = 100.0 / ($span * 1e7 * $cpus) # 100 ns units -> percent of all logical processors
        $total = ($rows | measure c -Sum).Sum
        $totalIo = ($rows | measure i -Sum).Sum
        $line = [ordered]@{
            t       = (Get-Date).ToString('HH:mm:ss.fff')
            span    = [math]::Round($span, 2)
            cpu_pct = [math]::Round($total * $toCpu, 1)
            io_mb   = [math]::Round($totalIo / 1MB, 1)
            cpu_top = @($rows | sort c -Descending | select -First 10 | % { , @($_.n, $_.p, [math]::Round($_.c * $toCpu, 1)) })
            io_top  = @($rows | sort i -Descending | select -First 10 | % { , @($_.n, $_.p, [math]::Round($_.i / 1MB, 1)) })
            new     = @($new)
        }
        ac $path ($line | ConvertTo-Json -Compress -Depth 4) -Enc UTF8
    }
}

function Export-Processes {
    [ProcSnapshot]::Take() | sort CreateTime | % {
        [pscustomobject]@{
            Name     = $_.Name
            Pid      = $_.Pid
            Parent   = $_.ParentPid
            Started  = $_.CreateTime ? [datetime]::FromFileTime($_.CreateTime).ToString('HH:mm:ss.fff') : ''
            CpuSec   = [math]::Round($_.Cpu100ns / 1e7, 2)
            ReadMB   = [math]::Round($_.ReadBytes / 1MB, 1)
            WriteMB  = [math]::Round($_.WriteBytes / 1MB, 1)
        }
    } | Export-Csv "$Dir\processes.csv" -NoTypeInformation -Encoding utf8
}

# Windows writes its boot record a few minutes after logon, so this runs last.
function Export-Diagnostics {
    $events = Get-WinEvent -LogName 'Microsoft-Windows-Diagnostics-Performance/Operational' -MaxEvents 60 -ea Stop
    $text = foreach ($e in $events) {
        "=== $($e.TimeCreated.ToString('MM-dd HH:mm:ss')) id=$($e.Id)"
        $e.Message
        if ($e.Id -eq 100) { $e.ToXml() }
    }
    $text > "$Dir\diagnostics.txt"
}

$traced = (tp $Marker) -and ((gc $Marker -Raw).Trim() -ne 'notrace') -and (isadmin)
rm $Marker -ea 0 # Removed first: a failure below must not make every later startup run this again.
Write-Step "Collect started (admin: $(isadmin), trace: $traced, $Seconds s every $IntervalSeconds s)"
try {
    Invoke-Sampling
    Write-Step "Sampling finished"
    Export-Processes
} catch {
    Write-Step "Sampling failed: $_"
} finally {
    if ($traced) {
        # Stopped in finally: a boot trace left armed would keep recording every later startup.
        Write-Step "Stopping the trace"
        $output = wpr -stopboot "$Dir\boot.etl" "startup profile" 2>&1
        Write-Step "wpr -stopboot exit $LASTEXITCODE`: $($output -join ' ')"
        if ($LASTEXITCODE -ne 0) {
            $output = wpr -cancelboot 2>&1
            Write-Step "wpr -cancelboot exit $LASTEXITCODE`: $($output -join ' ')"
        } elseif (Get-Command xperf -ea 0) {
            $output = xperf -i "$Dir\boot.etl" -o "$Dir\boot-summary.xml" -a boot 2>&1
            Write-Step "xperf -a boot exit $LASTEXITCODE`: $($output -join ' ')"
        }
    }
}
try {
    Export-Diagnostics
} catch {
    Write-Step "Diagnostics not read: $_"
}
gci $Logs -Directory -Filter 'boot-profile-*' | sort Name -Desc | select -Skip $Keep | rm -Recurse -Force -ea 0
Write-Step "Done"
Show-PopupNotification "Boot profile" "Finished: boot-profile-$Stamp" 5000
