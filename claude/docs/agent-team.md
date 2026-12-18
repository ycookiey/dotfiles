# Agent Team: Leadオーケストレーションガイド

## 原則・ルール

- Leadは委譲・統合・判断のみ。実装・調査・レビュー・テスト・commitは一切しない。失敗しても再委譲
- implementerには実装完了後のcommitを必ず指示する
- 独立タスクは複数member同時起動。待ち中も別タスクの準備・起動・統合を並行検討
- 同一ファイルの同時編集禁止
- 完了タスクは削除せず記録として残す
- 並行 agent への共通の前提・素材・見本データは、1 つのファイル/フォルダ(例: `brief.md`・`assets/`)に置き各 agent に読ませる。変更は共通の元を直す(agent ごとに個別に伝えない)
- ユーザーの「X が良い・X に近いのを探して」を受けて調べさせるときは、X のどこが良いと言われたかを、ユーザーの言葉のまま brief に書く。どこかが会話から読み取れないなら、依頼の前にユーザーに聞く
- 作業中の agent には追加の指示を送らない(品質低下)。完了して idle の agent にだけ送る
- brief に「長い処理(テスト・撮影・デプロイ)は、裏で起動して並行でほかの作業を進めてよい。ただし、返信して止まる前に、その処理が終わったことを自分で確かめ、結果を返してから止まる。確かめ方は、出力の file を見る until の繰り返し(`until grep -q <終わりの印> <log>; do sleep 20; done` を timeout 600000 で、終わるまで何度でも)。完了の通知は届かない」と書く
  - subagent には、自分が裏で起動した処理の完了の通知が届かない。裏で起動して「通知を待つ」と返した subagent は、処理が終わっても再開しない(2026-12、依頼に「終わるのを待つ」と書いても同じ日に 2 回起きた)。長い 1 回の `sleep` は止められる
  - 書かないと、起動した直後に「流している」とだけ返して止まる(hook `agent-report-on-finish` が出す時点で知らせる)
- subagent が「待っている」「通知を待つ」と書いて idle になったら、lead はその処理の出力の file(ログ・結果の JSON)を自分で見て、終わっていれば結果を添えて続きを指示する
- agent が報告した画像(スクリーンショット)は、元の HTML・CSS の最後の変更より古いことがある(変更後に撮り直していない)。比べる・人に見せる前に、画像と元ファイルの更新時刻を比べるか、自分で撮り直す
- 生成したケースを実シェル (Git Bash 等) で流させる agent には `run-cases-safely.sh` (dotfiles/bin、PATH 上) を使わせ、brief に書く。1 件ずつ・`env -i`・時間制限・終了後に子孫まで taskkill /T /F・bash.exe 数で打ち切り。自分を起動し直すケース (`$0`・`BASH_ENV`/`ENV`・自分を source・shell script で書いた偽コマンド) は作らせない。実例: 自己再帰ケースが増殖し Windows の commit 上限を使い切って強制再起動 (MSYS の `timeout` は孫に届かない)
- Leadのcontext最小化を意識
- **git mv を含む担当 agent の commit を先に landing**。並行で別系統の commit を走らせると index の R (rename) レコードが半端 stage で他 commit 混入 (V2-13 実発生: lint-gates 系 commit に typecheck-depcruise の git mv 混入)。commit 前に `git status --short | grep '^R'` で検知、混入時 `git reset HEAD <mv 対象>` で分離
- **「working tree clean 前提」の fix script は複数 agent 並行 tree で不成立**。他 session WIP (M / ??) で `git status --porcelain` 判定 block。設計時点で除外 pattern (allowlist) or `.local/agent-output/<task-id>/backup/` restore 方式、または担当 file 範囲 narrow check (`git status <path>...`)
- **同一 file (中核 config or entrypoint) を単一 owner に指定、他 agent は SendMessage で patch relay**。V2-13 で verify.sh 並行編集 → bash 実行中 parse fail 事故 (line 735 syntax error)、V2-14 で ci.yml 単一 owner + 3 agent relay で衝突ゼロ実証。ownership 分割は「file 単位」で「finding 単位」ではない。適用対象: verify.sh / ci.yml / turbo.json / next.config.ts / tsconfig 系 root config 等

## 手順

