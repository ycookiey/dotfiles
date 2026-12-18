-- ysidepaney (会話の横の区画の TUI) に、見ている pane を知らせる。
-- pane 番号を ysidepaney のデータフォルダの focus に書き、ysidepaney は OS の変更通知で読む。
-- 定期的な処理を足さないため、書くのはフォーカスを動かす操作の直後と、既存の update-status の中だけ。
-- 番号が前回と同じなら書かない。ysidepaney を入れていない (データフォルダが無い) 環境では何もしない。
local wezterm = require("wezterm")
local act = wezterm.action

local M = {}

-- ysidepaney の data_dir() と同じ場所: $YSIDEPANEY_HOME、なければ OS のローカルデータフォルダ
local function data_dir()
  local home = os.getenv("YSIDEPANEY_HOME")
  if home and home ~= "" then return home end
  if wezterm.target_triple:find("windows") then
    local base = os.getenv("LOCALAPPDATA")
    return base and (base .. "\\ysidepaney") or nil
  end
  if wezterm.target_triple:find("darwin") then
    return os.getenv("HOME") .. "/Library/Application Support/ysidepaney"
  end
  local xdg = os.getenv("XDG_DATA_HOME")
  return ((xdg and xdg ~= "") and xdg or (os.getenv("HOME") .. "/.local/share")) .. "/ysidepaney"
end

local focus_path = (function()
  local dir = data_dir()
  if not dir then return nil end
  local sep = wezterm.target_triple:find("windows") and "\\" or "/"
  return dir .. sep .. "focus"
end)()

-- この GUI のソケット。GUI を複数起動すると pane の番号は GUI ごとに振られるので、番号と組で書く
-- GUI 自身の環境には WEZTERM_UNIX_SOCKET が無いことがある (ペインから起動したときだけ引き継ぐ)。
-- 無ければソケットの名前 gui-sock-<GUI のプロセス番号> を書く (ysidepaney はフォルダを補う)
local socket = os.getenv("WEZTERM_UNIX_SOCKET")
if not socket or socket == "" then
  socket = "gui-sock-" .. tostring(wezterm.procinfo.pid())
end

local last_written = nil

-- この GUI の全 pane の「番号<タブ>題名」の行。ysidepaney はこれがあれば wezterm cli list を
-- 呼ばない (list は GUI を pane の数に応じて止める。18 pane で約 260 ms。実測)
local function pane_lines()
  local lines = {}
  for _, mw in ipairs(wezterm.mux.all_windows()) do
    for _, tab in ipairs(mw:tabs()) do
      -- ズーム中でも panes_with_info は全ペインを返す
      for _, info in ipairs(tab:panes_with_info()) do
        local title = info.pane:get_title():gsub("[\r\n\t]", " ")
        table.insert(lines, info.pane:pane_id() .. "\t" .. title .. "\n")
      end
    end
  end
  return table.concat(lines)
end

-- フォーカスのある窓の、アクティブな pane の番号と GUI のソケットを 2 行で書き、3 行目から全 pane を書く。
-- フォーカスの無い窓 (ゲーム中など) ではすぐ戻る。force は前回と同じでも書く
-- (GUI が複数あると、前回の値は GUI ごとに別々に覚えるため、窓を移ったときは必ず書く)。
-- 書くかどうかは先頭の 2 行だけで決める。題名は Claude の表示などで常に変わるので、
-- 比べると update-status のたびに書くことになり、ysidepaney を起こし続ける
function M.write(window, force)
  if not focus_path or not window:is_focused() then return end
  local pane = window:active_pane()
  if not pane then return end
  local key = tostring(pane:pane_id()) .. "\n" .. socket .. "\n"
  if key == last_written and not force then return end
  local f = io.open(focus_path, "w")
  if not f then return end
  f:write(key .. pane_lines())
  f:close()
  last_written = key
end

-- action を実行した後に書く。フォーカスがその場で動く操作 (pane・タブの切り替え) に使う
function M.after(action)
  return act.Multiple({
    action,
    wezterm.action_callback(function(window, _) M.write(window) end),
  })
end

return M
