# Windows のプロセス・窓の扱い

## Explorer でファイルを選んだ状態で開く

- `explorer /select,<path>`: 一度も開いたことのないフォルダだと、フォルダは開くがファイルは選ばれない
- `SHOpenFolderAndSelectItems`(shell32): 毎回選ばれる。窓が出るまで 1〜5 秒戻らないことが多く、窓が出る前に戻ることもある → 別スレッドで呼び、窓は時間を決めて探す
- どちらも最小化や裏での表示は指定できない。窓が出たら `ShowWindow(SW_SHOWMINNOACTIVE)` で最小化する(実装例: yhooky `src/explorer.rs`)

## 裏で子プロセスを起動すると、親の出力を読む側が待たされる

- 子は親の継承可能なハンドルを全部受け継ぐ。stdout のパイプも含むので、読む側(Claude Code の hook 呼び出し等)は子が終わるまで EOF を受け取れない
- 子の stdio を null にするだけでは足りない
- 対処: spawn の間だけ `SetHandleInformation(<std handle>, HANDLE_FLAG_INHERIT, 0)` で継承を切り、終わったら戻す(例: yhooky `src/builtin/sendfile.rs` の `start_show_file`)

## 窓の手前への切り替え・入力の向き先を試す

- `LockSetForegroundWindow` は本人の入力(クリック・キー)で自動的に解ける
- 窓を開く処理(`SHOpenFolderAndSelectItems` 等)は、開いた側に手前へ出る許可を渡す。禁止が解けた瞬間に、その窓が入力を取りうる
- 裏のプロセスからの `SetForegroundWindow` は、`AttachThreadInput` でつないでも断られることが多い
- 本人が使っている PC で試すと、入力の重なりが結果を左右する。5〜10 回では方法どうしの優劣を判断できない → 試すなら本人に「15 秒ほど触らない」よう頼む

## 常駐オーバーレイの最前面(topmost)

- `WS_EX_TOPMOST` が立ったまま、普通の窓より下に沈むことがある。topmost の窓の塊ごと沈んだ例あり。きっかけは未特定(Windows 11)
- スタイル・WPF の `Topmost` は立ったままなので判定に使えない。`GetWindow(GW_HWNDPREV)` で上へたどり、`WS_EX_TOPMOST` の無い窓があれば沈んでいる
- 戻す: `SetWindowPos(HWND_TOPMOST, SWP_NOMOVE|SWP_NOSIZE|SWP_NOACTIVATE)`。WPF の `Topmost = true` は値が変わらず何も起きない
- `EVENT_SYSTEM_FOREGROUND` のたびに調べれば定期処理は要らない。沈んでいるときだけ呼ぶ(毎回呼ぶと IME の候補の窓やメニューの上に重なりうる)
- Win+D: 正常な状態の topmost の窓は沈まず、デスクトップの手前に残る。デスクトップが前面になり `EVENT_SYSTEM_FOREGROUND` が届く
- 試験で沈める: `hWndInsertAfter` に普通の窓を渡す(topmost の属性は外れる)。topmost の窓を渡すと沈まない。起動直後のアプリが前面だと前面の窓の下では沈まないので、沈んだことを確かめてから本処理へ進む

## 重ねて描く窓(layered window)を動かす

- コマをタイマーで刻むと、画面の書き換えの回数が描く回数の整数倍でないとき、同じ絵の出ている時間が不ぞろいになる(毎秒 144 回の画面で毎秒 30 コマなら、書き換え 4 回分と 5 回分が混ざる)。`DwmFlush` で合成を待ち、`DwmGetCompositionTimingInfo` の `cRefresh` で書き換えを数えて、N 回ごとに 1 コマを渡す。数が進まないとき(リモートの画面など)はタイマーに戻す
- コマは先に描いておき、待ちが明けた直後に `UpdateLayeredWindow` で渡す。待ちが明けてから描く・渡すのが遅れるほど、次の書き換えに間に合わないコマが増える
- CPU が埋まる場面(ログオンの直後など)で動かす表示は、プロセスの優先度を上げる(`SetPriorityClass` の `ABOVE_NORMAL_PRIORITY_CLASS`。権限は要らない)。通常の優先度では、数ミリ秒で描けるコマが数十ミリ秒待たされる
- 動きの時刻を壁時計(`GetLocalTime`・`GetSystemTimeAsFileTime`)から取らない。刻みはシステムのタイマーの間隔で、ほかのプログラムの要求しだいで 1 ミリ秒にも 15.6 ミリ秒にもなる(今の値は `NtQueryTimerResolution`)。高分解能のカウンター(`QueryPerformanceCounter`。Rust なら `Instant`)で進める
- 中身の高さが 1px 未満の端数を持つとき、窓の大きさは整数に切り上げ、中身は窓を固定している側の端(下に固定なら下端)に合わせて描く。反対の端から描くと、高さが変わる間、全体が最大 1px 揺れる
## 題名で窓を探す・大きさを変える

