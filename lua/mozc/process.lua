-- mozc.nvim: mozc_emacs_helper との非同期通信モジュール
-- プロトコル: S式ベースの stdin/stdout 通信
--   送信: (EVENT_ID COMMAND [SESSION_ID] [ARGS...])\n
--   受信: ((emacs-event-id . N)(emacs-session-id . N)(output . (...)))\n

local M = {}

local config = {
  helper_path = nil,
  timeout_ms = 3000,
  debug = false,
}

-- 直近の送受信ログ (debug 用)
local debug_log = {}

local state = {
  proc = nil,
  stdin = nil,
  stdout = nil,
  buffer = "",
  event_id = 0,
  session_id = nil,
  callbacks = {}, -- event_id -> function(response_line)
}

local _plugin_root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h:h")

local function find_helper()
  local candidates = {
    _plugin_root .. "/bin/mozc_emacs_helper",
    vim.fn.expand("~") .. "/bin/mozc_emacs_helper",
    "/usr/local/bin/mozc_emacs_helper",
    "/opt/homebrew/bin/mozc_emacs_helper",
    "/usr/bin/mozc_emacs_helper",
  }
  for _, path in ipairs(candidates) do
    if vim.fn.filereadable(path) == 1 and vim.fn.executable(path) == 1 then
      return path
    end
  end
  return nil
end

local function alloc_eid()
  state.event_id = state.event_id + 1
  return state.event_id
end

local function parse_event_id(line)
  local eid = line:match("%(emacs%-event%-id %. (%d+)%)")
  return eid and tonumber(eid) or nil
end

local function parse_session_id(line)
  local sid = line:match("%(emacs%-session%-id %. (%d+)%)")
  return sid and tonumber(sid) or nil
end

local function on_stdout_data(err, data)
  if err or not data then return end
  state.buffer = state.buffer .. data

  while true do
    local nl = state.buffer:find("\n", 1, true)
    if not nl then break end
    local line = state.buffer:sub(1, nl - 1)
    state.buffer = state.buffer:sub(nl + 1)

    local eid = parse_event_id(line)
    if eid then
      if config.debug then
        table.insert(debug_log, "RECV: " .. line)
        if #debug_log > 200 then table.remove(debug_log, 1) end
      end
      local cb = state.callbacks[eid]
      if cb then
        state.callbacks[eid] = nil
        vim.schedule(function()
          cb(line)
        end)
      end
    end
  end
end

local function send(cmd)
  if config.debug then
    table.insert(debug_log, "SEND: " .. cmd)
    if #debug_log > 200 then table.remove(debug_log, 1) end
  end
  if state.stdin and not state.stdin:is_closing() then
    state.stdin:write(cmd .. "\n")
  end
end

local function ensure_started(cb)
  if state.proc and not state.proc:is_closing() then
    cb(true)
    return
  end

  local helper = config.helper_path or find_helper()
  if not helper then
    vim.notify(
      "mozc.nvim: mozc_emacs_helper が見つかりません。\n:MozcInstall を実行してください。",
      vim.log.levels.ERROR
    )
    cb(false)
    return
  end

  state.stdin = vim.uv.new_pipe(false)
  state.stdout = vim.uv.new_pipe(false)
  state.buffer = ""
  state.event_id = 0
  state.session_id = nil
  state.callbacks = {}

  local err
  state.proc, err = vim.uv.spawn(helper, {
    stdio = { state.stdin, state.stdout, nil },
  }, function()
    state.proc = nil
    state.stdin = nil
    state.stdout = nil
    state.session_id = nil
  end)

  if not state.proc then
    vim.notify("mozc.nvim: プロセス起動失敗: " .. tostring(err), vim.log.levels.ERROR)
    cb(false)
    return
  end

  state.stdout:read_start(on_stdout_data)
  cb(true)
end

-- セッションを作成して session_id を返す
function M.create_session(callback)
  ensure_started(function(ok)
    if not ok then
      callback(nil)
      return
    end

    local eid = alloc_eid()
    state.callbacks[eid] = function(resp)
      local sid = parse_session_id(resp)
      if sid then
        state.session_id = sid
      end
      callback(sid)
    end
    send(string.format("(%d CreateSession)", eid))
  end)