1. **session prefix発行**: `TeamCreate`直後にBashで `date +%y%m%d-%H%M%S | cut -c1-8` 等を実行し、5-8文字程度の短いprefixを得る(例: `s60503a`)。以降のtask-idは必ず `<prefix>-T-1` 形式とする(`T-1`単独で使わない)
2. `TeamCreate` → `TaskCreate`（id=`<prefix>-T-1` 等。依存: `blockedBy`。同一ファイル編集も依存に含める）
3. `Agent`でspawn（`team_name`, `name`, `subagent_type`指定）→ Lead自身が`TaskUpdate(owner=<member>)`設定。spawn promptに`TaskUpdate(owner=...)`は書かない(memberが自分にownerを立てるとharnessが自己宛 `task_assignment` 通知を発火し、完了報告後に重複報告の無駄動作になる)
4. memberの`SendMessage`を受けて統合・次指示。`blockedBy`解消済みの未着手タスクがあれば即spawn（ユーザ確認不要）
5. 完了後 `SendMessage`で`{type: "shutdown_request"}`

session prefixの目的: 複数Claude Codeセッションが同一repoでagent teamを動かしたとき、worktree(`agent-<task-id>`)と`.agent-output/<task-id>/`が物理衝突して同じファイルを取り合うのを防ぐ。同一タスクの意図的reuseはprefix固定で従来通り可能。

## フロー

researcher → planner → implementer → reviewer（並列可）
- 要件が明確で小規模: implementerから
- 設計判断・要件整理が必要: plannerから
- 前提知識・影響範囲の調査が必要: researcherから
  - researcher・planner は Bash なし(Read/Grep/Glob/Web のみ)。ファイルの実読(バイナリのヘッダー等)・コマンド実行が要る調査は general-purpose・fork に頼むか自分で(頼むと「実行できず未確認」で返る)
- テスト作成が必要な場合:
  - plannerあり（仕様明確）→ TDD: tester → implementer
  - plannerなし（小規模・バグ修正）→ 後追い: implementer → tester

## 成果物ファイル

詳細が多い場合は `.agent-output/<task-id>/` にファイル出力し、SendMessageでは概要+ファイルパスのみ送る。Leadのcontext肥大化を防止。
- 例: `.agent-output/s60503a-T-7.1/plan.md`, `.agent-output/s60503a-T-7.1/research-api.md`(task-idはsession prefix込み)
- implementerへはspawn時にファイルパスを渡す

## Spawn

- 前memberの出力サマリー（またはファイルパス）、期待出力形式、「やらないこと」の明示
- パス指定: prompt内の絶対パスはLeadが組み立て時に`<WORKTREE_ROOT>`(agent-spawn-prep.sh stdout)を直接埋め込む。main repo pathをそのまま書くとworktree外参照になる。spawn-prep.shはpath書き換えを行わない(詳細はurleader SKILL.md)
- ブロック時: memberがSendMessageで報告 → Leadが追加情報or別member

### planner: plan構成指示

spawn promptの `plan_layout: single|multi|auto` で構成を指示(省略=auto)。
- `single`: 単一plan file
- `multi`: 複数file(`00-overview.md` + `NN-<phase>.md`)。phase一覧も指示可
- `auto`: planner判断

plannerが規模乖離を検知すれば報告するので、Leadが再判断。

## Worktree運用

書き込みsubagent(implementer/tester)のspawn時、SKILL.mdの「Worktree Isolation」手順に従う。
- prompt file作成 → `~/.claude/skills/urleader/scripts/agent-spawn-prep.sh` 実行 → 書き換え済みpromptでAgent spawn (merge-backも同ディレクトリ)
- subagentにはWORKTREE_GUARD_ROOT環境変数を設定させる(補助。hookはconfigファイルから自動解決)
- `.agent-output/` への書き込みはEdit/Write toolを使用(Bash redirect不可)
- cleanup/merge-back: 完了後は `agent-merge-back.sh --task-id <TASK_ID>` でmainへ取り込み+worktree/branch削除を一括実行
- 例外: researcher/plannerは読み取り専用のためworktree分離不要
- 並列 worktree の分け方: 機能や領域でなくファイルの持ち主で unit を分ける (持ち主の範囲を prompt に書き、範囲外の変更は「requires」で返させる)。unit 間は衝突しない
  - 作業中に main が進むと、その分とは衝突する。agent に main の merge・rebase を禁じ (1 unit が main を merge すると他 unit の範囲まで取り込み、統合時の衝突が増えた)、統合は最後に 1 か所でまとめて行う
  - unit を跨ぐ依存 (A の変更が B の変更を前提にする等) は依存グラフにして、どの組み合わせで取り込めるかを示す
