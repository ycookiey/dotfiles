# yscoopy — Scoop バケット

リポジトリ: ycookiey/yscoopy

自作アプリの Scoop マニフェストを管理するバケットリポジトリ。

## リリース自動更新の仕組み


アプリリポジトリ ── GitHub webhook (release) ──> Cloudflare Worker ──> yscoopy repository_dispatch
                                                 (PAT 1箇所保管)        update.yml → scoop checkver -u


- 各アプリリポジトリにはPATを置かない
- Worker の URL を GitHub Webhooks に登録するだけ
- update.yml は日次 cron / 手動 / repository_dispatch で実行（checkver.ps1 で全マニフェスト一括チェック）

## アプリをリリースしたとき

webhook が設定済みなら何もしなくてよい。Worker 経由で自動更新される。

- 自作のツールを手元の source から入れ直す前に、今使われている版と入れ方を確かめる: `where <app>`(どの exe が先に見つかるか)・`scoop list <app>`(scoop の版)・source の `git fetch` 後の `origin/main` の版。手元の main は公開した版より古いことがある。`cargo install` の exe(`.cargo\bin`)は PATH で scoop の shim より先に見つかり、新しい scoop の版を古い版で覆い、以後の `scoop update` も効かなくする。試すだけなら、入れずに `target\release\<app>.exe` を直接動かす。公開は release → scoop の流れで入れる

- `gh release create --target` には完全な SHA(`git rev-parse <sha>`)か branch 名を渡す。短い SHA は `target_commitish is invalid`(HTTP 422)
- url を配列にして exe と archive を一緒に取るとき、`extract_to` は url の順でなく展開した archive の順に当たる。exe が混じるなら archive の分だけ書く(`["", "dir"]` だと archive が app の直下に展開)。試すなら、名前を変え `bin` を外した写しの manifest を `scoop install <path>`(今の shim を上書きしない)
- 版を持たない補助の asset(辞書等)は固定の tag の release に `gh release create --latest=false` で置き、autoupdate の url 配列に固定の URL で書く。latest にすると checkver の見る版が変わる

## 新しいアプリを yscoopy に追加する手順

`yscoopy-add.ps1` で一発実行:

```bash
pwsh -c '. $PROFILE; & "C:/Main/Project/dotfiles/bin/yscoopy-add.ps1" <AppName> <RepoName> "説明文"'
# 例: pwsh -c '. $PROFILE; & "C:/Main/Project/dotfiles/bin/yscoopy-add.ps1" yclocky yClocky "A minimal clock app for Windows"'
```

マニフェスト生成・yscoopyへのpush・webhook登録をすべて自動で行う。

### 前提

`~/.config/yscoopy.json` に Worker URL と WEBHOOK_SECRET を設定済みであること:
```json
{ "worker_url": "https://...", "webhook_secret": "..." }
```

## Worker 環境変数

wrangler secret put または Cloudflare ダッシュボードで設定。

| 変数名 | 用途 |
|--------|------|
| GITHUB_PAT | repository_dispatch 用。fine-grained token で contents:write on yscoopy |
| WEBHOOK_SECRET | webhook 署名検証用 |

### Secret のローテーション

ユーザーは WEBHOOK_SECRET の値を直接把握していない。変更が必要な場合:

1. openssl rand -hex 32 で新しい値を生成
2. cd yscoopy/worker && echo "<new>" | npx wrangler secret put WEBHOOK_SECRET
3. 全リポジトリの webhook を更新（gh api repos/ycookiey/<repo>/hooks/<id> -X PATCH -f "config[secret]=<new>"）

webhook 登録済みリポジトリの一覧とhook IDは gh api repos/ycookiey/<repo>/hooks -q '.[0].id' で確認できる。