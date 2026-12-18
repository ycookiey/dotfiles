# Hook for TaskStop (PreToolUse and PostToolUse): tells the session when
# processes of the background task it just stopped are still running.
#
# Observed on Windows with Git Bash (MSYS): TaskStop stops the MSYS processes of
# the task, but a Windows process that an MSYS bash started (node run by an npm
# script, for example) can outlive it. In another case a whole tree below npm's
# shim kept running for 20 minutes. Left over, a dev server keeps its port and a
# long computation keeps the CPU busy and may later overwrite its output with
# results from the stopped run.
#
# PreToolUse saves the process list (PID, parent PID, start time). PostToolUse
# lists the processes again and counts a tree as left over when its root
# started after the task did and:
#   - its parent was running before the stop and is gone after it (the stop
#     reached the parent but not the child), or
#   - it has no parent, started within 10 seconds of the task, and its command
#     line shares a distinctive word with the stopped command (for a tree whose
#     parent was gone before the stop; the root is where the link broke, the
#     command's first fork/exec, as in `bash .../npm run build`).
# Scripts that other sessions run from Git Bash have no parent link while they
# are running normally, so the word match is kept narrow: only the root's
# command line, no words from a `cd` target (a project folder is in many
# command lines), only roots that started right after the task, and never a
# root that names another session's task output (watch-run and the like).
# The task's start is the creation time of its output file
# (<temp>\claude\<hash>\<session>\tasks\<task>.output), which is written when
# the command starts, also for a command moved to the background at its time
# limit.
#
# Dot-source with -Lib to load the functions only (tests).
param([switch]$Lib)

$script:StopWords = @(
    'bash', 'echo', 'done', 'exit', 'code', 'tail', 'head', 'grep', 'sleep', 'then', 'true',
    'false', 'null', '/dev/null', 'with', 'exited', 'node', 'npm', 'npx', 'pnpm', 'yarn',
    'cd', 'run', 'exec', 'mkdir', 'tee', 'cat', 'time', 'timeout', 'wait', 'nohup', 'python',
    'python3', 'uv', 'cargo', 'pwsh', 'powershell', 'command', 'set-location'
)
# Console hosts close a moment after the process they serve.
$script:Ignored = @('conhost.exe')

# Distinctive words of a command: runs of 4 or more word characters (with . : / \ -),
# and the last part of a path, without the words every command has and without
# the target of cd, pushd or Set-Location.
function Get-CommandWords([string]$Command) {
    $words = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $Command = $Command -replace '(?i)(^|[;&|(])\s*(cd|pushd|set-location|sl)\s+("[^"]*"|''[^'']*''|[^\s;&|]+)', '$1'
    foreach ($m in [regex]::Matches($Command, '[\w.:/\\-]{4,}')) {
        foreach ($w in @($m.Value, ($m.Value -split '[/\\]')[-1])) {
            $w = $w.Trim('.', ':', '-')
            if ($w.Length -ge 4 -and $w -notmatch '^[\d.:-]+$' -and $script:StopWords -notcontains $w) {
                [void]$words.Add($w)
            }
        }
    }
    , @($words)
}

# A process is identified by its PID and start time (PIDs are reused).
function Get-ProcKey($p) { "$([int]$p.ProcessId)@$(([datetime]$p.CreationDate).Ticks)" }

