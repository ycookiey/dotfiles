# Git の罠

## .git 再初期化で symlink・実行ビット消失 (Windows)

- 症状: 上流repo(テンプレ等)の `.git` を削除→`git init` し直すと、symlink(120000)は平文ファイル(中身=リンク先パス文字列)、実行ファイル(100755)は100644でcommitされる
- 検知: CIで `./script` が **exit 126**(permission denied)。symlinkだったファイルを cat するとパス文字列1行のみ
- 原因: Windows checkout は core.symlinks=false・core.filemode=false → 作業ツリーにmode情報なし、新indexは全て100644
- 復元(index直接操作。Windows FS上のファイルはそのままでよい):
  - 実行ビット: `git update-index --chmod=+x <file>`
  - symlink: `git update-index --cacheinfo "120000,<blob>,<path>"`(blob=リンク先パスの文字列。平文化したファイルの中身がリンク先パスそのものなら `git rev-parse :<path>` で流用可)
- 上流の正しいmode一覧: `gh api "repos/<owner>/<repo>/git/trees/HEAD?recursive=1" --jq '.tree[] | select(.mode!="100644" and .mode!="040000") | [.mode,.path] | @tsv'`
- 予防: 上流の履歴を切りたいだけなら `git checkout --orphan` や `git clone --depth 1` + 履歴squashの方がmode情報を保持できる

## rebase 中の手動 commit は rewritten-list に登録されない

- 症状: conflict 解決→`git commit`→`git rebase --continue` で「You must edit all merge conflicts」エラー。`git ls-files -u` 空・conflict marker 無しなのに詰む
- 原因: rebase の `pick` ステップは内部 `rewritten-list`(元 sha → 新 sha)に対応を登録して進む。手動 `git commit` は rebase 機構の外で commit を作るだけで未登録、git は「まだ pick 中」と判定し続ける
- 検知: `.git/rebase-merge/rewritten-list` に該当 sha の対応が無い / `.git/rebase-merge/stopped-sha` が元 commit を指したまま
- 通常運用: conflict 解決は `git add` → `git rebase --continue` のみ。手動 `git commit` を打たない。メッセージ変更は `--continue` 後に `git commit --amend`、または `.git/rebase-merge/message` を事前書き換え
- 復旧(手動 commit 後): `git reset --soft HEAD~1` → `git commit -F .git/rebase-merge/message` → `git rebase --skip`(skip は「現 HEAD を採用して次へ」として作用し rewritten-list を進める)
- 関連: `GIT_EDITOR=true` を `--continue` に渡すと commit-msg が空で abort、同じ誤エラーが出る。`GIT_EDITOR=:` も同様。メッセージ保持には `git commit -F .git/rebase-merge/message` を先に明示実行

## skip-worktree flag は worktree local state = process 間で漂う

`git update-index --skip-worktree <file>` は git config でなく worktree local state。process 間 (別 clone / fresh checkout / CI runner) で失われる。

- 「skip-worktree 下で運用」を前提にする generated file は、flag 再設定を script 化 (postinstall / dev 起動時) しないと process 間で状態が漂う
- 実例: `git ls-files -v <file>` = H (通常 tracked、skip-worktree なし) だが README/CLAUDE.md 記述は「skip-worktree 下」を前提 → `pnpm dev:web` / verify で M として現れ `git add -A` で意図しない commit の事故導線
- 設計判断: tracked + skip-worktree は「暗黙契約」= fragile、**gitignore + generated-only 経路が robust** (絶対に tracked にしない、build 時再生成のみ)

## Windows で git-credential-wincred が「CredWrite failed」

- 症状: HTTPS の clone 自体は成功するが「CredWrite failed」と出る。資格情報が保存されず、fetch / push のたびにパスワードを聞かれる
- 切り分け結果(2026-09): ダミーの資格情報でも `git credential-wincred store` が失敗 → 原因は入力内容でなく、保存先にある。GCM の `wincredman` ストアも「Unable to persist credentials」。一方 `cmdkey /generic:` では書き込める。VaultSvc 稼働中・`DisableDomainCreds=0` でも発生し、根本原因は未特定
- 本物の資格情報を汚さないテスト: ホストを `credtest.invalid` にして store → `cmdkey /list` で確認 → 同じ入力から password 行を除いて erase

```bash
printf 'protocol=https\nhost=credtest.invalid\nusername=test-user\npassword=dummy\n\n' | git credential-wincred store
cmdkey /list | grep credtest
printf 'protocol=https\nhost=credtest.invalid\nusername=test-user\n\n' | git credential-wincred erase
```

