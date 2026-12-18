; AutoHotkey Shortcuts

#Include "discord.ahk"
#Include "wezterm.ahk"

; .ahk の変更は見張らない(書き換えの途中の状態を読み込まないため)。編集を終えてから、dotfiles の
; ahk-reload (bin/ahk-reload.ps1) で読み込み直す。AHK は管理者で動くので、管理者でない側から
; 送られるメッセージのうち、この名前のものだけを ChangeWindowMessageFilterEx で通す
ReloadMsg := DllCall("RegisterWindowMessage", "Str", "AutoHotkey.ReloadRequest", "UInt")
DllCall("ChangeWindowMessageFilterEx", "Ptr", A_ScriptHwnd, "UInt", ReloadMsg, "UInt", 1, "Ptr", 0)
OnMessage(ReloadMsg, (*) => Reload())

; Windows のシェルの知らせ(新しい窓・前面の窓の切り替え)で動く。定期的に確かめる処理は持たない
; - 新しい窓が UAC のダイアログ(consent.exe)なら、前面にする
; - ゲームが前面にある間は Suspend する。Suspend すると、$ 付きのホットキーのための
;   キーボードの低レベルのフックが外れ、ゲームのキー入力がこのスクリプトを通らない
; - WezTerm のペインの番号を出したまま離れた窓に戻ったら、番号を消す (wezterm.ahk)
; AHK は管理者で動く(startup manager で昇格起動)ので、通常の権限の explorer からの知らせを
; ChangeWindowMessageFilterEx で通す
ShellHookMsg := DllCall("RegisterWindowMessage", "Str", "SHELLHOOK", "UInt")
DllCall("ChangeWindowMessageFilterEx", "Ptr", A_ScriptHwnd, "UInt", ShellHookMsg, "UInt", 1, "Ptr", 0)
DllCall("RegisterShellHookWindow", "Ptr", A_ScriptHwnd)
OnMessage(ShellHookMsg, OnShellMessage)

OnShellMessage(wParam, lParam, *) {
    ; HSHELL_RUDEAPPACTIVATED は HSHELL_WINDOWACTIVATED に 0x8000 を足した値
    switch wParam & 0x7FFF {
        case 1: FocusIfUAC(lParam)        ; HSHELL_WINDOWCREATED
        case 4:                           ; HSHELL_WINDOWACTIVATED
            SuspendWhileGame(lParam)
            PaneNumbersOnActivated(lParam)
    }
}

FocusIfUAC(hwnd) {
    ; ahk_exe では検知できないため、クラスで見分ける
    try {
        if WinGetClass(hwnd) = "Credential Dialog Xaml Host"
            WinActivate(hwnd)
    }
}

SuspendWhileGame(hwnd) {
    try path := FinalPath(WinGetProcessPath(hwnd))
    catch
        return
    inGame := GameExes().Has(path)
    if inGame != A_IsSuspended
        Suspend(inGame)
}

; Windows が Xbox Game Bar のために記録しているゲームの一覧(実行ファイルのパス)。
; 読み直すのは、前面の窓が切り替わったときで、前回から 60 秒以上たっている場合だけ
GameExes() {
    static exes := Map(), loadedAt := 0
    if loadedAt && A_TickCount - loadedAt < 60000
        return exes
    exes := Map()
    loop reg "HKCU\System\GameConfigStore\Children", "K" {
        try path := RegRead(A_LoopRegKey "\" A_LoopRegName, "MatchedExeFullPath")
        catch
            continue
        if path != ""
            exes[FinalPath(path)] := true
    }
    loadedAt := A_TickCount
    return exes
}

; ジャンクションやシンボリックリンクを解決した実体のパス(小文字)。一覧と動いているプロセスで、
; 同じ実行ファイルが別の経路で書かれることがある(例: Scoop の Steam は apps\steam\current\steamapps が
; persist へのジャンクション)ので、比べる前に両方をこれで直す。開けないファイルは元のパスを返す
FinalPath(path) {
    ; FILE_READ_ATTRIBUTES、共有はすべて、OPEN_EXISTING、FILE_FLAG_BACKUP_SEMANTICS
    h := DllCall("CreateFileW", "Str", path, "UInt", 0x80, "UInt", 7, "Ptr", 0, "UInt", 3
        , "UInt", 0x02000000, "Ptr", 0, "Ptr")
    if h = -1
        return StrLower(path)
    buf := Buffer(32768 * 2)
    n := DllCall("GetFinalPathNameByHandleW", "Ptr", h, "Ptr", buf, "UInt", 32768, "UInt", 0, "UInt")
    DllCall("CloseHandle", "Ptr", h)
    if !n || n >= 32768
        return StrLower(path)
    final := StrGet(buf, n, "UTF-16")
    if SubStr(final, 1, 8) = "\\?\UNC\"
        final := "\\" SubStr(final, 9)
    else if SubStr(final, 1, 4) = "\\?\"
        final := SubStr(final, 5)
    return StrLower(final)
}

; WezTerm - 既に開いている場合はフォーカス、なければ新規起動
; ゲーム中の Suspend でも止めない。Windows 標準の Win+T を外してあれば (bootstrap.ps1 の DisabledHotkeys)、
; Win+T はフックを使わない登録で受けるので、Suspend 中にキーボードのフックは外れたまま
#SuspendExempt
#t::{
    if WinExist("ahk_exe wezterm-gui.exe")
    {
        WinActivate
    }
    else
    {
        RunUnelevated("wezterm-gui")
    }
}
#SuspendExempt false

