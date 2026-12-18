# PowerShell コーディング規約

- 実行エンジンは pwsh（PS7）。powershell.exe（PS5）は使わない

- | Out-Null でなく [void]() で出力を破棄
- Join-Path $a $b でなく "$a\$b" 文字列補間
- $env:USERPROFILE でなく $HOME
- -not でなく !
- -ea SilentlyContinue → -ea 0（数値enum: 0=SilentlyContinue）
- New-Object Type(args) → [Type]::new(args)
- using namespace で FQDN 短縮（[System.Windows.Forms.Form] → [Form]）
- [System.X] → [X]（System名前空間は省略可能）
- | Out-File $f → > $f、| Out-File $f -Append → >> $f
- Split-Path -Parent → Split-Path（-Parent はデフォルト）
- New-TimeSpan -Hours 1 → [timespan]'1:0:0'
- PS7+の三項演算子: if ($x) { $a } else { $b } → $x ? $a : $b
- Add-Type -AssemblyName → -AN
- 標準エイリアスを積極的に使う:
  - Get-Content → gc、Set-Content → sc、Add-Content → ac
  - Get-ChildItem → gci、Get-Item → gi
  - Remove-Item → rm、Copy-Item → cp、Move-Item → mv
  - New-Item → ni、Select-Object → select
  - Where-Object → ? またはパイプ外では Where-Object
  - ForEach-Object → % またはパイプ外では ForEach-Object
  - Write-Output → echo
  - Set-Location → cd、Get-Location → gl
  - Push-Location → pushd、Pop-Location → popd
  - Start-Process → start、Start-Sleep → sleep
  - Invoke-Expression → iex、Invoke-RestMethod → irm
  - Select-String → sls、Measure-Object → measure
  - Set-Alias → $alias:name = 'CmdletName'（コマンドレット JIT 回避。sal は使わない）
- カスタムエイリアス/ヘルパー（aliases.ps1 で定義）:
  - Test-Path → tp
  - Write-Host → wh
  - mkd $path — ディレクトリ作成（ni -I Directory $p -Force のラッパー）
  - mkl $path $target — シンボリックリンク作成（ni -I SymbolicLink のラッパー）
  - isadmin — 管理者権限判定（bool返却）
  - elevate $args_str — 管理者として再起動して exit
- パラメータ部分一致で短縮:
  - -ErrorAction → -ea
  - -WarningAction → -wa
  - -NoNewline → -No
  - -ForegroundColor → -Fo
  - -ArgumentList → -Arg
  - -ItemType → -I
  - -Encoding → -Enc
  - -WindowStyle → 略さない(`Start-Process` では `-W` は曖昧でエラー、`-Wi` は -WhatIf)
  - -Confirm → -Con
  - -Description → -Des
  - -Maximum → -Max

## 起動の速さ

- profile 等の起動経路で `| select` 不可: Microsoft.PowerShell.Utility を自動 import し約 +30 ms (pwsh 7.5)。`Get-Command x -TotalCount 1` / `@(...)[0]` で代用
- `Get-Command` の miss は module 自動探索で約 75 ms。`-CommandType Application` を付けても減らない
- 起動の計測で USERPROFILE / LOCALAPPDATA を temp に向けると `ModuleAnalysisCache-*` が無く、miss ごとに module 再解析で 1 秒超。live の cache を temp 側へ copy してから測る

## 実行と検証の罠

- 直接呼んだ console 用 exe (PE subsystem 3) は終了まで待つ (GUI 用は待たない)。常駐する console app (wezterm.exe の `start`・常駐 tool) を順に起動する script では後続が止まる → `start <exe>` (必要なら `-WindowStyle Hidden`)。subsystem は PE ヘッダ (0x3C の位置 + 24 + 68) で判定 (tests/test-startup-commands.ps1)
- タスクスケジューラ等から起動した console app (pwsh 等) は、既定のターミナルが「Windows に任せる」/ Windows Terminal だと `-WindowStyle Hidden` でも WindowsTerminal + OpenConsole が立ち、終了までタブが見える。窓を出さないなら action を `conhost.exe --headless <exe> ...` にする (非公式。EDR が検出することあり) か、console でない起動役にする
- 端末の外(agent の裏の処理等)から console 用の常駐 tool を `start` しても同じで、Windows Terminal の窓が開く → `start conhost.exe -ArgumentList '--headless', <exe> -WindowStyle Hidden`
- `start` で起動した GUI の窓は前面を取り、本人の入力の向き先が変わる。入れ替えの試験では起動前の `GetForegroundWindow` を控え、起動後に Alt の打鍵(`keybd_event(VK_MENU)`)を送ってから `SetForegroundWindow` で戻す
- `irm ... | iex` で実行中の script の `exit` はコンソールごと閉じる (結果が読めない)。失敗は throw で伝える (`-File` 実行なら exit 1 になる)
- 関数で上書きした stub は module の関数 (ScheduledTasks の `Register-ScheduledTask` 等) に効かないことがあり、実物が呼ばれた。副作用のある関数の検証は、AST で取り出したテキストのコマンド名を stub 名に書き換え、実物の呼び出しが残っていないことを AST で確かめてから実行
- `Add-Type` の C# で、W で終わる API(`GetClassNameW` 等)に `StringBuilder`・`string` を渡す `DllImport` は `CharSet = CharSet.Unicode` を付ける。無いと ANSI として渡り、UTF-16 の 1 文字目しか読めない(クラス名が `P` だけになった)
- `Add-Type` で定義した struct の入れ子のフィールドに `$x.Inner.Field = v` と書くと、`$x.Inner` が返したコピーに書かれ、元は変わらない(エラーも出ない。Job Object の上限が付かないまま動いた)。`$i = $x.Inner; $i.Field = v; $x.Inner = $i` と書き戻す
- `-like` は `[...]` を文字集合として読む。`app [123]` のような角かっこを含む題名は一致しない。照合は `.Contains()` か `-like "*$([WildcardPattern]::Escape($s))*"`
- `StatementBlockAst.Extent.Text` は `{}` を含むので `[scriptblock]::Create` しても中身は走らない。中身は `.Statements` から取る
- Windows PowerShell 5.1 (`powershell.exe`、.NET Framework) には `[Environment]::TickCount64` が無く、エラーにならずに空を返した (.NET Core 3.0 以降の API)。起動時刻は、システムのイベントログの Kernel-General 12 (OS の開始) の最新から取る (`Get-WinEvent -FilterHashtable @{LogName='System';ProviderName='Microsoft-Windows-Kernel-General';Id=12} -MaxEvents 1`、0.7 秒ほど)。正常なシャットダウンの時刻は同じく Id 13
- リフレクションで .NET の型を呼ぶとき(`[Activator]::CreateInstance`・`ConstructorInfo.Invoke`・`MethodInfo.Invoke` に `[object[]]` を渡す)、コマンドの出力(`Join-Path` 等)は PSObject に包まれたまま入り、string の引数に合わない。CreateInstance は「Constructor not found」、Invoke は「PSObject cannot be converted to System.String」で止まった。要素ごとに `[string]$x` のように型を付けて入れる。.NET Framework 向けの exe・dll(System.Web.Extensions 等を使うもの)を読み込むなら、pwsh 7 ではなく Windows PowerShell 5.1(`powershell.exe`)で動かす