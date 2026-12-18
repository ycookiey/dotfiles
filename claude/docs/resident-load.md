# 常駐 tool の負荷 (Windows)

## 設計方針

- 常駐 tool は定期処理の間隔を詰めない。OS の通知 (SetWinEventHook・ReadDirectoryChangesW 等) や相手からの知らせで動き、何も起きない間は走らない形にする。ゲーム中など無操作でも負荷が出ない
- 前面のアプリへの同期呼び出し (SendMessage・AttachThreadInput・UI Automation) を定期的に行わない。前面のアプリ (ゲーム等) のスレッドが答える。やむを得ないなら SendMessageTimeout(SMTO_ABORTIFHUNG)
- 最前面の窓は、位置・状態が変わったときだけ動かし描き直す
- Shell_NotifyIcon(NIM_MODIFY) を連発しない。毎回 explorer への通知になり、explorer の CPU に出る (16ms ごとの書き換えで explorer が 70 秒あたり 3 秒以上増えた実例)
- 定期的に外部コマンドを起動しない。Windows はプロセスの起動が重い (1 回 100ms 超・Defender の検査つき)

## 負荷の調べ方

- 各プロセスの `TotalProcessorTime` の差分を 1 秒刻みで 70 秒、2 回測る (揺れが大きく 1 回では判断不可)。合計だけでなく山の位置 (何秒ごとか) も見る
- 前後で比べるときは前面の窓を同じにする。前面のアプリによって、常駐 tool の動き (キャレットの有無等) が変わる
- 他のプロセスへの同期呼び出しの CPU は、呼ばれた側に計上される。疑う tool を止めて、相手 (前面のアプリ・explorer) の CPU の変化を見る
- 短命なプロセスは Get-Process で捕まらない。起動回数は管理者でなくても `__InstanceCreationEvent WITHIN 0.1` (Win32_Process) の WMI イベントで取れる (`Win32_ProcessStartTrace` は管理者が要る)。0.1 秒のポーリングなので取りこぼし、下限として扱う
- 計測中は自分の重いコマンド (全 tree の grep 等) を走らせない。別 session の作業 (test 等) も混ざるので、`ListAgents` で busy の session を確かめる
- 周期的に動く処理は、何も表示・処理しない状態で動かして、先に CPU を測る。描画だけを測っていると、裏の周期処理(プロセスの一覧など)の重さに気づけない
- プロセスの一覧を周期的に読むなら、Toolhelp のスナップショット(数百個で十数ミリ秒)でなく、ID の一覧(`EnumProcesses`。0.1 ミリ秒未満)を読み、新しい ID だけを 1 回開く
- 実行中のプロセスから読んだ実行ファイル名は今の名前で、作成時の名前とは限らない(更新のときに実行中の exe を改名するアプリがある)。名前の完全一致で数えない

## 低レベルのフック (WH_KEYBOARD_LL・WH_MOUSE_LL)

- フックを入れると、全てのキーの押下・解放 (ゲームの打鍵を含む) が、相手に渡る前にそのプロセスを通る。そのプロセスが忙しいと入力が遅れる。要る間だけ入れる (ゲーム中・修飾キーを押していない間は外す)
- Windows は Win+英字のショートカットを押さえていて、RegisterHotKey での登録が失敗する。AutoHotkey は黙ってフックで受ける。`HKCU\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced` の `DisabledHotkeys` (文字列) にその文字を入れ、explorer を再起動すると登録できる
- RegisterHotKey の失敗 (1409) は、誰かが登録済みというだけで、持ち主は分からない。Win+英字でも常駐ツール(ランチャーなど)のことがある。持ち主を書くときは確かめてから。成功も未使用を意味しない(Alt+Esc のように Windows が内部で処理するキーは登録できてしまう)
- AutoHotkey でどちらで受けるかは、試験用のスクリプトで `ListHotkeys` を開き、Edit1 の文字を読んで確かめる (`reg` = 登録、`k-hook` = フック)。管理者で動くスクリプトの中は、管理者でない側から読めない
- AutoHotkey の `#HotIf` (窓ごとの割り当て) と `$` 付きの割り当てはフックを使う。`Suspend(true)` でフックは外れる。`#SuspendExempt` を付けた RegisterHotKey の割り当ては、Suspend 中も効き、フックは外れたまま
- 管理者で動く AutoHotkey へ、管理者でない側から頼みごとをするときは、名前を付けたメッセージ (RegisterWindowMessage) を 1 つだけ `ChangeWindowMessageFilterEx` で通す。WM_COMMAND を通すと、終了・一時停止なども外から操作できてしまう
