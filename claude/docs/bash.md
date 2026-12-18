# Bash / sh スクリプト規約 (Git Bash on Windows)

実行シェルは Git Bash。Claude Code hook の bash も同環境。

## grep 3.0 ロケールクラッシュ (重要)

- Git Bash同梱 GNU grep 3.0 は **Cロケール/未設定 + `-i`** で SIGABRT(exit 134)。ファイル内容不問(ASCIIでも落ちる)
- Claude Code の **hook bash はロケール未継承(C相当)起動** → `grep -i` スクリプトが hook 経由で全クラッシュ。手動実行(`LANG=ja_JP.UTF-8`等)では再現せず気づきにくい
- 回避: 冒頭で UTF-8ロケール確保。判定に `grep -i` を使わない(鶏卵回避で case 照合):

```bash
case $'\n'"$(locale -a 2>/dev/null)"$'\n' in
  *$'\nC.utf8\n'*|*$'\nC.UTF-8\n'*) export LC_ALL=C.UTF-8 ;;
  *) case "${LANG:-}" in *[Uu][Tt][Ff]*) export LC_ALL="$LANG" ;; esac ;;
esac
```

## multi-byte 文字クラスの byte 化 (silent false positive)

- Cロケールでは `[αβγδεζ]` 等の multi-byte char class が UTF-8 バイト列 (CE B1..B6) から成る byte class に degrade → 日本語テキストのバイトに誤マッチ
- 異常終了(SIGABRT)はせず、エラーを出さずに誤検知する。hook などバックエンドで走る script では発火するまで気付かない
- 回避は上と同じく冒頭で UTF-8 locale 強制

## 確認に使う変数が空だと、もっともらしい誤った結果が出る

- 例: 値を抜く `grep -oP` が locale で失敗 → 変数が空のまま `git log -S"$tok"` = `-S""` が全 commit に当たり、それらしい件数が出た
- 確認 script では抜いた直後に空で止める: `: "${tok:?empty}"`(`set -u` は空文字を止めない)

## grep 終了コードを誤解しない

- exit: `0`=マッチ / `1`=非マッチ / **`≥2`=エラー**(クラッシュは 128+signal。SIGABRT=134)
- `grep -q … || fallback` は `≥2` も fallback に流す → 異常終了を「非マッチ」と誤判定し誤動作(例: 乖離検知が全項目を偽の「未掲載」に)
- エラーと非マッチを区別:

```bash
grep -qiF -- "$pat" "$f"; case $? in 0) 一致 ;; 1) 不一致 ;; *) エラー処理 ;; esac
```

## `grep -v` で除外すると、見たい行も一緒に消える

- 除外語は見たい event の行にも載りうる。実例: 診断出力を `grep -v "Mini Krug"` で絞ったら、`monster_reset Mini Krug` の行も消え、既にあった reset を見落とした
- 除外する前に、見たい種類の行を肯定で抜き出して数を確かめる(`grep -E 'reset|error' | wc -l`)。除外はその後に、表示を減らす目的だけで使う

## MSYS パス変換が `/X` 形式オプションを破壊

- Git Bash は `/` 始まりの引数を POSIX→Windows パスへ自動変換 → `iscc /DName=val` 等の Windows 形式オプションが壊れる(例: ISCC「You may not specify more than one script filename」)
- 回避: `MSYS2_ARG_CONV_EXCL="/D" cmd ...`(複数prefixは `;` 区切り、全除外は `*`)
- 全除外時は引数内のパスを自前で Windows 形式に(`cygpath -w`)
- 例: `cmd.exe /c <command>` の `/c` が `C:/` に変わり、cmd が対話の画面で起動して入力を待ち止まる → `cmd.exe //c ...`。hook(yhooky の規則 `cmd-switch-guard`)が `/c` の形を止める
- 例: `AutoHotkey64.exe /ErrorStdOut /validate x.ahk` の `/ErrorStdOut` が `C:/.../git/<版>/ErrorStdOut` になり、AutoHotkey はそれをスクリプトとして開こうとして、ユーザーの画面に「Script file not found」のダイアログを出す(stderr には何も出ない)。GUI のプログラムは、こうして実行の失敗がユーザーの画面に出る。hook(yhooky の規則 `exe-switch-guard`)が、`.exe` か、コマンドの位置の `$VAR` に `/英字` を渡す形を止める
- 書き換わる形(Git for Windows 2.53 で実測): `/Foo` と `/Foo=UTF-8` は `C:/.../git/<版>/Foo...` になり、引用符で囲んだ `"/Foo"` も同じ。1 文字の `/S` は `S:/` になる。書き換わらない形: `//Foo` と、`:` を含む `/Foo:x`。`MSYS_NO_PATHCONV=1` も `MSYS2_ARG_CONV_EXCL='*'` と同じく変換を止める