- `Get-Process` の `MainWindowTitle` は1プロセスにつき1つの窓の題名しか返さない。wezterm-gui などは1プロセスで複数の窓を持つので、他の窓は見つからない
- `Add-Type` の C# で `EnumWindows` を回し、`IsWindowVisible` かつ `GetWindowText`(`CharSet = CharSet.Unicode`)の題名が一致する窓を集める。一致が1つでないなら止める
- 大きさ・位置は `MoveWindow(hwnd, x, y, w, h, true)`。端末なら中の行数・桁数も変わる(TUI の撮影で縦長にするなど)

## ファイル使用中で更新・削除が失敗する

- 名前で推測して止めない。掴んでいるプロセスを特定してから止める
- 1. アプリ自身のログ: "locked by process" / "error 32" / "sharing violation" を grep
  - 例: Riot Client → `%LOCALAPPDATA%/Riot Games/Riot Client/Logs/Riot Client Logs/*.log` に「File is locked by process <名前> with PID <n> ... for path <パス>」
- 2. `handle64 <パス>` (scoop、Sysinternals): 管理者でないと見えない handle がある。対象が広いと止まることがある → 時間を区切る
- 実例: Raycast (ランチャー) が `C:/ProgramData/Riot Games/Metadata/*.db` を開いたまま → Riot の更新が失敗。Riot Client を止めても直らない

## CPU 使用率が高い原因のプロセスを調べる

- 道具によって、CPU 使用率の指標が違う。タスクマネージャーは `% Processor Utility`(クロック周波数で補正した値で、ブースト中は高めに出て 100% で頭打ちになる)。Get-Counter・常駐の監視ツールの多くは `% Processor Time`(CPU が処理に使った時間の割合)。2 つの道具の値の食い違いを聞かれたら、`\Processor Information(_Total)\% Processor Time` と `% Processor Utility` を同じ時刻に並べて測って答える。負荷は数秒で大きく上下するので、見た時刻のずれも疑う
- タスクマネージャーの「プロセス」タブは 1 行が 1 プロセス。並列に動く子プロセスは、1 本ずつは小さい値に見える。全体の値は「パフォーマンス」タブか、列の見出しで見る
- プロセスごとの値: `Get-Process` の `CPU`(秒)を数秒あけて 2 回取り、差 ÷ 秒数 ÷ 論理 CPU の数。起動元は `Get-CimInstance Win32_Process` の `CommandLine` と `ParentProcessId` を親までたどる。測る間に起動して終わった短いプロセスは差に出ないので、合計が全体の値に届かなければ、短いプロセスの積み重ねを疑う
- 報告は、冒頭にどのプロジェクト(フォルダ)の処理かを書き、次に中身・開始の時刻・進み具合を書く
- 起動元が別の Claude Code のセッションらしいとき(作業のフォルダが別のプロジェクト、起動元のシェルがもう無い等)は、止める前に `ListAgents` で持ち主の候補を探す。対処の選択肢に「持ち主のセッションに SendMessage で知らせる」を入れる。止めるかどうかは持ち主に任せる(意図して動かしている計算のことがある)
- 原因が自然に解消したと伝えるときも、再発を防ぐ案を添える。案は、防ぐ側(起動の仕方・優先度・本数)・ユーザーが気づく側・処理を起こした主体(セッション・agent)が気づく側、の 3 つの立場で並べる
- 使用率と体感は別のもの。対策を考える前に、測ったその時点で本人の体感(重いか)を聞くか、前面の窓の応答時間を測る。重い処理が BelowNormal なら、全体が 100% 近くでも操作は快適だった。後から通常の優先度の処理が加わると、BelowNormal の処理は CPU を譲った(実測)
- 体感を守る手段の第一は、重い処理の優先度を下げること。コアの数を絞る・使用率に上限を付けるのは、優先度で足りない例が出てから考える
- Claude Code のセッションは `dotcli job-run` が BelowNormal で起動する(既定。`--priority normal` で外す)。優先度は子・孫が引き継ぐので、AI が起動した処理は既定で BelowNormal。遅れると取り返せない処理(音声のリアルタイムの処理等)は、自分で AboveNormal に上げる
  - 優先度や速さを試すときは、起動の優先度を明示する(試験を起動したシェルが BelowNormal だと、`normal` の指定の試験が BelowNormal を引き継いで外れた)
