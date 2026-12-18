# startup/register.ps1 -Action Register|Unregister|RegisterLocalhosty
param(
    [Parameter(Mandatory)]
    [ValidateSet("Register", "Unregister", "RegisterLocalhosty")]
    [string]$Action
)

. "$PSScriptRoot\..\pwsh\aliases.ps1"

# Two tasks (startup/manager.ps1): the logon task runs with highest
# privileges and starts only what needs them, then runs the user task, which
# starts everything else with the normal (limited) user token.
$TaskName   = "CustomStartupManager"
$UserTask   = "CustomStartupManager-User"
$Pwsh       = (Get-Command pwsh).Source
$ScriptPath = "$PSScriptRoot\manager.ps1"
$RegKey     = "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run"

# WezTerm gets its own logon task with no PowerShell in front of it: right after logon the tasks' PowerShell
# took about 20 s to reach its first line (every logon in the logs; 0.5 s once warm), and WezTerm, started by the
# user task after the logon task, came up about 30 s after logon. manager.ps1 still starts it when it is not
# running (the task missing or WezTerm already closed).
$WezTermTask = "CustomStartupManager-WezTerm"

# A scoop shim starts the real program as a child and waits for it; the task runs the real one directly.
function Resolve-Shim([string]$Path) {
    $shim = [IO.Path]::ChangeExtension($Path, '.shim')
    if (tp $shim) {
        $line = gc $shim | ? { $_ -match '^\s*path\s*=' } | select -First 1
        if ($line -match '=\s*"?([^"]+)"?\s*$') { return $Matches[1] }
    }
    $Path
}

# Every 5 minutes, stops processes left with no parent (bin/reap-orphans.ps1).
# conhost --headless keeps a console window from flashing up each time.
$ReaperTask   = "OrphanReaper"
$ReaperScript = (Resolve-Path "$PSScriptRoot\..\bin\reap-orphans.ps1").Path

# Run-key entries (value names, compared trimmed) of apps manager.ps1 starts itself. Explorer was seen
# (Shell-Core/Operational events 9707/9708) starting Run-key apps one after another and waiting about
# 30 s on each that keeps running, so these got started a second time minutes after logon. Turned
# off the way Task Manager's Startup apps page does it (first byte 3
# = disabled, 2 = enabled, then the change time as a FILETIME): the installer's Run value stays and
# the entry can be turned back on from that page.
# NVIDIA Broadcast (2.3.0) undoes this on every launch while its own setting "Launch on startup" (Japanese
# UI: 「スタートアップで起動する」) is on: it writes its Run entry again and clears the StartupApproved value
# (its log: "Auto-launch intent is on. Asserting the Windows entry."). Explorer then starts it a second
# time, and Broadcast shows its window for that second start even with --launch-hidden. Turn that setting
# off: Broadcast then removes its Run entry, and manager.ps1 is the only thing that starts it.
$ManagedRunEntries = 'LGHUB', 'NVIDIA Broadcast'
$ApprovedKey       = "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run"

function Set-ManagedRunEntries([bool]$Enabled) {
    if (!(tp $ApprovedKey)) { [void](ni $ApprovedKey -Force) }
    $names = (gp $RegKey -ea 0).PSObject.Properties.Name | ? { $_.Trim() -in $ManagedRunEntries }
    foreach ($name in $names) {
        $value = [byte[]]::new(12)
        $value[0] = $Enabled ? 2 : 3
        [BitConverter]::GetBytes((Get-Date).ToFileTime()).CopyTo($value, 4)
        sp $ApprovedKey -Name $name -Value $value -Type Binary
        wh "$($Enabled ? 'Enabled' : 'Disabled') Run entry: $($name.Trim())" -Fo Green
    }
}