## Claude Code の Bash ツールで `\\` が縮む・長い heredoc が壊れる

- Bash ツールに渡したコマンド文字列は、bash が解釈する前に `\\` が `\` 1 本になる。`\d` や `\M` のような単独のバックスラッシュは残る
- シングルクォート内も `<<'EOF'` の heredoc 内も同じ。bash の仕様では変換されない場所なので、bash 側の問題と誤認しやすい
- 実測: `printf '%s\n' 'a\\b'` の出力が `a\b`。heredoc の行末の `\\` が `\` になって次の行とつながり、終端の `EOF` を読み飛ばした
- クォートを多く含む数百行の heredoc(Python スクリプト等)は `unexpected EOF while looking for matching` で構文解析に失敗し、何も実行されないことがある。原因は bash ではなく Bash ツールがコマンドを包む処理(同じ中身をファイルから `bash -c "$(cat file)"` で実行すると通る)。hook(yhooky の `heredoc-size-guard`)が、100 行を超え単一引用符を含む heredoc を session とコマンドの組ごとに一度止める
- 回避: バックスラッシュや複雑なクォートを含む内容は Write ツールでファイルに書いてから Bash で実行する。スクリプト内の Windows パスは `C:/path` のようにスラッシュで書く
- hook(yhooky の `backslash-shrink-guard`)は、heredoc・単一引用・二重引用の `$` `` ` `` `"` の直前の `\\` を止め、インラインのスクリプト(`node -e`・`python -c`・`perl -e`・`sed`・`awk` 等)の引数にある `\\` も session とコマンドの組ごとに一度止める(実例: sed の置換文字列や node -e で組んだ JS の `'\\n'` が壊れ、知らせだけでは同じ失敗を 3 回繰り返した)。意図どおりなら同じコマンドを出し直せば通る
- printf の書式文字列に Windows パスを書かない。`C:\Main\Project\twitchReader\venv` の `\t` `\v` がタブ・垂直タブになりパスが壊れる(実測: 生成した bat が「filename, directory name, or volume label syntax is incorrect」で exit 1)。`printf '%s' "..."` で引数に渡すか Write ツールで書く
- 改行コードの判定に `grep -c $'\r'` を使わない。Bash ツール経由では LF のファイルでも総行数が返り、全ファイルを CRLF と誤判定した。`file <path>` の「with CRLF line terminators」表示で判定する

## npm・pnpm の背景の処理は PowerShell の tool で起動する(dev server を含む。Git Bash の run_in_background だと TaskStop 後も残る)

- 現象: Git Bash の run_in_background で `pnpm dev` 等を起動 → TaskStop 後も node(vite)と、Cloudflare Vite plugin なら `workerd.exe` が残り port を掴み続ける。`--strictPort` の再起動が失敗、無指定なら別 port にずれる
- 現象(長い計算): `npm run <計算>` を TaskStop した後も子の node が 20 分以上動き続け、CPU を使い切った。さらに、止めたはずの古い条件の結果で出力のファイルを上書きした。やり直した計算と 2 本同時に動いていた(実例)
- 原因: npm の global の shim(`AppData/Roaming/npm/pnpm`、sh スクリプト)を Git Bash が MSYS の fork/exec で起動する所で Windows の親子のつながりが切れる(根元の `sh.exe` の ParentProcessId の process がもうない)。TaskStop は木をたどって止めるので、切れた先に届かないことがある。bash が `node` を直接起動した場合はつながり、全部止まる(実測)
  - 切れ方は一通りではない(実測、2026-12): 背景で `npm run <script>` を TaskStop すると、親の無い npm の shim の bash を含む MSYS のプロセスは止まり、npm の script の bash が起動した Windows の node だけが残った。別の例では、npm の shim の bash から下の木全体が 20 分残った
