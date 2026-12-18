#Requires -Version 7.0
# ahk-reload — 動いている AutoHotkey のスクリプトに、読み込み直しを頼む
# autohotkey/shortcuts.ahk は .ahk の変更を見張らない(書き換えの途中の状態を読み込まないため)。編集を終えたらこれで読み込み直す。
# スクリプトは管理者で動くので、管理者でない側から送れるよう、この名前のメッセージだけを受け付けている
$ErrorActionPreference = 'Stop'

Add-Type -Namespace AhkReload -Name Native -MemberDefinition @'
[DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern uint RegisterWindowMessageW(string name);
[DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern IntPtr FindWindowExW(IntPtr parent, IntPtr after, string cls, string title);
[DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetWindowTextW(IntPtr hwnd, System.Text.StringBuilder text, int max);
[DllImport("user32.dll")] public static extern bool PostMessageW(IntPtr hwnd, uint msg, IntPtr wParam, IntPtr lParam);
[DllImport("user32.dll")] public static extern bool IsWindow(IntPtr hwnd);
'@

# スクリプトごとに 1 つある、隠れた主窓 (クラス名 AutoHotkey、題はスクリプトのパス)
function Get-AhkWindow {
    $h = [IntPtr]::Zero
    while (($h = [AhkReload.Native]::FindWindowExW([IntPtr]::Zero, $h, 'AutoHotkey', [NullString]::Value)) -ne [IntPtr]::Zero) {
        $title = [Text.StringBuilder]::new(1024)
        [void][AhkReload.Native]::GetWindowTextW($h, $title, $title.Capacity)
        [pscustomobject]@{ Hwnd = $h; Title = "$title" }
    }
}

$msg = [AhkReload.Native]::RegisterWindowMessageW('AutoHotkey.ReloadRequest')
$windows = @(Get-AhkWindow)
if (!$windows) { throw 'AutoHotkey のスクリプトが動いていない' }
foreach ($w in $windows) { [void][AhkReload.Native]::PostMessageW($w.Hwnd, $msg, [IntPtr]::Zero, [IntPtr]::Zero) }

# 読み込み直したスクリプトは主窓を作り直すので、元の主窓が消えたかで見分ける
$deadline = (Get-Date).AddSeconds(3)
do {
    Start-Sleep -Milliseconds 100
    $pending = @($windows | ? { [AhkReload.Native]::IsWindow($_.Hwnd) })
} while ($pending -and (Get-Date) -lt $deadline)

$reloaded = @($windows | ? { $_ -notin $pending })
foreach ($w in $reloaded) { echo "読み込み直した: $($w.Title)" }
foreach ($w in $pending) { echo "受け付けなかった: $($w.Title)" }
if (!$reloaded) { throw '読み込み直したスクリプトが無い' }
