# bin/cpu-hogs.ps1 [list] [-Seconds 3] [-Min 0.3] | low <n|pid> | normal <n|pid> | stop <n|pid>
# Lists the work that keeps the CPU busy, and lowers, restores or stops one piece of it
# with all its child processes.
#
# A heavy computation at the normal priority makes the PC sluggish once the CPU nears
# 100%; the same computation at BelowNormal yields to the apps in use and the PC stays
# usable even at 100% (measured 2026-12-08: at 93-100% with the heavy work at BelowNormal
# the desktop stayed smooth, and a normal-priority job started later took the CPU it
# needed from it). So the first remedy is `low`, which keeps the work running; `stop` is
# for work that should not run at all.
#
# "Work" is the command a Claude Code session ran, not the single busiest process:
# stopping only the busy child (a Rust batch started by a node script) lets the parent
# start the next one. For each busy process the script walks up to the Claude Code
# process and takes the first process below the shell Claude Code started for the
# command. Work not started by Claude Code is the busy process itself.
#
# `list` numbers the work and remembers the numbers for 10 minutes in
# ~/.local/state/cpu-hogs/last.json, so `low 1` acts on what was shown. A pid works too.
param(
    [Parameter(Position = 0)][ValidateSet('list', 'low', 'normal', 'stop')][string]$Action = 'list',
    [Parameter(Position = 1)][int]$Target,
    [double]$Seconds = 3,
    [double]$Min = 0.3,
    [string]$StateDir = "$HOME\.local\state\cpu-hogs"
)

$StatePath = "$StateDir\last.json"
$Cpus = [Environment]::ProcessorCount
# Processes that only start the command: the shell Claude Code runs it in (Bash tool:
# bash; PowerShell tool: cmd -> scoop shim -> pwsh), and the session wrappers.
$Launchers = 'cmd.exe', 'pwsh.exe', 'powershell.exe', 'bash.exe', 'sh.exe', 'nu.exe', 'dotcli.exe', 'conhost.exe'

function Get-Table {
    $t = @{}
    Get-CimInstance Win32_Process -Property ProcessId, ParentProcessId, Name, CommandLine, CreationDate |
        % { $t[[int]$_.ProcessId] = $_ }
    $t
}

# Parent of $p, or $null when the parent id was reused by a process started later.
function Get-Parent($t, $p) {
    $q = $t[[int]$p.ParentProcessId]
    if ($q -and $q.CreationDate -le $p.CreationDate) { $q } else { $null }
}

function Test-Claude($p) { $p.Name -like 'claude*.exe' -or $p.Name -eq 'Claude.exe' }

# The work a busy process belongs to: { Root; Claude } (Claude is $null outside Claude Code).
function Get-Work($t, $p) {
    $chain = [Collections.Generic.List[object]]::new()
    $cur = $p
    for ($i = 0; $cur -and $i -lt 30; $i++) {
        if (Test-Claude $cur) {
            # chain runs from the busy process up to the child of claude; skip the launchers
            for ($j = $chain.Count - 1; $j -ge 0; $j--) {
                $c = $chain[$j]
                $isShell = $c.Name -in $Launchers -and ($j -eq $chain.Count - 1 -or "$($c.CommandLine)" -match '__claudeCodeScript|CLAUDE_CODE_SHELL|scoop\\shims\\' -or "$((Get-Parent $t $c).Name)" -in 'cmd.exe')
                if (!$isShell) { return @{ Root = $c; Claude = $cur } }
            }
            return @{ Root = $p; Claude = $cur }
        }
        $chain.Add($cur)
        $cur = Get-Parent $t $cur
    }
    @{ Root = $p; Claude = $null }
}

function Get-Descendants($t, [int]$id) {
    $out = [Collections.Generic.List[int]]::new(); $out.Add($id)
    for ($i = 0; $i -lt $out.Count; $i++) {
        $parent = $t[$out[$i]]
        foreach ($c in $t.Values) {
            if ([int]$c.ParentProcessId -eq $out[$i] -and $c.CreationDate -ge $parent.CreationDate -and $out -notcontains [int]$c.ProcessId) { $out.Add([int]$c.ProcessId) }
        }
    }
    $out
}

# The session a Claude Code process belongs to: its name when it was resumed by id
# (the transcript keeps the name), else its pid.
function Get-SessionLabel($c) {
    if (!$c) { return '(Claude Code の外か、起動元が終了)' }
    if ("$($c.CommandLine)" -match '--resume\s+([0-9a-f-]{36})') {
        $id = $Matches[1]
        $f = gci "$HOME\.claude*\projects\*\$id.jsonl" -ea 0 | select -First 1
        if ($f) {
            $m = sls -Path $f.FullName -Pattern '"(?:agentName|customTitle)":"([^"]{1,80})"' | select -Last 1
            $proj = $f.Directory.Name -replace '^C--Main-Project-', ''
            if ($m) { return "$($m.Matches[0].Groups[1].Value) ($proj)" }
            return "$($id.Substring(0, 8)) ($proj)"
        }
    }
    "claude pid $($c.ProcessId)"
}

function Get-Short([string]$s, [int]$n = 100) { $s = $s.Trim(); $s.Length -gt $n ? $s.Substring(0, $n) + '…' : $s }

# CPU seconds and priority of every process, stamped with the middle of the time the read took.
function Read-CpuTimes {
    $start = $sw.Elapsed.TotalSeconds
    $cpu = @{}; $pri = @{}
    foreach ($p in [Diagnostics.Process]::GetProcesses()) {
        try { $cpu[$p.Id] = $p.TotalProcessorTime.TotalSeconds; $pri[$p.Id] = "$($p.PriorityClass)" } catch {}
    }
    @{ Cpu = $cpu; Pri = $pri; At = ($start + $sw.Elapsed.TotalSeconds) / 2 }
}

