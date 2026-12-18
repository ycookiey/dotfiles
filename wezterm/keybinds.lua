local wezterm = require("wezterm")
local act = wezterm.action
local session_restore = require("session_restore")
-- フォーカスがその場で動く操作 (タブ/ペインの切り替え) は after で包み、ysidepaney に知らせる
local ysidepaney_focus = require("ysidepaney_focus")
local after = ysidepaney_focus.after

-- wezterm cli の実行ファイル。GUI と同じフォルダの本体を直接呼び、scoop の shim を経由する
-- 分のプロセス起動を省く。見つからなければ PATH 上の wezterm に任せる
local wezterm_exe = (function()
  local is_windows = wezterm.target_triple:find("windows") ~= nil
  local sep = is_windows and "\\" or "/"
  local path = wezterm.executable_dir .. sep .. (is_windows and "wezterm.exe" or "wezterm")
  local f = io.open(path, "rb")
  if f then
    f:close()
    return path
  end
  return "wezterm"
end)()

-- `wezterm cli <args...>` を実行し、成否を返す。失敗時は stderr をログに出す
local function cli(args)
  local argv = { wezterm_exe, "cli" }
  for _, a in ipairs(args) do argv[#argv + 1] = a end
  local ok, _, stderr = wezterm.run_child_process(argv)
  if not ok then
    wezterm.log_error("wezterm cli " .. table.concat(args, " ") .. " failed: " .. tostring(stderr))
  end
  return ok
end

-- ペインとそのタブにフォーカスを移す
local function focus_pane(pane_id)
  local p = wezterm.mux.get_pane(pane_id)
  if not p then return end
  local t = p:tab()
  if t then t:activate() end
  p:activate()
end

-- tab:panes() の並びで pane の位置を返す (見つからなければ nil)
local function pane_index(panes, pane_id)
  for i, p in ipairs(panes) do
    if p:pane_id() == pane_id then return i end
  end
  return nil
end

-- ペイン/タブ統合ナビゲーション。delta=1 で次へ、-1 で前へ。端のペインではタブを移る
local function navigate(delta)
  return wezterm.action_callback(function(window, pane)
    local panes = window:active_tab():panes()

    if #panes == 1 then
      window:perform_action(act.ActivateTabRelative(delta), pane)
      return
    end

    local idx = pane_index(panes, pane:pane_id())
    if idx == nil then return end

    if (delta > 0 and idx == #panes) or (delta < 0 and idx == 1) then
      window:perform_action(act.ActivateTabRelative(delta), pane)
    else
      window:perform_action(act.ActivatePaneDirection(delta > 0 and "Next" or "Prev"), pane)
    end
  end)
end

-- 現在のタブの全ペインを左隣のタブに統合する。T (左隣のアクティブペイン) の右に、
-- tab:panes() の順で A|B|C とつなげ、全ペインの幅をそろえる
local merge_adjacent_tab = wezterm.action_callback(function(window, pane)
  local tab = window:active_tab()
  local tabs = tab:window():tabs()

  local current_tab_idx = nil
  for i, t in ipairs(tabs) do
    if t:tab_id() == tab:tab_id() then
      current_tab_idx = i
      break
    end
  end

  -- 左隣のタブが存在しない場合は何もしない
  if current_tab_idx == nil or current_tab_idx <= 1 then
    return
  end

  local target_pane_id = tabs[current_tab_idx - 1]:active_pane():pane_id()
  local active_pane_id = pane:pane_id()

  -- 最後のペインを移すとタブが消えるので、先に ID だけを控える
  local ids = {}
  for _, p in ipairs(tab:panes()) do ids[#ids + 1] = p:pane_id() end

  -- i 番目の split で移したペインに直前のセルの (n-i+1)/(n-i+2) を渡すと、
  -- T を含む n+1 個のペインがほぼ等幅になる (n=3 なら 75, 67, 50)
  local n = #ids
  for i, id in ipairs(ids) do
    local pct = math.floor(100 * (n - i + 1) / (n - i + 2) + 0.5)
    if not cli({
      "split-pane",
      "--move-pane-id", tostring(id),
      "--pane-id", tostring(target_pane_id),
      "--right", "--percent", tostring(pct),
    }) then
      return
    end
    target_pane_id = id
  end

  focus_pane(active_pane_id)
end)

-- 隣のペインを画面上の配置から探す。dir は "left" / "right" / "up" / "down"。
-- 辺を丸ごと共有するペイン (左右なら同じ top と height、上下なら同じ left と width) だけを隣とみなす。
-- 部分的に接するペインと入れ替えると分割の木が作り替わるため対象外
local function find_neighbor(infos, cur, dir)
  local function touches(a_start, a_len, b_start)
    -- 区切り線の幅は 0 か 1 セル
    local gap = b_start - (a_start + a_len)
    return gap == 0 or gap == 1
  end
  for _, o in ipairs(infos) do
    if o.pane:pane_id() ~= cur.pane:pane_id() then
      local same_row = o.top == cur.top and o.height == cur.height
      local same_col = o.left == cur.left and o.width == cur.width
      if (dir == "left" and same_row and touches(o.left, o.width, cur.left))
        or (dir == "right" and same_row and touches(cur.left, cur.width, o.left))
        or (dir == "up" and same_col and touches(o.top, o.height, cur.top))
        or (dir == "down" and same_col and touches(cur.top, cur.height, o.top)) then
        return o
      end
    end
  end
  return nil
end

-- swap で何をするかを決める。戻り値:
--   "swap", nbr, flag, size  辺を丸ごと共有する隣 nbr と入れ替える (flag は split-pane の向き)
--   "tab"                    delta 方向の角のペイン (-1 は左上、1 は右下) なのでタブを動かす
--   "none"                   その方向に部分的にしか接しない隣しかない。分割の木を作り替えないよう何もしない
-- ペインはタブを隙間なく埋めるので、左上の角は left == 0 かつ top == 0、右下の角は
-- 右端と下端がそれぞれ全ペインの最大値に届くことで判定できる
-- TODO: 辺を丸ごと共有する隣が無いときの動作はユーザの選択待ち。
--   A (今の動作): 角のペインだけタブを動かし、それ以外は何もしない
--   B: 角かどうかに関わらず MoveTabRelative(delta) でタブを動かす
--   C: A に加え、何もしないときに window:toast_notification で理由を短く知らせる
local function swap_plan(infos, cur, delta)
  local candidates = delta < 0
    and { { "left", "--left", "width" }, { "up", "--top", "height" } }
    or { { "right", "--right", "width" }, { "down", "--bottom", "height" } }

  for _, c in ipairs(candidates) do
    local nbr = find_neighbor(infos, cur, c[1])
    if nbr then return "swap", nbr, c[2], c[3] end
  end

  local at_corner
  if delta < 0 then
    at_corner = cur.left == 0 and cur.top == 0
  else
    local max_right, max_bottom = 0, 0
    for _, o in ipairs(infos) do
      max_right = math.max(max_right, o.left + o.width)
      max_bottom = math.max(max_bottom, o.top + o.height)
    end
    at_corner = cur.left + cur.width == max_right and cur.top + cur.height == max_bottom
  end
  return at_corner and "tab" or "none"
end

-- 隣のペインと位置を入れ替える。delta=-1 は左 (なければ上)、1 は右 (なければ下)。
-- サイズは 2 ペインの合計に対する今の比で保つ。delta 方向の角のペインならタブ自体を動かし、
-- 部分的に接する隣しかなければ何もしない
local function swap(delta)
  return wezterm.action_callback(function(window, pane)
    local tab = window:active_tab()
    local infos = tab:panes_with_info()
    local current_id = pane:pane_id()

    local cur = nil
    for _, pi in ipairs(infos) do
      if pi.pane:pane_id() == current_id then cur = pi; break end
    end
    if cur == nil then return end

    local plan, nbr, flag, size = swap_plan(infos, cur, delta)
    if plan == "swap" then
      local pct = math.floor(cur[size] / (cur[size] + nbr[size]) * 100 + 0.5)
      if cli({
        "split-pane",
        "--move-pane-id", tostring(current_id),
        "--pane-id", tostring(nbr.pane:pane_id()),
        flag, "--percent", tostring(pct),
      }) then
        focus_pane(current_id)
      end
    elseif plan == "tab" then
      window:perform_action(act.MoveTabRelative(delta), pane)
    else
      wezterm.log_info("swap: pane " .. current_id .. " has no neighbor sharing a whole edge in direction "
        .. delta .. "; nothing to do")
    end
  end)
end

-- 今のタブの n 番目 (1 始まり、tab:panes() の並び) のペインへ移る。ズーム中は、移った先をズームする
-- (ActivatePaneByIndex はズーム中、フォーカスだけを移し、表示は元のペインのままになる)
local function activate_pane_number(n)
  return wezterm.action_callback(function(window, pane)
    local target, zoomed = nil, false
    for _, info in ipairs(window:active_tab():panes_with_info()) do
      if info.is_zoomed then zoomed = true end
      if info.index == n - 1 then
        if info.is_active then return end
        target = info.pane
      end
    end
    if not target then return end
    if zoomed then window:perform_action(act.SetPaneZoomState(false), pane) end
    target:activate()
    if zoomed then window:perform_action(act.SetPaneZoomState(true), target) end
  end)
end

-- 番号の表示 (PaneSelect) で 10 番目以降のペインに付く英字。z は使わない
-- (番号の表示中の Alt+Z を、ズームの切り替えに残すため)
local PANE_LETTERS = "abcdefghijklmnopqrstuvwxy"

-- 10 番目以降のペインへの切替。Alt+英字はほかの操作に使っているので、Ctrl+Alt+Shift+英字で受ける。
-- AutoHotkey (autohotkey/wezterm.ahk) が、番号の表示中の Alt+英字をこのキーに変えて送る
local pane_letter_keys = {}
for i = 1, #PANE_LETTERS do
  pane_letter_keys[i] = {
    key = PANE_LETTERS:sub(i, i),
    mods = "CTRL|ALT|SHIFT",
    action = after(activate_pane_number(9 + i)),
  }
end

-- 現在のペインを新規タブに分離
local split_pane_to_tab = wezterm.action_callback(function(window, pane)
  pane:move_to_new_tab()
end)

return {
  keys = {
    -- タブ/ペイン統合ナビゲーション
    { key = "Tab", mods = "CTRL", action = after(navigate(1)) },
    { key = "Tab", mods = "SHIFT|CTRL", action = after(navigate(-1)) },
    -- タブ新規作成 (default_prog で開き、cwd は現在ペインから引き継ぐ)
    { key = "t", mods = "CTRL", action = act.SpawnTab("CurrentPaneDomain") },
    -- 新規ウィンドウ
    { key = "n", mods = "SHIFT|CTRL", action = act.SpawnWindow },
    -- nvimを新規ウィンドウで開く（現在ペインのCWDを引き継ぐ）
    {
      key = "e",
      mods = "ALT",
      action = wezterm.action_callback(function(window, pane)
        window:perform_action(act.SpawnCommandInNewWindow({
          args = { "nvim" },
          cwd = session_restore.pane_cwd(pane),
        }), pane)
      end),
    },
    -- タブを閉じる
    { key = "w", mods = "CTRL", action = act({ CloseCurrentTab = { confirm = true } }) },
    -- タブ/ペイン位置入れ替え（隣のペインとスワップ、隣がなければタブ移動）
    { key = ",", mods = "ALT", action = swap(-1) },
    { key = ".", mods = "ALT", action = swap(1) },

    -- タブ合成・分離
    { key = "m", mods = "ALT", action = merge_adjacent_tab },
    { key = "M", mods = "ALT|SHIFT", action = split_pane_to_tab },

    -- Enter: Win32 Input Mode のエスケープシーケンス漏れ対策
    { key = "Enter", mods = "NONE", action = act.SendString("\r") },
    -- コピーモード
    { key = "v", mods = "ALT", action = act.ActivateCopyMode },
    -- コピー（選択範囲がある場合）またはターミナル停止（選択範囲がない場合）
    {
      key = "c",
      mods = "CTRL",
      action = wezterm.action_callback(function(window, pane)
        local has_selection = window:get_selection_text_for_pane(pane) ~= ""
        if has_selection then
          window:perform_action(act.CopyTo("Clipboard"), pane)
        else
          window:perform_action(act.SendKey({ key = "c", mods = "CTRL" }), pane)
        end
      end),
    },
    -- 貼り付け
    { key = "v", mods = "CTRL", action = act.PasteFrom("Clipboard") },

    -- ペイン作成 (default_prog で開き、cwd は現在ペインから引き継ぐ)
    { key = "d", mods = "ALT", action = act.SplitVertical({ domain = "CurrentPaneDomain" }) },
    { key = "r", mods = "ALT", action = act.SplitHorizontal({ domain = "CurrentPaneDomain" }) },
    -- ペインを閉じる
    { key = "x", mods = "ALT", action = act({ CloseCurrentPane = { confirm = true } }) },
    -- ペイン移動 (Alt+矢印。Alt+hjkl は nvim の編集操作用に解放)
    { key = "LeftArrow", mods = "ALT", action = after(act.ActivatePaneDirection("Left")) },
    { key = "RightArrow", mods = "ALT", action = after(act.ActivatePaneDirection("Right")) },
    { key = "UpArrow", mods = "ALT", action = after(act.ActivatePaneDirection("Up")) },
    { key = "DownArrow", mods = "ALT", action = after(act.ActivatePaneDirection("Down")) },
    -- ペインズーム
    { key = "z", mods = "ALT", action = act.TogglePaneZoomState },
    -- 前回の WezTerm の窓・タブ・ペインと Claude Code の会話を復元
    { key = "R", mods = "ALT|SHIFT", action = session_restore.restore_action() },
    -- フォントサイズ
    { key = "+", mods = "CTRL", action = act.IncreaseFontSize },
    { key = "-", mods = "CTRL", action = act.DecreaseFontSize },
    { key = "0", mods = "CTRL", action = act.ResetFontSize },

    -- デバッグオーバーレイ
    { key = "L", mods = "SHIFT|CTRL", action = act.ShowDebugOverlay },
    -- タブ切替 Ctrl + 数字
    { key = "1", mods = "CTRL", action = after(act.ActivateTab(0)) },
    { key = "2", mods = "CTRL", action = after(act.ActivateTab(1)) },
    { key = "3", mods = "CTRL", action = after(act.ActivateTab(2)) },
    { key = "4", mods = "CTRL", action = after(act.ActivateTab(3)) },
    { key = "5", mods = "CTRL", action = after(act.ActivateTab(4)) },
    { key = "6", mods = "CTRL", action = after(act.ActivateTab(5)) },
    { key = "7", mods = "CTRL", action = after(act.ActivateTab(6)) },
    { key = "8", mods = "CTRL", action = after(act.ActivateTab(7)) },
    { key = "9", mods = "CTRL", action = after(act.ActivateTab(-1)) },
    -- ペイン切替 Alt + 数字 (今のタブの中。順番は、タブバーのそのタブに並ぶペインのタイトルの左からの順。ズーム中は移った先をズーム)
    { key = "1", mods = "ALT", action = after(activate_pane_number(1)) },
    { key = "2", mods = "ALT", action = after(activate_pane_number(2)) },
    { key = "3", mods = "ALT", action = after(activate_pane_number(3)) },
    { key = "4", mods = "ALT", action = after(activate_pane_number(4)) },
    { key = "5", mods = "ALT", action = after(activate_pane_number(5)) },
    { key = "6", mods = "ALT", action = after(activate_pane_number(6)) },
    { key = "7", mods = "ALT", action = after(activate_pane_number(7)) },
    { key = "8", mods = "ALT", action = after(activate_pane_number(8)) },
    { key = "9", mods = "ALT", action = after(activate_pane_number(9)) },
    -- 各ペインに番号を重ねて表示し、押した番号のペインへ移る (番号は Alt + 数字 と同じ。ズームは解ける)
    { key = "0", mods = "ALT", action = act.PaneSelect({ alphabet = "123456789" .. PANE_LETTERS }) },

    -- コマンドパレット
    { key = "p", mods = "SHIFT|CTRL", action = act.ActivateCommandPalette },
    -- 設定再読み込み
    { key = "r", mods = "SHIFT|CTRL", action = act.ReloadConfiguration },
    -- ペインサイズ調整モード
    { key = "S", mods = "ALT|SHIFT", action = act.ActivateKeyTable({ name = "resize_pane", one_shot = false }) },
    -- 10 番目以降のペインへの切替 (表の最後の要素なので、全部が展開される)
    table.unpack(pane_letter_keys),
  },
  -- キーテーブル
  key_tables = {
    -- ペインサイズ調整 Alt+s
    resize_pane = {
      { key = "h", action = act.AdjustPaneSize({ "Left", 1 }) },
      { key = "l", action = act.AdjustPaneSize({ "Right", 1 }) },
      { key = "k", action = act.AdjustPaneSize({ "Up", 1 }) },
      { key = "j", action = act.AdjustPaneSize({ "Down", 1 }) },
      { key = "Enter", action = "PopKeyTable" },
      { key = "Escape", action = "PopKeyTable" },
    },
    -- コピーモード Alt+v
    copy_mode = {
      -- 移動
      { key = "h", mods = "NONE", action = act.CopyMode("MoveLeft") },
      { key = "j", mods = "NONE", action = act.CopyMode("MoveDown") },
      { key = "k", mods = "NONE", action = act.CopyMode("MoveUp") },
      { key = "l", mods = "NONE", action = act.CopyMode("MoveRight") },
      -- 最初と最後に移動
      { key = "^", mods = "NONE", action = act.CopyMode("MoveToStartOfLineContent") },
      { key = "$", mods = "NONE", action = act.CopyMode("MoveToEndOfLineContent") },
      -- 左端に移動
      { key = "0", mods = "NONE", action = act.CopyMode("MoveToStartOfLine") },
      { key = "o", mods = "NONE", action = act.CopyMode("MoveToSelectionOtherEnd") },
      { key = "O", mods = "NONE", action = act.CopyMode("MoveToSelectionOtherEndHoriz") },
      --
      { key = ";", mods = "NONE", action = act.CopyMode("JumpAgain") },
      -- 単語ごと移動
      { key = "w", mods = "NONE", action = act.CopyMode("MoveForwardWord") },
      { key = "b", mods = "NONE", action = act.CopyMode("MoveBackwardWord") },
      { key = "e", mods = "NONE", action = act.CopyMode("MoveForwardWordEnd") },
      -- ジャンプ機能 t f
      { key = "t", mods = "NONE", action = act.CopyMode({ JumpForward = { prev_char = true } }) },
      { key = "f", mods = "NONE", action = act.CopyMode({ JumpForward = { prev_char = false } }) },
      { key = "T", mods = "NONE", action = act.CopyMode({ JumpBackward = { prev_char = true } }) },
      { key = "F", mods = "NONE", action = act.CopyMode({ JumpBackward = { prev_char = false } }) },
      -- 一番下へ
      { key = "G", mods = "NONE", action = act.CopyMode("MoveToScrollbackBottom") },
      -- 一番上へ
      { key = "g", mods = "NONE", action = act.CopyMode("MoveToScrollbackTop") },
      -- viewport
      { key = "H", mods = "NONE", action = act.CopyMode("MoveToViewportTop") },
      { key = "L", mods = "NONE", action = act.CopyMode("MoveToViewportBottom") },
      { key = "M", mods = "NONE", action = act.CopyMode("MoveToViewportMiddle") },
      -- スクロール
      { key = "b", mods = "CTRL", action = act.CopyMode("PageUp") },
      { key = "f", mods = "CTRL", action = act.CopyMode("PageDown") },
      { key = "d", mods = "CTRL", action = act.CopyMode({ MoveByPage = 0.5 }) },
      { key = "u", mods = "CTRL", action = act.CopyMode({ MoveByPage = -0.5 }) },
      -- 範囲選択モード
      { key = "v", mods = "NONE", action = act.CopyMode({ SetSelectionMode = "Cell" }) },
      { key = "v", mods = "CTRL", action = act.CopyMode({ SetSelectionMode = "Block" }) },
      { key = "V", mods = "NONE", action = act.CopyMode({ SetSelectionMode = "Line" }) },
      -- コピー
      { key = "y", mods = "NONE", action = act.CopyTo("Clipboard") },
      -- コピーモードを終了
      {
        key = "Enter",
        mods = "NONE",
        action = act.Multiple({ { CopyTo = "ClipboardAndPrimarySelection" }, { CopyMode = "Close" } }),
      },
      { key = "Escape", mods = "NONE", action = act.CopyMode("Close") },
      { key = "c", mods = "CTRL", action = act.CopyMode("Close") },
      { key = "q", mods = "NONE", action = act.CopyMode("Close") },
    },
  },
}
