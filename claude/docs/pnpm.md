# pnpm

## Windows で `link:` 依存を追加すると区切りがバックスラッシュになる

- 現象: `pnpm add "<pkg>@link:../path"` → package.json と pnpm-lock.yaml の specifier が `link:..\\path`
- 影響: Linux では区切りと解釈されない。片方だけ直すと `--frozen-lockfile` が manifest と lockfile の不一致で失敗
- 対策: 追加後に両ファイルの specifier を `/` に直す → `pnpm install --frozen-lockfile` で整合確認

## better-sqlite3 13 の install が C++ のビルドで止まる(Windows)

- 現象: 新しい git worktree などで `pnpm install` → better-sqlite3 が node-gyp → MSBuild の ClangCL ツールセットで失敗し、install 全体が ELIFECYCLE で止まる(Node 24、VS 2019 Build Tools に ClangCL なし)
- 原因: package に `binding.gyp` があると、install の script がなくても pnpm が暗黙に `node-gyp rebuild` を走らせる
- 対策: 実行時は同梱の `prebuilds/win32-x64.node`(`lib/binding.js` が読む)を使うのでビルド不要。`pnpm install --ignore-scripts` で入れ、ビルドと test が通るか確認。他に install の script が要る package だけ `pnpm rebuild <name>`

## `link:` の package の peer(hono・drizzle-orm 等)が link 先の copy に解決され、型が合わない

- 現象: consumer が `link:` で入れた package の型・実行時の import が、link 先の repo の node_modules(dev 依存)に解決される。class・unique symbol を持つ型(hono の `Hono`・`HonoRequest`、drizzle の table)は、同じ版でも copy ごとに別の型 → `app.route("/", sub)` 等が TS2345
- 対処: consumer の copy に揃える。TS は `compilerOptions.paths`、実行時は Vite・vitest の `resolve.dedupe`
- link 先の d.ts は推論された型に深い path を出す(`import("hono/hono-base")`・`hono/utils/types`)→ `"hono": [".../dist/types/index.d.ts"]` に加え `"hono/*": [".../dist/types/*.d.ts", ".../dist/types/*/index.d.ts"]` の wildcard まで揃える。確認は `tsc --traceResolution | grep "Module name 'hono'"`
- 不可: pnpm の injected(`file:` + `dependenciesMeta.injected`)は link 先の `workspace:*` 依存を解決できず install が失敗

## `link:` の package を build し直すと、動いている Vite の dev server が壊れる

- 現象: link 先を `rm -rf dist && tsc` 型の build で作り直すと、起動中の dev server(@cloudflare/vite-plugin の Worker 側)が `Failed to load url /@fs/.../dist/index.js ... Does the file exist?` → API が 500、画面は読み込み失敗(2026-10、vite 8 + @cloudflare/vite-plugin)
- 対処: link 先の build の後は dev server を再起動。branch の切り替え・rebase で build し直したときも同じ
- `vite.config.ts` を変えたときも、動いている dev server の再起動が失敗することがある
- agent が同じ作業場所で build やテストを流すと、人が見ている dev server が壊れる。人が見る dev server は別の worktree で動かし(agent の commit のたびに `git checkout --detach <commit>` で進める)、`bin/watch-dev <作業場所> <port> <確かめるパス> <ログ>` で見張る(404・`Cannot GET`・無応答なら起動し直す)。link 先の install は `--ignore-scripts` でよい(動かすだけなら native の build は要らない)

## `pnpm deploy` は package の `deploy` の script を動かさない

- 現象: `pnpm deploy` → `ERR_PNPM_CANNOT_DEPLOY  A deploy is only possible from inside a workspace`
- 原因: `deploy` は pnpm の組み込みの命令(workspace の package を別のフォルダに書き出す)で、package.json の script より先に当たる
- 対策: `pnpm run deploy`。README・手順書にも `run` 付きで書く