- 回避候補: GCM の DPAPI ストア(`credential.credentialStore=dpapi`)はダミーで保存・削除を確認済み。保存先は `~/.gcm/dpapi_store/`
- リポジトリ単位で GCM に切り替える場合、system gitconfig の wincred が先に走るので、local config で `credential.helper` を空値でリセットしてから `manager` を足す
- GCM はホストに通信してプロバイダを自動判定する。自前ホストの Gitea 等では `credential.provider=generic` を設定して判定を止める
- scoop の git は helper を system gitconfig(`<scoop>/apps/git/<ver>/etc/gitconfig`)で wincred に設定している

## 部分 stage の単独検証と worktree の後片付け(Windows + pnpm)

- 検証: 兄弟 dir に `git worktree add --detach <dir> HEAD` → `git diff --cached --binary > p.patch` を `git apply p.patch` → `pnpm install --offline --frozen-lockfile` → typecheck/lint/test。`link:../x` 依存は兄弟 dir なら同じ相対パスで解決
- 同一 file 内で commit を分ける: 片方の変更を除いた版を作り `git hash-object -w --path=<file> <版>` → `git update-index --cacheinfo 100644,<sha>,<file>`(非対話。`git add -p` 不可の環境向け)
- 確かめは CI の手順を全部(format:check を含む)。package.json の CI 用 script か workflow を見て並べる
- Windows の作業ツリー(autocrlf)では prettier --check が CRLF で全ファイル落ちる → コミットした中身で確かめる: `git show HEAD:<f> | prettier --check --stdin-filepath <f>`
- 後片付け: pnpm の node_modules(junction)で `git worktree remove --force` が "Directory not empty" で失敗(登録は外れる)。残骸は `cmd //c "rmdir /s /q C:\path"`(junction はリンクだけ消し、先をたどらない)。rm -rf の junction の扱いは環境依存のため使わない
- `git worktree remove --force` は worktree の中の junction をたどり、つないだ先の中身まで消すことがある。実例: 計測用 worktree に本体の node_modules を junction でつなぎ `--force` で消したら、本体の node_modules から 142 パッケージと `.bin` が消えた (`npm install` で復旧)。先に junction をリンクだけ外す (PowerShell `(Get-Item <worktree>\node_modules -Force).Delete()`、または `cmd //c rmdir <worktree>\node_modules`)、その後 `--force` なしで remove。hook `worktree-remove-force-guard` (rules/common.toml) が `--force`/`-f` を止める

## commit の数は fetch の後に、何と何の差かを決めて数える

- 「push していない commit は N 個」と言う前に `git fetch` し、`git log --oneline origin/<branch>..HEAD | wc -l` で数える。この会話で作った commit だけを数えて、全体の数のように書かない。ほかの session の commit も同じ branch に溜まっている。実例: この会話の 2 個だけを「push していないのは 2 つ」と伝えたが、実際は 159 個が数週間 push されていなかった
- 「main は今使っている版より N commit 先」と言う前に `git fetch` し、`git log --oneline <固定した版>..origin/<branch> | wc -l` で数える。共有の checkout の手元の branch は古いことがあり、`git status -sb` の ahead・behind は手元の branch と追跡先の差で、固定した版との差ではない。実例: 手元の main と origin/main の差(数百)を、固定した版からの差と取り違えて伝えた(実際は数十)

## dotfiles の repo は、Owner が承認した案の反映を、確認を取らずに commit する

- 対象: Owner が中身を承認した案(meta-update の案、会話で選ばれた案)を dotfiles に反映した変更。反映した回のうちに、自分の行だけを commit する(`git stage-own-edit stage --max <行数>`)。commit の指示は待たない
- 対象外: 承認されていない変更(自分の判断で始めた直し、承認の範囲を超えて足したもの)は、commit の指示を待つ。push は下の節のとおり Owner がする
- 理由: 複数の session が同じ作業ツリーを直し、`~/.claude` がその作業ツリーを指す。未 commit の時間が長いと、同じ file に他の session の変更が重なり、自分の行の切り分けが要る。Owner が判断するのは、中身(案の承認)と外に出す時点(push)の 2 つ

## dotfiles の repo は push するかを聞かない

- dotfiles は public で見られる機会が多いので、溜まった commit は Owner が精査・整理してから自分で push する。エージェントは手元に commit を作るだけにし、push するか・push してよいかを聞かない。報告にも push の確認を書かない

