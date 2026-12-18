# WezTerm の Lua 設定の罠

nightly 20251201 / Windows で実測。

## 設定の評価時に始めたタイマーが動かない

- 観測: 設定の自動再読込 1 回で、設定ファイルの評価が 2 回走った (ログ上で 0.2 秒差)
- 実測: 評価時に世代番号を `wezterm.GLOBAL` に書き、`wezterm.time.call_after` で定期処理を始めた。すると後の評価の世代番号が残り、その世代のループは一度も発火しなかった。先の世代のループは、世代が違うため止まった
- 原因は要確認 (後の評価の Lua 状態が使われずに捨てられている、と推定)
- 対処: 定期処理は評価時ではなく、イベント (`window-config-reloaded` など) の中から始める
  - モジュール内のフラグで、1 回に絞る
  - 古いループが残っても重複しないよう、`wezterm.GLOBAL` の世代番号で古いループを止め、前回実行時刻で間引く
  - 実測: この形で、ウィンドウを開いたときと再読込のたびに 1 本だけ動いた
- イベントから始めた `call_after` のループも、GUI が動いたまま止まったことがある (実測 1 回: 30 秒ごとの保存が 1 時間止まり、ログにエラーは無かった。原因は未確認)。止まると困る定期処理は、`update-status` (窓ごとに毎秒出る) の中で前回の実行時刻を見張り、間が空きすぎたらその場で実行してループを始め直す
  - 見張りを入れた後も、止まって始め直すことが 1 日に数回あった。設定の読み直しが 3 分で 20 回ほど続いた直後に止まった例がある (実測)。読み直しの無いところで止まった例もあり、こちらの原因は未確認
  - 止まる前に遅れて動いていたかを見るには、毎回の実行時刻を `wezterm.GLOBAL` に残し、間が予定より大きく空いた回と、見張りが始め直したときの直前の実行時刻を記録する

## `CloseCurrentPane` は渡したペインを閉じない

- `window:perform_action(act.CloseCurrentPane{...}, pane)` は、引数の `pane` ではなく、その窓でアクティブなペインを閉じる
- 対処: 閉じたいペインの `pane:tab():activate()` と `pane:activate()` を先に呼ぶ

## ズーム中のペインの切り替え

- `ActivatePaneByIndex` はズーム中、フォーカスだけを移し、表示はズームしていたペインのままになる (実測)
- ズームを保ったまま番号で移るには、`tab:panes_with_info()` から `index` で選び、`SetPaneZoomState(false)` → `pane:activate()` → `SetPaneZoomState(true)` の順に実行する (実測)
- ズーム中の窓は、既定の題名の先頭に `[Z] ` が付く (`format-window-title` を登録していない場合。実測)。外のツールからズームを判定できる

## `PaneSelect` (各ペインに札を重ねて選ぶ)

- 札の順は `tab:panes()` の並び (`ActivatePaneByIndex` の番号) と同じ (実測)
- `alphabet` の文字数よりペインが多いと、最後の文字が 2 文字の札の頭に回る (9 文字で 11 ペインなら、8 個が 1 文字、残りが「9 文字目 + 1 文字」。実測)。札と番号をそろえたいなら、1 文字で足りる数の文字を渡す
- ペインが 1 つでも札は出る (実測)
- 開いた時点でズームを解く (実測)。`Escape` で消すとズームは戻らず、札で選ぶと移った先がズームされる (main の `paneselect.rs`。手元の版では未確認)
- 表示中も、修飾キー付きの割り当ては動き、札は出たまま残る (実測: 表示中の `Alt+数字` の割り当てでペインが切り替わった)。札の画面が受けるのは、修飾なしと Shift だけの文字・`Escape`・`Ctrl+G` など
- `config.keys` には、修飾キーだけの押下や、キーを離したときに割り当てる欄が無い。「修飾キーを押している間だけ札を出す」は、外のツール (AutoHotkey 等) が長押しを検出して表示のキーを送り、離したときに `Escape` を送る形で作れる。札はペインが 1 つでも出るので、消すための `Escape` は中のプログラムに届かない

## プロセス情報

