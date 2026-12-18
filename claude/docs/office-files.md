# Office ファイル(pptx・docx)を生成するときの罠

スクリプトで pptx・docx を作る・書き換えるときに、見た目が崩れる・開けなくなる原因と対処。

## pptxgenjs のフォント

- `pres.theme = { headFontFace, bodyFontFace }` はテーマの英字用(`<a:latin>`)だけを決める。日本語用(`<a:ea>`)は空のままで、日本語は `<a:font script="Jpan">`(游ゴシック)に回る
- テーマの参照(`+mn-lt`・`+mj-lt`)は、ONLYOFFICE などテーマを読まないアプリで Arial になる(2026-10 実測: ユーザーの ONLYOFFICE で本文が Arial)
- グラフは、`*FontFace` を渡さない所に pptxgenjs が `Arial` を書く(タイトル・数値ラベル等。非表示の数値ラベルも含む)
- 対処: 文字ごとに直接書く
  - `addText` の既定の options に `fontFace` と `lang: "ja-JP"`(英字用・日本語用の両方に入る)
  - レイアウトのプレースホルダの options、`slideNumber`、グラフの `titleFontFace`・`dataLabelFontFace`・`catAxisLabelFontFace` 等の全部
  - テーマの `<a:ea typeface="">` と `<a:font script="Jpan">` は、`applyTheme` の後に JSZip で `ppt/theme/theme*.xml` を書き換える
  - 確認: 展開して `grep -o 'typeface="[^"+]*"' ppt/slides/*.xml ppt/charts/*.xml` で残った Arial を数える(マスターの `buFont` の Arial は箇条書きの記号用なので無害)
- 太さを変えられる 1 ファイルの可変フォント(例: NotoSansJP-VF)は、LibreOffice の PDF でフォント名が `-Thin` になるが、描画の太さは正しい。名前だけで判断しない

## pptxgenjs の改行

- 書式の違う文字を並べる指定(`addText` に配列で渡す text)で、途中の要素の文字に `\n` を入れると、次の要素から段落が分かれ、行の途中で改行される
- 対処: 行の終わりは、その行の最後の要素に `breakLine: true` を付けて表す。文字に `\n` を入れてよいのは、配列の最後の要素か、後ろに要素が続かない所だけ

## pptxgenjs の数式(斜体の記号・下付き)

- 斜体の記号(Cambria italic の f・w 等)の直後に和文や「:」を隙間なく置くと、字形が割り当ての幅の右へはみ出して詰まって見える。PowerPoint にはイタリック補正がない → 文中の数式の直後に、後ろが空白でなければ U+2009(thin space)を足す
- 下付き(subscript)は pptxgenjs が `baseline="-40000"`(−40%)で書き、低すぎる → 書き出した後に `ppt/slides/slide*.xml` の `baseline="-40000"` を `"-25000"` に置き換える

## pptx のノートがダークモードで見えない

- ONLYOFFICE のダークモードでは、ノートの欄の背景が暗くなる。pptxgenjs のノートのマスター(`ppt/notesMasters/notesMaster1.xml` の `p:notesStyle`)は文字の色を `tx1` に固定しているので、黒い文字が暗い背景に重なって読めない
- 対処: 書き出した後に JSZip で `p:notesStyle` の中の `<a:solidFill><a:schemeClr val="tx1"/></a:solidFill>` を消す。色の指定がなければ、表示するアプリが読める既定の色を選ぶ

## python-pptx でスライドを消す

- `sldIdLst` から外し `drop_rel` するだけでは、セクションの一覧(`p14:sectionLst` の `p14:sldId`)に消したスライドの番号が残る。PowerPoint が修復を求める原因になる
- 対処: 残したスライドの id だけを残し、空になったセクションも消す

## 日本語の docx の行間

- 日本語の様式は、本文の行の位置が文書のグリッド(`w:docGrid` の `linePitch`)に合わせられ、段落の `w:spacing` の `line` を小さくしても行間が変わらない
- 対処: 足す段落の `w:pPr` に `<w:snapToGrid w:val="0"/>` を入れてから `w:spacing` を付ける

## 確認

- 見た目は LibreOffice で PDF にして画像で見る(`soffice --headless --convert-to pdf` → `pdftoppm`)。ページ数が様式どおりかも数える
- 行の最後の 1〜2 字だけが次の行に落ちる所は、フォントを替えると増える(字幅が違う)。替えたら全ページを見直す
- ユーザーが ONLYOFFICE で開いている pptx は、ファイルを上書きしても表示が変わらない(開いた時点の内容を持ち続ける)。決まった名前の PDF に書き出して SumatraPDF で開いてもらうと、書き出すたびに読み直されるので、それを変更の確認に使う
- PDF をユーザーに見せるときは `open-pdf-bg FILE.pdf [--page N]` で開く(dotfiles `bin/`)。前面の窓からフォーカスを奪わず、すでに表示中なら何もしない(上書きした内容は窓をクリックしたときに読み直される)。`Start-Process`・`start` で開くと SumatraPDF が前面に出る(起動の表示方法の指定は効かない)
- 非表示のスライドも PDF にするときは、`--convert-to 'pdf:impress_pdf_Export:{"ExportHiddenSlides":{"type":"boolean","value":"true"}}'`(既定では非表示のスライドを書き出さない)
