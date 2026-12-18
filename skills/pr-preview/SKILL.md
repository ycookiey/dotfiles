---
name: pr-preview
description: GitHub に作成する Pull Request のタイトル・本文・変更したファイル・commit を、github.com の Pull Request の画面と同じ幅とレンダリングで 1 つの HTML にし、投稿の前にブラウザで表示する。本文は GitHub の Markdown の API でレンダリングするので、表・コード・自動リンク・メンションが実際の表示と同じになる。PR を作成する前に文面と差分を実際の表示で確認したいとき、ユーザーが PR をローカルで見たいと言ったときに使う。投稿はしない。
---

# pr-preview

投稿する前の Pull Request を、github.com の Pull Request の画面に近い形で見せる。依存は `gh`(ログイン済み)と Python 3。

## 手順

1. 題と本文を file にする。本文は、投稿のときに `gh pr create --body-file` に渡す file そのもの(見本と投稿で同じ file を使う)
2. 作って開く:

   ```bash
   python <この skill>/scripts/pr_preview.py --upstream OWNER/REPO \
     --repo-dir <clone> --base main --head <branch> \
     --title <title.txt> --body <body.md> --out <出力のフォルダ>
   ```

   - `--title` は文字か file。`--head-label USER:BRANCH` を省くと、`gh` のログイン名と branch 名で表示する
   - 差分は `git diff BASE...HEAD`(Pull Request と同じ 3 点の比較)、commit は `git log BASE..HEAD`
   - 既にある Pull Request を描くときは、`--repo-dir` の代わりに `--diff-file`(`gh pr diff N -R OWNER/REPO` の出力)。commit は出ない
   - 出力のフォルダを `live-page <出力のフォルダ> --port <番号>`(dotfiles の `bin/live-page`)で `run_in_background` で配信し、`http://127.0.0.1:<番号>/` を `dev-open` で開く。再生成するたびに、開いているページが自動で再読み込みされる(Owner に再読み込みを依頼しない)。Claude in Chrome でも同じ URL を開く。終了したら停止する
   - `--open` を指定すると、`index.html` をファイルのまま(`file:///`)既定のブラウザで開く。再生成しても更新されないので、1 回だけ確認する場合に限る
3. 題の上限(256 字)・本文の上限(65536 字)を超える、本文に CR がある、のときは警告を出す
   - 本文の file を `yhooky text-lint` で外に出す文として点検し、`TEXT-LINT` の行に出力する(日本語と英数字の間の空白・カギかっこの多用・避ける語・動詞の表。`TEXT-LINT ok` なら違反は無い)。違反があれば file を修正し、`pr_preview.py` を再実行してから投稿する
4. 本文を GitHub の API に送る(変換するだけで、Pull Request や Issue は作らない)。送れない内容なら `--offline`(Markdown を描かず、元の文字のまま見せる)

## ページ

- 上の帯の「ページの幅」で、窓の幅を切り替えて見られる。「広い窓」は本文の欄が最大(816px)になる幅、「1280pxの窓」は窓が 1280px のときの幅。帯の右端に、今の本文の欄の幅を出す
- タブは「Conversation」(本文)・「Commits」・「Files changed」(行番号と、行の中で変えた字の強調つき)
- 色は OS の明暗に合わせる(github.com の「自動」と同じ)

## 本物との違い

- 本文の欄: 幅(窓の幅 − 464px、最大 816px)・字の指定・コードの枠の高さの下限・チェック欄の箇条書きの寸法を、github.com の Pull Request の画面で測って合わせてある。同じ窓の幅なら、本文の各ブロックの高さが本物と一致する(既存の Pull Request で確かめる方法は下)
- チェック欄の箇条書きは、コメントを編集できる人(Pull Request を出した人と repo の管理者)の見え方。ほかの人には左の余白が狭く見える
- 本文の欄の外(題の行・タブ・右の欄)と「Files changed」は近い形にとどまる。構文の色分け・ファイルの一覧・折り畳みは無い
- github.com の画面の作りが変わると、ずれることがある

## 本物と見比べる

GitHub の画面が変わったときや、見本の幅を疑うときは、既存の Pull Request で比べる。

1. 本文に表やコードを含む公開の Pull Request を選び、`gh pr view N -R OWNER/REPO --json title,body` の題と本文、`gh pr diff N -R OWNER/REPO` を file にし、`--diff-file` で見本を作る
2. 本物のページと見本を同じ窓の幅で開き、それぞれで `scripts/measure.js` の中身を実行する
3. 出た `width`・`height` と各ブロックの高さを比べる。違うブロックがあれば、本物のページでそのブロックの CSS(`getComputedStyle`)を読み、`scripts/template.html` に足す
