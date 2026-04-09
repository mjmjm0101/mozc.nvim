-- mozc.nvim: IME 状態機械 + キーマップ管理
--
-- 状態遷移:
--   IDLE → (enable/toggle) → COMPOSING
--   COMPOSING → (a-z)      → COMPOSING (mozc にキー送信、プリエディット更新)
--   COMPOSING → (Space)    → SELECTING (変換候補を取得)
--   COMPOSING → (BS)       → COMPOSING / IDLE (プリエディットが空になったら IDLE)
--   COMPOSING → (Enter)    → IDLE (プリエディットをそのまま確定)
--   COMPOSING → (Esc)      → IDLE (IME状態を記憶してNormalモードへ、次のInsertEnterで復元)
--   SELECTING → (next)     → SELECTING (次候補)
--   SELECTING → (prev)     → SELECTING (前候補)
--   SELECTING → (Enter)    → IDLE (選択候補を確定)
--   SELECTING → (Esc)      → COMPOSING (変換キャンセル、サブパネル表示中はメインパネルへ戻る)
--   SELECTING → (a-z)      → COMPOSING (確定して新しい入力を開始)

local process = require("mozc.process")
local preedit = require("mozc.preedit")
local popup = require("mozc.popup")

local M = {}

-- デフォルト設定
M.config = {
  toggle_key = nil,
  enable_key = nil,
  disable_key = nil,
  border = "none",
  winblend = 0,
  highlights = {},
  keys = {
    next_candidate = { "<Space>", "<Down>" },
    prev_candidate = { "<Up>" },
  },
}

-- 内部状態
local state = {
  active = false,       -- 日本語入力モードか
  was_active = false,   -- Normalモードへ抜けた時点のIME状態 (次のInsertEnterで復元)
  selecting = false,    -- 候補選択中か (Space 後の変換)
  predicting = false,   -- 予測変換候補表示中か (入力中サジェスト)
  navigating_prediction = false,  -- 予測候補ウィンドウを操作中か
  session_id = nil,     -- 現在の mozc セッション ID
  candidates = nil,     -- { main = [...], extended = [...] }
  selected = 0,         -- 選択中インデックス (0-based)
  panel = "main",       -- 表示中パネル
  anchor = nil,           -- プリエディット挿入位置 { line(0-based), col(0-based) }
  preedit_empty = true,   -- プリエディットが空か
  preedit_segments = {},  -- 最後の mozc レスポンスから得たセグメント一覧
}

-- ステータスライン用の状態文字列を返す
function M.status()
  if not state.active then return "" end
  if state.selecting then return "[変換]" end
  return "[JP]"
end

-- 予測変換候補を非表示にして predicting 状態を解除
local function clear_prediction()
  if state.predicting then
    state.predicting = false
    state.navigating_prediction = false
    state.candidates = nil
    popup.hide()
  end
end

-- extended 候補があるか
local function has_extended()
  return state.candidates ~= nil and #state.candidates.extended > 0
end

-- プリエディットを選択中候補に更新
-- mozc レスポンスで保存したセグメント列の highlight セグメントだけ差し替える
-- (他のセグメントはそのまま保持して消えないようにする)
local function update_preedit_to_selected()
  if not state.anchor or not state.candidates then return end
  local bufnr = vim.api.nvim_get_current_buf()
  local c
  if state.panel == "extended" then
    c = state.candidates.extended[state.selected + 1]
  else
    c = state.candidates.main[state.selected + 1]
  end
  if not c then return end

  local result = {}
  local updated = false
  for _, seg in ipairs(state.preedit_segments) do
    if not updated and seg.annotation == "highlight" then
      table.insert(result, { annotation = "highlight", value = c.label })
      updated = true
    else
      table.insert(result, seg)
    end
  end
  if not updated then
    result = { { annotation = "highlight", value = c.label } }
  end
  preedit.show(bufnr, state.anchor.line, state.anchor.col, result)
end

