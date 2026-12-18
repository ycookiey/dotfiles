---
name: claude-credit
description: 重い非対話の作業(調査・レビュー・一括変換)を、Claude プランの使用量でなく Claude Console の組織の API クレジットで実行される `claude -p` に任せる。多数のファイル・Web を読む調査や観点別のレビューは、subagent より先にこれを使う(Chrome の操作・対話が必要なものと、失敗したときは subagent)。ほかに、プランの使用量の上限が近いとき、ユーザーが「クレジットで」「API で」動かしてと言ったときに使う。
---

# claude-credit

Max・Ultra・Team の各プランには、月ごとに API クレジットが付く。ただし対話で使う Claude Code には使えない。使えるのは、API キーで動かした `claude -p` などに限られる。
この skill は、`claude -p` を動かすときにだけ API キーを使わせる。対話の画面はプランのまま動く。

- キーは環境変数 `ANTHROPIC_API_KEY` では渡さない。`--settings` の `apiKeyHelper`(Claude Code 自身がキーを読むためのコマンド)で渡す
  - 環境変数で渡すと、任せた先のエージェントが動かすコマンド(`env` など)にも引き継がれ、キーがモデルへの入力に紛れ込むおそれがある
- 任せた先のエージェントには、キーのファイルを読む操作を `permissions.deny` で禁じる

- 仕様: https://platform.claude.com/docs/en/about-claude/api-credits-for-subscribers
- 認証の優先順位: https://code.claude.com/docs/en/authentication
  - `apiKeyHelper` は、プランのログインより優先される。`-p` は承認を求めずにキーを使う

## 実行

```bash
bash ~/.claude/skills/claude-credit/run.sh [claude -p のオプション...] "<依頼>"
```

- 引数は、すべてそのまま `claude -p` に渡る
- 失敗したとき(終了コード 2 はキーのファイルが無い。残高切れは結果の `is_error`)は、同じ依頼を subagent に頼み直す
- 実行のたびに、最初に標準エラーへ残高の行が出る(例 `claude-credit: 残り ~$50.00(今月のクレジットの 75% を使用、期間の 50% が経過、失効まで 15.0 日)`)。次の依頼の前に読み、続く指示に従う
  - 「使うペースが期間より速い」: モデルは Haiku・Sonnet にし、並行の数を減らし、急がない依頼はクレジットで実行しない
  - 「残りがわずか」($3 未満): 新しい依頼はクレジットで実行せず、subagent で行う
  - 依頼の前に残高だけ確かめるときは `python ~/.claude/skills/claude-credit/ledger.py status`
- API キーのファイル: `~/.config/anthropic/credit-api-key`(環境変数 `CLAUDE_CREDIT_KEY_FILE` で替えられる)。git の管理外に置き、値はチャット・ログ・commit に出さない
- 作業ディレクトリは、呼び出したときのディレクトリ。repo の作業なら repo の最上位から呼ぶ

## 準備: API キーの作成(本人の操作)

https://platform.claude.com/settings/keys で、クレジットを受け取る組織を選んで「キーを作成」を押す。

1. 「コードはどこで実行されますか？」: 「その他の場所」を選ぶ
   - 「自分のマシン」(ant CLI でサインイン)は選ばない。Claude Code の認証の優先順位では、ant のプロファイルがプランのログインより上にある。対話の画面までクレジットの課金に切り替わるおそれがある
2. 「API キーを作成」の欄を埋める
   - 名前: 用途が分かる名前(例: `claude-credit`)
   - 有効期限: 本人が選ぶ(選択肢は 3 時間・1 日・7 日間・30 日間・カスタム・なし)。「なし」を選ぶと、長く有効なキーは漏れたときのリスクになる、という警告が出る
     - 「なし」: 期限切れで処理が止まることはない。漏れたときの損は、自動チャージがオフなら残高までに収まる。気づくまでは毎月のクレジットを使われ続ける
     - 「30 日間」など: 漏れたときの被害は期限までで止まる。期限ごとに作り直し、ファイルを上書きする
     - 警告が勧める Workload Identity Federation(外部の ID 基盤が出す短命のトークンで認証する仕組み)は、クラウドや CI の上で動かす用途向け。手元の PC には、トークンを出す基盤が無い
   - 連携済みアカウント: 自分のまま。スコープ: 「デフォルトワークスペース」のまま
3. 「キーを作成」を押し、表示されたキーをコピーする。一覧の画面には先頭と末尾しか出ないので、ここでコピーする
4. nushell でキーのファイルに保存する。入力は画面に出ない

```nu
mkdir ~/.config/anthropic; input -s "API key: " | save -f ~/.config/anthropic/credit-api-key
```

## 依頼の書き方

subagent と同じく、呼んだ側の会話は相手に見えない。依頼文だけで完結させる。

- 目的、読む場所、除外済みのこと、返す形(要約・ファイルへ書き出し)を書く
- 長い結果は scratchpad などのファイルに書かせ、標準出力は要約とパスだけにする
- 書き込みを許すかを、オプションで明示する
  - 読むだけ: `--allowedTools "Read,Grep,Glob,WebSearch,WebFetch"`
  - 書き込みも: `--permission-mode acceptEdits` に、必要な Bash を `--allowedTools` で足す
- 長い作業は `run_in_background` で起動する

## 確認

- 動作の確かめ方: Haiku で小さな依頼を 1 回動かし、プロモーションクレジットが減って、購入したクレジットが減らないことを見る(2026-12 に、この方法で $0.01 減るのを確かめた)
- Windows では、Claude Code は `apiKeyHelper` を cmd.exe で動かす。そのため `run.sh` は `type "C:\...\credit-api-key"` でキーを読む。キーのファイルの末尾に改行を入れない
- 実際の引かれ先は Console の画面で確かめる: https://platform.claude.com/spending/billing の「プロモーションクレジット」の残高、https://platform.claude.com/cost の使用量
- `--output-format json` の `total_cost_usd` は、手元で計算した定価での見積もり。プランで動いたときにも出るので、引かれ先の証拠にはならない
- 費用の記録: `run.sh` は 1 回ごとに `total_cost_usd` を `~/.local/state/claude-credit/ledger.jsonl` に追記する(`ledger.py`。`CLAUDE_CREDIT_LEDGER` で変更できる)。そのため出力を受け取る: `--output-format json`・`stream-json` はそのまま出力し、指定が無いとき(text)は json で実行して回答だけを出力する
- 残高の表示: Claude Code の下部(statusline)に、`7d`・`7t` と同じ形で `$d`(今月のクレジットの使用の割合)と `$t`(その期間の経過の割合)を表示する。`$d` が `$t` より大きければ、期間より速いペース。実際の残高は、Console のページで yUserscripty の部品 `claude-console-credit` が取得した値(10 分ごと)に、その後の記録分を加えて計算する。実際の値が 30 分より古いと、Console のタブを自動で開いて取得する(3 時間に 1 回まで)。ほかの PC や CI での使用分は、次に実際の値を取得した時点で表示に反映される
- クレジットは請求の周期ごとに失効し、繰り越さない。尽きると、購入したクレジットから引かれる。それも尽きると API が止まる(Console の自動チャージをオフにしている場合)

## 使わない場面

- Chrome の操作・本人との対話が要る作業(`-p` は 1 回の依頼で終わる)
- 秘密の値(キー・パスワード)を扱う作業