## push 前の検査は結果を見てから push(検査と push を 1 コマンドに繋げない)

- 症状: 公開 repo への push 前に禁止語(実名・大会名等)を `git diff ... | grep` で検査したが、同じコマンドで `; git push` まで繋げたため、検査が hit しても push が進んで公開された
- 対処: 検査と push を別コマンドに分け、結果を読んでから push。1 コマンドにするなら hit で止まる形 (`! git diff ... | grep -qiE '<語>' && git push`)
- 禁止語は表記ゆれ(英字の綴り・区切り違い・カタカナ・略称)まで並べてから探す。実測: 英字の綴りだけで探しカタカナ表記を見落とし、履歴の書き換えが 2 回になった
- 漏れた後: 履歴から消すには force-push が要る。書き換えは、外部が commit ID で固定している commit(本番 deploy の ref 等)より後の範囲に限る(固定先が消えると deploy が壊れる)
  - 手順: scratch に `git clone --no-local` → `git filter-repo --replace-text <file>`(1 行 `旧==>新`。tag も書き換わる)→ `git rev-list --all` の全 commit を `git grep` して 0 件 → 旧 ref を fetch し commit ごとに `diff --shortstat` と作者・日時・本文の一致を確認 → main は `--force-with-lease=main:<旧 SHA>`、tag は `--force` で push → 手元は `reset --hard` で合わせる
  - GitHub release は tag 名で引かれ asset ごと残る(exe・scoop の hash も不変)。旧 commit は SHA 直指定の URL で見え続ける(完全に消すには GitHub Support)
  - `git filter-repo` は `#!/usr/bin/env python3`。python3 が無い環境では setup.ps1 の python3 shim(py -3)を作る
  - 本文中の commit 参照(`(abc1234: ...)`・`cherry picked from`)も新 SHA に書き換わる → メタデータ比較で本文だけ違うのは正常
- push 前に消す(他 session が同じ作業ツリーで作業中の repo):
  - 範囲を未 push に限る: scratch clone(local branch を足すので `--force`)で `filter-repo --refs <branch>... ^<origin/main の SHA>`。範囲を限らないと push 済みの署名付き commit の署名が外れ SHA が変わる
  - 関門: `git merge-base --is-ancestor <origin/main> <新>`。不成立なら push 済みに手が入っている(次の push が force になる)→ 差し替えない
  - 検証: 旧新の対応は `.git/filter-repo/commit-map`(merge を含むと `rev-list` の並べ比べは対応しない)。commit 数・merge 数・変わったファイル・全 commit の grep 0 件
  - 差し替え: 対象パスに未 commit の変更なし・`index.lock` なし・`git diff --cached` 空を確認 → 新 ref を `refs/rewrite/*` へ fetch → `git update-ref refs/heads/<b> <新> <旧>`(他 session が commit していれば失敗するので作り直す)→ `git checkout HEAD -- <変えたパス>` → `git status --short` を事前の控えと比較 → 他 session に SHA の変化を知らせる(旧 SHA で reset・cherry-pick すると古い履歴が戻る)

## CI の結果は `gh run watch` の終了コードでなく conclusion で確かめる

- `gh run watch <id> --exit-status` は、run が失敗したときだけでなく、GitHub の API が一時的に 5xx(HTTP 502 等)を返したときも終了コード 1 で終わる。実測: run は test の段の途中で、監視だけが止まった
- 終了コードだけで「CI が落ちた」と結論しない。`gh run view <id> --json status,conclusion` で、status が completed か、conclusion が何かを確かめる。in_progress なら監視をやり直す
- Windows で通った lint が Linux の CI で落ちることもある(oxlint の `import/no-absolute-path` は、`/` で始まる import を Linux でだけ指摘する)。push の前に WSL でも流す: `wsl -e bash -lc 'cd ~ && npx -y oxlint@<repo の版> -c /mnt/c/<repo>/.oxlintrc.json --deny-warnings /mnt/c/<repo>'`(数十秒)
  - repo の中で npx を使わない。repo の `node_modules` の Windows 版を拾って落ちる。版は repo の `package.json` の oxlint に合わせる
  - ESLint は /mnt/c 越しだと数分かかる。path・改行に関わる設定を変えたときだけ流す

## `git rm` の削除は即 stage され、別のファイルを指定した次の commit に混ざる

