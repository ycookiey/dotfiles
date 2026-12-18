-- セッション復元: 窓・タブ・分割ペインの配置と各ペインの cwd を定期保存し、
-- 前回の WezTerm プロセスの状態や、閉じた窓・タブをキー操作で復元する。
-- Claude Code が動いていたペインは、その会話 ID を再開するコマンドで開く。
--
-- 保存先 (環境変数 WEZTERM_SESSION_RESTORE_DIR で変えられる。既定は %USERPROFILE%\.local\share\wezterm):
--   session-snapshot-<instance>.json  今の状態 (WezTerm プロセスごとに 1 ファイル。新しい起動が前回分を上書きしない)
--   session-closed-<instance>.json    そのプロセスで閉じた窓・タブ (保存の差分から見つける)
-- 会話 ID の取得元 (優先順):
--   1. %USERPROFILE%\.local\state\claude-pid-sessions\<pid>.json
--      (Claude Code の SessionStart hook が CLAUDE_PID ごとに stdin JSON を保存。/clear に追従)
--   2. %USERPROFILE%\.claude\sessions\<pid>.json (Claude Code 本体の起動中セッション一覧)
local wezterm = require("wezterm")

local M = {}

local home = os.getenv("USERPROFILE") or os.getenv("HOME") or ""
-- 試すときに普段の保存と混ざらないよう、保存先を環境変数で変えられる
local snapshot_dir = os.getenv("WEZTERM_SESSION_RESTORE_DIR") or (home .. "\\.local\\share\\wezterm")
local snapshot_prefix = "session-snapshot-"
local closed_prefix = "session-closed-"
local record_dir = home .. "\\.local\\state\\claude-pid-sessions"
local registry_dir = home .. "\\.claude\\sessions"

local SAVE_INTERVAL = 30 -- 秒
local PRUNE_EVERY = 20 -- 保存 n 回ごとに古いファイルを掃除
local KEEP_SNAPSHOTS = 10 -- 保存のファイルも、閉じた窓・タブのファイルも、新しい順にこの数だけ残す
local KEEP_CLOSED = 20 -- 1 プロセスで記録する閉じた窓・タブの数
-- Claude を同時に起動しないよう、ペインごとにずらす。前に出ているタブ (1 枚目の窓のアクティブなタブ) の分を先に、
-- ほかのタブの分は間を空けて起動する。13 個をまとめて再開すると、git・hook・MCP サーバーの起動と、それを検査する
-- Defender で、CPU が 3 分ほど 80〜90% に張りついた (実測)
local RESUME_STAGGER_MS = 1000
local BACKGROUND_RESUME_AFTER_MS = 20000
local BACKGROUND_STAGGER_MS = 4000
-- 復元の後の最初の保存は、最後の Claude が起動してからこの秒数だけ待つ。起動中の Claude のペインを全部
-- 問い合わせ直すと、混んだ CPU の上で GUI が 11 秒止まった (実測)
local SAVE_AFTER_RESUME = 30

local opts = {
  -- 復元する各ペインの起動コマンド (argv) を作る。nil なら default_prog で開く。
  -- cwd: そのペインのフォルダ。spawn / split に渡した cwd が無視され、分割元などのフォルダで
  --   開くことがあった (実測。起動コマンドの有無にかかわらず) ため、コマンド側でも移動するとよい
  -- session_id: Claude Code の会話を再開するペインならその ID、それ以外は nil
  -- delay_ms: 複数の Claude が同時に起動しないよう、ペインごとにずらす待ち時間の目安
  pane_args = function(cwd, session_id, delay_ms)
    if session_id then return { "claude", "--resume", session_id } end
    return nil
  end,
  -- 再開できなかったペインのシェルに、やり直しとして打ち込むコマンド
  retry_command = function(session_id)
    return "claude --resume " .. session_id
  end,
}

local function is_uuid(s)
  return type(s) == "string"
    and s:match("^%x%x%x%x%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%x%x%x%x%x%x%x%x$") ~= nil
end

local function read_json(path)
  local f = io.open(path, "rb")
  if not f then return nil end
  local s = f:read("*a")
  f:close()
  local ok, v = pcall(wezterm.serde.json_decode, s)
  if ok and type(v) == "table" then return v end
  return nil
end

-- Windows の os.rename は既存の宛先を上書きできないため、tmp → 削除 → rename の順で置き換える
local function write_json(path, value)
  local tmp = path .. ".tmp"
  local f = io.open(tmp, "wb")
  if not f then return false end
  f:write(wezterm.serde.json_encode(value))
  f:close()
  os.remove(path)
  return os.rename(tmp, path) ~= nil
end

-- 設定の再読み込み (automatically_reload_config) で Lua の状態が作り直されても続ける状態は
-- wezterm.GLOBAL に置く。GLOBAL に入れた表の入れ子の書き換えに頼らないよう、表は JSON 文字列として
-- 丸ごと読み書きする
local STATE_PREFIX = "session_restore_state_"

local function state_get(name)
  local s = wezterm.GLOBAL[STATE_PREFIX .. name]
  if type(s) ~= "string" then return nil end
  local ok, v = pcall(wezterm.serde.json_decode, s)
  if ok and type(v) == "table" then return v end
  return nil
end

-- value が nil なら消す
local function state_set(name, value)
  wezterm.GLOBAL[STATE_PREFIX .. name] = value ~= nil and wezterm.serde.json_encode(value) or nil
end

local function proc_name(info)
  return ((info and info.name) or ""):lower()
end

-- Claude Code の自動更新は、実行中の claude.exe を claude.exe.old.<時刻>.<pid> に改名する (実測)
local function is_claude_name(name)
  return name == "claude" or name:match("^claude%.exe") ~= nil
end

local function current_pid()
  return wezterm.procinfo.pid()
end

local function instance_id()
  if not wezterm.GLOBAL.session_restore_instance then
    wezterm.GLOBAL.session_restore_instance = string.format("%d-%d", os.time(), current_pid())
  end
  return wezterm.GLOBAL.session_restore_instance
end

-- 復元の手順を 1 行ずつ書く記録 (session-restore.log)。復元の直後に WezTerm が落ちたことがあり
-- (例外コード 0xc0000409 / 0xc000041d、WezTerm のログには何も出なかった)、どこまで進んでいたかを後で見るため。
-- 書くたびに開いて閉じ、落ちても直前の行まで残す。1 MB を超えたら .1 に移す
local LOG_MAX = 1024 * 1024
local log_path = snapshot_dir .. "\\session-restore.log"

-- 今の時刻 (秒、ミリ秒まで)。経過時間を測るのに使う
local function now_s()
  local ok, s = pcall(function() return wezterm.time.now():format("%s%.3f") end)
  return (ok and tonumber(s)) or os.time()
end

local function now_text()
  local ok, s = pcall(function() return wezterm.time.now():format("%Y-%m-%d %H:%M:%S%.3f") end)
  if ok and s then return s end
  return os.date("%Y-%m-%d %H:%M:%S")
end

local function rlog(fmt, ...)
  local ok, line = pcall(string.format, fmt, ...)
  if not ok then line = tostring(fmt) end
  local f = io.open(log_path, "ab")
  if not f then return end
  local size = f:seek("end")
  if size and size > LOG_MAX then
    f:close()
    os.remove(log_path .. ".1")
    os.rename(log_path, log_path .. ".1")
    f = io.open(log_path, "ab")
    if not f then return end
  end
  f:write(string.format("%s pid=%d %s\n", now_text(), current_pid(), line))
  f:close()
end

-- ペインの cwd を、spawn の cwd にそのまま渡せるパスで返す (分からなければ nil)。
-- Windows の Url.file_path は /C:/foo/ の形なので、先頭の / を外して C:/foo/ にする
local function cwd_of(pane)
  local ok, url = pcall(function() return pane:get_current_working_dir() end)
  if not ok or not url then return nil end
  local path = type(url) == "string" and url:gsub("^file://[^/]*", "") or url.file_path
  if not path then return nil end
  return (path:gsub("^/(%a):", "%1:"))
end

M.pane_cwd = cwd_of

local SHELLS = { nu = true, pwsh = true, powershell = true, cmd = true, bash = true, sh = true, zsh = true, fish = true }

local function is_shell_name(name)
  return SHELLS[((name or ""):gsub("%.exe$", ""))] == true
end