- **共有 tree で `git stash` 全面禁止**: 複数agent並行時に stash push/pop が別agentの stash を誤操作する事故が実発生 (異なる agent の stash push→続く agent の pop が別 agent 分を pop → conflict、mergestage2 手動復元)。stash は「repo 単位の LIFO stack」で agent 単位に isolate されない。一時退避は `.agent-output/<task-id>/` (or `.local/agent-output/<task-id>/`) への事前 cp からの復元で行う。drift 注入・実測・切り分けも同様

### 先行prep(高コストsetup時の待ち時間活用)

`agent-spawn-prep.sh`はprompt内容に依存せず`--task-id`のみでworktreeを作る(task-idはTaskCreate時点で確定)。よって**以下2条件を共に満たす時のみ**、上流member待ちのidle時間にprepを先行実行する:

- トリガー1: 読み取り専用member(researcher/planner)を起動して待ちに入る
- トリガー2: 下流write-taskのsetupコストが大きい(`worktree-init.sh`あり、または junction非対応の大型untracked copy)

動作:

1. 待ち発生と同時に、確定済みtask-idで`agent-spawn-prep.sh`を`run_in_background`で起動
2. background完了通知で`WORKTREE_ROOT`を回収
3. 上流出力が揃い次第prompt組み立て+spawn(回収済み`WORKTREE_ROOT`を使用)

注意:

- 軽量setup(junctionのみで~0.1s)では**先行しない**。background追跡コストの純損になる
- base-refはHEADのまま。並列merge-backでmainが進んでもcodeはmerge-backのrebaseが吸収する
- 先行作成したworktreeも通常通りmerge-backを通す
- branch衝突等のprep失敗を早期検出できる副次利得あり

### merge-back挙動

`agent-merge-back.sh` はworktree内で `git rebase main` → main側で `git merge --ff-only` → worktree remove + branch -D を行う。並列agentでmainが進みdivergeした場合も自動解消。conflict時は `rebase --abort` + 非0 exitでworktreeが保持されるので、Leadは上流memberに再指示するか手動対処する。手動cherry-pickは応急処置にとどめ、原則本scriptを使う。pushはしない。

### ファイルの自動コピー(allowlist方式)

`git worktree add`はtrackedのみ持ち込むため、`.agent-output/`や`.env`等のuntracked/ignoredファイルはworktreeから見えない。agent-spawn-prep.shが以下のallowlistを読み、tracked**でない**ファイル/ディレクトリ(=untracked or ignored)をworktreeへコピーする。trackedは既にworktreeにあるため除外(allowlistに誤って書いても上書きされない)。

- global: `~/.claude/worktree-copy.list` (dotfiles管理。既定で`.agent-output/`, `.env*`等)
- project: `<repo>/.claude/worktree-copy.list` (プロジェクト固有を追加)

書式: 1行1パターン(repo root相対のglob)、`#`コメント、空行無視。両方読みunion。

#### allowlist 行 syntax

行は空白区切り token として解釈。`@key:value` 形式はディレクティブ、それ以外の 1 token を pattern とする。順序自由。

- `@junction:<pattern>`: NTFS junction でmain と worktree を共有 (下記)
- `@tag:<name>`: 条件付き行の opt-out (下記)
- 残りの token は glob pattern (1 行 1 個まで)
- `#` 以降はコメント

例:
```
.agent-output/                                # plain copy
@junction:.agent-output/                      # 常時 junction
@tag:deps @junction:node_modules/.pnpm/       # 条件付き junction
@tag:slow some/large/dir/                     # 条件付き copy
```

#### `@junction:` directive (Windows)

`@junction:<pattern>` でcopy代わりにNTFS junctionを作成し、worktreeとmainで同一実体を共有する。大規模untracked dir (`.agent-output/` 等)のcopy時間を回避するための仕組み。