- 対処: PowerShell の tool の run_in_background で起動(`Set-Location C:/path/app; pnpm dev --port <port> --strictPort *> <log>`)。claude.exe までつながり、TaskStop で workerd まで止まって port も空く(実測)。hook(yhooky の規則 `npm-background-guard`)が、Bash の run_in_background での npm・pnpm・yarn・bun・npx と node_modules/.bin のコマンド(vite・wrangler 等)の起動を止める。Bash のまま動かすなら `node <script>` で node を直接起動する
- TaskStop の後に残ったものは、hook(`~/.claude/hooks/taskstop-orphan-check.ps1`、settings.json の PreToolUse・PostToolUse の `TaskStop`)が知らせる。止める直前にプロセスの一覧を保存し、止めた後に「止める前は親が動いていたのに親だけ無くなったもの」と「親が無く、止めたコマンドの語を含む木」を挙げる。知らせが無くても、`Get-CimInstance Win32_Process -Filter "Name='node.exe'"` の CommandLine で、止めた処理の node が残っていないか確かめてよい
- 残ったものの片付け: `Get-NetTCPConnection -LocalPort <port> -State Listen` の OwningProcess の CommandLine を `Get-CimInstance Win32_Process -Filter "ProcessId=<pid>"` で確認し、自分が起動したものだけ止める。つながりが切れた木は、切れた所の根元(親のない `sh.exe`)を `taskkill /PID <pid> /T /F` で止めると workerd まで止まる
- 他の session の dev server が同じ PC で動いていることがある。CommandLine の path と port で自分のものか確かめてから止める

## Git Bash の `sed -i` が CRLF を LF に変える

- 現象: CRLF のファイルに `sed -i` → 置換していない行も含めて全行 LF になる (GNU sed 4.9 で実測)
- git 管理下 (autocrlf) は commit 時に正規化され差分にならない。問題になるのは CRLF 必須のファイル (.bat 等) と git 管理外のファイル
- 対処: `sed -i` の代わりに `sed-keep-eol`(dotfiles `bin/`)を、同じ引数で使用する(`sed-keep-eol 's/a/b/' <file>...`。`-i` は付けても省略してもよい)。ファイルごとに実行前の改行を記録し、CRLF だったファイルは CRLF に戻す。改行の種類と変更された行数を出力するので、置換が 1 行も当たらなかった場合にも気づける。CRLF と LF が混在するファイルは処理されないので、Edit ツールで修正する
  - `sed -b -i`(バイナリのモード)は改行を維持するが、行末の `$` を使う置換が CRLF のファイルで一致しなくなる(実測)。代わりにならない
  - 手で戻す場合: 先に元の改行を確認する(`git ls-files --eol <file>` の `w/`、管理外は `file <file>`)。`sed -i` で CRLF を崩したときだけ `unix2dos -q <file>` で戻す。LF のファイルに使うと逆に全行 CRLF になる(実例: 作業ツリーが LF の repo で 5 ファイルを CRLF にした)
  - Git Bash の grep は、パターンの末尾の CR を落とす。`grep -c $'\r$'` は全行を数えるので、CRLF の行数は `tr -cd '\r' < <file> | wc -c` で数える

## autocrlf の作業ツリーは CRLF のことがある: スクリプトで照合する前に改行をそろえる

- 現象: `core.autocrlf=true` の repo の作業ツリー(とそこから cp したファイル)は CRLF のことがある。node / python で `'...\n...'` を `includes` / `replace` すると一致せず、置換が空振りする(実例: 衝突解消・コピーへのパッチが 2 回外れた)。Write で書いたファイルは LF なので、同じフォルダに CRLF と LF が混ざる
- autocrlf=true でも一律 CRLF とは限らない(実測: 作業ツリーがすべて LF の repo、同じ repo で `w/lf` と `w/crlf` が混ざる例)。repo で決めつけず、`git ls-files --eol <file>` の `w/` でファイルごとに確かめる
- 対処: 読んだ直後に `\r\n` → `\n` にそろえてから照合し、書き戻す改行を決める。照合が外れたら、まず `file <path>` で CRLF か確かめる