- GPU には CPU の優先度が効かない。本人の PC で GPU の学習・推論のバッチを動かすときは、上限を既定にする: 1 歩ごとに計算した時間に比例して休む(半分休むと使用率は約 7 割)、メモリは割合を決める(PyTorch は `torch.cuda.set_per_process_memory_fraction`)。上限なしで学習を回すと使用率 98%・メモリ 8 GB 中 7.4 GB になり、ほかの操作に響く。休みは無くさずに少し残す
- 重い処理を始める前の返答に、どれくらい使うか(GPU・CPU)・どれくらいかかるか・止め方を 1 行書く。本人がゲームなど重いことを始めると言ったら、走っている処理の優先度を最低(Idle)に下げる。そのとき、処理の中の待つ上限(時間切れ)を延ばす。延ばさないと、待たされた処理が時間切れで外れた結果を出す
- 事後の対処: `cpu-hogs`(dotfiles `bin/cpu-hogs.ps1`)で、CPU を使っている処理を、起動したセッションの名前・優先度付きで一覧する。`low <番号>` で子プロセスごと優先度を下げ(処理は続く)、`stop <番号>` で子プロセスごと止める
- 複数のセッションで 1 つの資源を分け合う仕組みの案を出す前に、同じ型の既存の仕組みを見る(GPU の順番と持ち主の印: gpu.md。プロセスの数とメモリの上限: `dotcli job-run`)

## GPU の VRAM が溢れる(共有 GPU メモリへのはみ出し)

- 症状: CUDA の処理が OOM にならず極端に遅くなる。プロセスの私用メモリ・commit が増え続け、ページファイルも広がる
- 原因: NVIDIA の Windows ドライバの sysmem fallback。溢れた分を共有 GPU メモリ(RAM)に置き、PCIe 越しに読み書きする
- nvidia-smi の Memory-Usage は専用分だけ → はみ出しは見えない。「余裕あり」と誤判断しやすい
- `GPU Process Memory` の Dedicated Usage はプロセスごとの値で、足すと GPU 全体の実際の使用量を超える(共有している領域を重ねて数えていると見られる)。全体の空きは nvidia-smi か `GPU Adapter Memory` で見る。プロセスの値は、はみ出し(Shared)の確認に使う
- 確かめ方: `Get-Counter '\GPU Process Memory(pid_<PID>*)\Dedicated Usage','\GPU Process Memory(pid_<PID>*)\Shared Usage'`。Shared が数百 MB を超えて増え続ける → 溢れている。私用メモリは概ね Dedicated + Shared + ライブラリ分
- 長い処理は Shared Usage を見張りながら回す。増えだしたら止めて直す
  - PyTorch: バッチごとに `torch.cuda.memory_allocated()` / `memory_reserved()` を出し、どこで増えるかを特定する
- エラーで止めたいとき: NVIDIA コントロールパネル「3D 設定の管理」→「CUDA - Sysmem Fallback Policy」→「Prefer No Sysmem Fallback」。PC 全体に効く。公式の説明は未確認

## 導入済みのアプリの場所を探す

- 既定のフォルダ(`Program Files`・`AppData`)だけで「無い」としない。scoop で入れたものは `scoop prefix <app>`(`~/scoop/apps/<app>/current`)
- Steam のゲーム: Steam の場所はレジストリ `HKCU:\Software\Valve\Steam` の `SteamPath`。ゲームは `<SteamPath>/steamapps/libraryfolders.vdf` の各 `path` の `steamapps/common/<名前>`(ライブラリは複数のドライブにありうる)