- `pane:get_foreground_process_name()` / `get_foreground_process_info()` は、そのペインで最も深い子孫を返すことがある。Claude Code のペインでは claude.exe ではなく、その子の node.exe や python.exe (MCP サーバー等) が返った。特定のプログラムが動いているかは、`wezterm.procinfo.get_info_for_pid(pid).ppid` で親をたどって判定する
- 前面のプロセスは短命なもの (Claude Code のステータス行で起動するコマンド等) のことがある。その pid を `get_info_for_pid` で問い合わせ直すと、既に終了していて nil になり、親をたどれなかった (実測)。最初の一歩は `get_foreground_process_info()` が返した情報 (`ppid` を含む) をそのまま使う
- Claude Code の自動更新は、実行中の `claude.exe` を `claude.exe.old.<時刻>.<pid>` に改名する (実測)。プロセス名を `claude.exe` との完全一致で判定すると、更新後に見つけられなくなる。前方一致で判定する
- 前面のプロセスの情報は古いことがある。シェルに打ち込んで起動した claude が、画面に出力の無い間 (フォルダの信頼の確認画面で止まっている間) は見えず、前面がシェルのままだった (実測)。親をたどって見つからなければ、`get_info_for_pid(fg.pid).children` (問い合わせ直すと最新の子が入る) を浅い順に探す
- `wezterm.procinfo.get_info_for_pid` は、終了したプロセスに対して nil を返す。プロセスが生きているかの判定に使える
- Lua の状態が作り直される (モジュールの変数が消える) のは `config::reload()` のとき: 設定フォルダの中のファイルの変更 (親フォルダを監視するので `README.md` でも起きる)、`require` したファイルの変更、`ReloadConfiguration`、OS のテーマの切り替え (窓ごとに 1 回)。`set_config_overrides` では作り直されない (WezTerm のソースで確認)。読み直しを越えて残したい値は `wezterm.GLOBAL` に置く
- `wezterm.procinfo.get_info_for_pid` は 1 回 20 ms ほどかかる (実測 23 ms)。定期処理は GUI のスレッドで動くので、全ペインで親をたどると全窓の描画とキー処理が止まる (18 ペイン・85 回で 2〜3 秒)。ペインの一番上のプロセスを覚えて 1 回の問い合わせで配下を見る、題 (`pane:get_title()`) が変わったペインだけ問い合わせ直す、とすると 1 秒超の停止は無くなった (3 分で 6 回 → 0 回)
- `wezterm cli list` は GUI のスレッドを pane の数に応じて止める(実測: 18 pane で 240〜280 ms)。定期的に、またはフォーカスの変化のたびに呼ばない。pane の題名だけなら Lua の `get_title` で足りる(全 pane を毎回読んでも保存全体で 100 ms 未満)
- GUI の停止の調べ方: 窓に WM_NULL を送って応答時間を測り、CPU 時間(計算か待ちか)と子プロセスの起動時刻を突き合わせる。疑わしいコマンドは、時刻を控えて実行して因果を確かめる
- 自分自身の GUI プロセスの `argv` は空で返る (`wezterm start -- prog` で起動した場合も)。起動引数で窓の用途を見分けることはできない
- シェルが入力待ちかを、前面のプロセスがシェルかどうかで判定すると取りこぼす。nushell のペインで、コマンドの実行直後 (次のプロンプトを描く間) に前面が `git.exe` になっていた (実測。プロンプトの表示で git を呼ぶため)。「Claude が動いていない」のように、除外したいものが動いていないことで判定する

## ペインの配置

- `tab:panes_with_info()` は、ズーム中でも全ペインを元の位置と大きさ (left / top / width / height) で返す (`is_zoomed` が true になるだけ)
- `wezterm.mux.get_pane(id)` は、閉じたペインの ID だと nil を返さずにエラーにする (実測: `pane id 4 not found in mux`)。後から ID でペインを引く処理 (少し後の確認など) は `pcall` で包む。包まないと、1 つ閉じただけで残りのペインの処理も止まる
- ペイン間の境界線は 1 セル分ある。左右に並ぶペインでは、右のペインの `left` が左のペインの `left + width + 1` になる

## ペインの番号とタイトル

- ペインの番号は、WezTerm を再起動すると振り直される。前に控えた番号 (ファイルに残した番号、起動時の `WEZTERM_PANE`) は、別のペインを指すことがある
  - 実害: 控えた番号のペインに `wezterm cli send-text` で `q` を送ったところ、そのペインが別の会話になっていて、入力欄に打ち込まれた
  - 対処: 送る前に相手を確かめる。自分のプログラムなら、起動時にペインのタイトルへ一意な文字列 (pid 入りなど) を設定し、`wezterm cli list --format json` の `title` と照合する。hook (yhooky の規則 `wezterm-send-text-reminder`) が `send-text` の直前に知らせる
