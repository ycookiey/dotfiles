# public repo の書き物

誰でも読める repo (GitHub の public、npm 等で公開する package) に出す文の決まり。hook `public-repo-writing-reminder` (最初の file の書き込み・最初の `gh pr create` / `gh release create`) と `push-check-reminder` (書き物を変える push の前にレビュー) がここを案内する。

## 前提: 製品として公開する

- 公開 repo は「自分用を公開」でなく、他人に使ってもらう製品として扱う。作業の最初に、想定する利用者と、その利用者への約束 (何ができるか・対応環境・導入と削除・制限) を決める
- 文書・既定値・機能の判断は、その利用者を基準にする。「自分の環境で直った」を、そのまま公開する文にしない
- 文書は保守できる分量に絞る。書いた文書はコードを変更するたびに更新する必要があり、分量が品質維持のコストになる。README の分量は、同種のよく使われる repo の README と行数・単語数で比べて決める
- 詳細は別の文書に移さず削除する (移すと保守する文書が増える)。別の文書にするのは、外部の人が実装に使う仕様だけ。決定の理由はそれが適用されるコードのコメント、測定結果・経緯は commit の本文、進捗・作業の記録は repo の外 (非公開の保存先) に置く

## 原則: 書き手の文脈を前提にしない

- 読み手は、書き手の環境 (使っているアプリ・端末・ブラウザ・機材・配置)、経緯 (バージョン履歴)、会話の中だけの呼び名、個人の事情、非公開のツールを知らない
- 例は、読み手の役に立つ種類や仕組みで書く (作者が使う製品の名前で書かない)。測定した条件のように、条件として示すものは残してよい

## レビューの方法

- 種類の一覧と照合するだけにしない。レビュー役に「書き手を知らず、初めて repo を開いた想定利用者」として読ませ、書き手の文脈を知らないと意味が分からない箇所・役に立たない箇所を挙げさせる
- 不足している情報は、利用者がつまずく・誤解する箇所に限って挙げさせる。分量を増やす指摘より、削る・短くする指摘を優先させる
- subagent に文書を書かせるときも、同種の repo と比べた量の目安を渡す
- 以下の各節 (基準・置き場所・言語・後から非公開にできないもの) は、その観点の例

## 基準

- 普通の public repo として標準的な形か。今の repo の書き方は根拠にしない (既存のコメント・README にあった、は理由にならない)。ただし commit メッセージの形は例外で、repo の既存の形に揃える (下の「ほかに標準と照らすもの」)
- 判定の仕方: よく使われている同種の repo を数件選び、`gh api repos/<owner>/<repo>/readme -H "Accept: application/vnd.github.raw"`・`gh api repos/<owner>/<repo>/releases --jq length`・`gh api repos/<owner>/<repo>/contents/CHANGELOG.md` で README の節・変更点の置き場所を比べる

## 置き場所

- README: 何をするものか・install・使い方・設定だけ。バージョンごとの変更点・設計の経緯は書かない (バージョンが上がるたびに増え続け、PR の説明文と重複する)
- バージョンごとの変更点: tag を push するときに GitHub の Release。本文は PR の説明文。`CHANGELOG.md` は repo に既にあるときだけ続ける
- コード内のコメント: code-comments.md (理由だけ、バージョンの経緯・README と同じ説明は書かない)

## 言語

- repo ごとに次のいずれかに決める。判断の基準は利用者で、現在の README の言語だけを根拠にしない
  - 日本語だけ: 日本語の文章・日本のサービスを扱うツール(日本語が前提)。README・コメント・commit・PR・Release・package の description を日本語に
  - 英語だけ: 利用者を日本人に限らない開発者向けのツールで、README と commit が英語のもの
  - 日英: それ以外の汎用のツール。`README.md` を英語・`README.ja.md` を日本語にし、内容を同じにする。冒頭で相互にリンク(`[日本語版 README](README.ja.md)`・`[English README](README.md)`)。`README.ja.md` の見出しは日本語の README で一般的な語にする(Features→機能、Install→インストール、Usage→使い方)。コメント・commit・PR・Release・package と Scoop の manifest の description は英語
- 画面・`--help` が日本語だけなら、英語の README の既知の制限に 1 行書く(UI の英語化は別の作業)
- 判断に迷う repo(README と commit の言語が食い違う、README がタイトルだけ等)は、いずれにするかユーザーに確認する

## 後から非公開にできないもの

- PR・issue・コメント・Release の説明文、push した branch と commit メッセージ。PR はユーザーが求めたときだけ作る (hook `pr-create-guard`)
- 個人を推測させる語・非公開の repo や project の名前: push 前に `private-word-guard` が候補を出す

## ほかに標準と照らすもの

- package の情報: `description`・`repository`・`license`・`keywords`、公開する file を絞る `files`
- LICENSE の file
- commit メッセージの形: repo の既存の形 (初回 commit の書式。Conventional Commits 等) に揃える。履歴は書き換えられないので、途中で一般的な形 (件名 72 文字以内・本文) に変えると不揃いになる
- file の置き方 (`docs/`・`examples/`・`test/` 等、同種の repo で普通の場所)
