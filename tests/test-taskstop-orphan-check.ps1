# Tests for claude/hooks/taskstop-orphan-check.ps1: which process trees count as left over
# after TaskStop. The process lists are shaped after a real case: `npm run precompute:sweep`
# started from Git Bash in the background, stopped with TaskStop, kept running below npm's shim.
param([string]$Script = "$PSScriptRoot\..\claude\hooks\taskstop-orphan-check.ps1")
$ErrorActionPreference = 'Stop'
$fail = 0
function Check($name, $ok) { if ($ok) { "ok   $name" } else { "FAIL $name"; $script:fail++ } }

. $Script -Lib

function P($id, $parent, $name, $time, $cmd) {
    [pscustomobject]@{ ProcessId = $id; ParentProcessId = $parent; Name = $name; CreationDate = [datetime]"2026-12-06 $time"; CommandLine = $cmd }
}
$day = [datetime]'2026-12-06'
$procs = @(
    P 8564 4928 'explorer.exe' '07:00:00' 'C:\Windows\Explorer.EXE'
    P 30924 8564 'app.exe' '07:10:00' '"C:\Program Files\Example\app.exe"'
    # An old process whose parent is gone, long before the task.
    P 15024 36708 'Service.exe' '06:00:00' '"C:\Program Files\Example\service\Service.exe"'
    # The left-over tree: its root's parent (the Bash tool's shell, 47688) has exited.
    P 26560 47688 'bash.exe' '19:50:17' 'C:\Users\u\scoop\apps\git\2.53.0\usr\bin\bash.exe "/c/Program Files/nodejs/npm" run precompute:sweep'
    P 32892 26560 'node.exe' '19:50:20' '"C:\Program Files\nodejs\node.exe" "C:\Program Files\nodejs/node_modules/npm/bin/npm-cli.js" run precompute:sweep'
    P 34464 32892 'bash.exe' '19:50:21' 'bash.exe -c "npm run build:wasm && node node_modules/.cache/precompute-sweep.mjs"'
    P 17624 34464 'node.exe' '19:50:48' '"C:\Program Files\nodejs\node.exe" node_modules/.cache/precompute-sweep.mjs'
    P 51052 17624 'node.exe' '19:50:50' '"C:\Program Files\nodejs\node.exe" C:\app\node_modules\.cache\precompute-sweep.mjs --child in-0.json out-0.json'
    # A process of another session, still linked to its parent.
    P 40000 19556 'claude.exe' '07:47:02' 'claude --resume x'
    P 40100 40000 'pwsh.exe' '19:55:00' 'pwsh -NoProfile -Command npm run precompute:sweep'
    # A script another session started from Git Bash a second later: it has lost its
    # parent link while running normally.
    P 45220 99999 'bash.exe' '19:50:18' 'bash.exe bin/tests/git-stage-own-edit.test.sh'
    # A script run by the stopped command: the link broke at its bash.
    P 60000 99998 'bash.exe' '19:50:17' 'bash.exe repro.sh'
    P 60001 60000 'node.exe' '19:50:19' '"C:\Program Files\nodejs\node.exe" npm-cli.js run hold'
    # A PID reused: 70000 is the parent of 70001 in the list, but started after it.
    P 70000 1 'notepad.exe' '19:59:00' 'notepad.exe'
    P 70001 70000 'python.exe' '19:58:30' 'python long_job.py --sweep'
)
$now = [datetime]'2026-12-06 20:10:00'

$t = Find-LeftOverTree $procs ([datetime]'2026-12-06 19:50:16') $now 'npm run precompute:sweep 2>&1 | tail -5'
Check 'finds the tree by a word of the command' (@($t).Count -eq 1 -and $t[0].Root.ProcessId -eq 26560)
Check 'counts every process of the tree' ($t[0].Members.Count -eq 5)
Check 'names the word it matched' ($t[0].Matched -eq 'precompute:sweep')

$t = Find-LeftOverTree $procs ([datetime]'2026-12-06 19:50:16') $now 'bash repro.sh'
Check 'finds the tree of a script the command ran, by the script name' (@($t).Count -eq 1 -and $t[0].Root.ProcessId -eq 60000 -and $t[0].Members.Count -eq 2)
Check 'leaves out a script of another session that started at the same time' (!@($t | ? { $_.Root.ProcessId -eq 45220 }).Count)

