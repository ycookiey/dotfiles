#Requires AutoHotkey v2.0

; WezTerm が前面のとき、左 Alt だけを押し続けると、各ペインに番号 (10 番目以降は英字) を重ねて表示する。
; 表示中は、Alt を押したまま数字・英字でそのペインへ移れる。Alt を離すと表示を消す。
; WezTerm 側の割り当てを使う (wezterm/keybinds.lua):
;   Alt+0                    番号の表示 (PaneSelect)。ズーム中なら、ズームを解いて全ペインを見せる
;   Alt+数字                 1〜9 番目のペインへ移る
;   Ctrl+Alt+Shift+英字      10 番目以降のペインへ移る
;   Escape                   番号の表示の取り消し
; 番号はペインが 1 つでも出るので、消すための Escape が中のアプリに届くことはない。
; ズーム中に表示したときは、Alt を離したときにズームし直す (表示中の Alt+Z で、し直すかを切り替える)。
; 表示中にほかの窓へ移ってから Alt を離したとき (Alt+Tab 等) は、その窓が前面に戻ったときに消す。
; 前面の窓の切り替えは、shortcuts.ahk のシェルの知らせ (OnShellMessage) から PaneNumbersOnActivated で受ける。
; 定期的な処理は持たない。待つのは 1 回きりのタイマーで、ほかのキーを見張るのは待っている間だけ

PaneNumbersHoldMs := 250     ; 押し続けてから表示するまでの時間
PaneNumbersLetters := "abcdefghijklmnopqrstuvwxy"  ; 10 番目以降のペインの英字 (wezterm/keybinds.lua の PANE_LETTERS と同じ)
PaneNumbersState := "idle"   ; idle → armed (待っている) → shown (表示中)。skip は、離すまで何もしない
PaneNumbersTarget := 0       ; 押し始めたときに前面だった窓
PaneNumbersWatch := 0        ; 待っている間のキーの見張り
PaneNumbersSeenAt := 0       ; 最後に Alt の押下 (押し続けたときの連続入力を含む) を受けた時刻
PaneNumbersZoom := false     ; Alt を離したときにズームするか
PaneNumbersLeftIn := 0       ; 番号を出したまま離れた窓。前面に戻ったときに消す
PaneNumbersLeftZoom := false ; その窓で、消した後にズームし直すか

#HotIf WinActive("ahk_exe wezterm-gui.exe")
~*LAlt::PaneNumbersArm()
#HotIf PaneNumbersState != "idle"
~*LAlt up::PaneNumbersRelease()
#HotIf PaneNumbersState = "shown"
!z::PaneNumbersToggleZoom()
#HotIf

; 表示中の Alt+英字。上の #HotIf と同じ条件で登録する
HotIf 'PaneNumbersState = "shown"'
for letter in StrSplit(PaneNumbersLetters)
    Hotkey("!" letter, PaneNumbersPickLetter)
HotIf

PaneNumbersArm() {
    global PaneNumbersState, PaneNumbersTarget, PaneNumbersWatch, PaneNumbersSeenAt, PaneNumbersLeftIn
    ; 離れた窓に戻ったことの知らせを受け損ねていた。番号が残っていても、この長押しを離したときに消える
    if PaneNumbersLeftIn = WinExist("A")
        PaneNumbersLeftIn := 0
    stale := A_TickCount - PaneNumbersSeenAt > 1500
    PaneNumbersSeenAt := A_TickCount
    if PaneNumbersState != "idle" {
        ; 押し続けている間は、連続入力でここへ来る。間が空いていれば、離したことを受け損ねている
        if !stale
            return
        PaneNumbersCancel()
    }
    ; ほかの修飾キーやマウスのボタンと一緒なら、別の操作
    if PaneNumbersOtherInput() {
        PaneNumbersState := "skip"
        return
    }
    PaneNumbersState := "armed"
    PaneNumbersTarget := WinExist("A")
    ; 待っている間にほかのキーが押されたら、普通の Alt+キーの操作なので取りやめる
    PaneNumbersWatch := InputHook("V L0")
    PaneNumbersWatch.KeyOpt("{All}", "N")
    PaneNumbersWatch.OnKeyDown := PaneNumbersOnKey
    PaneNumbersWatch.Start()
    SetTimer(PaneNumbersShow, -PaneNumbersHoldMs)
}