- ペインのタイトルを変えるのは OSC 2 (`ESC ] 2 ; <title> BEL`)。Windows の ConPTY を通すと、OSC 0 (crossterm の `SetTitle` が出す) はシェル (nushell) が付けたタイトルのまま変わらなかった。OSC 2 は反映された (実測)

## GUI を複数起動したとき

- GUI のプロセスごとに mux が別で、ペインの番号もそれぞれ 0 から振られる。番号だけではどの GUI のペインか決まらない。GUI のソケット (`gui-sock-<GUI の pid>`) と番号の組で扱う
- `wezterm cli` は `WEZTERM_UNIX_SOCKET` が指す GUI にしか届かない。ペインの中のプロセスは、自分の GUI のソケットをこの環境変数で受け取る。別の GUI のペインを操作するなら、その GUI のソケットを入れて呼ぶ
- GUI 自身のプロセスには `WEZTERM_UNIX_SOCKET` が無いことがある (ペインから `wezterm start` したときだけ引き継ぐ。直接起動した GUI では無かった。実測)。Lua で自分の GUI を名乗るなら `"gui-sock-" .. wezterm.procinfo.pid()`。ソケットのファイル名と一致した (実測)
- 止まった GUI のソケットのファイルは残る。そこへ `--no-auto-start` 無しで `wezterm cli` を呼ぶと、mux サーバーを起動しようとして戻らなかった (実測)。`--no-auto-start` を付ければ約 0.2 秒で失敗する

## spawn / split の指定 (`cwd`・`args`) が使われないことがある

- 実測 (Lua の `mux_window:spawn_tab{cwd, args}` / `pane:split{cwd, args, direction}`、ペインを続けて 5〜9 個作る処理):
  - `cwd` が無視され、分割元・操作したペインのフォルダや nu.exe のインストール先で開いた。起きる位置は回ごとに違い、`args` の有無にかかわらず起きた
  - 9 ペイン中 1 つで、`cwd` と `args` が丸ごと使われず、`default_prog` が起動コマンドなしで開いた
  - 単独の実験 (`args` を指定した `spawn_tab`) では、3 回中 3 回 `cwd` が無視された
- `wezterm cli split-pane` でも、繰り返し実行したときに空のペイン ID が返る失敗があり、Lua より確実とは言えない
- 原因は要確認
- 対処:
  - フォルダは、起動コマンドの先頭で移動する (nushell なら `cd r#'<path>'#; ...`。raw 文字列なので、パスに引用符が入っても壊れない)
  - 起動コマンドが落ちたことに気づけるよう、後から結果を確かめる (例: 再開するはずのプログラムが動いているかを見て、動いていなければ手で戻すコマンドを知らせる)

## nushell の `cd` は端末に伝わらない (Windows の既定)

- 観測: `nu -e "cd X"` で開いたペインは、プロンプトでは X にいるのに、WezTerm の `pane:get_current_working_dir()` は起動時のフォルダのままだった
- nushell の `shell_integration.osc7` は Windows では既定で false。WezTerm はその場合プロセスの作業フォルダを見るが、nushell は `cd` してもそれをすぐには変えないと推定 (要確認)
- 対処: nushell の設定で `$env.config.shell_integration.osc7 = true`。有効にすると、`cd` のたびに WezTerm 側のフォルダも追従した (実測)

## 分割を作ってから窓を広げると比率が崩れる

- 観測: 80 桁の窓で 5 ペインを比率どおりに分割してから最大化すると、配置が元の比率から崩れた
- 対処: 先に窓を目標の大きさにし、`window-resized` イベントを受けてから分割する
  - タイマーでは待たない
  - 実測: 最大化してから分割すると、元の 118/119/119/119 桁に対して 119/121/117/118 桁になった (比率を整数の桁に丸めるため 1〜2 桁ずれる)