## ツール入力の `\uXXXX` は文字に復号される

- 症状: Bash の heredoc や Edit の文字列に書いた `\u0020` が、送信時に実際の文字(空白など)へ変わる。正規表現の `\uXXXX` エスケープをそのまま書けない(Edit は「old と new が同一」エラー、python は想定外の文字で置換)
- 対処: python で `chr(92) + "u0020"` のように組み立てて書き、`od -c` で確認する
- `\\` が `\` 1 本になる件(上の「`\\` が縮む」)も同時に当たる。python の文字列に `"\\n"` と書くと改行 1 文字になり、パッチの照合が失敗した。`javascript_tool` では `\d` `\/` `\s` `\w` `\]` はそのまま届いた

## 長い背景の処理は、終了の通知だけに頼らない

- `run_in_background` の通知は、処理が終わったときにだけ来る。固まった処理は終わらないので、通知が来ないまま待ち続ける。分単位の処理は、`watch-run <ログ> <静かでよい分数> <完了の正規表現> [失敗の正規表現]`(dotfiles の bin)も背景で一緒に起動する。問題が起きると終了するので、通知が来る
- 長い処理は、終わってからでなく途中で気づく(読み取りが 10 分の上限に 2 回当たるまで待つことになる)。`WATCH_RUN_LONG_MINUTES=3` を付けた watch-run は、処理が 3 分を過ぎても動いていると終了コード 3 で終わり、session を起こす(`~/.claude/logs/long-tasks.jsonl` にも残す)。Claude Code の背景の処理は、出力の file を完了の正規表現 `'^\[exited with code'` で見張る。起きたら進み具合を測り、待つか、止めて速くしてから流し直すかを決める
  - yhooky の規則: `background-long-watch`(背景で起動した直後に見張りの手順を知らせる)、`foreground-long-timeout`(3 分以上の timeout の前景のコマンドを一度止め、背景へ回すよう促す。前景は実行中に何もできないため)、`foreground-took-long`(前景で 3 分以上かかったコマンドの後に、短くする案を促す。PostToolUse の `duration_ms` を読む)
- 「動いている」「進んでいる」と報告する前に、ログの最新の行と時刻を確かめる。起動の成功、GPU の使用率、プロセスが生きていることでは言わない
- 終了コード 0 でも失敗していることがある(複数の作業者の一部が失敗しても、全体は正常に終わる)。結果を使う前にログのエラーの行を確かめる

## Windows: http.server を配るフォルダの中から起動すると、そのフォルダを消せない

- 症状: `cd dir && python -m http.server` の実行中、`dir` を削除すると EPERM(プロセスの作業フォルダがロックする)。生成し直す処理(`rmSync(dir)` 等)が失敗する
- 対処: 別の場所から `python -m http.server <port> --directory <dir>` で配る

## `wsl.exe -- bash -c '...$VAR...'` が何も出さずに失敗する

- 現象: Git Bash から `MSYS_NO_PATHCONV=1 wsl.exe -d <distro> -- bash -c '<$ を含むコマンド>'` が出力なしの exit 2 / 1。`$` を含まないコマンドは通る(2026-10 実測、原因は未確認)
- 回避: コマンドを WSL 側のファイル(`//wsl.localhost/<distro>/home/<user>/x.sh`)に書き、`wsl.exe -d <distro> -- bash /home/<user>/x.sh` で実行する
- WSL の出力を `| grep` などに通すと、終わるまで溜まって流れないことがある。結果は WSL 側のファイルに書いて読む

## Windows の python を Git Bash から使うときの食い違い