- 現象: `git rm <a>` → 後で `git add <b> <c>` だけを指定して commit しても、index にある `<a>` の削除が一緒に入る(commit を分けるつもりが崩れる)
- 対処: commit の直前に `git diff --cached --name-only` で中身を確かめる。commit を分けるなら、削除は作業ツリーで消し(`rm`)、入れたい commit で `git add <消したパス>` で stage する
- 未 push なら作り直し可: `git reset --soft <base>` → `git reset`(index を空に)→ commit ごとに add し直す

## 他人の未コミットの変更がある file で、自分の編集だけを stage する

- 状況: 同じ作業ツリーを別 session・別 tool も編集し、対象 file に他人の未コミットの変更がある。`git add <file>` は他人の変更も入れる。`git add -p` は対話で使えない
- 手段: `git stage-own-edit begin <file>` → 任意の tool で編集 → `git stage-own-edit stage <file>`(dotfiles `bin/git-stage-own-edit`、PATH 上)
  - begin 時点の写しと index を行で対応づけ、begin 以降に自分が変えた行だけを index に当てる。隣の行が他人の変更でも可。他人の行が上に増減していても自分の行の位置に当たる
  - 自分の編集が、写しと index で違う行(他人の変更)に触れると拒否(exit 1、index は不変)。新規 file は対象外(`git add`)
  - 行末は行ごとに index の版のまま保つ(CRLF と LF が混ざった版でも全行をそろえない)。新しい行は、その版で多いほうの行末(autocrlf の CRLF 作業ツリー + LF の blob も可)
  - begin の後に別の session が同じ file に足した行は、自分の行として入る。begin から stage までを短くし、長く空いたら `abort` → `begin` し直す
  - 写しは file と session ごと(session は `$GIT_STAGE_OWN_EDIT_SESSION` か `$CLAUDE_CODE_SESSION_ID`)。別の session が同じ file で begin・stage しても、自分の写しは残る
  - 別の session が先に stage した行に自分の編集が重なっても、その結果が既に index にあれば飛ばし、残りを stage する(出力に `N already in the index`)。index に無ければ今までどおり拒否
  - begin は、すでに index と違う行(他人の未コミットの行)の番号を出す。その行は直さない(直すと stage が拒否し、手で戻すことになる)
- 後(commit): `git stage-own-edit commit --max <行数> -m <題> <file>...`。共有の index を使わないので、別の session の commit が自分の行を持っていくことも、自分の commit が別の session の stage した行を持っていくことも無い。test: `bash bin/tests/git-stage-own-edit.test.sh`
  - HEAD から作った専用の一時的な index に、file ごとの「HEAD の版 + begin 以降の自分の行」を入れて `git commit` する(commit の hook は走る)。HEAD と違う行は、stage 済みかどうかに関わらず他人の行とみなし、自分の編集が触れると拒否
  - 入れる行数(追加 + 削除)が `--max` を超える・1 file でも拒否される・hook が拒否する、のどれかなら、HEAD・共有の index・写しを変えずに止まる(exit 1)。stage と違い、残りの file だけを commit することはしない
  - commit の後、共有の index のその file が commit 前の HEAD の版のままなら、新しい HEAD の版にそろえる。別の session がその file を stage していたら触らず、標準エラーで知らせる(その版は今回の行を戻す差分に見える。`git diff --cached -- <file>` で確かめる)
  - hook の実行中に別の commit が HEAD を進めると、`git commit` が HEAD を動かさずに失敗する(相手の commit を打ち消さない)。写しは残るので、もう一度 commit する
  - 出力は file ごとの行数と、最後に `committed <commit の id>`
- commit を別にしたいとき(差分を見てから commit する等): `git stage-own-edit stage <file>` → `git diff --cached` で確認 → `git commit …`。間を空けると、別の session の commit が stage 済みの行を持っていく。stage は入れた行数を出す
  - stage と commit を 1 つのコマンドでつなぐなら、`git stage-own-edit stage --max <行数> <file> && git commit …`(間で差分を読まないので、上限で begin の後に別の session が足した行の混入を止める)。入れる行数(追加 + 削除)が上限を超えると、何も stage せずに止まる