- 2 枚目以降の窓 (`wezterm.mux.spawn_window{width, height}` で開く) の最大化は、GUI の窓ができてから行う。`window-config-reloaded` だけでは 2 枚中 1 枚を取りこぼした (実測) ため、`update-status` でも確かめる
- `update-status` と、非推奨の `update-right-status` は、WezTerm のソース (`emit_status_event`) で両方とも毎回出されている。片方に処理を登録しても、もう片方は止まらない
- 最大化の状態を返す API は無い (`window:get_dimensions()` は pixel_width / pixel_height / dpi / is_full_screen だけ)。最大化かどうかは、窓の大きさを `wezterm.gui.screens().by_name` の各モニターの width / height と比べて判定した。3840×1080 のモニターで最大化した窓は 3840×1080 ピクセルだった
- 最小化した窓の `get_dimensions()` は、144×20 ピクセルのような潰れた大きさを返す (`tab:get_size()` のセル数は元のまま。実測)。窓の大きさを保存して後で戻すなら、最小化中は前回の大きさを使う。潰れた大きさで窓を作ってから分割すると、ペインが幅 1 列・高さ 1 行になった

## ペインを作った直後にシェルへ文字を送ると取りこぼす

- 観測: action_callback の中で新しいペインを作り、`call_after` で 0.5 秒以上待ってから `pane:send_text("cmd\r")` を送った。ペインには nushell のプロンプトが出たが、コマンドは実行されず、ログにもエラーが出なかった
- 原因は要確認。`call_after` が発火しなかったのか、文字がシェルの起動前に届いて失われたのかは切り分けていない
- 一方、ペインを作ってから 30 秒以上たち、シェルが入力待ちのときに `update-status` のイベントの中から `send_text` すると、コマンドは実行された (実測 2 回)
- 対処: 最初のコマンドは、ペインを作るときの `args` に入れる (例: `{ "nu", "-e", "cmd" }`)。`nu -e` はコマンドの実行後に対話シェルとして残る。後から打ち込むのは、やり直しのように時間がたってからに限る

## Lua で多数のペインを復元した直後に GUI が落ちた (原因は未解明)

- 実測 2 回 (nightly 20251201): Lua から窓・タブ・ペインを 15 個前後作り、各ペインで Claude Code の会話を 1 秒ずつずらして再開した。その 8〜9 秒後に wezterm-gui が落ちた
  - 例外コードは `0xc0000409` と `0xc000041d` (ウィンドウのコールバック中の例外)
  - アプリのイベントログ (Application Error) に残り、WezTerm のログには何も出なかった
- 再現しなかった条件:
  - 同じ配置を別プロセスの GUI で、何もしないコマンドで作った
  - 各ペインで新しい Claude を起動した
  - 幅 1 列のペインに大量の出力を流した
  - `wezterm cli` で 11 個の会話を同じように再開した
- 落ちても戻せるよう、復元済みの印は、戻した GUI が戻した後に保存してから有効とみなす
- 次に起きたら、Application Error の時刻と、`session_restore.lua` が書く `~/.local/share/wezterm/session-restore.log` の最後の行 (落ちる前に終えた手順) を突き合わせる
- 2 回目 (10/27) は PC の起動の 75 秒後の復元、1 回目 (10/25) は PC 自体が 4 分後に突然止まった (Kernel-Power 41) 中で起きた

## テストのときの注意

- 普段使いの GUI を止めずに試すには、`wezterm start --always-new-process` で別プロセスを起動し、`WEZTERM_UNIX_SOCKET` にそのプロセスのソケット (`~/.local/share/wezterm/gui-sock-<pid>`) を指定して `wezterm cli` で操作する
- 指定したソケットのプロセスがまだ起動していないと、`wezterm cli` は `wezterm-mux-server --daemonize` を勝手に起動する。テストの後に `wezterm-mux-server.exe` が残っていないか確かめる
- Claude Code の Bash ツールから `wezterm start` や `wezterm cli spawn` で起動すると、呼び出し側の `CLAUDE_CODE_CHILD_SESSION` などの環境変数を引き継ぐ (`cli spawn` でも引き継いだ。実測)。その中で起動した Claude Code は、画面に「Transcript saving is off」と出て、会話を記録しない (`.jsonl` ができない)
  - 普段の使い方を再現するには、セッションの印だけを `env -u` で外して起動する: `CLAUDE_CODE_CHILD_SESSION`・`CLAUDE_CODE_SESSION_ID`・`CLAUDECODE`・`CLAUDE_CODE_ENTRYPOINT`・`CLAUDE_CODE_EXECPATH`・`CLAUDE_CODE_SESSION_ATTENDED`・`CLAUDE_CODE_MESSAGING_*`・`CLAUDE_CODE_BRIDGE_SESSION_ID`・`CLAUDE_PID`
  - `CLAUDE_*` を全部外さない。`CLAUDE_CONFIG_DIR` まで外すと、既定の設定フォルダで起動し、設定フォルダを変えている環境では未ログインになった (実測)