# $Before: the process list saved before the stop, or $null. $Procs: the list after
# it. Both are objects with ProcessId, ParentProcessId, Name, CommandLine (may be
# missing in $Before), CreationDate.
# $SessionId: the session that stopped the task; a root naming another session's
# task output is not taken by the word match.
# Returns one object per left-over tree: Root, Members, Matched (the word found, or
# $null), LostParent (the parent the stop took, or $null).
function Find-LeftOverTree($Procs, [datetime]$Start, [datetime]$Now, [string]$Command, $Before = $null, [string]$SessionId = '') {
    $byPid = @{}
    foreach ($p in $Procs) { $byPid[[int]$p.ProcessId] = $p }
    $alive = [Collections.Generic.HashSet[string]]::new()
    foreach ($p in $Procs) { [void]$alive.Add((Get-ProcKey $p)) }
    $beforeByPid = @{}
    foreach ($p in @($Before)) { if ($p) { $beforeByPid[[int]$p.ProcessId] = $p } }
    $children = @{}
    foreach ($p in $Procs) {
        $parent = $byPid[[int]$p.ParentProcessId]
        if ($parent -and $parent.CreationDate -le $p.CreationDate -and $parent.ProcessId -ne $p.ProcessId) {
            $key = [int]$parent.ProcessId
            if (!$children[$key]) { $children[$key] = [Collections.Generic.List[object]]::new() }
            $children[$key].Add($p)
        }
    }
    $words = Get-CommandWords $Command
    $from = $Start.AddSeconds(-2)
    $found = [ordered]@{}
    foreach ($p in $Procs) {
        if ([int]$p.ProcessId -le 4 -or !$p.CreationDate) { continue }
        if ($p.CreationDate -lt $from -or $p.CreationDate -gt $Now) { continue }
        if ($script:Ignored -contains $p.Name.ToLower()) { continue }
        $parent = $byPid[[int]$p.ParentProcessId]
        if ($parent -and $parent.CreationDate -le $p.CreationDate) { continue }
        # The parent this process had before the stop, if it was running then.
        $lost = $null
        $old = $beforeByPid[[int]$p.ProcessId]
        if ($old -and (Get-ProcKey $old) -eq (Get-ProcKey $p)) {
            $oldParent = $beforeByPid[[int]$old.ParentProcessId]
            if ($oldParent -and $oldParent.CreationDate -le $p.CreationDate -and !$alive.Contains((Get-ProcKey $oldParent))) {
                $lost = $oldParent
            }
        }
        $members = [Collections.Generic.List[object]]::new()
        $queue = [Collections.Generic.Queue[object]]::new()
        $queue.Enqueue($p)
        while ($queue.Count) {
            $q = $queue.Dequeue()
            $members.Add($q)
            foreach ($c in @($children[[int]$q.ProcessId])) { if ($c) { $queue.Enqueue($c) } }
        }
        $matched = $null
        $rc = [string]$p.CommandLine
        $otherTask = [regex]::Matches($rc, '(?i)claude[\\/][0-9a-f]+[\\/]([0-9a-f-]{36})[\\/]tasks') | ? { $_.Groups[1].Value -ne $SessionId }
        if ($rc -and !$otherTask -and $p.CreationDate -le $Start.AddSeconds(10)) {
            foreach ($w in $words) {
                if ($rc.IndexOf($w, [StringComparison]::OrdinalIgnoreCase) -ge 0) {
                    $matched = $w
                    break
                }
            }
        }
        if ($lost -or $matched) {
            $found[[string]$p.ProcessId] = [pscustomobject]@{ Root = $p; Members = $members; Matched = $matched; LostParent = $lost }
        }
    }
    , @($found.Values)
}

function Format-LeftOverMessage($Trees, [string]$TaskId, [string]$Command) {
    $cmd = $Command -replace '\s+', ' '
    if ($cmd.Length -gt 120) { $cmd = $cmd.Substring(0, 120) + '…' }
    $lines = @(
        "止めた背景の処理(task $TaskId`: $cmd)のプロセスが残っている。Git Bash から起動した処理では、TaskStop の後も、そこから起動された Windows のプロセス(npm が起動した node など)が残ることがある。残った処理は CPU を使い続け、後で出力のファイルを書き換えることもある。CommandLine を見て自分の処理のものか確かめてから、根元を taskkill /T /F /PID <PID> で止める(子まで止まる)。止めたら、出力のファイルが止めた処理に書き換えられていないかも確かめる。"
    )
    foreach ($t in @($Trees | select -First 5)) {
        $r = $t.Root
        $rc = ($r.CommandLine -replace '\s+', ' ')
        if ($rc.Length -gt 160) { $rc = $rc.Substring(0, 160) + '…' }
        $why = $t.LostParent ? "止める前の親 PID $($t.LostParent.ProcessId) $($t.LostParent.Name) だけが止まった" : "親が無く、コマンドの語「$($t.Matched)」を含む"
        $lines += "- 根元 PID $($r.ProcessId) $($r.Name)($($r.CreationDate.ToString('HH:mm:ss')) 起動、プロセス $($t.Members.Count) 個、$why): $rc"
    }
    if (@($Trees).Count -gt 5) { $lines += "- ほか $(@($Trees).Count - 5) 件" }
    $lines += '詳細 ~/.claude/docs/bash.md の「npm・pnpm の背景の処理は PowerShell の tool で起動する」'
    $lines -join "`n"
}