-- ペインの前面プロセスから親をたどり、シェルに最も近い claude の pid と、ペインの一番上のプロセス
-- (GUI の直下。シェルか、`wezterm start -- <prog>` のアプリか) の名前を返す。
-- Claude から起動された入れ子の `claude -p` はこれで除外される
local function top_claude_pid(pane)
  local ok, fg = pcall(function() return pane:get_foreground_process_info() end)
  if not ok or not fg then return nil end
  -- 前面のプロセスは短命なもの (Claude のステータス行の表示で起動するコマンド等) のことがあり、
  -- pid で問い合わせ直すと既に終了していて nil になる (実測)。最初は受け取った情報をそのまま使う
  local pid, info, top, root, root_pid = fg.pid, fg, nil, nil, nil
  local gui_pid = current_pid()
  for _ = 1, 32 do
    local name = proc_name(info)
    if is_claude_name(name) then top = pid end
    -- 親がこの GUI なら問い合わせずに止める。get_info_for_pid は渡した pid の配下の全プロセス木を
    -- キャッシュせずに作るため、GUI の pid を渡すと全ペインのプロセスを読むことになる。
    -- 名前の判定の後に置くので、GUI の直下で動く claude (`wezterm start -- claude`) も拾う
    if info.ppid == gui_pid then
      root, root_pid = name, pid
      break
    end
    if name:match("^wezterm") or not info.ppid or info.ppid == 0 or info.ppid == pid then break end
    pid = info.ppid
    info = wezterm.procinfo.get_info_for_pid(pid)
    if not info then break end
  end
  if top then return top, root, root_pid end
  -- WezTerm の前面のプロセスの情報は古いことがある (出力の無い間に起動した claude が見えず、
  -- シェルのままだった。実測)。問い合わせ直して子孫を浅い順に探す
  local fresh = wezterm.procinfo.get_info_for_pid(fg.pid)
  local queue = { fresh }
  while #queue > 0 do
    local node = table.remove(queue, 1)
    for cpid, child in pairs((node and node.children) or {}) do
      if is_claude_name(proc_name(child)) then return child.pid or cpid, root, root_pid end
      table.insert(queue, child)
    end
  end
  return nil, root, root_pid
end

local function session_for_pid(pid)
  local rec = read_json(record_dir .. "\\" .. pid .. ".json")
  if rec and is_uuid(rec.session_id) then
    return { id = rec.session_id, transcript = rec.transcript_path, cwd = rec.cwd }
  end
  local reg = read_json(registry_dir .. "\\" .. pid .. ".json")
  if reg and is_uuid(reg.sessionId) and (reg.kind == nil or reg.kind == "interactive") then
    return { id = reg.sessionId, cwd = reg.cwd }
  end
  return nil
end

-- 最大化を直接返す API が無いため、窓の大きさがどれかのモニターとほぼ同じかで判定する
local function looks_maximized(dims)
  local ok, screens = pcall(wezterm.gui.screens)
  if not ok or not screens then return false end
  for _, sc in pairs(screens.by_name or {}) do
    if math.abs(dims.pixel_width - sc.width) <= 32
      and dims.pixel_height >= sc.height * 0.85 and dims.pixel_height <= sc.height + 32 then
      return true
    end
  end
  return false
end

-- 最小化した窓の get_dimensions() は 144×20 ピクセルのような大きさを返す (実測)。
-- その大きさで復元すると窓が潰れ、分割したペインが幅 1 列・高さ 1 行になる
local MIN_PIXEL_WIDTH, MIN_PIXEL_HEIGHT = 200, 100

-- 復元に使える大きさか (最小化中の大きさや、それを保存した古い保存を除く)
local function usable_size(size)
  if not size or not size.pixel_width or not size.pixel_height then return nil end
  if size.pixel_width < MIN_PIXEL_WIDTH or size.pixel_height < MIN_PIXEL_HEIGHT then return nil end
  return size
end

-- 窓の大きさ。cols / rows はタブの領域のセル数で、復元後に合っているかの判定に使う。
-- 最小化中は、前回の保存の同じ窓の大きさ (prev_sizes[window_id]) を使う。無ければ記録しない
local function window_size(mw, prev_sizes)
  local tab = mw:active_tab()
  local size = tab and tab:get_size()
  local gui = mw:gui_window()
  local dims = gui and gui:get_dimensions()
  if not size or not dims then return nil end
  if dims.pixel_width < MIN_PIXEL_WIDTH or dims.pixel_height < MIN_PIXEL_HEIGHT then
    return prev_sizes and usable_size(prev_sizes[mw:window_id()]) or nil
  end
  return {
    cols = size.cols,
    rows = size.rows,
    pixel_width = dims.pixel_width,
    pixel_height = dims.pixel_height,
    maximized = looks_maximized(dims),
  }
end

-- ペインごとの問い合わせの結果 (pane_id -> { title, root_pid, program, claude_pid, cwd })。
-- 保存は GUI のスレッドで動く。プロセスの問い合わせは 1 回 20 ms ほどかかり (システム全体のプロセス一覧を作るため)、
-- 全ペインの親をたどると 18 ペインで 85 回、GUI が 2〜3 秒止まった (実測)。そのため変化があったペインだけ問い合わせ直す。
-- 問い合わせ直すのは: 結果が無い / ペインの題が変わった / 新しい Claude が起動した / そのペインの順番が来た
-- 結果は GLOBAL に置く (state_get / state_set)。設定の読み直しで Lua の状態が作り直されても全ペインを問い合わせずに済む

-- ペインの題。Claude Code が先頭に出す進み具合の 1 字 (「✳ 」「◐ 」等) は比べない
local function title_key(pane)
  local ok, title = pcall(function() return pane:get_title() end)
  if not ok or not title then return nil end
  return (title:gsub("^[\226-\239][\128-\191][\128-\191] ", ""))
end

-- 前回から新しい Claude が起動したか。hook の記録は pid ごとのファイルなので、新しい名前が増えたかを見る。
-- 題が同じまま別の Claude に入れ替わっても見逃さないため。
-- known は前回見た pid の集合。起動したかと、今回見た pid の集合を返す
local function new_claude_started(known)
  local ok, entries = pcall(wezterm.read_dir, record_dir)
  if not ok then return true, known end
  local found, seen = false, {}
  for _, path in ipairs(entries) do
    local pid = (path:match("([^/\\]+)$") or ""):match("^(%d+)%.json$")
    if pid then
      seen[pid] = true
      if not known[pid] then found = true end
    end
  end
  return found, seen
end

-- root_pid の配下で最も浅い claude の pid を返す。2 つ目の値は root_pid のプロセスが生きているか
local function claude_under(root_pid)
  local info = wezterm.procinfo.get_info_for_pid(root_pid)
  if not info then return nil, false end
  local queue = { info }
  while #queue > 0 do
    local node = table.remove(queue, 1)
    if is_claude_name(proc_name(node)) then return node.pid, true end
    for _, child in pairs(node.children or {}) do table.insert(queue, child) end
  end
  return nil, true
end

-- ペインのプロセスを問い合わせる。一番上のプロセスが分かっていれば、親をたどらず 1 回で済ませる
-- (ペインの一番上のプロセスは、ペインが閉じるまで変わらない)
local function query_pane(pane, cached)
  if cached and cached.root_pid then
    local cpid, alive = claude_under(cached.root_pid)
    if alive then return { root_pid = cached.root_pid, program = cached.program, claude_pid = cpid } end
  end
  local cpid, program, root_pid = top_claude_pid(pane)
  return { root_pid = root_pid, program = program, claude_pid = cpid }
end

local function snapshot()
  local windows = {}
  local pane_count = 0
  local cache = state_get("pane_cache") or {}
  local pane_cache = cache.panes or {}
  local save_seq = (cache.seq or 0) + 1
  local force, seen_records = new_claude_started(cache.records or {})
  -- 見逃しの保険として、毎回 1 ペインは変化が無くても問い合わせ直す (全ペインを順に回る)
  local slot = save_seq % math.max(cache.pane_count or 1, 1)
  local new_cache = {}
  local index = -1
  -- 最小化中の窓の大きさの代わりに使う、前回の保存の窓の大きさ
  local prev_sizes = {}
  for _, w in ipairs((state_get("prev_snapshot") or {}).windows or {}) do
    if w.window_id then prev_sizes[w.window_id] = w.size end
  end
  for _, mw in ipairs(wezterm.mux.all_windows()) do
    local active_tab = mw:active_tab()
    local tabs = {}
    for _, tab in ipairs(mw:tabs()) do
      local panes = {}
      -- ズーム中でも panes_with_info は全ペインを元の配置で返す
      for _, info in ipairs(tab:panes_with_info()) do
        local p = {
          pane_id = info.pane:pane_id(),
          left = info.left,
          top = info.top,
          width = info.width,
          height = info.height,
          active = info.is_active,
        }
        index = index + 1
        local cached = pane_cache[tostring(p.pane_id)]
        local key = title_key(info.pane)
        local st = cached
        if force or not cached or not key or cached.title ~= key or index == slot then
          st = query_pane(info.pane, cached)
          st.title = key
          st.cwd = cwd_of(info.pane)
        end
        new_cache[tostring(p.pane_id)] = st
        p.cwd = st.cwd
        -- ペインの一番上のプロセス。シェルでも Claude でもないアプリだけの窓は、復元で戻さない
        p.program = st.program
        -- 会話 ID は毎回読み直す (同じプロセスのまま /resume や /clear で変わるため)
        if st.claude_pid then p.claude = session_for_pid(st.claude_pid) end
        table.insert(panes, p)
        pane_count = pane_count + 1
      end
      table.insert(tabs, {
        tab_id = tab:tab_id(),
        title = tab:get_title(),
        active = active_tab ~= nil and active_tab:tab_id() == tab:tab_id(),
        panes = panes,
      })
    end
    table.insert(windows, { window_id = mw:window_id(), size = window_size(mw, prev_sizes), tabs = tabs })
  end
  -- 閉じたペインの分は new_cache に入らないので、ここで消える
  state_set("pane_cache", { panes = new_cache, records = seen_records, seq = save_seq, pane_count = pane_count })
  return {
    version = 1,
    instance = instance_id(),
    gui_pid = current_pid(),
    saved_at = os.time(),
    pane_count = pane_count,
    windows = windows,
  }
