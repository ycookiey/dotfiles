# Python 環境(venv・uv)と長時間の実行の罠

venv の中のツールを、有効にしないまま使うときに止まる原因と対処。途中から再開できる長時間の実行の、完了の判定の書き方。

## venv の CLI をフルパスで呼ぶ

- `<venv>/Scripts/<tool>.exe` をフルパスで呼んでも、そのツールが同じ venv の別の console script(サーバー等)を子プロセスとして PATH から探して起動することがある。venv を有効にしない(`Scripts` が PATH にない)と `[WinError 2]` / `No such file` で止まる(2026-10 実測: あるフレームワークの CLI が、手元用のサーバーのコマンドを起動できず停止)
- 対処: フルパスで呼ぶときも `PATH="<venv>/Scripts:$PATH"` を付ける(Git Bash)。ドキュメントの「activate your environment」は、この子プロセスの起動のために要る

## uv で作った venv

- uv で作った venv には pip がない(`No module named pip`)。足すときは `uv pip install --python <venv>/Scripts/python.exe <pkg>`
- `uv run --with …` を pyproject.toml のあるフォルダで実行すると、一時の環境ではなくそのプロジェクトの `.venv` が同期され、`uv sync --extra …` で入れたものが消える。ほかのプロジェクトの道具を動かすだけなら `uv run --no-project` を付ける。消えたら `uv sync` を同じ extra でやり直す

## 途中から再開できる長時間の実行

- 実行ごとに結果ファイルへ 1 行ずつ追記し、再開時に「最後の行まであるか」で完了を判定する作りでは、判定の読み込みで例外を受けて未完了として扱う(`except ValueError` で JSON の壊れと文字コードの壊れの両方を受ける)
- 理由: Windows では電源断の後、追記中だったファイルの末尾に NUL の並びが残る。`line.strip()` は NUL を落とさないので、空行の読み飛ばしをすり抜けて `json.loads` が例外になり、再開の判定ごと止まる(2026-11 実測)
- 集計のスクリプトも同じファイルを読むなら、同じ扱いにするか、再開で作り直すまで集計しない
