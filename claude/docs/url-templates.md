# 外部サービスURLプリフィルテンプレ

URL案内時にユーザ操作を減らすためのクエリパラメータ集。対応可否不明のサービスは案内前にWebSearchで確認し、判明したらここに追記。

画面の操作を手順で案内する前に、自分のタブで同じ画面を開き、確定(作成・送信・保存)の手前まで進めて全段を読む。勧める選択肢は実際に選び、出る警告・追加の欄まで読んでから、画面の表記どおりに全段を書く。確定のボタンは押さない。タブが裏で撮影できなければ、文字で読む(get_page_text)

## Claude Console の API キー作成

- `https://platform.claude.com/settings/keys` →「キーを作成」→「コードはどこで実行されますか？」の 4 択(自分のマシン・クラウドまたは Kubernetes・CI パイプライン・その他の場所。キーが出るのは「その他の場所」だけ)→ 名前・有効期限(3 時間〜なし。「なし」は警告が出る)・連携済みアカウント・スコープ →「キーを作成」(2026-12 確認)
- プリフィルのクエリは未確認。選び方は skill `claude-credit` の「準備」

## GitHub fine-grained PAT 作成

- `https://github.com/settings/personal-access-tokens/new?name=<40字以内URLenc>&description=<1024字以内URLenc>&target_name=<owner>&expires_in=<1-366|none>&<permission>=<read|write|admin>`
- permission は `&` 連結(例 `contents=write&pull_requests=write`)。metadata:read 自動付与
- リポジトリ選択(Only select repositories)はプリフィル不可 → 手動箇所と明記して案内
- 例(repository_dispatch 用): `.../new?name=repo-dispatch&target_name=<owner>&expires_in=366&contents=write`
- 出典: docs.github.com "Managing your personal access tokens" / GitHub changelog 2025-08-26

## Cloudflare Pages project 作成

- `https://dash.cloudflare.com/<account id>/workers-and-pages/create/pages`: Pages の「Get started」(Git から取り込むか、ファイルを直接上げるかを選ぶ画面)に直接入る(2026-10-15 確認)
- Git 連携の repo 選択以降はプリフィル不可

## GitHub classic PAT 作成

- `https://github.com/settings/tokens/new?scopes=repo,workflow&description=<説明>`
- fine-grained で足りる場合はそちらを優先(最小権限)

## YouTube のチャンネル検索(人の活動名・表記を調べる)

- `https://www.youtube.com/results?search_query=<名前>&sp=EgIQAg%253D%253D`(`sp` はチャンネルだけに絞る)
- 公開の活動名の表記(ひらがな・カタカナなど)は、WebSearch より先にこれと Twitch のチャンネルページで探す。WebSearch はチャンネル名を拾わず、見つからないと返すことがある
- 同じ人かは、チャンネルの説明・動画の題・リンク先(Twitch・X)を、公開されている事実と突き合わせて確かめる