if ($Lib) { return }

try {
    [Console]::InputEncoding = [Text.Encoding]::UTF8
    [Console]::OutputEncoding = [Text.Encoding]::UTF8
    $in = [Console]::In.ReadToEnd() | ConvertFrom-Json
    if ($in.tool_name -ne 'TaskStop') { exit 0 }
    $resp = $in.tool_response
    if ($resp -is [string]) { $resp = $resp | ConvertFrom-Json -ea 0 }
    $taskId = $resp.task_id ?? $in.tool_input.task_id ?? $in.tool_input.shell_id
    if (!$taskId -or $taskId -notmatch '^[\w-]+$' -or $in.session_id -notmatch '^[\w-]+$') { exit 0 }
    $tmp = $env:TEMP ? $env:TEMP : [IO.Path]::GetTempPath()
    $out = @(gci "$tmp\claude\*\$($in.session_id)\tasks\$taskId.output" -ea 0)[0]
    if (!$out) { exit 0 }
    $dir = "$tmp\claude-taskstop-orphan"
    $saved = "$dir\$($in.session_id)-$taskId.json"
    if ($in.hook_event_name -eq 'PreToolUse') {
        [void](ni -I Directory $dir -Force)
        # Old lists from stops whose PostToolUse never ran.
        gci $dir -Filter *.json -ea 0 | ? { $_.LastWriteTime -lt (Get-Date).AddHours(-1) } | rm -ea 0
        Get-CimInstance Win32_Process -Property ProcessId, ParentProcessId, Name, CreationDate |
            ? { $_.CreationDate } |
            % { [pscustomobject]@{ ProcessId = $_.ProcessId; ParentProcessId = $_.ParentProcessId; Name = $_.Name; Ticks = $_.CreationDate.Ticks } } |
            ConvertTo-Json -Compress > $saved
        exit 0
    }
    if ($in.hook_event_name -ne 'PostToolUse') { exit 0 }
    $before = $null
    if (Test-Path $saved) {
        $before = gc $saved -Raw | ConvertFrom-Json |
            % { [pscustomobject]@{ ProcessId = $_.ProcessId; ParentProcessId = $_.ParentProcessId; Name = $_.Name; CreationDate = [datetime]::new([long]$_.Ticks) } }
        rm $saved -ea 0
    }
    if ($resp.task_type -and $resp.task_type -ne 'local_bash') { exit 0 }
    # The part of the tree the stop reached may still be closing.
    sleep -Milliseconds 1500
    $procs = Get-CimInstance Win32_Process -Property ProcessId, ParentProcessId, Name, CommandLine, CreationDate
    $trees = Find-LeftOverTree $procs $out.CreationTime (Get-Date) ([string]($resp.command ?? '')) $before $in.session_id
    if (!@($trees).Count) { exit 0 }
    $msg = Format-LeftOverMessage $trees $taskId ([string]($resp.command ?? ''))
    @{ hookSpecificOutput = @{ hookEventName = 'PostToolUse'; additionalContext = $msg } } | ConvertTo-Json -Compress -Depth 4
} catch {
    exit 0
}