-- 全セグメントを結合した確定テキストを返す
-- highlight セグメントだけ選択中候補のラベルで差し替える
local function build_full_committed_text()
  local parts = {}
  local replaced = false
  for _, seg in ipairs(state.preedit_segments) do
    if not replaced and seg.annotation == "highlight" then
      local cands = state.panel == "extended" and state.candidates.extended or state.candidates.main
      local c = cands and cands[state.selected + 1]
      parts[#parts + 1] = c and c.label or seg.value
      replaced = true
    else
      parts[#parts + 1] = seg.value
    end
  end
  if not replaced then
    local cands = state.panel == "extended" and state.candidates.extended or state.candidates.main
    local c = cands and cands[state.selected + 1]
    if c then parts[#parts + 1] = c.label end
  end
  return table.concat(parts)
end

-- 選択中候補のラベルを返す (確定用)
local function selected_label()
  if not state.candidates then return nil end
  local cands = state.panel == "extended" and state.candidates.extended or state.candidates.main
  local c = cands[state.selected + 1]
  return c and c.label or nil
end

-- 「そのほかの文字種」に到達: extended パネルへ切り替え
-- direction: "next" (下から入る=先頭) | "prev" (上から入る=末尾)
local function enter_extended(direction)
  state.panel = "extended"
  if direction == "prev" then
    state.selected = #state.candidates.extended - 1
  else
    state.selected = 0
  end
  popup.select_main(#state.candidates.main)  -- 「そのほかの文字種」をハイライト
  popup.show_extended(state.candidates.extended, state.selected)
  update_preedit_to_selected()
end

-- プリエディットをパースして表示更新 (セグメントをstateに保存)
local function update_preedit(resp)
  local bufnr = vim.api.nvim_get_current_buf()
  if not state.anchor then return end

  local segments = process.parse_preedit(resp)
  state.preedit_empty = #segments == 0
  state.preedit_segments = segments
  preedit.show(bufnr, state.anchor.line, state.anchor.col, segments)
end

-- カーソル位置のアンカーを記録
local function record_anchor()
  local cursor = vim.api.nvim_win_get_cursor(0)
  state.anchor = {
    line = cursor[1] - 1, -- 0-indexed
    col = cursor[2],      -- byte column, 0-indexed
  }
  popup.set_anchor(state.anchor.line, state.anchor.col)
end

local del_selecting_keymaps  -- forward declaration (後で定義)

-- 確定後にコンポーズ状態へリセット (日本語入力モードは維持)
local function reset_to_composing()
  del_selecting_keymaps()
  local bufnr = vim.api.nvim_get_current_buf()
  preedit.clear(bufnr)
  popup.hide()

  local old_sid = state.session_id
  state.session_id = nil
  state.selecting = false
  state.predicting = false
  state.navigating_prediction = false
  state.candidates = nil
  state.selected = 0
  state.panel = "main"
  state.anchor = nil
  state.preedit_empty = true
  state.preedit_segments = {}

  if old_sid then
    process.delete_session(old_sid)
  end

  process.create_session(function(sid)
    if not sid then
      del_keymaps()
      state.active = false
      return
    end
    state.session_id = sid
    record_anchor()
  end)
end

-- IDLE 状態に戻る (プリエディット・ポップアップをクリア)
local function go_idle()
  del_selecting_keymaps()
  local bufnr = vim.api.nvim_get_current_buf()
  preedit.clear(bufnr)
  popup.hide()

  if state.session_id then
    process.delete_session(state.session_id)
    state.session_id = nil
  end

  state.selecting = false
  state.predicting = false
  state.navigating_prediction = false
  state.candidates = nil
  state.selected = 0
  state.panel = "main"
  state.anchor = nil
  state.preedit_empty = true
  state.preedit_segments = {}
end

-- バッファの anchor 位置にテキストを挿入
local function insert_text(text)
  if not state.anchor then return end
  local bufnr = vim.api.nvim_get_current_buf()
  local row = state.anchor.line
  local col = state.anchor.col

  -- バッファにテキストを直接挿入
  vim.api.nvim_buf_set_text(bufnr, row, col, row, col, { text })

  -- カーソルを挿入後の位置に移動 (byte 数を考慮)
  local new_col = col + #text
  vim.api.nvim_win_set_cursor(0, { row + 1, new_col })
end

-- 数字キーによる候補直接選択 (SELECTING / PREDICTING 共通)
-- n: 1-9 (1-based, 現在ページ内オフセット)
local function direct_select(n)
  if not state.candidates then return end
  local cands = state.panel == "extended" and state.candidates.extended or state.candidates.main
  local page_size = 9
  local current_page = math.floor(state.selected / page_size)
  local target = current_page * page_size + (n - 1)
  if target >= #cands then return end

  state.selected = target

  if state.predicting then
    -- 予測: そのラベルをそのまま確定
    local c = cands[target + 1]
    if not c then return end
    preedit.clear(vim.api.nvim_get_current_buf())
    popup.hide()
    state.predicting = false
    state.candidates = nil
    insert_text(c.label)
    reset_to_composing()
  else
    -- 通常変換: 選択候補で全セグメントを確定
    update_preedit_to_selected()
    local full_text = build_full_committed_text()
    preedit.clear(vim.api.nvim_get_current_buf())
    popup.hide()
    if full_text ~= "" then insert_text(full_text) end
    reset_to_composing()
  end
end

-- Shift+Space: 全角スペースを挿入
local function handle_shift_space()
  if not state.active then return end
  -- 予測・変換中なら確定してから挿入
  if state.selecting then
    local full_text = build_full_committed_text()
    preedit.clear(vim.api.nvim_get_current_buf())
    popup.hide()
    if full_text ~= "" then insert_text(full_text) end
    reset_to_composing()
    return
  end
  clear_prediction()
  if not state.preedit_empty then
    -- プリエディットを確定してから全角スペース
    process.send_key(state.session_id, "enter", function(resp)
      local committed = resp:match('%(committed%-text %. "([^"]*)"%)') or ""
      preedit.clear(vim.api.nvim_get_current_buf())
      if committed ~= "" then insert_text(committed)
      elseif not state.preedit_empty then
        local parts = {}
        for _, seg in ipairs(state.preedit_segments) do parts[#parts + 1] = seg.value end
        local t = table.concat(parts)
        if t ~= "" then insert_text(t) end
      end
      reset_to_composing()
    end)
    return
  end
  insert_text("\xe3\x80\x80")  -- 全角スペース U+3000 (UTF-8: E3 80 80)
end

-- Ctrl+W: プリエディットを単語単位で削除
local function handle_ctrl_backspace()
  if not state.active or not state.session_id then return end
  if state.preedit_empty then
    -- プリエディットなし: 通常の単語削除にフォールスルー
    local key = vim.api.nvim_replace_termcodes("<C-w>", true, false, true)
    vim.api.nvim_feedkeys(key, "in", false)
    return
  end
  clear_prediction()
  process.send_key(state.session_id, "backspace", function(resp)
    update_preedit(resp)
    if state.preedit_empty then record_anchor() end
  end, { "ctrl" })
end

-- プリエディット内カーソル左移動 (COMPOSING 中のみ)
local function handle_preedit_left()
  if not state.active or not state.session_id then return end
  if state.preedit_empty then
    -- プリエディットなし: 通常カーソル移動にフォールスルー
    local key = vim.api.nvim_replace_termcodes("<Left>", true, false, true)
    vim.api.nvim_feedkeys(key, "in", false)
    return
  end
  clear_prediction()
  process.send_key(state.session_id, "left", function(resp)
    update_preedit(resp)
  end)
end

-- プリエディット内カーソル右移動 (COMPOSING 中のみ)
local function handle_preedit_right()
  if not state.active or not state.session_id then return end
  if state.preedit_empty then
    local key = vim.api.nvim_replace_termcodes("<Right>", true, false, true)
    vim.api.nvim_feedkeys(key, "in", false)
    return
  end
  clear_prediction()
  process.send_key(state.session_id, "right", function(resp)
    update_preedit(resp)
  end)
end

-- F6-F10: 文字種変換
-- mozc が小文字→大文字→先頭のみ大文字のサイクルを自動処理する
local function handle_fkey(key_name)
  if not state.active or not state.session_id then return end
  if state.preedit_empty then return end

  if state.selecting then
    popup.hide()
    state.selecting = false
    state.candidates = nil
    state.selected = 0
    state.panel = "main"
    del_selecting_keymaps()
  end

  process.send_key(state.session_id, key_name, function(resp)
    local committed = resp:match('%(committed%-text %. "([^"]*)"%)') or ""
    if committed ~= "" then
      preedit.clear(vim.api.nvim_get_current_buf())
      insert_text(committed)
      reset_to_composing()
    else
      update_preedit(resp)
    end
  end)
end

-- 印字可能 ASCII のキー文字列を返す (<lt> などを考慮)
local function printable_key(code)
  local ch = string.char(code)
  if ch == "<" then return "<lt>", ch end
  return ch, ch
end

-- キーマップを設定 (日本語入力モード ON 時)
local function set_keymaps()
  local buf = vim.api.nvim_get_current_buf()
  local o = { buffer = buf, nowait = true }

  -- 印字可能 ASCII 33-126 (Space=32 は handle_space で別途処理)
  -- ただし制御キー (<BS>=8, <CR>=13, <Esc>=27) は範囲外なので重複なし
  for code = 33, 126 do
    local key, ch = printable_key(code)
    local char = ch
    vim.keymap.set("i", key, function() M.handle_char(char) end, o)
  end

  -- 制御キー
  vim.keymap.set("i", "<BS>",    M.handle_backspace, o)
  vim.keymap.set("i", "<CR>",    M.handle_enter,     o)
  vim.keymap.set("i", "<Esc>",   M.handle_escape,    o)
  vim.keymap.set("i", "<Space>", M.handle_space,     o)

  -- 候補ナビゲーション
  for _, k in ipairs(M.config.keys.next_candidate) do
    if k ~= "<Space>" then
      vim.keymap.set("i", k, M.handle_next_candidate, o)
    end
  end
  for _, k in ipairs(M.config.keys.prev_candidate) do
    vim.keymap.set("i", k, M.handle_prev_candidate, o)
  end

  -- F6-F10: 文字種変換
  local fkeys = { "<F6>", "<F7>", "<F8>", "<F9>", "<F10>" }
  local fnames = { "f6",  "f7",  "f8",  "f9",  "f10" }
  for i, fk in ipairs(fkeys) do
    local name = fnames[i]
    vim.keymap.set("i", fk, function() handle_fkey(name) end, o)
  end

  -- Tab: 候補あり → 次候補、プリエディットあり → 変換開始、なし → 通常 Tab
  vim.keymap.set("i", "<Tab>", function()
    if state.selecting or state.predicting then
      M.handle_next_candidate()
    elseif not state.preedit_empty then
      M.handle_space()
    else
      local key = vim.api.nvim_replace_termcodes("<Tab>", true, false, true)
      vim.api.nvim_feedkeys(key, "in", false)
    end
  end, o)

  -- Shift+Tab: 候補ウィンドウ内で前候補
  vim.keymap.set("i", "<S-Tab>", function()
    if state.selecting or state.predicting then
      M.handle_prev_candidate()
    else
      local key = vim.api.nvim_replace_termcodes("<S-Tab>", true, false, true)
      vim.api.nvim_feedkeys(key, "in", false)
    end
  end, o)

  -- Shift+Space: 全角スペース
  vim.keymap.set("i", "<S-Space>", handle_shift_space, o)

  -- Ctrl+W: 単語単位削除 (プリエディット内)
  vim.keymap.set("i", "<C-w>", handle_ctrl_backspace, o)

  -- プリエディット内カーソル移動 (SELECTING では set_selecting_keymaps で上書きされる)
  vim.keymap.set("i", "<Left>",  handle_preedit_left,  o)
  vim.keymap.set("i", "<Right>", handle_preedit_right, o)
end

-- 変換中専用キーマップを設定
local function set_selecting_keymaps()
  local buf = vim.api.nvim_get_current_buf()
  local o = { buffer = buf, nowait = true }
  vim.keymap.set("i", "<Left>",    M.handle_segment_left,   o)
  vim.keymap.set("i", "<Right>",   M.handle_segment_right,  o)
  vim.keymap.set("i", "<S-Left>",  M.handle_segment_shrink, o)
  vim.keymap.set("i", "<S-Right>", M.handle_segment_expand, o)
end

-- 変換中専用キーマップを削除 (前方宣言あり)
del_selecting_keymaps = function()
  local buf = vim.api.nvim_get_current_buf()
  local del = function(k) pcall(vim.keymap.del, "i", k, { buffer = buf }) end
  del("<Left>")
  del("<Right>")
  del("<S-Left>")
  del("<S-Right>")
end

-- キーマップを削除 (日本語入力モード OFF 時)
local function del_keymaps()
  local buf = vim.api.nvim_get_current_buf()
  local del = function(k)
    pcall(vim.keymap.del, "i", k, { buffer = buf })
  end

  for code = 33, 126 do
    local key = printable_key(code)
    del(key)
  end

  del("<BS>")
  del("<CR>")
  del("<Esc>")
  del("<Space>")

  for _, k in ipairs(M.config.keys.next_candidate) do
    del(k)
  end
  for _, k in ipairs(M.config.keys.prev_candidate) do
    del(k)
  end

  for _, fk in ipairs({ "<F6>", "<F7>", "<F8>", "<F9>", "<F10>" }) do
    del(fk)
  end

  del("<Tab>")
  del("<S-Tab>")
  del("<S-Space>")
  del("<C-w>")
  del("<Left>")
  del("<Right>")
end

-- 文節操作後の候補リフレッシュ
local function refresh_candidates(resp)
  local parsed = process.parse_candidates(resp)
  if #parsed.main > 0 or #parsed.extended > 0 then
    state.candidates = parsed
    state.selected = 0
    state.panel = "main"
    popup.show_main(parsed.main, 0, has_extended())
  end
  -- mozc レスポンスに全セグメントが含まれるので update_preedit だけで十分
  update_preedit(resp)
end

-- ────────────────────────────────────────
-- 公開 API: モード制御
-- ────────────────────────────────────────

function M.enable()
  if state.active then return end
  state.active = true
  record_anchor()

  process.create_session(function(sid)
    if not sid then
      state.active = false
      vim.notify("mozc.nvim: セッション作成に失敗しました", vim.log.levels.ERROR)
      return
    end
    state.session_id = sid
    set_keymaps()
    popup.show_indicator("あ")
  end)
end

function M.disable()
  if not state.active then return end
  go_idle()
  del_keymaps()
  state.active = false
  popup.show_indicator("A")
end

function M.toggle()
  if state.active then
    M.disable()
  else
    M.enable()
  end
end

-- ────────────────────────────────────────
-- キーハンドラー
-- ────────────────────────────────────────

-- 通常文字 (a-z 含む全印字可能 ASCII)
function M.handle_char(char)
  if not state.active or not state.session_id then return end

  -- 数字キー (1-9) による候補直接選択
  local code = string.byte(char)
  if (state.selecting or state.predicting) and code >= 49 and code <= 57 then
    direct_select(code - 48)
    return
  end

  -- 候補選択中: 全セグメントを確定してセッションをリセット後、新しい入力を開始
  if state.selecting then
    local full_text = build_full_committed_text()
    preedit.clear(vim.api.nvim_get_current_buf())
    popup.hide()
    if full_text ~= "" then
      insert_text(full_text)
    end
    state.selecting = false
    state.predicting = false
    state.candidates = nil
    state.selected = 0
    state.panel = "main"
    state.preedit_segments = {}
    del_selecting_keymaps()

    -- mozc セッションを作り直してクリーンな状態で新しい入力を開始
    local old_sid = state.session_id
    state.session_id = nil
    process.delete_session(old_sid)
    process.create_session(function(sid)
      if not sid then
        state.active = false
        return
      end
      state.session_id = sid
      record_anchor()
      local ascii = string.byte(char)
      process.send_key(state.session_id, ascii, function(resp)
        update_preedit(resp)
      end)
    end)
    return
  end

  -- 予測変換中に文字入力: 予測をリセットして通常入力へ
  if state.predicting then
    state.predicting = false
    state.candidates = nil
    popup.hide()
  end

  -- mozc にキーを送信
  local ascii = string.byte(char)
  process.send_key(state.session_id, ascii, function(resp)
    local committed = resp:match('%(committed%-text %. "([^"]*)"%)') or ""
    if committed ~= "" then
      preedit.clear(vim.api.nvim_get_current_buf())
      insert_text(committed)
      record_anchor()
    end
    update_preedit(resp)
    -- 予測変換: プリエディットがあれば候補を表示
    if not state.preedit_empty and not state.selecting then
      local parsed = process.parse_candidates(resp)
      if #parsed.main > 0 or #parsed.extended > 0 then
        state.predicting = true
        state.navigating_prediction = false
        state.candidates = parsed
        state.selected = -1
        -- 予測: ハイライトなしで表示 (まだ操作していない)
        popup.show_main(parsed.main, -1, #parsed.extended > 0)
      else
        clear_prediction()
      end
    end
  end)
end

-- バックスペース
function M.handle_backspace()
  if not state.active or not state.session_id then return end

  if state.selecting then
    -- 候補選択中はキャンセルして入力状態に戻る
    state.selecting = false
    state.candidates = nil
    state.selected = 0
    state.panel = "main"
    del_selecting_keymaps()
    popup.hide()
    -- mozc に Escape を送ってプリエディットに戻る
    process.send_key(state.session_id, "escape", function(resp)
      update_preedit(resp)
    end)
    return
  end

  -- プリエディットが空のときは通常のバックスペース動作
  if state.preedit_empty then
    local pos = vim.api.nvim_win_get_cursor(0)
    local row, col = pos[1] - 1, pos[2]
    local line = vim.api.nvim_buf_get_lines(0, row, row + 1, false)[1]
    if col > 0 then
      -- UTF-8 の前の文字開始バイトを探す (継続バイト: 0x80-0xBF)
      local start = col - 1
      while start > 0 do
        local b = line:byte(start + 1)
        if b < 0x80 or b > 0xBF then break end
        start = start - 1
      end
      vim.api.nvim_buf_set_text(0, row, start, row, col, {})
      vim.api.nvim_win_set_cursor(0, { row + 1, start })
      state.anchor = { line = row, col = start }
    elseif row > 0 then
      local prev_line = vim.api.nvim_buf_get_lines(0, row - 1, row, false)[1]
      local prev_len = #prev_line
      vim.api.nvim_buf_set_text(0, row - 1, prev_len, row, 0, {})
      vim.api.nvim_win_set_cursor(0, { row, prev_len })
      state.anchor = { line = row - 1, col = prev_len }
    end
    return
  end

  process.send_key(state.session_id, "backspace", function(resp)
    clear_prediction()
    update_preedit(resp)
    if state.preedit_empty then
      record_anchor()
    end
  end)
end

-- スペース: 入力中なら変換、選択中なら次候補
function M.handle_space()
  if not state.active or not state.session_id then return end

  if state.selecting then
    M.handle_next_candidate()
    return
  end

  if state.predicting and state.navigating_prediction then
    -- 予測ウィンドウを操作中はスペースも次候補
    M.handle_next_candidate()
    return
  end

  if state.preedit_empty then
    -- プリエディットが空のときは全角スペースを挿入 (IME維持)
    record_anchor()               -- 現在カーソル位置をアンカーに同期
    insert_text("\xe3\x80\x80")  -- U+3000 全角スペース
    record_anchor()               -- 挿入後の位置を次のアンカーに
    return
  end

  -- 予測ウィンドウ表示中だが未操作 → 予測を閉じて通常変換へ
  clear_prediction()

  -- 変換モードに移行
  process.send_key(state.session_id, "space", function(resp)
    local parsed = process.parse_candidates(resp)

    if #parsed.main == 0 and #parsed.extended == 0 then
      update_preedit(resp)
      return
    end

    state.candidates = parsed
    state.selected = 0
    state.panel = "main"
    state.selecting = true
    set_selecting_keymaps()

    update_preedit(resp)
    popup.show_main(parsed.main, 0, has_extended())
    update_preedit_to_selected()
  end)
end

-- Enter: 確定
function M.handle_enter()
  if not state.active then return end

  if state.selecting then
    local full_text = build_full_committed_text()
    local bufnr = vim.api.nvim_get_current_buf()
    preedit.clear(bufnr)
    popup.hide()
    if full_text ~= "" then
      insert_text(full_text)
    end
    reset_to_composing()
    return
  end

  -- プリエディットが空なら通常の改行
  if state.preedit_empty then
    local cr = vim.api.nvim_replace_termcodes("<CR>", true, false, true)
    vim.api.nvim_feedkeys(cr, "in", false)
    return
  end

  process.send_key(state.session_id, "enter", function(resp)
    local committed = resp:match('%(committed%-text %. "([^"]*)"%)') or ""
    local bufnr = vim.api.nvim_get_current_buf()
    preedit.clear(bufnr)
    if committed ~= "" then
      insert_text(committed)
    elseif not state.preedit_empty then
      -- mozc が committed-text を返さない場合はプリエディットをそのまま確定
      local parts = {}
      for _, seg in ipairs(state.preedit_segments) do
        parts[#parts + 1] = seg.value
      end
      local text = table.concat(parts)
      if text ~= "" then insert_text(text) end
    end
    reset_to_composing()
  end)
end

-- Escape: キャンセル
function M.handle_escape()
  if not state.active then return end

  if state.selecting then
    if state.panel == "extended" then
      -- サブパネル → メインの「そのほかの文字種」の一つ上へ
      state.panel = "main"
      state.selected = math.max(0, #state.candidates.main - 1)
      popup.select_main(state.selected)
      popup.hide_extended()
      update_preedit_to_selected()
      return
    end
    -- 変換キャンセル → 入力状態に戻る
    state.selecting = false
    state.candidates = nil
    state.selected = 0
    state.panel = "main"
    del_selecting_keymaps()
    popup.hide()
    process.send_key(state.session_id, "escape", function(resp)
      update_preedit(resp)
    end)
    return
  end

  -- 予測変換中: 予測を閉じてコンポーズ状態に戻る
  if state.predicting then
    clear_prediction()
    return
  end

  state.was_active = state.active
  go_idle()
  del_keymaps()
  state.active = false
  -- Normalモードへ
  local esc = vim.api.nvim_replace_termcodes("<Esc>", true, false, true)
  vim.api.nvim_feedkeys(esc, "in", false)
end

-- 次候補 (下方向)
function M.handle_next_candidate()
  if not state.selecting and not state.predicting then
    -- 変換中でない: 通常の下カーソル移動にフォールスルー
    local key = vim.api.nvim_replace_termcodes("<Down>", true, false, true)
    vim.api.nvim_feedkeys(key, "in", false)
    return
  end

  -- ────── 予測変換中 ──────
  if state.predicting then
    if not state.navigating_prediction then
      -- 初めての操作 → 先頭を選択してナビゲーション開始
      state.navigating_prediction = true
      state.selected = 0
      popup.select_main(0)
      -- ナビゲーション開始と同時にバックグラウンドで追加候補をプリフェッチ
      local initial_n = #state.candidates.main
      process.send_key(state.session_id, "down", function(pre_resp)
        if not state.predicting then return end
        local pre_parsed = process.parse_candidates(pre_resp)
        if #pre_parsed.main > initial_n then
          state.candidates = pre_parsed
        end
      end)
      return
    end

    local main_n = #state.candidates.main
    local next_idx = state.selected + 1

    if next_idx >= main_n then
      -- 末尾を超えた
      local current_n = #state.candidates.main
      if next_idx < current_n then
        -- プリフェッチ済みで候補が増えている → ポップアップを全候補で更新して進む
        state.selected = next_idx
        popup.show_main(state.candidates.main, state.selected, #state.candidates.extended > 0)
      else
        -- プリフェッチ未完またはそもそも増えない → もう一度 down を試行
        process.send_key(state.session_id, "down", function(resp)
          if not state.predicting then return end
          local parsed = process.parse_candidates(resp)
          if #parsed.main > current_n then
            state.candidates = parsed
            state.selected = current_n  -- 最初の追加候補
            popup.show_main(parsed.main, state.selected, #parsed.extended > 0)
          end
          -- 増えなかった場合: 現在位置のままキープ (ラップしない)
        end)
        -- 非同期中は selected を変えない
      end
    else
      state.selected = next_idx
      popup.select_main(state.selected)
    end
    return
  end

  -- ────── 通常変換中 (SELECTING) ──────
  if state.panel == "extended" then
    if state.selected + 1 >= #state.candidates.extended then
      state.panel = "main"
      state.selected = 0
      popup.select_main(0)
      popup.hide_extended()
      update_preedit_to_selected()
    else
      state.selected = state.selected + 1
      popup.select_extended(state.selected)
      update_preedit_to_selected()
    end
    return
  end

  local next_idx = state.selected + 1
  local main_n = #state.candidates.main

  if has_extended() and next_idx == main_n then
    enter_extended("next")
  elseif next_idx >= main_n then
    -- 末尾を越えた → 先頭へ
    state.selected = 0
    popup.select_main(0)
    update_preedit_to_selected()
  else
    state.selected = next_idx
    popup.select_main(state.selected)
    popup.hide_extended()
    update_preedit_to_selected()
  end
end

-- 前候補 (上方向)
function M.handle_prev_candidate()
  if not state.selecting and not state.predicting then
    -- 変換中でない: 通常の上カーソル移動にフォールスルー
    local key = vim.api.nvim_replace_termcodes("<Up>", true, false, true)
    vim.api.nvim_feedkeys(key, "in", false)
    return
  end

  -- ────── 予測変換中 ──────
  if state.predicting then
    if not state.navigating_prediction then
      -- 初めての操作 → 末尾を選択してナビゲーション開始
      state.navigating_prediction = true
      state.selected = #state.candidates.main - 1
      popup.select_main(state.selected)
      -- ナビゲーション開始と同時にバックグラウンドで追加候補をプリフェッチ
      local initial_n = #state.candidates.main
      process.send_key(state.session_id, "down", function(pre_resp)
        if not state.predicting then return end
        local pre_parsed = process.parse_candidates(pre_resp)
        if #pre_parsed.main > initial_n then
          state.candidates = pre_parsed
        end
      end)
      return
    end

    local prev_idx = state.selected - 1
    if prev_idx < 0 then
      -- 先頭を越えた → 末尾へ
      state.selected = #state.candidates.main - 1
      popup.select_main(state.selected)
    else
      state.selected = prev_idx
      popup.select_main(state.selected)
    end
    return
  end

  -- ────── 通常変換中 (SELECTING) ──────
  if state.panel == "extended" then
    if state.selected <= 0 then
      state.panel = "main"
      state.selected = #state.candidates.main - 1
      popup.select_main(state.selected)
      popup.hide_extended()
      update_preedit_to_selected()
    else
      state.selected = state.selected - 1
      popup.select_extended(state.selected)
      update_preedit_to_selected()
    end
    return
  end

  -- メインパネル
  local prev_idx = state.selected - 1

  if prev_idx < 0 then
    -- 先頭を越えた → 末尾へ
    if has_extended() then
      enter_extended("prev")
    else
      state.selected = #state.candidates.main - 1
      popup.select_main(state.selected)
      update_preedit_to_selected()
    end
  else
    state.selected = prev_idx
    popup.select_main(state.selected)
    popup.hide_extended()
    update_preedit_to_selected()
  end
end

-- 文節の左移動 (変換中のみ)
function M.handle_segment_left()
  if not state.selecting or not state.session_id then return end
  process.send_key(state.session_id, "left", refresh_candidates)
end

-- 文節の右移動 (変換中のみ)
function M.handle_segment_right()
  if not state.selecting or not state.session_id then return end
  process.send_key(state.session_id, "right", refresh_candidates)
end

-- 変換範囲を縮小 (Shift+Left, 変換中のみ)
function M.handle_segment_shrink()
  if not state.selecting or not state.session_id then return end
  process.send_key(state.session_id, "left", refresh_candidates, { "shift" })
end

-- 変換範囲を拡大 (Shift+Right, 変換中のみ)
function M.handle_segment_expand()
  if not state.selecting or not state.session_id then return end
  process.send_key(state.session_id, "right", refresh_candidates, { "shift" })
end

-- ────────────────────────────────────────
-- セットアップ
-- ────────────────────────────────────────

function M.setup(opts)
  M.config = vim.tbl_deep_extend("force", M.config, opts or {})
  process.setup({ helper_path = M.config.helper_path, timeout_ms = M.config.timeout_ms })
  popup.setup({ border = M.config.border, winblend = M.config.winblend, highlights = M.config.highlights })

  local function bind(key, fn)
    if key then
      vim.keymap.set("i", key, fn, { desc = "mozc.nvim: " .. key })
    end
  end

  bind(M.config.toggle_key, M.toggle)
  bind(M.config.enable_key, M.enable)
  bind(M.config.disable_key, M.disable)

  local aug = vim.api.nvim_create_augroup("mozc_nvim_autocmds", { clear = true })

  -- InsertEnter: was_active なら日本語入力モードを復元
  vim.api.nvim_create_autocmd("InsertEnter", {
    group = aug,
    callback = function()
      if state.was_active and not state.active then
        state.was_active = false
        M.enable()
      end
    end,
  })

  -- InsertLeave: Ctrl+C など ESC 以外でモードを抜けた場合のクリーンアップ
  -- ESC 経由の場合は handle_escape で state.active = false 済みのため早期リターンする
  vim.api.nvim_create_autocmd("InsertLeave", {
    group = aug,
    callback = function()
      if not state.active then return end
      state.was_active = true
      go_idle()
      del_keymaps()
      state.active = false
    end,
  })

  -- BufLeave: バッファ切り替え時にプリエディットをクリア
  vim.api.nvim_create_autocmd("BufLeave", {
    group = aug,
    callback = function()
      if not state.active then return end
      local bufnr = vim.api.nvim_get_current_buf()
      preedit.clear(bufnr)
      popup.hide()
    end,
  })

  -- CursorMovedI: プリエディットが空のときアンカーをカーソル位置に同期
  vim.api.nvim_create_autocmd("CursorMovedI", {
    group = aug,
    callback = function()
      if state.active and state.preedit_empty
          and not state.selecting and not state.predicting then
        record_anchor()
      end
    end,
  })
end

return M