- 書き換え中の設定は、普段の設定フォルダ (`~/.config/wezterm`) ではなく作業用のコピーに置き、`wezterm --config-file <コピー>\wezterm.lua start --always-new-process` で試す。普段の設定フォルダのファイルを保存するたびに、普段使いの GUI が設定を読み直すため
  - `--config-file` は `start` より前に書く (後ろに書くと `unexpected argument` で起動しない)
  - 設定に error があると、`wezterm --config-file <x> show-keys` などは黙って既定の設定で動き exit 0 になる。読めたかは exit code で判断せず、設定に置いた目印 (`wezterm.log_info` の出力や、目印の key 割り当てが show-keys に出るか) で確かめる
  - `--config-file` で別のフォルダの設定を読ませても、`require` は普段の設定フォルダのモジュールを読んだ (実測)。コピーのモジュールを読ませるには、コピーの `wezterm.lua` の先頭で `package.path = [[<コピーのフォルダ>\?.lua;]] .. package.path` とする
- TUI の画面の描き残し(前フレームの字や背景色が残る)は、`wezterm cli get-text --pane-id <n> --escapes` を、窓の大きさを1px変えて全体を描き直させる前後で取り、セルごとの字と背景色(SGR を解いた値)で比べる。差が出たセルが描き残し。`\x1b(B` など SGR 以外のエスケープは比べる前に除く
- キーで呼ぶ処理を `wezterm cli` から試すには、テスト用の設定に `user-var-changed` のハンドラを足し、ペインのシェルから OSC 1337 の SetUserVar を出させる。nushell なら `wezterm cli send-text` で次を送る: `print -n $"(ansi escape)]1337;SetUserVar=<名前>=(random chars | encode base64)(char bel)"` (値を毎回変える)
- キーの押下そのもの (修飾キーの長押し、常駐ツールとの連携) は、`wezterm cli` からは試せない。別のスクリプトから実際のキー入力を送る (AutoHotkey なら `SendLevel 1` を付けると、常駐している別のスクリプトのホットキーにも届く。実測)
  - 送り先の窓を前面にする必要がある。前面にしている間の本人の打鍵はテスト用の窓に入り、前面が元の窓に戻った後に送ったキーは本人の窓に届く (実測: 前面にした直後に別の窓へ戻った回があった)
  - 本人が作業中なら、キーを伴う再現は自動で繰り返さず、割り当ての中身を `user-var-changed` で確かめたうえで、押下は本人に頼む

## 応答・出力にアイコンを出す (Nerd Font の私用領域)

- モデルの応答では U+E000〜F8FF (BMP の私用領域) の字が抜け落ちる。会話の JSONL で、書いたはずの字が無いことを確認した。U+F0000 以降 (plane 15/16) の私用領域の字は残る
- 対処: dotfiles `install/nerd-pua-astral.py` が、主フォントの Nerd Font のアイコンを写した予備フォント `Nerd PUA Astral` を `wezterm/fonts/` に作る (setup.ps1 から実行。生成物はライセンスの都合で gitignore)
  - 単色: U+FExxxx (BMP の元の字 + 0xF0000)
  - U+10xxxx: 元の字の下 4 桁を使う。`COLOR_ICONS` に挙げたものは色付き (COLRv0/CPAL)
- 足し方: `font_dirs` と `font_with_fallback`。確かめ方: `wezterm ls-fonts --text <字>` (出力に NUL が混じるので grep には `-a` を付ける)
- 予備フォントのアイコンは 1 マスに収まるよう縮小される。`scale` で拡大すると下にずれる
- 色: 応答の文字に付けた ANSI の色は Claude Code が捨てる。色はフォントに持たせる (COLRv0 は色付きで描かれる)
- 描画を試すとき: `--always-new-process --config-file` で別プロセスの窓を 1 回だけ開いて撮影する。開いている間は生成物を置き換えられないことがあった (窓を閉じたら置き換えられた。原因は推定)