function Show-List {
    # Reading every process takes a second or more, so the elapsed time is measured, not
    # assumed: dividing by -Seconds alone reported more CPU than the PC has.
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $before = Read-CpuTimes
    sleep -Milliseconds ([int]($Seconds * 1000))
    $after = Read-CpuTimes
    $elapsed = ($after.At - $before.At)
    $t = Get-Table
    $busy = foreach ($id in $after.Cpu.Keys) {
        if ($before.Cpu.ContainsKey($id) -and $t.ContainsKey($id) -and $id -ne $PID) {
            $l = ($after.Cpu[$id] - $before.Cpu[$id]) / $elapsed
            if ($l -gt 0.05) { [pscustomobject]@{ Id = $id; L = $l } }
        }
    }
    $works = @{}
    foreach ($b in $busy) {
        $w = Get-Work $t $t[$b.Id]
        $key = [int]$w.Root.ProcessId
        if (!$works.ContainsKey($key)) { $works[$key] = @{ Root = $w.Root; Claude = $w.Claude; L = 0.0; Top = $null; TopL = 0.0 } }
        $works[$key].L += $b.L
        if ($b.L -gt $works[$key].TopL) { $works[$key].TopL = $b.L; $works[$key].Top = $t[$b.Id] }
    }
    $rows = $works.Values | ? { $_.L -ge $Min } | sort { $_.L } -Descending
    $total = ($busy | measure L -Sum).Sum
    "CPU: 論理 {0} 個中 {1:N1} 個分を使用({2:N0}%、{3:N1} 秒間)" -f $Cpus, $total, ($total / $Cpus * 100), $elapsed
    if (!$rows) { "論理 CPU {0} 個分以上を使っている処理は無い" -f $Min; return }
    $saved = @(); $n = 0
    foreach ($r in $rows) {
        $n++
        $root = $r.Root
        $p = $after.Pri[[int]$r.Top.ProcessId]
        ''
        "{0}. 論理 CPU {1:N1} 個分  優先度 {2}  {3}" -f $n, $r.L, $(if ($p) { $p } else { '?' }), (Get-SessionLabel $r.Claude)
        "   {0} pid {1}(開始 {2:MM/dd HH:mm})  {3}" -f $root.Name, $root.ProcessId, $root.CreationDate, (Get-Short "$($root.CommandLine)")
        if ($r.Top.ProcessId -ne $root.ProcessId) { "   いちばん使っている子: {0} pid {1}" -f $r.Top.Name, $r.Top.ProcessId }
        $saved += @{ n = $n; pid = [int]$root.ProcessId; created = $root.CreationDate.ToString('o') }
    }
    ''
    'cpu-hogs low <番号>: 子プロセスごと優先度を下げる(処理は続き、ほかのアプリに CPU を譲る)'
    'cpu-hogs stop <番号>: 子プロセスごと止める / normal <番号>: 優先度を戻す'
    [void](ni -I Directory $StateDir -Force)
    @{ at = (Get-Date).ToString('o'); items = $saved } | ConvertTo-Json -Depth 3 > $StatePath
}

# The root process a number or pid names, checked against what `list` saw.
function Resolve-Target($t) {
    if ($Target -le 0) { throw '番号か pid を指定する(例: cpu-hogs low 1)' }
    if ($Target -lt 1000 -and (tp $StatePath)) {
        $s = gc $StatePath -Raw | ConvertFrom-Json
        $item = $s.items | ? { $_.n -eq $Target } | select -First 1
        if ($item) {
            if ((Get-Date) - [datetime]$s.at -gt [timespan]'0:10:0') { throw '一覧が 10 分より前のもの。cpu-hogs を実行し直してから番号を指定する' }
            $p = $t[[int]$item.pid]
            if (!$p -or [math]::Abs(($p.CreationDate - [datetime]$item.created).TotalSeconds) -gt 1) { throw "$Target 番の処理(pid $($item.pid))はもう終わっている" }
            return $p
        }
    }
    $p = $t[$Target]
    if (!$p) { throw "番号 $Target は一覧に無く、pid $Target のプロセスも無い" }
    $p
}

. "$PSScriptRoot\..\pwsh\aliases.ps1"
trap { [Console]::Error.WriteLine("cpu-hogs: $($_.Exception.Message)"); exit 1 }

if ($Action -eq 'list') { Show-List; return }

$t = Get-Table
$root = Resolve-Target $t
$ids = Get-Descendants $t ([int]$root.ProcessId)
"{0} pid {1} と子プロセス、計 {2} 個: {3}" -f $root.Name, $root.ProcessId, $ids.Count, (Get-Short "$($root.CommandLine)" 80)
switch ($Action) {
    'stop' {
        # taskkill /T stops the whole tree, including children whose parent already exited
        # only if they are still linked; stop the collected ids too.
        [void](taskkill /PID $root.ProcessId /T /F 2>&1)
        foreach ($id in $ids) { Stop-Process -Id $id -Force -ea 0 }
        $left = @($ids | ? { Get-Process -Id $_ -ea 0 })
        if ($left) { "止まらなかった pid: $($left -join ', ')" } else { '止めた' }
    }
    default {
        $class = $Action -eq 'low' ? 'BelowNormal' : 'Normal'
        $failed = @()
        foreach ($id in $ids) {
            try { (Get-Process -Id $id -ea Stop).PriorityClass = $class } catch { $failed += $id }
        }
        "優先度を $class にした" + $(if ($failed) { "(できなかった pid: $($failed -join ', '))" } else { '' })
        if ($Action -eq 'low') { 'この後に起動する子プロセスも、同じ優先度を引き継ぐ' }
    }
}
