# Scoop + PortableApps wrapper 起動

scoop 経由の PortableApps 系アプリ (`xxx-portable.exe` で起動するもの, e.g. `discord-portable`, `vscode-portable`, `signal-portable`) は **wrapper exe を直接起動**するのが正規。

## 罠

URI ハンドラ (`scheme:`) や Squirrel が作るスタートメニューショートカットを経由すると、wrapper が行う env/user-data-dir/cleanup setup を飛ばすため不安定 or 壊れる。

例: `discord:` URI は HKCU にバージョン入り `app\app-<ver>\Discord.exe` を直接指して登録される。Discord update で stale 化する可能性。

## 対処

ランチャー定義は wrapper exe を直接指定:
- dotcli: `type = "exe"`, `path = '{USERPROFILE}\scoop\apps\<app>\current\<app>-portable.exe'`
- PowerShell: `Start-Process "$env:USERPROFILE\scoop\apps\<app>\current\<app>-portable.exe"`

## 罠: wrapper の外に残ったインスタンス

wrapper 経由で起動した Electron アプリが自身を再起動すると、wrapper の外で動き続ける(トレイ常駐・窓なし)。再起動の仕組みは推定で app.relaunch(根拠: CommandLine の引数が引用符付き・親プロセスは消滅済み)。この状態で wrapper を起動すると既存側へ引き継がず、スプラッシュで止まって開かない(discord-portable で確認)。
- 目印: wrapper のログに `Unable to move the cache: アクセスが拒否されました` が出て、メイン窓の読込完了(Discord は `did-finish-load web2`)が出ない
- 調べ方: `Get-CimInstance Win32_Process -Filter "Name='<App>.exe'"` の CreationDate・ParentProcessId・CommandLine で、同じ `--user-data-dir` の本体が複数あるかを見る
- 対処: dotcli の launcher に `kill_first = ["<App>.exe", "<app>-portable.exe"]`(`dotcli kill-image` で終了させ、消えるまで待ってから起動)

## scoop の rustup: cargo の置き場所

- `CARGO_HOME` = `%USERPROFILE%\scoop\persist\rustup\.cargo`(既定の `~/.cargo` ではない)
- crate のソース: `$CARGO_HOME/registry/src/<index>/<crate>-<ver>/`、または `cargo metadata --format-version 1` の `packages[].manifest_path`
- `~/.cargo` を探して無い → `find /` で探さない(ディスク全体の走査で時間切れ)

## historical artifact

Discord 本体 / Squirrel が起動時に作る `Discord Inc\Discord.lnk` 等は cold start で再生成されない one-time artifact のことがある (cold start 60 秒検証済み)。残存していれば手動削除で恒久対処。