- `/tmp` が別の場所: Git Bash の `/tmp` = `%TEMP%`(`C:\Users\<user>\AppData\Local\Temp`)、Windows の python・node の `/tmp` = `C:\tmp`。受け渡しは Windows パス(`C:/...`、scratchpad 等)で書く。yhooky の規則 `tmp-path-reminder` が、node・python と `/tmp/` を含むコマンドの直前に差し込む
- text mode は改行を変える: 読込は `\r\n` → `\n`、書込(`Path.write_text` / `open(p, "w")`)は `\n` → `\r\n`。LF のファイルを置換すると全行 CRLF、`newline=""` を書込だけに付けると CRLF のファイルが全行 LF になる(git の警告「CRLF will be replaced by LF」/「LF will be replaced by CRLF」で気づく)。元の改行を保つには読込・書込の両方を `newline=""` にするか、`read_bytes().decode()` → `write_bytes(s.encode())`(`\n` を含む目印の照合は次項)。確認は `git ls-files --eol <path>` の `w/` が変更前と同じか
- 作業ツリーの file は autocrlf で CRLF のことがある(git の中の版は LF)。Python で `"…\n"` の目印を探すと、作業ツリーでは見つからず、HEAD の版では見つかる、と食い違う。目印は改行を検出して(`"\r\n" in t`)合わせる。実例: 作業ツリーの plan.md(CRLF)で `assert t.count(anchor) == 1` が止まり、先に `open(p, "wb")` で開いていたので file が空になった(yhooky の規則 `truncating-write-reminder`)。既存の file の一部を直すだけなら Edit ツールを使う(改行を保つ)
- `print` も stdout に `\r\n` を書く(Windows の `jq -r` の出力も同じ): bash の `while read a b` で読むと最後の変数の末尾に `\r` が残る(ファイル名なら ffmpeg が「出力の形式を選べない」で失敗)。読む側で `tr -d '\r' <file | while read …`、出す側で `sys.stdout.reconfigure(newline="\n")`。test で出力を比べるときも同じ: `$(…)` は末尾の改行だけを落とし、途中の行の `\r` は残すので、1 行を比べる test は通り、複数行を比べる test だけが落ちる(出す側を `sys.stdout.buffer` に bytes の LF で書いて直した)

- `python -I` は user site(`pip install --user`、Windows では `AppData/Roaming/Python`)も無効にするので、そこに入れた numpy 等が `ModuleNotFoundError` になる。スクリプトのフォルダや cwd を `sys.path` に入れない目的なら `python -E -P -B`(3.11+)で足り、user site は残る(実測 3.14)。`-B` が要るのは `-E` が `PYTHONDONTWRITEBYTECODE` も無視し、スクリプトの横に `__pycache__` を作るため。hook(yhooky の規則 `python-isolated-reminder`)が `python -I` の直前に差し込む
- `python -` に中身の空の heredoc を渡すと、python の対話モード(REPL)が起動して終わらず、tool の出力が数百 MB に膨らむ(2 回起きた)。スクリプトは Write でファイルにして `python <file>` で動かす。hook(yhooky の規則 `python-stdin-heredoc-guard`)が `python -` に heredoc を渡す行を一度止める

## ファイルを変数で渡すコマンドは `"$f"` と引用する

- 引用しない `$f` が空だと grep・sed・cat は引数なしになり、標準入力を待って止まる(Bash ツールでは時間切れまで返らない。`f=$(… | head -1)` が何も返さなかったときに起きた)
- 引用すれば「ファイルが無い」で即座に失敗する。入力が要らないコマンドには `</dev/null` も付ける

## 長い計測を background で回す間に import 元を編集しない

background の計測 (tsx / node / python の script) は、後から起動するプロセスや遅延 import がその時点の working tree を読む。計測中に src を編集すると、結果が新旧混在になる (前半と後半で別の code)。

- 対策: 計測を `git worktree add <tmp> HEAD` の固定版で回す、または計測が終わるまで import 元を編集しない
- 結果を使う前に、計測開始後に import 元を編集・commit していないか確かめる。していれば測り直す

## 作る・確かめる処理の後の commit・公開は `&&` でつなぐ

- `build ...; git commit ...` のように `;` でつなぐと、作る処理が止まっても commit・公開だけが通る(実例: 設定の YAML の書き間違いでページが作れなかったのに、元の YAML が commit された)
- 生成・検査・ビルドと、その結果を前提にする commit・push・公開は `&&` でつなぐ。止まってよい確認(`grep -c` で 0 件など)を間に挟むときは、そこで鎖を切る