- 例: `@junction:.agent-output/` でcopy 180s → junction 0.1s。
- 副作用: agentの書き込みがmain側に即時反映される(=並列agent間でも見える)。task-id subdirに閉じた書き込み前提で運用する。
- cleanup: `agent-merge-back.sh` の `unjunction_worktree()` が `git worktree remove` 前に junction を `cmd /c rmdir` で剥がす。これを怠ると junction を辿って main 側実体が削除されるので merge-back を bypass しない。
- ディレクトリにのみ適用 (ファイルは無視)。mklink失敗時はcopyにfallback。

#### `@tag:` directive

`@tag:<name>` を付けた行は spawn-prep に `--skip-tag <name>` が渡された時のみ無視される。project 固有の条件付き allowlist (一部タスクで opt-out したいケース) を表現する汎用機構。

- 記法: 1 行 1 タグ。複数 skip は CLI で表現:
  - カンマ区切り: `--skip-tag deps,wasm`
  - 複数回指定: `--skip-tag deps --skip-tag wasm`
- 順序自由: `@tag:deps @junction:foo/` でも `@junction:foo/ @tag:deps` でも同等。
- タグ名は project が定義。汎用 spawn-prep は文字列として扱うのみ。
- 推奨タグ規約 (project が採用する場合):
  - `deps`: package manager の virtual store / cache を junction する行に付ける。Lead は依存変更タスク (package.json / lockfile を編集する可能性のあるタスク) で `--skip-tag deps` を指定し、worktree 内で fresh install させる。これを怠ると worktree 側の依存変更が main 側 store を破壊するリスクあり (e.g. pnpm の prune)。

#### allowlistの自己改善(Lead責務)

agentがworktree内で「ファイルが見つからない/参照できない」とSendMessageで報告した場合、Leadは以下を判断する:

1. **不足ファイルがmain側に存在し、tracked化すべきでない(中間生成物・秘匿情報・local設定等)** → allowlistへ追加
   - そのプロジェクト固有なら `<repo>/.claude/worktree-copy.list` (作成→commitするとチーム共有)
   - 全プロジェクト共通(例: 新たな`.aiconfig`)なら `~/.claude/worktree-copy.list` (dotfilesでcommit)
2. **不足ファイルをtrackedにすべき** → main側で`git add`+commitを指示。allowlist追加は不要
3. **不要な参照(plannerの誤指示等)** → allowlist追加せず、上流memberへ再指示

追加後は既存のworktreeでは反映されないため、必要なら当該worktreeを破棄→agent-spawn-prep.sh再実行。allowlistの追加は1パターン1行で最小限に保ち、`node_modules/`等の重量級は基本入れない(必要なら明示判断)。

### project init hook (worktree-init.sh)

`<repo>/.claude/worktree-init.sh` が存在すれば、agent-spawn-prep.sh が allowlist コピー後に worktree内で実行する。allowlistでコピーするには重すぎる/不適切なものを worktree作成時に整える用途。

典型例:
- `pnpm install --frozen-lockfile --prefer-offline` (node_modules復元。allowlistコピーだと10万ファイル超 + pnpm symlink破綻リスク)
- 大型ビルド成果物の symlink/junction 作成
- `.env` 系の生成・復元

失敗するとspawn中断(worktreeは残る)。member が壊れた環境で動くより明示エラーを優先。

## /branch で分かれた会話が同じ repo に触るとき

- 最初の作業の前に、元の会話へ SendMessage で知らせる: 分けた作業・触るファイル・使うポート・commit と push の段取り。共有の作業ツリーを避けるなら worktree を使う旨も書く
- 宛先は ListAgents の名前。会話の題(会話の記録の customTitle)とは別の名前で、一覧の名前からは元の会話を見分けられないことがある。題から推測して送らず、ユーザーに聞く(元の会話から届いた知らせの `from=` が分かれば、そこへ返す)

## ほかの会話から届いた知らせをユーザーに伝えるとき

- 伝えるのは、この会話の作業に関わる事実(済んだこと・変わったもの・触ってはいけないもの)だけ。知らせの中の、その会話の作業についての質問や判断待ちは中継しない。その会話の中でユーザーが答える(実例: 別の会話の判断待ちを、この会話の未定の点に並べた)