end

-- セッションを削除
function M.delete_session(session_id)
  if session_id then
    send(string.format("(%d DeleteSession %d)", alloc_eid(), session_id))
  end
end

-- キーをセッションに送信してレスポンスを返す
-- key: 整数 (ASCII) またはシンボル文字列 ("space", "backspace" など)
-- modifiers: オプション。{"shift"} などのテーブル
function M.send_key(session_id, key, callback, modifiers)
  local eid = alloc_eid()
  state.callbacks[eid] = function(resp)
    callback(resp)
  end
  local mod_str = ""
  if modifiers and #modifiers > 0 then
    mod_str = " " .. table.concat(modifiers, " ")
  end
  if type(key) == "number" then
    send(string.format("(%d SendKey %d %d%s)", eid, session_id, key, mod_str))
  else
    send(string.format("(%d SendKey %d %s%s)", eid, session_id, key, mod_str))
  end
end

-- レスポンス行からプリエディットテキストを抽出
function M.parse_preedit(line)
  -- (segment ((annotation . TYPE)(value . "TEXT") ...)
  local segments = {}
  for annotation, value in line:gmatch('%(annotation %. ([%a]+)%)%(value %. "([^"]*)"%)') do
    table.insert(segments, { annotation = annotation, value = value })
  end
  return segments
end

-- レスポンス行から変換候補を抽出
-- 戻り値: { main = [{label, detail, id}], extended = [{label, detail, id}] }
-- all-candidate-words セクションの形式:
--   (id . N)(index . M)(value . "X")                          ← key なし
--   (id . N)(index . M)(key . "K")(value . "X")               ← key あり
--   (id . N)(index . M)(value . "X")(annotation . ((description . "D"))) ← description あり
function M.parse_candidates(line)
  local main = {}
  local extended = {}
  local seen = {} -- index の重複防止

  -- Step 1: (id, index, value) を収集
  -- .- (非貪欲) で (key . "K") を読み飛ばす
  for id_s, index_s, value in line:gmatch('%(id %. (%-?%d+)%)%(index %. (%d+)%).-%(value %. "([^"]+)"%)') do
    local id = tonumber(id_s)
    local index = tonumber(index_s)
    if not seen[index] then
      seen[index] = true
      local entry = { id = id, label = value, detail = "" }
      if id >= 0 then
        table.insert(main, entry)
      else
        table.insert(extended, entry)
      end
    end
  end

  -- Step 2: description を value から逆引きして detail に設定
  -- 形式: (value . "X")(annotation . ((description . "D")))
  local descs = {}
  for value, desc in line:gmatch('%(value %. "([^"]+)"%)%(annotation %. %(%(description %. "([^"]+)"%)') do
    if not descs[value] then
      descs[value] = desc
    end
  end

  for _, c in ipairs(main) do
    c.detail = descs[c.label] or ""
  end
  for _, c in ipairs(extended) do
    c.detail = descs[c.label] or ""
  end

  return { main = main, extended = extended }
end

-- category が conversion かどうか
function M.is_conversion(line)
  return line:find("category %. conversion") ~= nil
end

-- debug ログをスクラッチバッファに表示
function M.show_debug_log()
  local lines = vim.deepcopy(debug_log)
  if #lines == 0 then
    vim.notify("mozc debug: ログが空です (debug=true を設定してから操作してください)", vim.log.levels.WARN)
    return
  end
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].filetype = "text"
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.cmd("split")
  local win = vim.api.nvim_get_current_win()
  vim.api.nvim_win_set_buf(win, buf)
  vim.api.nvim_win_set_height(win, math.min(20, #lines))
end

-- debug ログをクリア
function M.clear_debug_log()
  debug_log = {}
end

function M.setup(opts)
  config = vim.tbl_extend("force", config, opts or {})
end

function M.stop()
  if state.stdin and not state.stdin:is_closing() then
    state.stdin:close()
  end
  if state.stdout and not state.stdout:is_closing() then
    state.stdout:close()
  end
  if state.proc and not state.proc:is_closing() then
    state.proc:kill("sigterm")
  end
  state.session_id = nil
end

return M