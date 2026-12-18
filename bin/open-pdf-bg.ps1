# Open a PDF in SumatraPDF and give the focus back to the window that had it (called by open-pdf-bg).
# SumatraPDF brings its window to the front whatever window style it is started with (with tabs on, a running
# instance opens the file in a tab and activates itself), so the previous foreground window is activated again.
param([Parameter(Mandatory)][string]$File, [Parameter(Mandatory)][string]$Exe, [int]$Page = 0, [switch]$Min)

Add-Type -Namespace OpenPdfBg -Name U -MemberDefinition @'
public delegate bool EnumProc(System.IntPtr h, System.IntPtr l);
[DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc cb, System.IntPtr l);
[DllImport("user32.dll")] public static extern System.IntPtr GetForegroundWindow();
[DllImport("user32.dll")] public static extern bool SetForegroundWindow(System.IntPtr h);
[DllImport("user32.dll")] public static extern bool ShowWindow(System.IntPtr h, int cmd);
[DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(System.IntPtr h, out uint p);
[DllImport("user32.dll")] public static extern bool AttachThreadInput(uint a, uint b, bool attach);
[DllImport("kernel32.dll")] public static extern uint GetCurrentThreadId();
[DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetWindowText(System.IntPtr h, System.Text.StringBuilder s, int n);
[DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetClassName(System.IntPtr h, System.Text.StringBuilder s, int n);
'@
$U = [OpenPdfBg.U]

function Get-Text($h, [switch]$Class) {
    $sb = New-Object System.Text.StringBuilder 512
    if ($Class) { [void]$U::GetClassName($h, $sb, 512) } else { [void]$U::GetWindowText($h, $sb, 512) }
    $sb.ToString()
}
# SumatraPDF's frame windows; the title names the active tab's file
function Get-Frames {
    $list = New-Object System.Collections.ArrayList
    $cb = [OpenPdfBg.U+EnumProc] { param($h, $l) if ((Get-Text $h -Class) -eq 'SUMATRA_PDF_FRAME') { [void]$list.Add($h) }; $true }
    [void]$U::EnumWindows($cb, [IntPtr]::Zero)
    $list
}
function Set-Front($h) {
    # a background process may not take the foreground; sharing the input state of the current foreground thread
    # lets it
    $p = 0
    $fg = $U::GetWindowThreadProcessId($U::GetForegroundWindow(), [ref]$p)
    $me = $U::GetCurrentThreadId()
    [void]$U::AttachThreadInput($me, $fg, $true)
    [void]$U::SetForegroundWindow($h)
    [void]$U::AttachThreadInput($me, $fg, $false)
}

$name = [IO.Path]::GetFileName($File)
if (Get-Frames | Where-Object { (Get-Text $_) -like "$name - *" }) {
    "already open (reloads when its window gets the focus): $name"; exit 0
}

$prev = $U::GetForegroundWindow()
$arg = @()
if ($Page -gt 0) { $arg += '-page', $Page }
Start-Process -FilePath $Exe -ArgumentList ($arg + "`"$File`"")

# wait for the file's window, then keep the focus where it was for a while, since SumatraPDF may activate itself a
# little after the window appears
$deadline = (Get-Date).AddSeconds(8); $settled = $null; $frame = $null
while ((Get-Date) -lt $deadline) {
    Start-Sleep -Milliseconds 50
    $fg = $U::GetForegroundWindow()
    if ($fg -ne $prev -and (Get-Text $fg -Class) -eq 'SUMATRA_PDF_FRAME') { Set-Front $prev }
    if (-not $frame) { $frame = Get-Frames | Where-Object { (Get-Text $_) -like "$name - *" } | Select-Object -First 1 }
    if ($frame -and -not $settled) { $settled = (Get-Date).AddMilliseconds(1500) }
    if ($settled -and (Get-Date) -gt $settled) { break }
}
if (-not $frame) { "opened, but no SumatraPDF window shows $name yet"; exit 1 }
if ($Min) { [void]$U::ShowWindow($frame, 7) } # SW_SHOWMINNOACTIVE
$front = if ($U::GetForegroundWindow() -eq $prev) { 'the previous window kept the focus' } else { 'the focus moved' }
"opened in the background: $name ($front)"