; Alt+S (S は Side): ysidepaney の窓へ移る。その窓で押すと、移る前の窓へ戻る。
; 窓が無ければ開き、最後にあった場所に置く
; 題名の形全体で照合する。会話の窓の題名にも「ysidepaney」が入ることがある。
; WezTerm の pane が zoom 中の窓は、題名の先頭に「[Z] 」が付く
SidePaneTitlePattern := "^(\[Z\] )?ysidepaney \[\d+\]$"
SidePaneTitle := SidePaneTitlePattern " ahk_exe wezterm-gui.exe"
; 窓の最後の場所 (x, y, 幅, 高さ, 最大化か) の控え
SidePanePlaceFile := EnvGet("LOCALAPPDATA") "\AutoHotkey\side-pane-place.ini"

!s::{
    static before := 0
    SetTitleMatchMode "RegEx"
    if side := WinActive(SidePaneTitle) {
        RememberSidePanePlace(side)
        if before && WinExist(before)
            WinActivate(before)
        else if other := FindOtherTerminal()
            WinActivate(other)
    } else if target := FindSidePane() {
        RememberSidePanePlace(target)
        before := WinExist("A")
        WinActivate(target)
    } else {
        before := WinExist("A")
        OpenSidePane()
    }
    ; 押し続けたときの連続入力で行き来しないよう、離すまでこの処理を終えない
    KeyWait "s"
}

; ysidepaney を専用の WezTerm (GUI のプロセス) で開き、控えた場所に置いて前面に出す。
; 専用にするのは、会話の窓の GUI が止まったときに巻き込まれないため。会話と同じ GUI で開くなら
; --always-new-process を外す。シェル (nu) の中で動かすのは、scripts/reinstall.sh が
; q で閉じた後、同じ pane のシェルに打ち込んで開き直すため
OpenSidePane() {
    place := ReadSidePanePlace()
    args := "start --always-new-process"
    if place
        args .= " --position=" place.x "," place.y
    RunUnelevated("wezterm-gui", args " -- nu -e ysidepaney")
    ; 題名は TUI が起動してから付ける
    if !hwnd := WinWait(SidePaneTitle, , 15) {
        TrayTip("ysidepaney の窓が開かなかった", "AutoHotkey", "Iconx")
        return
    }
    if place {
        WinMove(place.x, place.y, place.w, place.h, hwnd)
        if place.max
            WinMaximize(hwnd)
    }
    WinActivate(hwnd)
}

RememberSidePanePlace(hwnd) {
    static last := ""
    max := WinGetMinMax(hwnd)
    if max = -1
        return
    WinGetPos(&x, &y, &w, &h, hwnd)
    value := x "," y "," w "," h "," (max = 1 ? 1 : 0)
    if value = last
        return
    DirCreate(RegExReplace(SidePanePlaceFile, "\\[^\\]+$"))
    IniWrite(value, SidePanePlaceFile, "window", "place")
    last := value
}

ReadSidePanePlace() {
    value := IniRead(SidePanePlaceFile, "window", "place", "")
    p := StrSplit(value, ",")
    if p.Length != 5
        return 0
    return {x: Integer(p[1]), y: Integer(p[2]), w: Integer(p[3]), h: Integer(p[4]), max: p[5] = "1"}
}

; ysidepaney の窓を返す。最小化された窓より、表示中の窓を優先する
FindSidePane() {
    minimized := 0
    for hwnd in WinGetList(SidePaneTitle) {
        if WinGetMinMax(hwnd) != -1
            return hwnd
        minimized := minimized || hwnd
    }
    return minimized
}

; 移る前の窓が閉じていたときの戻り先: ysidepaney 以外で一番手前の、最小化されていない WezTerm の窓
FindOtherTerminal() {
    for hwnd in WinGetList("ahk_exe wezterm-gui.exe") {
        title := WinGetTitle(hwnd)
        if title != "" && !RegExMatch(title, SidePaneTitlePattern) && WinGetMinMax(hwnd) != -1
            return hwnd
    }
    return 0
}

; 昇格した AHK の Run は管理者トークンと優先度を子に引き継ぐため、デスクトップの
; explorer に ShellExecute させて Medium IL・通常優先度で起動する (AHK v2 docs の ShellRun)。
; 失敗時に Run へ戻すと端末が黙って管理者になるので、戻さずに通知する。
RunUnelevated(target, args := "", dir := A_WorkingDir) {
    if !A_IsAdmin {
        Run(args = "" ? target : target " " args, dir)
        return
    }
    try {
        ShellRun(target, args, dir)
    } catch Error as e {
        TrayTip("非昇格で起動できない: " target "`n" e.Message, "AutoHotkey", "Iconx")
    }
}

ShellRun(file, args := "", dir := "", operation := "", show := 1) {
    ; SWC_DESKTOP = 8, SWFO_NEEDDISPATCH = 1。explorer が無いと例外になる
    desktop := ComObject("Shell.Application").Windows.FindWindowSW(0, 0, 8, 0, 1)
    tlb := ComObjQuery(desktop
        , "{4C96BE40-915C-11CF-99D3-00AA004AE837}"   ; SID_STopLevelBrowser
        , "{000214E2-0000-0000-C000-000000000046}")  ; IID_IShellBrowser
    ; IShellBrowser.QueryActiveShellView -> IShellView
    ComCall(15, tlb, "ptr*", sv := ComValue(13, 0))  ; VT_UNKNOWN
    ; IID_IDispatch
    NumPut("int64", 0x20400, "int64", 0x46000000000000C0, iidDispatch := Buffer(16))
    ; IShellView.GetItemObject(SVGIO_BACKGROUND) -> IShellFolderViewDual
    ComCall(15, sv, "uint", 0, "ptr", iidDispatch, "ptr*", sfvd := ComValue(9, 0))  ; VT_DISPATCH
    ; IShellDispatch2.ShellExecute
    sfvd.Application.ShellExecute(file, args, dir, operation, show)
}