function Register-Reaper {
    $action    = New-ScheduledTaskAction -Execute "conhost.exe" -Argument "--headless `"$Pwsh`" -NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$ReaperScript`""
    $trigger   = New-ScheduledTaskTrigger -Once -At (Get-Date) -RepetitionInterval ([timespan]'0:5:0')
    $principal = New-ScheduledTaskPrincipal -UserId $env:USERNAME -RunLevel Limited -LogonType Interactive
    $settings  = New-ScheduledTaskSettingsSet -ExecutionTimeLimit ([timespan]'0:2:0') -MultipleInstances IgnoreNew -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
    [void](Register-ScheduledTask -TaskName $ReaperTask -Action $action -Trigger $trigger -Principal $principal -Settings $settings -Force)
    wh "Registered: $ReaperTask (TaskScheduler)" -Fo Green
}

# yLocalhosty (the yLocalhosty repo next to dotfiles): a small server on 127.0.0.1:80 that sends
# http://<name>.localhost/ on to each local tool's port and lists the tools for the start page. Its list of
# sites lives outside dotfiles (see the repo's README). Skipped when the repo is not there.
$LocalhostyTask   = "yLocalhosty"
$LocalhostyScript = [IO.Path]::GetFullPath("$PSScriptRoot\..\..\yLocalhosty\ylocalhosty.py")

# Needs no administrator rights: `register.ps1 -Action RegisterLocalhosty` registers only this task.
# pythonw runs it without a console window. The task's process is the server itself, so no time limit. The
# logon trigger starts it, and the 5-minute trigger starts it again if it has stopped (IgnoreNew skips that
# run while it is up).
function Register-Localhosty {
    if (!(tp $LocalhostyScript)) {
        wh "Skipped: $LocalhostyTask ($LocalhostyScript not found)" -Fo Yellow
        return
    }
    $pythonw = (Get-Command pythonw -ea 0).Source
    if (!$pythonw) {
        wh "Skipped: $LocalhostyTask (pythonw not found)" -Fo Yellow
        return
    }
    $pythonw   = Resolve-Shim $pythonw
    $action    = New-ScheduledTaskAction -Execute $pythonw -Argument "`"$LocalhostyScript`"" -WorkingDirectory (Split-Path $LocalhostyScript)
    $triggers  = @(
        (New-ScheduledTaskTrigger -AtLogOn -User $env:USERNAME),
        (New-ScheduledTaskTrigger -Once -At (Get-Date) -RepetitionInterval ([timespan]'0:5:0'))
    )
    $principal = New-ScheduledTaskPrincipal -UserId $env:USERNAME -RunLevel Limited -LogonType Interactive
    $settings  = New-ScheduledTaskSettingsSet -ExecutionTimeLimit ([timespan]::Zero) -Priority 4 -MultipleInstances IgnoreNew -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
    [void](Register-ScheduledTask -TaskName $LocalhostyTask -Action $action -Trigger $triggers -Principal $principal -Settings $settings -Force)
    wh "Registered: $LocalhostyTask (TaskScheduler, $pythonw)" -Fo Green
}

function Register-Startup {
    if (!(tp $ScriptPath)) {
        wh "Error: manager.ps1 not found" -Fo Red
        exit 1
    }

    if (!(isadmin)) { elevate "-ExecutionPolicy Bypass -File `"$PSCommandPath`" -Action Register" }

    # 旧レジストリ登録を解除
    if (gp $RegKey -Name $TaskName -ea 0) {
        rp $RegKey -Name $TaskName
        wh "Removed old registry entry" -Fo Gray
    }

    # Shared by both tasks. Priority 4 = NORMAL_PRIORITY_CLASS. The default 7 (BelowNormal) is
    # inherited by every app manager.ps1 starts (AHK hotkeys, and everything launched from them).
    # The battery switches keep the tasks from being skipped on a laptop running on battery.
    $settings  = New-ScheduledTaskSettingsSet -ExecutionTimeLimit ([timespan]'0:5:0') -Priority 4 -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries

    # -NoProfile (both tasks): manager.ps1 loads the aliases it needs itself. The shells opened in
    # the WezTerm it starts (nushell) set their own PATH and STARSHIP_CONFIG, so the profile's env
    # is not needed.
    # Registered first: the logon task runs it.
    $action    = New-ScheduledTaskAction -Execute $Pwsh -Argument "-NoProfile -ExecutionPolicy Bypass -W Hidden -NonInteractive -File `"$ScriptPath`" -Part User"
    $principal = New-ScheduledTaskPrincipal -UserId $env:USERNAME -RunLevel Limited -LogonType Interactive
    [void](Register-ScheduledTask -TaskName $UserTask -Action $action -Principal $principal -Settings $settings -Force)
    wh "Registered: $UserTask (TaskScheduler, on demand)" -Fo Green

    $action    = New-ScheduledTaskAction -Execute $Pwsh -Argument "-NoProfile -ExecutionPolicy Bypass -W Hidden -NonInteractive -File `"$ScriptPath`" -Part Elevated"
    $trigger   = New-ScheduledTaskTrigger -AtLogOn
    $principal = New-ScheduledTaskPrincipal -UserId $env:USERNAME -RunLevel Highest -LogonType Interactive
    [void](Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Principal $principal -Settings $settings -Force)
    wh "Registered: $TaskName (TaskScheduler)" -Fo Green

    # The task's process is WezTerm itself and keeps running, so no time limit (the 5 minutes above would stop it).
    $wezterm   = Resolve-Shim (Get-Command wezterm-gui).Source
    $action    = New-ScheduledTaskAction -Execute $wezterm -WorkingDirectory $HOME
    $trigger   = New-ScheduledTaskTrigger -AtLogOn -User $env:USERNAME
    $principal = New-ScheduledTaskPrincipal -UserId $env:USERNAME -RunLevel Limited -LogonType Interactive
    $wtSettings = New-ScheduledTaskSettingsSet -ExecutionTimeLimit ([timespan]::Zero) -Priority 4 -MultipleInstances IgnoreNew -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
    [void](Register-ScheduledTask -TaskName $WezTermTask -Action $action -Trigger $trigger -Principal $principal -Settings $wtSettings -Force)
    wh "Registered: $WezTermTask (TaskScheduler, $wezterm)" -Fo Green
    Register-Reaper
    Register-Localhosty
    Set-ManagedRunEntries $false
}