$t = Find-LeftOverTree $procs ([datetime]'2026-12-06 19:58:20') $now 'python long_job.py'
Check 'reads a PID reused by a newer process as a lost parent' (@($t).Count -eq 1 -and $t[0].Root.ProcessId -eq 70001)

$t = Find-LeftOverTree $procs ([datetime]'2026-12-06 18:00:00') $now 'sleep 300'
Check 'quiet when nothing ties a lost-parent tree to the task' (@($t).Count -eq 0)

$t = Find-LeftOverTree $procs ([datetime]'2026-12-06 19:52:00') $now 'npm run precompute:sweep'
Check 'leaves out trees that started before the task' (@($t).Count -eq 0)

$t = Find-LeftOverTree $procs ([datetime]'2026-12-06 19:54:00') $now 'npm run precompute:sweep'
Check 'leaves out a process still linked to its parent' (@($t).Count -eq 0)

$w = Get-CommandWords 'cd /c/Main/Project/app && npx tsx scripts/build-data.ts --release 26.24 > out.txt 2>&1; echo done'
Check 'keeps the file name of a path' ($w -contains 'build-data.ts')
Check 'drops common command words and numbers' (!($w -contains 'echo') -and !($w -contains 'done') -and !($w -contains '26.24'))

$t = Find-LeftOverTree $procs ([datetime]'2026-12-06 19:50:16') $now 'npm run precompute:sweep'
$msg = Format-LeftOverMessage $t 'b1' 'npm run precompute:sweep'
Check 'message names the root and how to stop it' ($msg.Contains('PID 26560') -and $msg.Contains('taskkill /T /F'))

# A second real case: `npm run hold` (node -e "setInterval(...)") started from Git Bash in
# the background. TaskStop stopped every MSYS process, including the npm shim's bash that had
# no parent, but not the Windows node that the script's bash started.
$before = @(
    P 4240 18084 'claude.exe' '07:47:00' 'claude'
    P 40616 4240 'bash.exe' '20:40:55.570' 'bash.exe -c "source snapshot; cd /c/tmp/orphan-repro && x=np; npm run hold"'
    P 41100 40616 'bash.exe' '20:40:55.616' 'bash.exe -c "source snapshot; ..."'
    P 49000 41100 'conhost.exe' '20:40:55.660' 'conhost.exe 0x4'
    P 46236 24472 'bash.exe' '20:40:56.002' 'bash.exe "/c/Program Files/nodejs/npm" run hold'
    P 48040 46236 'bash.exe' '20:40:57.344' 'bash.exe "/c/Program Files/nodejs/npm" run hold'
    P 51500 48040 'node.exe' '20:40:57.452' '"C:\Program Files\nodejs\node.exe" npm-cli.js run hold'
    P 2852 51500 'bash.exe' '20:40:58.163' 'bash.exe -c "node -e \"setInterval(()=>{},1000)\""'
    P 15100 2852 'node.exe' '20:40:58.502' '"C:\Program Files\nodejs\node.exe" -e setInterval(()=>{},1000)'
    # Another session's script with no parent link, running on through the stop.
    P 45300 99997 'bash.exe' '20:40:57.000' 'bash.exe run.sh other-work'
    P 45301 45300 'node.exe' '20:40:57.500' 'node other-work.js'
)
$after = @(
    P 4240 18084 'claude.exe' '07:47:00' 'claude'
    P 15100 2852 'node.exe' '20:40:58.502' '"C:\Program Files\nodejs\node.exe" -e setInterval(()=>{},1000)'
    P 45300 99997 'bash.exe' '20:40:57.000' 'bash.exe run.sh other-work'
    P 45301 45300 'node.exe' '20:40:57.500' 'node other-work.js'
    # A console host left a moment after its process.
    P 49000 41100 'conhost.exe' '20:40:55.660' 'conhost.exe 0x4'
)
$start = [datetime]'2026-12-06 20:40:55.564'
$stopAt = [datetime]'2026-12-06 20:41:10'
$t = Find-LeftOverTree $after $start $stopAt 'cd /c/tmp/orphan-repro && x=np; "${x}m" run hold' $before
Check 'finds a process whose parent the stop took' (@($t).Count -eq 1 -and $t[0].Root.ProcessId -eq 15100 -and $t[0].LostParent.ProcessId -eq 2852)
Check 'leaves out a parentless script that had no parent before the stop either' (!@($t | ? { $_.Root.ProcessId -eq 45300 }).Count)
Check 'leaves out console hosts' (!@($t | ? { $_.Root.Name -eq 'conhost.exe' }).Count)
$t = Find-LeftOverTree $after $start $stopAt 'cd /c/tmp/orphan-repro && x=np; "${x}m" run hold' $null
Check 'without the saved list, the word match alone misses this shape' (@($t).Count -eq 0)
$msg = Format-LeftOverMessage (Find-LeftOverTree $after $start $stopAt 'x' $before) 'b2' 'x'
Check 'message says the stop took only the parent' ($msg.Contains('親 PID 2852 bash.exe だけが止まった'))