- commit に path を付けない。`git commit -- <file>` は index でなく作業ツリーの版を丸ごと commit し、他人の行も入る(hook `commit-pathspec-guard`)
- HEAD も共有される。`git commit --amend`・`git reset --soft HEAD~1` は、同じコマンドの中で HEAD が自分の commit かを確認してから実行する(`[ "$(git rev-parse HEAD)" = "$(git rev-parse <自分の commit>)" ] && git commit --amend …`)。自分の commit の 14 秒後の amend が、間に入った別の session の commit のメッセージを置き換えた(hook `amend-head-own-guard`)。別の commit が載っていたら amend せず、新しい commit にし、訂正はその本文に書く
- 編集前に begin し忘れないよう、hook(yhooky の組み込みの判定 `stage-own-edit-reminder`)がその file の初回の Edit/Write を止める(追跡済み・HEAD との差分あり・begin 前のときだけ、session ごと file ごとに 1 回)。写しは repo に 1 つで session ごとではないので、今の file と一致する写しだけを begin 済みとみなす(stage の失敗などで残った古い写しでは通さない)。begin してから同じ編集を出し直す。単独で commit しないなら、そのまま出し直せば通る
- 他人の変更が混ざった file を、中身ごとに別の commit に分けるとき(begin をしていない、または自分の変更でない差分を分ける): `git stage-hunks <file>` で差分の塊の一覧を出し、`git stage-hunks <file> 1-4` で選んだ塊だけを index に当てる(`git apply --cached --unidiff-zero`。作業ツリーは不変)

## ignore の対象の下にある追跡済み file は `git add <path>` が拒否される

- 現象: global ignore 等で `.claude/` が ignore 対象の repo で、追跡済みの `.claude/skills/x/SKILL.md` を `git add <path>` → 「The following paths are ignored」で何も stage されない(追跡済みでも)
- 対処: `git add -u -- <path>`(追跡済み file の変更だけを stage)。新規 file を足すときだけ `git add -f`

## autocrlf の作業ツリーで stash / checkout した後、スクリプトの置換が一致しない

- 現象: `core.autocrlf=true` (Windows) で `git stash` → `stash pop`、`git checkout -- <file>` をすると、git が書き戻したファイルは CRLF になる。LF に直して編集していたファイルも CRLF に戻る
- 影響: python や sed で `"...\n..."` を含む複数行を完全一致で置換するパッチが「見つからない」で失敗する。文字化けや日本語の問題に見えて原因を取り違えやすい
- 対処: 置換前に `file <path>` で改行を確かめる。複数行の置換は Edit ツールで行う (改行の違いを吸収する)。スクリプトで置換するなら読み込み時に `\r\n` → `\n` に正規化する
- stash を使った前後比較 (変更前の版でスクリプトを走らせる等) は、この書き戻しが起きる操作だと意識しておく

## HEAD にない途中の形へは git checkout で戻せない

- 現象: 未 commit の変更の上で別の手を試していると、前の手の形に戻したくなっても `git checkout` で戻るのは HEAD の形だけ(今日の変更が全部消える)
- 対処: 別の手を試す前に、作業中のファイルを scratchpad に複製して控える。戻すときはその控えから
- `git stash create` は作業ツリーを変えずに控えを作れるが、未追跡のファイルを含まない

## 前後比較の基準を stash で作らない

- 現象: `git stash && build && cp dist base && git stash pop` で変更前の版をビルドすると、build 失敗で && が切れて pop が走らず、未 commit の作業全体が stash に残る。未追跡のファイルは stash されないので、退避中のソースは新旧が混ざり、build が落ちやすい
- 対処: 基準は作業ツリーを動かさずに作る。ソースと設定を scratchpad に複製してビルド(tsc なら `--outDir` で出力先を分け、複製先に `{"type":"module"}` の package.json を置かないと NodeNext が CommonJS と見て落ちる)、または `git worktree add <dir> HEAD`(HEAD の版。依存は入れ直すか node_modules を link)
- stash を使ったら、終わりに `git stash list` で残っていないか確かめる(hook `stash-chain-pop-reminder`)

## グローバル attributes / ignore は link だけでは読まれない

- Git が読むのは `core.attributesFile` / `core.excludesFile` が指すファイルか、未設定なら `$XDG_CONFIG_HOME/git/attributes`・`ignore`(既定 `~/.config/git/`)だけ。`~/.gitattributes` に link を置いても読まれない
- 2 つの key を設定すると XDG の既定パスは読まれなくなる(両方は効かない)。切り替える前に既存の `~/.config/git/ignore` の中身を移す
- 確認: 一時 repo で `git check-ignore -v <file>` / `git check-attr -a <file>`。`.gitattributes` の無い repo では正規化の差分が出うるので、`git -c core.attributesFile=/nonexistent status` と件数を比べる
