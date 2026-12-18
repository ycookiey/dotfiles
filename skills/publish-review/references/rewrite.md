# 書き直し役

文章を、同じ種類の文章を書き慣れた日本語の書き手として、文ごとに書き直させる役。点検役(指摘を挙げる)と違い、書き直した全文を返させる。

根拠: 同じ文章を伏せて比べた測定(2026-12)。書き直しの修正は、改善するものが悪化するものの約 2 倍あった(33 項目で 20 対 9)。改善したのは、語をその場面の具体的な動作に置き換える修正と、入れ子になった助詞の文を整理する修正。悪化したのは、書き手の癖の語を持ち込む修正と、語を追加して文を組み替える修正。PR の本文では改善しなかった。

## 対象

- Discord の返信・告知、画面の文言、アプリの更新内容のような、短めの外に出る文章(重さは問わない)
- PR の本文と、長い文書は、効果を確認するまで対象にしない

## 依頼文

依頼文は英語で書き、修正してほしい語や規則を挙げない(依頼文の語は書き直しに反映される。挙げると規則の効果を測定することになる)。依頼文の後ろに、点検する文章の全文をそのまま付ける。

```
Below is a Japanese text that was written for its reader. Rewrite it as a native Japanese writer who regularly writes this kind of text would write it, going through it sentence by sentence:

- Replace words and phrasings that such a writer would not use in this kind of text.
- Untangle sentences that are hard to read.
- Keep the facts, the meaning, the register and the structure (headings, lists, tables, code, links, mentions, quotes) as they are, and keep the length about the same.
- If a sentence is already natural, leave it unchanged.

Do not create or edit any files. Output only the rewritten text, between a line `<<<本文` and a line `本文>>>`.

The text:

```

## 受け取った後

1. 元の文と書き直しを行ごとに比較し、変更箇所を 1 つずつ修正案にする(`scripts/review_items.py` の項目と同じ形式)
2. 書き直しの全文を `scripts/check_words.py` に通す。書き込み時の通知と同じ照合(避ける語の表・動詞の表、原形で照合)で、書き直しが持ち込んだ語を表示する。元の文に無かった語があれば、その修正に印を付ける(測定では、書き直しが「〜の側」「確かめる」を持ち込んだ)
3. 修正は一括で採用しない。ほかの点検役の指摘とは別のグループにし、修正ごとに現在の文と案を差分で示して、ユーザーに採用するかを選んでもらう(測定では、修正の 3 回に 1 回ほどが悪化した)