end

local function list_files(prefix)
  local ok, entries = pcall(wezterm.read_dir, snapshot_dir)
  if not ok then return {} end
  local files = {}
  for _, path in ipairs(entries) do
    local name = path:match("([^/\\]+)$") or ""
    if name:sub(1, #prefix) == prefix and name:match("%.json$") then
      table.insert(files, path)
    end
  end
  table.sort(files) -- ファイル名の instance が起動時刻で始まるため、古い順になる
  return files
end

local function list_snapshot_files()
  return list_files(snapshot_prefix)
end

local function closed_path(instance)
  return snapshot_dir .. "\\" .. closed_prefix .. instance .. ".json"
end

local function prune()
  for _, prefix in ipairs({ snapshot_prefix, closed_prefix }) do
    local files = list_files(prefix)
    for i = 1, #files - KEEP_SNAPSHOTS do
      os.remove(files[i])
    end
  end
  local ok, entries = pcall(wezterm.read_dir, record_dir)
  if not ok then return end
  for _, path in ipairs(entries) do
    local pid = tonumber((path:match("([^/\\]+)$") or ""):match("^(%d+)%.json$"))
    if pid and not is_claude_name(proc_name(wezterm.procinfo.get_info_for_pid(pid))) then
      os.remove(path)
    end
  end
end

-- 閉じた窓・タブのうち記録するもの: 中で Claude が動いていたか、ペインが 2 つ以上あったもの。
-- 1 ペインのシェルだけの使い捨ての窓まで残すと、戻すときにそれが先に出てくるため
local function worth_keeping(tabs)
  local n = 0
  for _, t in ipairs(tabs) do
    for _, p in ipairs(t.panes or {}) do
      if p.claude then return true end
      n = n + 1
    end
  end
  return n >= 2
end

local function count_panes(entry)
  local n = 0
  for _, w in ipairs(entry.windows or {}) do
    for _, t in ipairs(w.tabs or {}) do n = n + #(t.panes or {}) end
  end
  return n
end

-- 前回の保存にあって今回は無い窓・タブを、閉じたものとして session-closed-<instance>.json に足す。
-- 中のペインがどこかで生きているタブ (Alt+M の統合や Alt+Shift+M の分離で移ったもの) は閉じたとみなさない。
-- ペインの ID はプロセスの中で変わらず、ペインを別のタブへ移しても保たれる
local function record_closed(prev, cur)
  local live_windows, live_tabs, live_panes = {}, {}, {}
  for _, w in ipairs(cur.windows or {}) do
    if w.window_id then live_windows[w.window_id] = true end
    for _, t in ipairs(w.tabs or {}) do
      if t.tab_id then live_tabs[t.tab_id] = true end
      for _, p in ipairs(t.panes or {}) do
        if p.pane_id then live_panes[p.pane_id] = true end
      end
    end
  end
  local function gone(t)
    if t.tab_id == nil or live_tabs[t.tab_id] then return false end
    for _, p in ipairs(t.panes or {}) do
      if p.pane_id == nil or live_panes[p.pane_id] then return false end
    end
    return true
  end

  local found = {}
  for _, w in ipairs(prev.windows or {}) do
    if w.window_id ~= nil then
      local tabs = {}
      for _, t in ipairs(w.tabs or {}) do
        if gone(t) then table.insert(tabs, t) end
      end
      if not live_windows[w.window_id] then
        if #tabs > 0 and worth_keeping(tabs) then
          table.insert(found, { kind = "window", windows = { { size = w.size, tabs = tabs } } })
        end
      else
        for _, t in ipairs(tabs) do
          if worth_keeping({ t }) then
            table.insert(found, { kind = "tab", windows = { { tabs = { t } } } })
          end
        end
      end
    end
  end
  if #found == 0 then return end

  local path = closed_path(cur.instance)
  local data = read_json(path)
  local entries = (data and data.entries) or {}
  for i, e in ipairs(found) do
    -- 閉じた時刻は、閉じたことに気づいた保存の時刻 (実際より最大で保存の間隔だけ遅い)
    e.id = string.format("%d-%d", cur.saved_at, i)
    e.closed_at = cur.saved_at
    e.instance = cur.instance
    e.pane_count = count_panes(e)
    table.insert(entries, e)
  end
  while #entries > KEEP_CLOSED do table.remove(entries, 1) end
  write_json(path, { entries = entries })
end

local function save()
  local snap = snapshot()
  local prev = state_get("prev_snapshot")
  -- 記録の途中で失敗しても同じ差分を二重に記録しないよう、先に今回の保存を前回分として置く
  state_set("prev_snapshot", snap)
  write_json(snapshot_dir .. "\\" .. snapshot_prefix .. snap.instance .. ".json", snap)
  if prev and prev.instance == snap.instance then record_closed(prev, snap) end
end

-- この Lua の状態で保存ループを始めたか。
-- 設定の評価時に call_after でループを始めると、読込ごとに 2 回評価され、後の評価で仕掛けた
-- ループが一度も発火しなかった (実測。原因は未確認)。そのため評価時ではなく
-- window-config-reloaded のイベントからループを始める
local loop_started = false

local function start_saving()
  local gen = (wezterm.GLOBAL.session_restore_gen or 0) + 1
  wezterm.GLOBAL.session_restore_gen = gen
  local ticks = 0
  local function tick()
    -- 設定の再読み込みで新しいループが始まったら、古いループは止まる
    if wezterm.GLOBAL.session_restore_gen ~= gen then
      rlog("save loop: gen %d stops (now gen %s)", gen, tostring(wezterm.GLOBAL.session_restore_gen))
      return
    end
    -- ループが止まる原因を切り分けるため、予定より大きく遅れて動いた回と、時間のかかった保存を記録する
    -- (止まる前に遅れていたか、保存が重かったか、遅れなく突然止まったか)
    local t0 = now_s()
    local prev = wezterm.GLOBAL.session_restore_tick_gen == gen and wezterm.GLOBAL.session_restore_tick_at or nil
    wezterm.GLOBAL.session_restore_tick_at = t0
    wezterm.GLOBAL.session_restore_tick_gen = gen
    if prev and t0 - prev > SAVE_INTERVAL + 15 then
      rlog("save loop: gen %d ran %.1f s after its previous run", gen, t0 - prev)
    end
    local ok, err = pcall(function()
      -- 読込の重なりでループが複数走っても、書き込みは間隔ごとに 1 回にする
      local now = os.time()
      if now - (wezterm.GLOBAL.session_restore_last_save or 0) < SAVE_INTERVAL - 1 then return end
      wezterm.GLOBAL.session_restore_last_save = now
      save()
      local took = now_s() - t0
      wezterm.GLOBAL.session_restore_save_took = took
      if took > 0.5 then rlog("save loop: save took %.1f s", took) end
      ticks = ticks + 1
      if ticks % PRUNE_EVERY == 1 then prune() end
    end)
    if not ok then wezterm.log_error("session_restore: save failed: " .. tostring(err)) end
    wezterm.time.call_after(SAVE_INTERVAL, tick)
  end
  wezterm.time.call_after(5, tick)
end

-- 保存のループが止まっていたら、その場で保存してループを始め直す (update-status のたびに呼ぶ)。
-- プロセスが動いたまま保存だけが 1 時間止まり、再起動後の復元の候補から外れたことがある
-- (実測。エラーはログに無く、call_after のつながりが切れた原因は未確認)
local STALL_AFTER = 2 * SAVE_INTERVAL

local function restart_saving_if_stalled()
  local now = os.time()
  local last = wezterm.GLOBAL.session_restore_last_save or wezterm.GLOBAL.session_restore_watch_since
  if not last then
    -- まだ一度も保存していない: ループが始まらないままの場合に備え、見張り始めた時刻から数える
    wezterm.GLOBAL.session_restore_watch_since = now
    return
  end
  if now - last < STALL_AFTER then return end
  wezterm.log_error(string.format("session_restore: no save for %d s, restarting the save loop", now - last))
  local tick_at = wezterm.GLOBAL.session_restore_tick_at
  rlog("save loop: no save for %d s, restarting (gen %s; last run %s s ago by gen %s; last save took %s s)",
    now - last, tostring(wezterm.GLOBAL.session_restore_gen),
    tick_at and string.format("%.1f", now_s() - tick_at) or "-", tostring(wezterm.GLOBAL.session_restore_tick_gen),
    wezterm.GLOBAL.session_restore_save_took and string.format("%.1f", wezterm.GLOBAL.session_restore_save_took) or "-")
  wezterm.GLOBAL.session_restore_last_save = now
  loop_started = true
  save()
  start_saving()
end

-- 保存のファイルに記録する「復元済み」の印が無いときの、この起動中だけの印 (ファイルに書けなかった場合の備え)
local function done_key(snap)
  return "session_restore_done_" .. snap.instance
end

-- 終了した WezTerm の保存に、復元済みの時刻と、戻した WezTerm (この起動) を書く (value が nil なら消す)。
-- 印を保存のファイルに置くので、WezTerm を終えた後も、戻した状態が候補に出てこない。
-- settle_at: 戻した会話がすべて起動し終わるはずの時刻。戻した WezTerm がこの時刻以降に保存して初めて、
-- 戻した配置と会話が別の保存に残ったことになる
local function mark_restored(snap, value, settle_at)
  local data = snap.path and read_json(snap.path)
  if not data then return false end
  data.restored_at = value
  data.restored_by = value and instance_id() or nil
  data.restored_settle_at = value and settle_at or nil
  return write_json(snap.path, data)
end

-- 同時に終わったとみなす保存の時刻の差 (再起動では全プロセスがほぼ同時に終わる)
local SAME_END = 2 * SAVE_INTERVAL + 30

-- 復元済みの印が今も有効か。戻した WezTerm が、会話を開き終えた後に一度も保存せずに終わっていたら、
-- 戻した配置はどの保存にも残っていないので無効とし、候補に戻す
-- (戻した 8〜9 秒後に WezTerm が落ち、次の起動で候補に出なかったことがある。実測 2 回)
local function restore_held(snap)
  if not snap.restored_at then return false end
  local by = snap.restored_by
  if not by or by == instance_id() then return true end -- 古い形式の印、またはこの起動で戻したもの
  local r = read_json(snapshot_dir .. "\\" .. snapshot_prefix .. by .. ".json")
  if not r then return false end
  if (r.saved_at or 0) >= (snap.restored_settle_at or snap.restored_at) then return true end
  -- 戻した WezTerm がまだ動いていれば、これから保存する
  return os.time() - (r.saved_at or 0) <= SAME_END
    and proc_name(wezterm.procinfo.get_info_for_pid(r.gui_pid)):match("^wezterm%-gui") ~= nil
end

-- 戻す価値のある状態か (Claude が動いていたか、ペインが 2 つ以上ある)。
-- シェル 1 ペインだけの WezTerm (再起動の後に開いただけのもの等) を候補にすると、押したときにそれが先に戻る
local function snapshot_worth(snap)
  local tabs = {}
  for _, w in ipairs(snap.windows or {}) do
    for _, t in ipairs(w.tabs or {}) do table.insert(tabs, t) end
  end
  return worth_keeping(tabs)
end

-- 終了した WezTerm の保存のうち、まだ戻していないもの。lost_at に終わった時刻を入れて返す。
-- 同時に終わったものはひとまとまりとし、まとまりの最も新しい時刻をそろって lost_at にする
-- (まとまりの中は、呼び出し元でペインの多い順に並べる。`wezterm start -- <prog>` で開いた単機能の窓を後にするため)
local function dead_snapshots()
  local me, my_pid = instance_id(), current_pid()
  local dead = {}
  for _, path in ipairs(list_snapshot_files()) do
    local snap = read_json(path) or read_json(path .. ".tmp")
    if snap and snap.instance ~= me and (snap.pane_count or 0) > 0 and snapshot_worth(snap)
      and not wezterm.GLOBAL[done_key(snap)] and not restore_held(snap) then
      -- 動いている WezTerm は保存を更新し続ける。古い保存は、pid が別のプロセスに再利用されていても終了済みとみなす
      local alive = false
      if snap.gui_pid ~= my_pid and os.time() - (snap.saved_at or 0) <= SAME_END then
        alive = proc_name(wezterm.procinfo.get_info_for_pid(snap.gui_pid)):match("^wezterm%-gui") ~= nil
      end
      if not alive then
        snap.path = path
        table.insert(dead, snap)
      end
    end
  end
  table.sort(dead, function(a, b) return (a.saved_at or 0) > (b.saved_at or 0) end)
  local top
  for _, snap in ipairs(dead) do
    if not top or (snap.saved_at or 0) < top - SAME_END then top = snap.saved_at or 0 end
    snap.lost_at = top
  end
  return dead
end

-- ペインの矩形の集まりを、端から端まで通る切れ目で再帰的に二分し、分割の木に戻す
local function extent(panes, pos, size)
  local lo, hi = math.huge, -math.huge
  for _, p in ipairs(panes) do
    lo = math.min(lo, p[pos])
    hi = math.max(hi, p[pos] + p[size])
  end
  return lo, hi
end

local function try_cut(panes, pos, size, direction)
  local cuts = {}
  for _, p in ipairs(panes) do table.insert(cuts, p[pos] + p[size]) end
  table.sort(cuts)
  for _, cut in ipairs(cuts) do
    local first, second = {}, {}
    for _, p in ipairs(panes) do
      if p[pos] + p[size] <= cut then
        table.insert(first, p)
      elseif p[pos] > cut then
        table.insert(second, p)
      end
    end
    if #first > 0 and #second > 0 and #first + #second == #panes then
      local lo1, hi1 = extent(first, pos, size)
      local lo2, hi2 = extent(second, pos, size)
      local a, b = hi1 - lo1, hi2 - lo2
      return { direction = direction, first = first, second = second, ratio = b / (a + b) }
    end
  end
  return nil
end

local function build_tree(panes)
  if #panes == 1 then return { leaf = panes[1] } end
  local cut = try_cut(panes, "left", "width", "Right") or try_cut(panes, "top", "height", "Bottom")
  if not cut then
    -- 通常は起きない (WezTerm の分割は常に二分木)。崩れた保存でも全ペインは開く
    local rest = {}
    for i = 2, #panes do table.insert(rest, panes[i]) end
    cut = { direction = "Right", first = { panes[1] }, second = rest, ratio = (#panes - 1) / #panes }
  end
  return {
    direction = cut.direction,
    ratio = cut.ratio,
    first = build_tree(cut.first),
    second = build_tree(cut.second),
  }
end

local function first_leaf(node)
  while not node.leaf do node = node.first end
  return node.leaf
end

local function spawn_opts(leaf)
  local o = {}
  if leaf.cwd then o.cwd = leaf.cwd end
  if leaf.spawn_args then o.args = leaf.spawn_args end
  return o
end

-- フォルダ dir に name のファイルがあるかを、フォルダの一覧で確かめる (ファイルを開かない)。
-- 記録ファイルを開いて確かめると、PC の起動直後は 13 個で 16 秒かかった (実測。開くたびに Defender が中身を
-- 検査するためと推定。100 MB を超える記録もある)。listings は 1 回の復元の中で一覧を使い回す入れ物
local function dir_has(listings, dir, name)
  local key = dir:lower()
  local set = listings[key]
  if not set then
    set = {}
    local ok, entries = pcall(wezterm.read_dir, dir)
    if ok then
      for _, path in ipairs(entries) do set[(path:match("([^/\\]+)$") or ""):lower()] = true end
    end
    listings[key] = set
  end
  return set[name:lower()] == true
end

-- 会話の記録ファイル (<ID>.jsonl) があるか。
-- hook が受け取る transcript_path は起動時の作業フォルダから組み立てたもので、会話を始めた
-- フォルダと違うと実在しない (実測) ため、見つからなければ各 projects フォルダを探す。
-- get_dirs は、記録の場所が分からないときだけ呼ぶ (フォルダの一覧は重いため)
local function transcript_exists(c, get_dirs, listings)
  if c.transcript then
    local dir, name = c.transcript:match("^(.*)[/\\]([^/\\]+)$")
    if dir and dir_has(listings, dir, name) then return true end
  end
  -- Claude Code は会話を、作業フォルダ (cwd) の英数字以外を "-" にした名前のフォルダに置く。そこを先に見る。
  -- 下の探し方は全フォルダを順に開くので、PC の起動直後は、記録の場所を持たない会話 2 つで約 7 秒かかった (実測)。
  -- 英数字以外の文字を含む cwd は名前が合わないことがあるが、下の探し方で見つかる
  if c.cwd then
    local own = (c.cwd:gsub("[^%w]", "-")):lower()
    for _, dir in ipairs(get_dirs()) do
      if (dir:match("([^/\\]+)$") or ""):lower() == own and dir_has(listings, dir, c.id .. ".jsonl") then
        return true
      end
    end
  end
  for _, dir in ipairs(get_dirs()) do
    if dir_has(listings, dir, c.id .. ".jsonl") then return true end
  end
  return false
end

-- ~/.claude*/projects/* (Claude Code の設定フォルダごとの会話の置き場)。
-- 既定の ~/.claude を先に並べる (見つかった時点で探すのをやめるため)。
-- アカウントごとの設定フォルダの projects が、同じフォルダへのリンクのことがある。中身の一覧が同じものは
-- 同じフォルダとみなし、2 度目からは加えない (PC の起動直後の復元で、この一覧に 15 秒ほどかかったことがある)
local function list_projects_dirs()
  local dirs, seen = {}, {}
  local ok, entries = pcall(wezterm.read_dir, home)
  if not ok then return dirs end
  table.sort(entries, function(a, b)
    local da = (a:match("([^/\\]+)$") or "") == ".claude"
    local db = (b:match("([^/\\]+)$") or "") == ".claude"
    if da ~= db then return da end
    return a < b
  end)
  for _, entry in ipairs(entries) do
    local name = entry:match("([^/\\]+)$") or ""
    if name:match("^%.claude") then
      local ok2, projects = pcall(wezterm.read_dir, entry .. "\\projects")
      if ok2 and #projects > 0 then
        local names = {}
        for i, dir in ipairs(projects) do names[i] = dir:match("([^/\\]+)$") or dir end
        table.sort(names)
        local key = table.concat(names, "\n")
        if not seen[key] then
          seen[key] = true
          for _, dir in ipairs(projects) do table.insert(dirs, dir) end
        end
      end
    end
  end
  return dirs
end

-- この WezTerm のペインで今動いている Claude の会話 ID の集合
local function running_session_ids()
  local ids = {}
  for _, mw in ipairs(wezterm.mux.all_windows()) do
    for _, tab in ipairs(mw:tabs()) do
      for _, p in ipairs(tab:panes()) do
        local cpid = top_claude_pid(p)
        local s = cpid and session_for_pid(cpid)
        if s then ids[s.id] = true end
      end
    end
  end
  return ids
end

-- 各ペインに起動コマンドを割り当て、会話を再開する数と、動いているため再開しなかった数を返す。
-- 後からシェルへ文字を送る方式 (call_after + send_text) ではコマンドが実行されなかったため
-- (実測。原因は未確認)、ペインの起動コマンド自体に含める
local function assign_spawn_args(snap)
  local n, skipped = 0, 0
  -- 復元の準備にかかる時間を、動いている会話の確認と、記録ファイルの確認に分けて記録する
  local t0 = now_s()
  local projects_dirs, listed_in
  local function get_dirs()
    if not projects_dirs then
      local t = now_s()
      projects_dirs = list_projects_dirs()
      listed_in = now_s() - t
    end
    return projects_dirs
  end
  local running = running_session_ids()
  local listings = {}
  local t1 = now_s()
  -- 前に出ているタブ: 1 枚目の窓 (押した窓に開く) のアクティブなタブ
  local first_window = (snap.windows or {})[1] or {}
  local front_tab = (first_window.tabs or {})[1]
  for _, t in ipairs(first_window.tabs or {}) do
    if t.active then front_tab = t end
  end
  local front, back = {}, {}
  for _, w in ipairs(snap.windows or {}) do
    for _, t in ipairs(w.tabs or {}) do
      for _, p in ipairs(t.panes or {}) do
        local c = p.claude
        -- /clear 直後で会話の中身がまだ無いものは、シェルだけ開く
        p.resumable = c ~= nil and is_uuid(c.id) and transcript_exists(c, get_dirs, listings)
        -- 同じ会話を 2 つのペインで動かさないよう、今動いているものと、この復元で先に開くものはシェルだけ開く
        -- (保存に同じ会話 ID のペインが 2 つ入っていたことがある)
        if p.resumable and running[c.id] then
          p.resumable = false
          skipped = skipped + 1
        end
        if p.resumable then
          running[c.id] = true
          table.insert(t == front_tab and front or back, p)
        else
          p.spawn_args = opts.pane_args(p.cwd, nil, 0)
        end
      end
    end
  end
  local last_delay = 0
  for i, p in ipairs(front) do
    last_delay = (i - 1) * RESUME_STAGGER_MS
    p.spawn_args = opts.pane_args(p.cwd, p.claude.id, last_delay)
  end
  for i, p in ipairs(back) do
    last_delay = BACKGROUND_RESUME_AFTER_MS + (i - 1) * BACKGROUND_STAGGER_MS
    p.spawn_args = opts.pane_args(p.cwd, p.claude.id, last_delay)
  end
  n = #front + #back
  snap.last_resume_ms = last_delay
  rlog("prepare: resume %d in the front tab (%d s apart), then %d others from %d s (%d s apart), last at %d s",
    #front, math.floor(RESUME_STAGGER_MS / 1000), #back, math.floor(BACKGROUND_RESUME_AFTER_MS / 1000),
    math.floor(BACKGROUND_STAGGER_MS / 1000), math.floor(last_delay / 1000))
  local opened = 0
  for _ in pairs(listings) do opened = opened + 1 end
  rlog("prepare: running sessions %.2f s, transcripts %.2f s, %d folders opened (folder list %s)", t1 - t0,
    now_s() - t1, opened, listed_in and string.format("%.2f s, %d folders", listed_in, #projects_dirs) or "not needed")
  return n, skipped
end

-- pane は node の最初の葉のペイン。木を外側から分割していく
local function realize(node, pane, out)
  if node.leaf then
    table.insert(out, { pane = pane, spec = node.leaf })
    return
  end
  local args = spawn_opts(first_leaf(node.second))
  args.direction = node.direction
  args.size = node.ratio
  rlog("split: pane %d %s %.3f cwd=%s", pane:pane_id(), node.direction, node.ratio, tostring(args.cwd))
  local new_pane = pane:split(args)
  rlog("split: -> pane %d", new_pane:pane_id())
  realize(node.first, pane, out)
  realize(node.second, new_pane, out)
end

local function restore_tab(tab_spec, spawn)
  local tree = build_tree(tab_spec.panes)
  local tab, root = spawn(spawn_opts(first_leaf(tree)))
  local placed = {}
  realize(tree, root, placed)
  if tab_spec.title and tab_spec.title ~= "" then tab:set_title(tab_spec.title) end
  return tab, placed
end

-- 復元の途中の状態 (窓の大きさ待ち・最大化待ち・会話再開の確認) は state_get / state_set で GLOBAL に置く

-- 窓の大きさを合わせる途中の復元。window_id (文字列) → 保存。window-resized を受けたら分割を作る
local function pending_get(window_id)
  local all = state_get("pending")
  return all and all[tostring(window_id)] or nil
end

local function pending_set(window_id, snap)
  local all = state_get("pending")
  if not all and snap == nil then return end
  all = all or {}
  all[tostring(window_id)] = snap
  state_set("pending", next(all) and all or nil)
end

-- 復元で新しく開いた窓のうち、GUI の窓ができたら最大化するもの (mux の window_id の集合)。
-- window-config-reloaded だけでは取りこぼす窓があった (実測) ため、update-status でも確かめる
local function maximize_on_open(window_id)
  local all = state_get("maximize") or {}
  all[tostring(window_id)] = true
  state_set("maximize", all)
end

local function maximize_if_pending(window)
  local all = state_get("maximize")
  if not all then return end
  local key = tostring(window:window_id())
  if not all[key] then return end
  all[key] = nil
  state_set("maximize", next(all) and all or nil)
  window:maximize()
end

-- 復元後の確認。spawn / split の指定 (cwd・起動コマンド) が丸ごと使われないことがあった (実測、
-- 9 ペイン中 1 つ、原因は未確認) ため、会話を再開するはずのペインで claude が動いているかを
-- 少し後に確かめる。段階:
--   0: 見つからなければ 10 秒後にもう一度確かめる (判定の取りこぼしで Claude に文字を送らないため)
--   1: それでも見つからなければ、そのペインのシェルに再開コマンドを打ち込み、20 秒後に確かめる
--   2: まだ見つからなければ、手で戻すコマンドを通知とファイルで知らせる
-- 文字を送るのは、ペインを作ってから 30 秒以上たち、シェルが入力待ちになっている時点だけ。
-- 確かめる時刻は update-status で毎回読むため、表とは別の数値で持つ
local VERIFY_AT_KEY = STATE_PREFIX .. "verify_at"
local failed_file = snapshot_dir .. "\\session-restore-failed.txt"

-- list が空なら確認をやめる (状態を消す)
local function set_verify(list, stage, at)
  if #list == 0 then
    wezterm.GLOBAL[VERIFY_AT_KEY] = nil
    state_set("verify", nil)
    return
  end
  state_set("verify", { list = list, stage = stage })
  wezterm.GLOBAL[VERIFY_AT_KEY] = at
end

-- 閉じたペインの ID を渡すと、wezterm.mux.get_pane は nil を返さずにエラーにする (実測: "pane id 4 not found in mux")。
-- 確かめる前に閉じたペインがあっても、残りのペインの確認を続けるため nil にする
local function find_pane(pane_id)
  local ok, pane = pcall(wezterm.mux.get_pane, pane_id)
  if ok then return pane end
  return nil
end

local function verify_resumed(window)
  local at = wezterm.GLOBAL[VERIFY_AT_KEY]
  if not at or os.time() < at then return end
  local v = state_get("verify") or {}
  local stage = v.stage or 0
  -- 先に消し、続ける場合は下で次の段階を置き直す
  set_verify({})
  local missing = {}
  for _, item in ipairs(v.list or {}) do
    local pane = find_pane(item.pane_id)
    if pane and not top_claude_pid(pane) then table.insert(missing, item) end
  end
  if #missing == 0 then return end
  if stage == 0 then
    set_verify(missing, 1, os.time() + 10)
    return
  end
  if stage == 1 then
    for _, item in ipairs(missing) do
      local pane = find_pane(item.pane_id)
      local text = opts.retry_command(item.session_id)
      if pane then
        wezterm.log_info("session_restore: retry pane " .. item.pane_id .. ": " .. text)
        rlog("verify: retry pane %d: %s", item.pane_id, text)
        pane:send_text(text .. "\r")
      end
    end
    set_verify(missing, 2, os.time() + 20)
    return
  end
  local lines = {}
  for _, item in ipairs(missing) do
    table.insert(lines, string.format("%s  %s", item.cwd or "?", opts.retry_command(item.session_id)))
  end
  local f = io.open(failed_file, "wb")
  if f then
    f:write(table.concat(lines, "\n") .. "\n")
    f:close()
  end
  wezterm.log_error("session_restore: not resumed: " .. table.concat(lines, " | "))
  rlog("verify: not resumed: %s", table.concat(lines, " | "))
  window:toast_notification(
    "WezTerm",
    string.format("%d 個の会話を再開できなかった。戻すコマンド: %s", #missing, failed_file),
    nil,
    15000
  )
end

-- 起動直後の窓 (1 タブ 1 ペインで、Claude が動いていない) か。復元の後にその初期ペインを閉じてよいかの判定。
-- 前面のプロセスがシェルであることまでは求めない: プロンプトの表示でシェルが起動する git などが
-- 前面に見えることがあり (実測)、起動直後の窓を取りこぼすため
local function is_fresh(mux_window)
  local tabs = mux_window:tabs()
  if #tabs ~= 1 then return false end
  local panes = tabs[1]:panes()
  return #panes == 1 and top_claude_pid(panes[1]) == nil
end

local function is_closed_entry(snap)
  return snap.kind == "window" or snap.kind == "tab"
end

-- 閉じた窓・タブの記録を、そのファイルから取り除く。取り除けたら true (別の窓で先に戻していたら false)
local function take_closed(entry)
  local path = closed_path(entry.instance)
  local data = read_json(path)
  local kept, found = {}, false
  for _, e in ipairs((data and data.entries) or {}) do
    if e.id == entry.id then
      found = true
    else
      table.insert(kept, e)
    end
  end
  if found then write_json(path, { entries = kept }) end
  return found
end

-- 戻すのに失敗した記録を、閉じた時刻の順を保ってファイルに戻す
local function put_back_closed(entry)
  local path = closed_path(entry.instance)
  local data = read_json(path)
  local entries = (data and data.entries) or {}
  local e = {}
  for k, v in pairs(entry) do e[k] = v end
  e.lost_at, e.remaining, e.into_current = nil, nil, nil
  table.insert(entries, e)
  table.sort(entries, function(a, b) return (a.closed_at or 0) < (b.closed_at or 0) end)
  write_json(path, { entries = entries })
end

-- 戻す候補のうち、無くなった時刻が最も新しいものと、残りの候補の数を返す。
-- 候補は、閉じた窓・タブ (このプロセスと前のプロセスのもの) と、終了した WezTerm の状態 (まだ戻していないもの)。
-- 押すたびに 1 つずつ、さかのぼって戻す。保存が途中で止まっていた WezTerm (終わった時刻が実際より早く見える)
-- も、押し続ければ届く
local function pick_next()
  local cands = {}
  for _, snap in ipairs(dead_snapshots()) do
    snap.kind = "instance"
    table.insert(cands, snap)
  end
  for _, path in ipairs(list_files(closed_prefix)) do
    local data = read_json(path)
    for _, e in ipairs((data and data.entries) or {}) do
      e.lost_at = e.closed_at or 0
      table.insert(cands, e)
    end
  end
  if #cands == 0 then return nil, 0 end
  table.sort(cands, function(a, b)
    if a.lost_at ~= b.lost_at then return a.lost_at > b.lost_at end
    -- 同じ時刻のものは、終了した WezTerm の状態を先に、その中ではペインの多いものを先にする
    local ia, ib = a.kind == "instance", b.kind == "instance"
    if ia ~= ib then return ia end
    if ia and (a.pane_count or 0) ~= (b.pane_count or 0) then return (a.pane_count or 0) > (b.pane_count or 0) end
    return (a.saved_at or a.closed_at or 0) > (b.saved_at or b.closed_at or 0)
  end)
  return cands[1], #cands - 1
end

-- 保存どおりに窓・タブ・ペインを作る。progress.created に作ったタブの数を数える
local function restore_all(window, pane, snap, progress)
  local mux_window = window:mux_window()
  -- 今の窓に作るか (false なら新しい窓に作る)。M.restore で決める
  local into_current = snap.into_current ~= false
  -- 起動直後の窓に前回の状態や閉じた窓を戻すときは、復元後にその初期ペインを閉じる (タブを戻すときは閉じない)
  local fresh = into_current and snap.kind ~= "tab" and is_fresh(mux_window)
  local resumed, skipped = assign_spawn_args(snap)
  local all_placed, actives = {}, {}
  rlog("restore_all: kind=%s from=%s windows=%d into_current=%s fresh=%s resume=%d skip=%d", tostring(snap.kind),
    tostring(snap.instance or snap.id), #(snap.windows or {}), tostring(into_current), tostring(fresh), resumed, skipped)

  for wi, win_spec in ipairs(snap.windows or {}) do
    local target = (wi == 1 and into_current) and mux_window or nil
    local active_tab
    for _, tab_spec in ipairs(win_spec.tabs or {}) do
      if #(tab_spec.panes or {}) > 0 then
        local tab, placed = restore_tab(tab_spec, function(o)
          if target then
            rlog("spawn_tab: window %d cwd=%s", target:window_id(), tostring(o.cwd))
            local t, p = target:spawn_tab(o)
            progress.created = progress.created + 1
            rlog("spawn_tab: -> tab %d pane %d", t:tab_id(), p:pane_id())
            return t, p
          end
          -- 新しく開く窓は、分割の前にセル数で保存時の大きさにしておく。
          -- 最大化は GUI の窓ができてから (window-config-reloaded / update-status で) 行う
          local size = usable_size(win_spec.size)
          if size then
            o.width = size.cols
            o.height = size.rows
          end
          rlog("spawn_window: %sx%s maximize=%s cwd=%s", tostring(o.width), tostring(o.height),
            tostring(size and size.maximized), tostring(o.cwd))
          local t, p, w = wezterm.mux.spawn_window(o)
          progress.created = progress.created + 1
          rlog("spawn_window: -> window %d tab %d pane %d", w:window_id(), t:tab_id(), p:pane_id())
          if size and size.maximized then maximize_on_open(w:window_id()) end
          target = w
          return t, p
        end)
        for _, item in ipairs(placed) do
          table.insert(all_placed, item)
          if item.spec.active then table.insert(actives, item.pane) end
        end
        -- 戻したタブは、保存時にアクティブでなくても前に出す
        if tab_spec.active or snap.kind == "tab" then active_tab = tab end
      end
    end
    if active_tab then table.insert(actives, active_tab) end
  end

  if fresh then
    -- CloseCurrentPane は渡したペインではなくアクティブなペインを閉じるため、先に初期ペインをアクティブにする
    rlog("close initial pane %d", pane:pane_id())
    pane:tab():activate()
    pane:activate()
    window:perform_action(wezterm.action.CloseCurrentPane({ confirm = false }), pane)
  end
  rlog("activate %d tabs and panes", #actives)
  for _, obj in ipairs(actives) do obj:activate() end
  rlog("restore_all: done, %d panes, %d resumed, %d skipped", #all_placed, resumed, skipped)
  local verify_list = {}
  for _, item in ipairs(all_placed) do
    if item.spec.resumable then
      table.insert(verify_list, { pane_id = item.pane:pane_id(), session_id = item.spec.claude.id, cwd = item.spec.cwd })
    end
  end
  -- 続けて押したときに、前の復元の確認を上書きで消さないよう、確認待ちの一覧に足す。
  -- 前のものも最初の段階から確かめ直す (やり直しのコマンドを打つのが少し遅れるだけ)
  local waiting = state_get("verify")
  for _, item in ipairs((waiting and waiting.list) or {}) do table.insert(verify_list, item) end
  local last_resume = math.ceil((snap.last_resume_ms or 0) / 1000)
  local at = os.time() + last_resume + 20
  set_verify(verify_list, 0, math.max(at, wezterm.GLOBAL[VERIFY_AT_KEY] or 0))
  -- 最初の保存を、最後の Claude が起動し終わるころまで遅らせる (保存の間隔の判定に使う前回の保存の時刻を先へずらす)
  if resumed > 0 then
    local first_save = os.time() + last_resume + SAVE_AFTER_RESUME
    wezterm.GLOBAL.session_restore_last_save = math.max(wezterm.GLOBAL.session_restore_last_save or 0,
      first_save - SAVE_INTERVAL)
    rlog("first save after the restore at %s", os.date("%H:%M:%S", first_save))
  end

  local what
  if snap.kind == "window" then
    what = os.date("%m/%d %H:%M", snap.closed_at) .. " に閉じた窓"
  elseif snap.kind == "tab" then
    what = os.date("%m/%d %H:%M", snap.closed_at) .. " に閉じたタブ"
  else
    what = os.date("%m/%d %H:%M", snap.saved_at) .. " の状態"
  end
  local msg = string.format("%sを復元: %d ペイン (Claude %d)", what, #all_placed, resumed)
  if skipped > 0 then
    msg = msg .. string.format("。動いている・重なった会話 %d 個はシェルだけ開いた", skipped)
  end
  if (snap.remaining or 0) > 0 then
    msg = msg .. string.format("。もう一度押すと、さらに前のものを戻す (残り %d)", snap.remaining)
  end
  window:toast_notification("WezTerm", msg, nil, 6000)
end

-- 終了した WezTerm の状態に、この起動で戻すという印を付ける (付けた後は、ほかの WezTerm の候補に出ない)
local function claim_snapshot(snap)
  wezterm.GLOBAL[done_key(snap)] = true
  -- 会話はずらして起動するので、全部が起動し終わる時刻に余裕を足す。どのタブが前に出るかはまだ決まっていないので、
  -- 全部をほかのタブの間隔で起動した場合の遅いほうで見積もる
  local claudes = 0
  for _, w in ipairs(snap.windows or {}) do
    for _, t in ipairs(w.tabs or {}) do
      for _, p in ipairs(t.panes or {}) do
        if p.claude then claudes = claudes + 1 end
      end
    end
  end
  local now = os.time()
  local settle = claudes > 0 and math.ceil((BACKGROUND_RESUME_AFTER_MS + claudes * BACKGROUND_STAGGER_MS) / 1000) or 0
  if not mark_restored(snap, now, now + settle + SAVE_AFTER_RESUME) then
    wezterm.log_error("session_restore: could not mark " .. tostring(snap.path) .. " as restored")
    rlog("could not mark %s as restored", tostring(snap.path))
  end
end

local function build(window, pane, snap)
  if is_closed_entry(snap) then
    if not take_closed(snap) then
      window:toast_notification("WezTerm", "その窓・タブはもう戻してある", nil, 4000)
      return
    end
  elseif not snap.claimed then
    -- 自動の復元 (claim_snapshot で先に印を付けたもの) 以外は、ここで印を付ける
    local cur = snap.path and read_json(snap.path)
    if wezterm.GLOBAL[done_key(snap)] or (cur and restore_held(cur)) then
      rlog("build: %s is already restored", tostring(snap.instance))
      window:toast_notification("WezTerm", "その WezTerm の状態はもう復元済み", nil, 4000)
      return
    end
    claim_snapshot(snap)
  end
  rlog("build: window %d kind=%s from=%s", window:window_id(), tostring(snap.kind), tostring(snap.instance or snap.id))
  local progress = { created = 0 }
  local ok, err = pcall(restore_all, window, pane, snap, progress)
  if ok then return end
  rlog("build: failed after %d tabs: %s", progress.created, tostring(err))
  -- 失敗したら、もう一度押せばやり直せるようにする (閉じた窓・タブは記録に戻し、前回の状態は復元済みの印を消す)。
  -- タブや窓を作った後の失敗 (pane:split の "No space for split!" 等) では作りかけのタブ・窓が残る。閉じるかどうかは
  -- 利用者に任せて閉じず、やり直すと重複することを、呼び出し元が出す失敗のトーストに足して知らせる
  if is_closed_entry(snap) then
    put_back_closed(snap)
  else
    wezterm.GLOBAL[done_key(snap)] = nil
    mark_restored(snap, nil)
  end
  if progress.created > 0 then
    err = string.format(
      "%s\n作りかけのタブ %d 個 (新しく開いた窓のものを含む) が残っている。閉じずにもう一度復元すると重複する",
      tostring(err),
      progress.created
    )
  end
  error(err, 0)
end

local function size_matches(window, spec)
  local tab = window:active_tab()
  local size = tab and tab:get_size()
  return size ~= nil and math.abs(size.cols - spec.cols) <= 1 and math.abs(size.rows - spec.rows) <= 1
end

local start_restore

-- 分割は窓の大きさに対する比率で作るが、作った後に窓を広げると WezTerm は比率どおりには
-- 配らない (実測)。そのため今の窓に作るときは、先に窓を保存時の大きさにし、window-resized を
-- 待ってから分割する
function M.restore(window, pane)
  local id = window:window_id()
  -- 大きさが変わらずイベントが来なかったときは、もう一度押すと待っていたものをそのまま作る
  local pending = pending_get(id)
  if pending then
    rlog("restore: key in window %d builds the restore waiting for a resize", id)
    pending_set(id, nil)
    build(window, pane, pending)
    return
  end
  -- 閉じた直後 (次の定期保存の前) に押しても戻せるよう、今の状態をその場で保存し、閉じた窓・タブを記録する。
  -- 前回分として置く保存も進むので、次の定期保存で同じものを二重に記録しない
  local ok, err = pcall(save)
  if not ok then wezterm.log_error("session_restore: save before restore failed: " .. tostring(err)) end
  local snap, remaining = pick_next()
  if not snap then
    rlog("restore: nothing to restore")
    window:toast_notification("WezTerm", "戻せる窓・タブも前回の状態もない", nil, 4000)
    return
  end
  rlog("restore: key in window %d -> kind=%s from=%s panes=%s remaining=%d", id, tostring(snap.kind),
    tostring(snap.instance or snap.id), tostring(snap.pane_count), remaining)
  start_restore(window, pane, snap, remaining)
end

-- 1 つのアプリ用に開いた窓 (`wezterm start -- <prog>`) か: どのペインも、シェルでも Claude でもない
-- プログラムが一番上で動いていた。戻すとシェルの空の窓になり、アプリ自身は別に起動していて重なった (実測)。
-- プログラムの記録が無い古い保存は、シェルとみなす
local function app_only_window(win_spec)
  local n = 0
  for _, t in ipairs(win_spec.tabs or {}) do
    for _, p in ipairs(t.panes or {}) do
      n = n + 1
      if p.claude or not p.program or is_shell_name(p.program) then return false end
    end
  end
  return n > 0
end

-- 選んだものを戻し始める (キーの操作と、起動時の自動の復元で共通)
start_restore = function(window, pane, snap, remaining)
  local id = window:window_id()
  snap.remaining = remaining
  local kept = {}
  for _, w in ipairs(snap.windows or {}) do
    if app_only_window(w) then
      rlog("skip a window of %s (an app, not a shell)", tostring(w.tabs[1].panes[1].program))
    else
      table.insert(kept, w)
    end
  end
  snap.windows = kept
  if #kept == 0 then
    rlog("restore: nothing left after skipping app windows")
    return
  end
  -- 終了した WezTerm の状態は、1 枚目の窓を押した窓に開き、残りを新しい窓に開く。
  -- 保存の順は窓を作った順で、最小化していた小さい窓が先のこともあるため、ペインの多い窓を先にする
  if snap.kind == "instance" and snap.windows then
    local order = {}
    for i, w in ipairs(snap.windows) do
      local n = 0
      for _, t in ipairs(w.tabs or {}) do n = n + #(t.panes or {}) end
      order[i] = { w = w, n = n, i = i }
    end
    table.sort(order, function(a, b)
      if a.n ~= b.n then return a.n > b.n end
      return a.i < b.i
    end)
    for i, o in ipairs(order) do snap.windows[i] = o.w end
  end
  -- タブは今の窓に足す。閉じた窓は、起動直後の窓ならそこに、そうでなければ新しい窓に開く
  if snap.kind == "window" then
    snap.into_current = is_fresh(window:mux_window())
  else
    snap.into_current = true
  end
  local spec = snap.into_current and snap.kind ~= "tab" and snap.windows and snap.windows[1]
    and usable_size(snap.windows[1].size)
  if spec and not size_matches(window, spec) then
    pending_set(id, snap)
    rlog("resize window %d first: maximize=%s %sx%s", id, tostring(spec.maximized), tostring(spec.pixel_width),
      tostring(spec.pixel_height))
    if spec.maximized then
      window:maximize()
    else
      window:set_inner_size(spec.pixel_width, spec.pixel_height)
    end
    return
  end
  build(window, pane, snap)
end

-- 起動時の自動の復元 ----------------------------------------------------------
-- PC の再起動 (や突然の停止) の前に動いていた WezTerm の状態を、再起動の後に開いた最初の普通の窓に自動で戻す。
-- WezTerm を普通に終えてから再起動した場合は戻さない (終えた状態は Alt+Shift+R で戻せる)

local AUTO_GIVE_UP = 30 -- 秒。窓ができてからこの間にペインのプロセスが見えなければ、自動の復元をしない
local AUTO_MAX_AGE = 120 -- 秒。WezTerm の起動からこれより後には、自動の復元をしない

-- PC の起動・シャットダウン・再起動の要求の記録 (システムのイベントログ)。
-- Kernel-General 12 は OS の開始、13 は OS の終了、User32 1074 はスタートメニューや Windows Update が出した
-- 再起動・シャットダウンの要求。
-- 取るのは wevtutil.exe (Windows 付属)。PowerShell の Get-WinEvent は、PC の起動直後に呼ぶと
-- 起動だけで 20 秒ほどかかった (実測。普段は 0.7 秒、wevtutil は 0.4 秒)
local BOOT_QUERY = {
  "wevtutil.exe", "qe", "System",
  "/q:*[System[(Provider[@Name='Microsoft-Windows-Kernel-General'] and (EventID=12 or EventID=13))"
    .. " or (Provider[@Name='User32'] and EventID=1074)]]",
  "/c:40", "/rd:true", "/f:xml",
}

-- "2026-10-29T15:54:59.9009998Z" (UTC) を os.time と同じ秒に直す
local function utc_to_unix(s)
  local y, mo, d, h, mi, se = (s or ""):match("^(%d+)-(%d+)-(%d+)T(%d+):(%d+):(%d+)")
  if not y then return nil end
  -- os.time は表を地方時として読むので、地方時と UTC の差を足す
  local t = os.time({ year = tonumber(y), month = tonumber(mo), day = tonumber(d),
    hour = tonumber(h), min = tonumber(mi), sec = tonumber(se), isdst = false })
  local now = os.time()
  return t + os.difftime(now, os.time(os.date("!*t", now)))
end

-- { boot = 今回の起動の時刻, events = { { id = "12" | "13" | "1074", at = 時刻 }, ... } (新しい順) }
local function boot_info()
  local ok, success, stdout, stderr = pcall(wezterm.run_child_process, BOOT_QUERY)
  if not ok or not success then
    rlog("auto: boot query failed: %s %s", tostring(success), tostring(stderr))
    return nil
  end
  local events, boot = {}, nil
  for ev in (stdout or ""):gmatch("<Event .-</Event>") do
    -- 1074 は <EventID Qualifiers='32768'>1074</EventID> の形
    local id = ev:match("<EventID[^>]*>(%d+)</EventID>")
    local at = utc_to_unix(ev:match("SystemTime='([^']+)'"))
    if id and at then
      table.insert(events, { id = id, at = at })
      if id == "12" and not boot then boot = at end
    end
  end
  if not boot then
    rlog("auto: boot query output not understood: %s", tostring(stdout):sub(1, 300))
    return nil
  end
  return { boot = boot, events = events }
end

-- saved_at に保存した WezTerm が、その起動の終わりまで動いていたか (再起動の前に動いていたか) と、その理由。
-- saved_at の後で最初の起動 (12) かシャットダウン (13) を見る。直近のシャットダウンではない:
-- Windows Update は再起動を続けて 2 回することがあり、その間は WezTerm が動いていない (実測)
--   起動が先: シャットダウンの記録が無い (突然止まった) ので、動いていたとみなす
--   シャットダウンが先: その直前の再起動の要求から SAME_END 以内に保存していれば動いていた。
--     シャットダウンの記録と比べない。更新を当てる再起動では、要求から記録まで 2 分かかった (実測)
--     要求の記録が無いとき (電源ボタン等) は、シャットダウンの記録から 180 秒以内
local function ran_until_shutdown(info, saved_at)
  local first
  for i = #info.events, 1, -1 do -- 古い順
    local e = info.events[i]
    if e.at > saved_at and (e.id == "12" or e.id == "13") then
      first = e
      break
    end
  end
  if not first then return false, "no boot or shutdown record after it" end
  if first.id == "12" then return true, "the PC stopped without a shutdown record" end
  for _, e in ipairs(info.events) do -- 新しい順なので、最初に当たるものがシャットダウンの直前の要求
    if e.id == "1074" and e.at <= first.at and e.at >= first.at - 600 then
      local gap = e.at - saved_at
      return saved_at >= e.at - SAME_END, string.format("saved %d s %s the restart request at %s", math.abs(gap),
        gap >= 0 and "before" or "after", os.date("%m-%d %H:%M:%S", e.at))
    end
  end
  return saved_at >= first.at - 180,
    string.format("saved %d s before the shutdown at %s (no restart request)", first.at - saved_at,
      os.date("%m-%d %H:%M:%S", first.at))
end

local function auto_restore(window)
  if wezterm.GLOBAL.session_restore_auto_checked then return end
  local now = os.time()
  -- 動いている WezTerm が設定を読み直したとき (このモジュールを書き換えたとき等) には動かさない。
  -- instance_id の先頭は、このプロセスで最初に呼んだ時刻 (起動の直後)
  local started = tonumber(instance_id():match("^(%d+)")) or now
  if now - started > AUTO_MAX_AGE then
    wezterm.GLOBAL.session_restore_auto_checked = true
    rlog("auto: skip, this WezTerm has been running for %d s", now - started)
    return
  end
  local since = wezterm.GLOBAL.session_restore_auto_since
  if not since then
    wezterm.GLOBAL.session_restore_auto_since = now
    since = now
  end
  local pane = window:active_pane()
  local root = pane and select(2, top_claude_pid(pane))
  if not root then
    if now - since < AUTO_GIVE_UP then return end
    wezterm.GLOBAL.session_restore_auto_checked = true
    rlog("auto: gave up, no process in window %d after %d s", window:window_id(), AUTO_GIVE_UP)
    return
  end
  -- 1 プロセスで 1 回だけ (設定の読み直しでも繰り返さない)
  wezterm.GLOBAL.session_restore_auto_checked = true
  -- 起動から復元までにかかった時間を、シェルの起動待ちと起動時刻の問い合わせに分けて見られるようにする
  rlog("auto: window %d first process %s, %d s after the WezTerm started", window:window_id(), root, now - started)
  local mux_window = window:mux_window()
  if not is_shell_name(root) or not is_fresh(mux_window) then
    rlog("auto: skip window %d (first process %s, tabs %d)", window:window_id(), root, #mux_window:tabs())
    return
  end
  rlog("auto: query boot and shutdown times")
  local info = boot_info()
  if not info then return end
  rlog("auto: boot=%s (%d boot, shutdown and restart records)", os.date("%m-%d %H:%M:%S", info.boot), #info.events)
  -- 再起動の前に動いていたもの: 起動より前に終わり、その起動の終わりまで動いていたもの (ran_until_shutdown)
  local cands = {}
  for _, snap in ipairs(dead_snapshots()) do
    local t = snap.saved_at or 0
    if t < info.boot then
      local ran, why = ran_until_shutdown(info, t)
      rlog("auto: %s (saved %s): %s, %s", snap.instance, os.date("%m-%d %H:%M:%S", t),
        ran and "was running" or "had ended", why)
      if ran then
        snap.kind = "instance"
        table.insert(cands, snap)
      end
    end
  end
  if #cands == 0 then
    rlog("auto: nothing was running before the restart")
    return
  end
  table.sort(cands, function(a, b)
    if a.lost_at ~= b.lost_at then return a.lost_at > b.lost_at end
    return (a.pane_count or 0) > (b.pane_count or 0)
  end)
  local snap = cands[1]
  rlog("auto: restore %s (saved %s, %d panes) into window %d", snap.instance, os.date("%m-%d %H:%M:%S", snap.saved_at),
    snap.pane_count or 0, window:window_id())
  -- 同時に開いたほかの WezTerm が同じものを戻さないよう、窓の大きさを合わせる前に印を付ける
  claim_snapshot(snap)
  snap.claimed = true
  start_restore(window, pane, snap, 0)
end

-- update-status のたびに呼ぶ (ハンドラは wezterm.lua にまとめてある)。
-- 起動時の自動の復元、保存のループの見張り、復元で開いた窓の最大化、会話を再開できたかの確認を進める
function M.on_update_status(window)
  local ok, err = pcall(auto_restore, window)
  if not ok then
    wezterm.log_error("session_restore: auto restore failed: " .. tostring(err))
    rlog("auto: failed: %s", tostring(err))
  end
  ok, err = pcall(restart_saving_if_stalled)
  if not ok then wezterm.log_error("session_restore: save watchdog failed: " .. tostring(err)) end
  ok, err = pcall(maximize_if_pending, window)
  if not ok then wezterm.log_error("session_restore: maximize failed: " .. tostring(err)) end
  ok, err = pcall(verify_resumed, window)
  if not ok then wezterm.log_error("session_restore: verify failed: " .. tostring(err)) end
end

-- user_opts.pane_args(cwd, session_id, delay_ms) -> 復元する各ペインの起動コマンド (argv) または nil
function M.setup(user_opts)
  for k, v in pairs(user_opts or {}) do opts[k] = v end
  wezterm.on("window-resized", function(window, pane)
    local snap = pending_get(window:window_id())
    if not snap then return end
    pending_set(window:window_id(), nil)
    rlog("window-resized: window %d, build the waiting restore", window:window_id())
    local ok, err = pcall(build, window, pane, snap)
    if not ok then
      wezterm.log_error("session_restore: restore failed: " .. tostring(err))
      window:toast_notification("WezTerm", "復元に失敗: " .. tostring(err), nil, 8000)
    end
  end)
  wezterm.on("window-config-reloaded", function(window)
    maximize_if_pending(window)
    if loop_started then return end
    local ok, err = pcall(function()
      -- 保存するのは GUI プロセスだけ。このイベントは GUI の窓でしか発火しないが、wezterm.gui を
      -- 持たない評価 (wezterm-mux-server 等) で保存を始めないよう、念のため確かめる
      if wezterm.gui then
        loop_started = true
        rlog("save loop: start (instance %s)", instance_id())
        start_saving()
      end
    end)
    if not ok then wezterm.log_error("session_restore: setup failed: " .. tostring(err)) end
  end)
end

function M.restore_action()
  return wezterm.action_callback(function(window, pane)
    local ok, err = pcall(M.restore, window, pane)
    if not ok then
      wezterm.log_error("session_restore: restore failed: " .. tostring(err))
      window:toast_notification("WezTerm", "復元に失敗: " .. tostring(err), nil, 8000)
    end
  end)
end

return M