# Scripts of other sessions that have no parent link while running normally, seen on a
# real process list: they must not be taken by the word match.
$others = @(
    P 36708 99990 'bash.exe' '20:35:40' 'bash.exe /c/Main/Project/dotfiles/bin/watch-run C:\Users\u\AppData\Local\Temp\claude\98910a5836a841d0\11111111-2222-3333-4444-555555555555\tasks\bother.output 30 ^\[exited'
    P 4832 99991 'bash.exe' '20:35:34' 'bash.exe /c/Users/u/.claude/skills/claude-credit/run.sh --model x --cwd /c/Main/Project/notes'
    P 4900 99992 'bash.exe' '20:35:41' 'bash.exe /c/Main/Project/dotfiles/bin/watch-run C:\Users\u\AppData\Local\Temp\claude\98910a5836a841d0\80b5c77c-43af-44eb-b58a-5d10f748a936\tasks\bmine.output 30 ^\[exited'
)
$mine = '80b5c77c-43af-44eb-b58a-5d10f748a936'
$t = Find-LeftOverTree $others ([datetime]'2026-12-06 20:35:38') ([datetime]'2026-12-06 20:40:00') "WATCH_RUN_POLL=5 watch-run 'C:\Users\u\AppData\Local\Temp\claude\98910a5836a841d0\$mine\tasks\bmine.output' 30 '^\[exited with code'" $null $mine
Check 'leaves out a watch-run of another session' (!@($t | ? { $_.Root.ProcessId -eq 36708 }).Count)
Check 'still finds a watch-run of this session for the stopped task' (@($t | ? { $_.Root.ProcessId -eq 4900 }).Count -eq 1)
$t = Find-LeftOverTree $others ([datetime]'2026-12-06 20:35:33') ([datetime]'2026-12-06 20:40:00') 'cd /c/Main/Project/notes && bash scripts/check-docs.sh --quiet' $null $mine
Check 'does not use the cd target as a word' (@($t).Count -eq 0)
$t = Find-LeftOverTree $others ([datetime]'2026-12-06 20:35:20') ([datetime]'2026-12-06 20:40:00') 'bash /c/Users/u/.claude/skills/claude-credit/run.sh --model y' $null $mine
Check 'leaves out a root that started more than 10 seconds after the task' (@($t).Count -eq 0)
$w = Get-CommandWords 'cd "/c/Main/Project/my app" && npm run build; pushd /c/tmp/work; Set-Location C:\Main\Project\notes'
Check 'drops cd, pushd and Set-Location targets' (!($w -contains 'my app') -and !($w -contains 'work') -and !($w -contains 'notes') -and ($w -contains 'build'))

# A PID reused after the stop: the new process with the old PID is not the old parent.
$afterReuse = $after + @(P 2852 1 'notepad.exe' '20:41:05' 'notepad.exe')
$t = Find-LeftOverTree $afterReuse $start $stopAt 'x' $before
Check 'reads the old parent as gone when its PID now belongs to a newer process' (@($t).Count -eq 1 -and $t[0].Root.ProcessId -eq 15100)

if ($fail) { "$fail failed"; exit 1 } else { 'all passed' }