function Unregister-Startup {
    if (Get-ScheduledTask -TaskName $TaskName -ea 0) {
        Unregister-ScheduledTask -TaskName $TaskName -Con:$false
        wh "Unregistered: $TaskName" -Fo Green
    } else {
        wh "Not registered" -Fo Yellow
    }
    if (Get-ScheduledTask -TaskName $UserTask -ea 0) {
        Unregister-ScheduledTask -TaskName $UserTask -Con:$false
        wh "Unregistered: $UserTask" -Fo Green
    }
    if (Get-ScheduledTask -TaskName $WezTermTask -ea 0) {
        Unregister-ScheduledTask -TaskName $WezTermTask -Con:$false
        wh "Unregistered: $WezTermTask" -Fo Green
    }
    if (Get-ScheduledTask -TaskName $ReaperTask -ea 0) {
        Unregister-ScheduledTask -TaskName $ReaperTask -Con:$false
        wh "Unregistered: $ReaperTask" -Fo Green
    }
    if (Get-ScheduledTask -TaskName $LocalhostyTask -ea 0) {
        Unregister-ScheduledTask -TaskName $LocalhostyTask -Con:$false
        wh "Unregistered: $LocalhostyTask" -Fo Green
    }
    # Nothing starts these apps without the tasks.
    Set-ManagedRunEntries $true
}

switch ($Action) {
    "Register"   { Register-Startup }
    "Unregister" { Unregister-Startup }
    "RegisterLocalhosty" { Register-Localhosty }
}