PaneNumbersOtherInput() {
    for key in ["Ctrl", "Shift", "LWin", "RWin", "RAlt", "LButton", "RButton", "MButton"]
        if GetKeyState(key)
            return true
    return false
}

PaneNumbersOnKey(hook, vk, sc) {
    global PaneNumbersState
    if vk = 0xA4 || vk = 0x12  ; 左 Alt 自身 (連続入力)
        return
    PaneNumbersCancel()
    PaneNumbersState := "skip"
}

PaneNumbersShow() {
    global PaneNumbersState, PaneNumbersZoom
    if PaneNumbersState != "armed"
        return
    PaneNumbersCancel()
    if !GetKeyState("LAlt") {
        PaneNumbersState := "idle"
        return
    }
    if WinExist("A") != PaneNumbersTarget || PaneNumbersOtherInput() {
        PaneNumbersState := "skip"
        return
    }
    ; ズーム中の窓は、WezTerm の既定の題名の先頭に「[Z] 」が付く
    PaneNumbersZoom := SubStr(WinGetTitle(PaneNumbersTarget), 1, 4) = "[Z] "
    PaneNumbersState := "shown"
    Send "{Blind}0"  ; Alt は押されたままなので Alt+0 になる
}

; 表示中の Alt+Z。WezTerm には送らず、離したときにズームするかを切り替える
; (ズーム中に表示したなら解いたままにし、ズームしていなかったならズームする)
PaneNumbersToggleZoom() {
    global PaneNumbersZoom
    PaneNumbersZoom := !PaneNumbersZoom
}

; 表示中の Alt+英字。Alt は押されたままなので Ctrl+Alt+Shift+英字になる
PaneNumbersPickLetter(hotkeyName) {
    Send "{Blind}^+" SubStr(hotkeyName, 2)
}

PaneNumbersRelease() {
    global PaneNumbersState, PaneNumbersLeftIn, PaneNumbersLeftZoom
    PaneNumbersCancel()
    if PaneNumbersState = "shown" {
        if WinActive("ahk_id " PaneNumbersTarget) {
            Send "{Escape}"
            if PaneNumbersZoom
                Send "!z"
        } else {
            ; ほかの窓へ移っていたら、今は送れない (前面の窓に届く)。その窓が前面に戻ったときに消す
            PaneNumbersLeftIn := PaneNumbersTarget
            PaneNumbersLeftZoom := PaneNumbersZoom
            ; 戻ったことの知らせが、ここより先に来ていた場合 (Alt+Tab の一覧で同じ窓を選び直した等)
            if WinActive("ahk_id " PaneNumbersTarget)
                PaneNumbersOnActivated(PaneNumbersTarget)
        }
    }
    PaneNumbersState := "idle"
}

; 前面の窓が変わったとき (shortcuts.ahk の OnShellMessage から呼ぶ)。番号を出したまま離れた窓に
; 戻ったなら、番号を消す。番号がもう消えていたとき (知らせの受け損ね等) に Escape がペインの中の
; アプリへ届かないよう、Alt+0 で番号を出し直してから Escape で消す
PaneNumbersOnActivated(hwnd) {
    global PaneNumbersLeftIn
    if !PaneNumbersLeftIn || hwnd != PaneNumbersLeftIn
        return
    PaneNumbersLeftIn := 0
    if !WinActive("ahk_id " hwnd)
        return
    Send "!0{Escape}"
    if PaneNumbersLeftZoom
        Send "!z"
}

; タイマーとキーの見張りを止める
PaneNumbersCancel() {
    global PaneNumbersWatch
    SetTimer(PaneNumbersShow, 0)
    if PaneNumbersWatch {
        PaneNumbersWatch.Stop()
        PaneNumbersWatch := 0
    }
}
