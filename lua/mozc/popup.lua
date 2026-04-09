-- mozc.nvim: 変換候補ポップアップ
-- メインパネルは PAGE_SIZE 件ごとにページング、最下行にページ情報を表示

local M = {}

local PAGE_SIZE = 9

local config = {
  border = "none",
  winblend = 0,
  highlights = {},
}

-- ポップアップ表示位置の基準 (プリエディット先頭, 0-indexed)
local popup_anchor = { row = 0, col = 0 }

local state = {
  main_winnr = nil,
  main_bufnr = nil,
  main_ns = nil,
  main_content_w = 0,  -- コンテンツ幅 (ボーダー除く)
  main_width = 0,      -- コンテンツ幅 + ボーダー幅 (サブパネル配置用)
  main_candidates = nil,
  main_has_extended = false,
  main_total = 0,
  main_current_page = -1,
  extend_line_page_idx = 0,  -- ページ内での「そのほかの文字種」行インデックス (0-based)
  ext_winnr = nil,
  ext_bufnr = nil,
  ext_ns = nil,
  v_anchor = "N",  -- 直近のメインパネルの垂直方向 ("N"=下表示 / "S"=上表示)
}

-- RGB 整数を {r,g,b} に分解
local function unpack_rgb(c)
  return math.floor(c / 0x10000) % 0x100,
         math.floor(c / 0x100)   % 0x100,
         c % 0x100
end

-- ダーク/ライトを判定して bg を少しずらす (delta: 正=明るく, 負=暗く)
local function shift_bg(bg, delta)
  local r, g, b = unpack_rgb(bg)
  local clamp = function(v) return math.max(0, math.min(255, v)) end
  return clamp(r + delta) * 0x10000
       + clamp(g + delta) * 0x100
       + clamp(b + delta)
end

local function ensure_highlights()
  if vim.fn.hlexists("MozcCandidate") == 0 then
    -- Normal の背景色を少しずらしてポップアップ背景を作る
    local n = vim.api.nvim_get_hl(0, { name = "Normal", link = false })
    local bg = n.bg
    if not bg or bg == 0 then
      local nf = vim.api.nvim_get_hl(0, { name = "NormalFloat", link = false })
      bg = nf.bg
    end
    if bg and bg > 0 then
      local r, g, b = unpack_rgb(bg)
      local brightness = (r * 299 + g * 587 + b * 114) / 1000
      local delta = brightness < 128 and 5 or -5  -- ダーク→明るく, ライト→暗く
      vim.api.nvim_set_hl(0, "MozcCandidate", { bg = shift_bg(bg, delta) })
    else
      vim.api.nvim_set_hl(0, "MozcCandidate", { link = "NormalFloat" })
    end
  end
  if vim.fn.hlexists("MozcCandidateSelected") == 0 then
    vim.api.nvim_set_hl(0, "MozcCandidateSelected", { link = "Visual" })
  end
  if vim.fn.hlexists("MozcCandidateExtend") == 0 then
    -- NormalFloat (なければ Normal) の fg を 75% に暗くして使う
    local nf = vim.api.nvim_get_hl(0, { name = "NormalFloat", link = false })
    local fg = nf.fg
    if not fg or fg == 0 then
      local n = vim.api.nvim_get_hl(0, { name = "Normal", link = false })
      fg = n.fg
    end
    if fg and fg > 0 then
      local r = math.floor(math.floor(fg / 0x10000) % 0x100 * 0.75)
      local g = math.floor(math.floor(fg / 0x100)  % 0x100 * 0.75)
      local b = math.floor(fg % 0x100 * 0.75)
      local new_fg = r * 0x10000 + g * 0x100 + b
      local candidate_hl = vim.api.nvim_get_hl(0, { name = "MozcCandidate", link = false })
      vim.api.nvim_set_hl(0, "MozcCandidateExtend", { fg = new_fg, bg = candidate_hl.bg })
    else
      vim.api.nvim_set_hl(0, "MozcCandidateExtend", { link = "NormalFloat" })
    end
  end
  if vim.fn.hlexists("MozcCandidateDetail") == 0 then
    vim.api.nvim_set_hl(0, "MozcCandidateDetail", { link = "NonText" })
  end
  do
    -- MozcIndicator: Normal bg/fg 両方を白/黒方向へ60%移動 (毎回再計算)
    local n = vim.api.nvim_get_hl(0, { name = "Normal", link = false })
    local nf = vim.api.nvim_get_hl(0, { name = "NormalFloat", link = false })
    local bg = (n.bg and n.bg > 0) and n.bg or (nf and nf.bg)
    local fg = (n.fg and n.fg > 0) and n.fg or (nf and nf.fg)
    if bg and bg > 0 then
      local clamp = function(v) return math.max(0, math.min(255, math.floor(v + 0.5))) end
      local r, g, b = unpack_rgb(bg)
      local brightness = (r * 299 + g * 587 + b * 114) / 1000
      local is_dark = brightness < 128
      local target = is_dark and 255 or 0
      local ratio = 0.2
      local nr = clamp(r + (target - r) * ratio)
      local ng = clamp(g + (target - g) * ratio)
      local nb = clamp(b + (target - b) * ratio)
      local new_fg
      if fg and fg > 0 then
        local fr, fgc, fb = unpack_rgb(fg)
        new_fg = clamp(fr + (target - fr) * ratio) * 0x10000
               + clamp(fgc + (target - fgc) * ratio) * 0x100
               + clamp(fb + (target - fb) * ratio)
      else
        new_fg = is_dark and 0xFFFFFF or 0x000000
      end
      vim.api.nvim_set_hl(0, "MozcIndicator", {
        bg = nr * 0x10000 + ng * 0x100 + nb,
        fg = new_fg,
        bold = true,
      })
    else
      vim.api.nvim_set_hl(0, "MozcIndicator", { link = "Visual" })
    end
  end
  -- ユーザー指定のハイライトで上書き
  for group, spec in pairs(config.highlights) do
    if type(spec) == "string" then
      vim.api.nvim_set_hl(0, group, { link = spec })
    else
      vim.api.nvim_set_hl(0, group, spec)
    end
  end
end

-- 画面端を考慮して最適な anchor と row/col オフセットを返す
-- @param popup_h   ポップアップの高さ (ボーダー込み)
-- @param popup_w   ポップアップの幅 (ボーダー込み)
-- @return anchor, row_off, v("N"/"S"), col_off
local function calc_anchor(popup_h, popup_w)
  local win = vim.api.nvim_get_current_win()
  local win_h = vim.api.nvim_win_get_height(win)
  local win_w = vim.api.nvim_win_get_width(win)
  local win_line = vim.fn.winline()  -- カーソルのウィンドウ内行 (1-indexed)
  local win_col  = vim.fn.wincol()   -- カーソルのウィンドウ内列 (1-indexed)

  local show_below = (win_h - win_line) >= popup_h
  local show_right = (win_w - win_col) >= popup_w

  local v = show_below and "N" or "S"
  local row_off = show_below and 1 or 0

  local anchor, col_off
  if show_right then
    -- 右に余裕あり: メインパネル左端をプリエディット先頭 (col=0) に揃える
    anchor = v .. "W"
    col_off = 0
  else
    -- 右端不足: メインパネル右端をプリエディット末尾（カーソル位置）に揃える
    -- bufpos の virtcol とカーソル virtcol の差がプリエディット表示幅
    local anchor_vcol = vim.fn.virtcol({ popup_anchor.row + 1, popup_anchor.col + 1 })
    local preedit_w   = math.max(0, win_col - anchor_vcol)
    anchor = v .. "E"
    col_off = preedit_w
  end

  return anchor, row_off, v, col_off
end

-- 全候補からコンテンツ幅を計算
local function calc_content_width(candidates, has_extended, total)
  local max_w = 10
  for i, c in ipairs(candidates) do
    local detail = c.detail ~= "" and ("  " .. c.detail) or ""
    local line = tostring(i) .. ". " .. c.label .. detail
    local w = vim.fn.strdisplaywidth(line)
    if w > max_w then max_w = w end
  end
  if has_extended then
    local ext = tostring(#candidates + 1) .. ". そのほかの文字種"
    local w = vim.fn.strdisplaywidth(ext)
    if w > max_w then max_w = w end
  end
  -- ステータス行 "total/total" の幅も確保
  local status_w = #tostring(total) * 2 + 1
  if status_w > max_w then max_w = status_w end
  return max_w + 1
end

local function get_page(selected)
  if selected < 0 then return 0 end
  return math.floor(selected / PAGE_SIZE)
end

-- ページ内のライン一覧を構築 (パディング済み)
-- 戻り値: lines, start_idx(0-based), extend_line_idx(nil可), detail_positions[{line_idx, byte_col}]
local function build_page_lines(candidates, has_extended, selected, width)
  local total = #candidates + (has_extended and 1 or 0)
  local page = get_page(selected)
  local start_idx = page * PAGE_SIZE
  local end_idx = math.min(start_idx + PAGE_SIZE - 1, total - 1)

  local lines = {}
  local extend_line_idx = nil
  local detail_positions = {}  -- { line_idx(0-based), byte_col }

  for i = start_idx, end_idx do
    local rel = i - start_idx + 1
    local line
    if i < #candidates then
      local c = candidates[i + 1]
      if c.detail ~= "" then
        local prefix = tostring(rel) .. ". " .. c.label
        local detail = "  " .. c.detail
        line = prefix .. detail
        detail_positions[#detail_positions + 1] = { #lines, #prefix }  -- byte offset
      else
        line = tostring(rel) .. ". " .. c.label
      end
    else
      line = tostring(rel) .. ". そのほかの文字種"
      extend_line_idx = #lines
    end
    local w = vim.fn.strdisplaywidth(line)
    lines[#lines + 1] = line .. string.rep(" ", math.max(0, width - w))
  end

  -- ステータス行: "現在/合計" 右揃え (selected=-1 は "-/合計")
  local cur_str = selected >= 0 and tostring(selected + 1) or "-"
  local status = cur_str .. "/" .. tostring(total)
  local pad = math.max(0, width - vim.fn.strdisplaywidth(status))
  lines[#lines + 1] = string.rep(" ", pad) .. status

  return lines, start_idx, extend_line_idx, detail_positions
end

local function set_buf_lines(bufnr, lines)
  vim.bo[bufnr].modifiable = true
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
  vim.bo[bufnr].modifiable = false
end

local function highlight_line(bufnr, ns, line_idx)
  vim.api.nvim_buf_clear_namespace(bufnr, ns, 0, -1)
  vim.bo[bufnr].modifiable = true
  vim.api.nvim_buf_add_highlight(bufnr, ns, "MozcCandidateSelected", line_idx, 0, -1)
  vim.bo[bufnr].modifiable = false
end

-- メインバッファのコンテンツを再描画 (ページ切り替え・選択更新)
local function redraw_main(selected)
  if not state.main_bufnr or not vim.api.nvim_buf_is_valid(state.main_bufnr) then return end

  local lines, start_idx, extend_line_idx, detail_positions = build_page_lines(
    state.main_candidates, state.main_has_extended, selected, state.main_content_w
  )

  set_buf_lines(state.main_bufnr, lines)

  -- ウィンドウの高さを更新 (ページによって候補数が変わる)
  if state.main_winnr and vim.api.nvim_win_is_valid(state.main_winnr) then
    vim.api.nvim_win_set_height(state.main_winnr, #lines)
  end

  state.main_current_page = get_page(selected)

  -- 「そのほかの文字種」行ハイライト + 位置を保存
  state.extend_line_page_idx = extend_line_idx or 0
  local ext_ns = vim.api.nvim_create_namespace("mozc_main_ext")
  vim.bo[state.main_bufnr].modifiable = true
  vim.api.nvim_buf_clear_namespace(state.main_bufnr, ext_ns, 0, -1)
  if extend_line_idx then
    vim.api.nvim_buf_add_highlight(state.main_bufnr, ext_ns, "MozcCandidateExtend", extend_line_idx, 0, -1)
  end

  -- detail テキスト + ステータス行ハイライト
  local detail_ns = vim.api.nvim_create_namespace("mozc_main_detail")
  vim.api.nvim_buf_clear_namespace(state.main_bufnr, detail_ns, 0, -1)
  for _, dp in ipairs(detail_positions) do
    vim.api.nvim_buf_add_highlight(state.main_bufnr, detail_ns, "MozcCandidateDetail", dp[1], dp[2], -1)
  end
  -- ステータス行 (最終行) も同じ色
  vim.api.nvim_buf_add_highlight(state.main_bufnr, detail_ns, "MozcCandidateDetail", #lines - 1, 0, -1)
  vim.bo[state.main_bufnr].modifiable = false

  -- 選択行ハイライト (selected=-1 の場合はハイライトなし)
  vim.api.nvim_buf_clear_namespace(state.main_bufnr, state.main_ns, 0, -1)
  if selected >= 0 then
    local line_in_page = selected - start_idx
    highlight_line(state.main_bufnr, state.main_ns, line_in_page)
    if state.main_winnr and vim.api.nvim_win_is_valid(state.main_winnr) then
      vim.api.nvim_win_set_cursor(state.main_winnr, { line_in_page + 1, 0 })
    end
  end
end

-- メインポップアップを表示
-- @param candidates  [{label, detail}]
-- @param selected    0-based (全候補のインデックス)
-- @param has_extended  bool
function M.show_main(candidates, selected, has_extended)
  ensure_highlights()
  M.hide()

  local total = #candidates + (has_extended and 1 or 0)
  local content_w = calc_content_width(candidates, has_extended, total)
  local border_w = (config.border == "none") and 0 or 2

  state.main_content_w = content_w
  state.main_width = content_w + border_w
  state.main_candidates = candidates
  state.main_has_extended = has_extended
  state.main_total = total
  state.main_current_page = -1

  -- 初期ページのライン数でウィンドウを開く
  local init_lines, _, _ = build_page_lines(candidates, has_extended, selected, content_w)

  local bufnr = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, init_lines)
  vim.bo[bufnr].modifiable = false

  local ns = vim.api.nvim_create_namespace("mozc_main_sel")
  state.main_ns = ns
  state.main_bufnr = bufnr

  local anchor, row_off, v, col_off = calc_anchor(#init_lines + border_w, content_w + border_w)
  state.v_anchor = v

  local winnr = vim.api.nvim_open_win(bufnr, false, {
    relative = "win",
    win = vim.api.nvim_get_current_win(),
    bufpos = { popup_anchor.row, popup_anchor.col },
    anchor = anchor,
    row = row_off,
    col = col_off,
    width = content_w,
    height = #init_lines,
    style = "minimal",
    border = config.border,
    focusable = false,
    zindex = 200,
  })

  vim.wo[winnr].winhl = "Normal:MozcCandidate,FloatBorder:MozcCandidate"
  vim.wo[winnr].winblend = config.winblend
  state.main_winnr = winnr

  redraw_main(selected)
end

-- メインパネルの選択行を更新
function M.select_main(selected)
  if not state.main_bufnr or not vim.api.nvim_buf_is_valid(state.main_bufnr) then return end
  redraw_main(selected)
end

-- サブパネル (そのほかの文字種) を表示
function M.show_extended(candidates, selected)
  M.hide_extended()
  if #candidates == 0 then return end

  local max_w = 10
  local lines = {}
  local detail_positions = {}  -- { line_idx(0-based), byte_col }
  for i, c in ipairs(candidates) do
    local line
    if c.detail ~= "" then
      local prefix = tostring(i) .. ". " .. c.label
      line = prefix .. "  " .. c.detail
      detail_positions[#detail_positions + 1] = { i - 1, #prefix }
    else
      line = tostring(i) .. ". " .. c.label
    end
    local w = vim.fn.strdisplaywidth(line)
    if w > max_w then max_w = w end
    lines[#lines + 1] = line
  end
  local width = max_w + 1

  -- パディング
  local padded = {}
  for _, line in ipairs(lines) do
    local w = vim.fn.strdisplaywidth(line)
    padded[#padded + 1] = line .. string.rep(" ", math.max(0, width - w))
  end

  local bufnr = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, padded)

  -- detail ハイライト
  local detail_ns = vim.api.nvim_create_namespace("mozc_ext_detail")
  for _, dp in ipairs(detail_positions) do
    vim.api.nvim_buf_add_highlight(bufnr, detail_ns, "MozcCandidateDetail", dp[1], dp[2], -1)
  end

  vim.bo[bufnr].modifiable = false

  local ns = vim.api.nvim_create_namespace("mozc_ext_sel")
  state.ext_ns = ns

  -- メインパネルを基準 (relative="win") にサブパネルを配置
  -- 垂直: 「そのほかの文字種」行に揃える
  -- 水平: 右に余裕があればメインパネル右隣、なければ左隣
  local border_adj = (config.border == "none") and 0 or 1
  local row_off = border_adj + state.extend_line_page_idx

  local win_w = vim.api.nvim_win_get_width(vim.api.nvim_get_current_win())
  local win_col = vim.fn.wincol()
  local show_right = (win_w - win_col) >= (state.main_width + width)
  local h_anchor = show_right and "W" or "E"
  local final_row = row_off - 2
  local final_col = show_right and (state.main_width - 1) or -1

  local winnr = vim.api.nvim_open_win(bufnr, false, {
    relative = "win",
    win = state.main_winnr,
    anchor = "N" .. h_anchor,
    row = final_row,
    col = final_col,
    width = width,
    height = #padded,
    style = "minimal",
    border = config.border,
    focusable = false,
    zindex = 200,
  })

  vim.wo[winnr].winhl = "Normal:MozcCandidate,FloatBorder:MozcCandidate"
  vim.wo[winnr].winblend = config.winblend
  state.ext_winnr = winnr
  state.ext_bufnr = bufnr

  highlight_line(bufnr, ns, selected)
end

-- サブパネルの選択行を更新
function M.select_extended(selected)
  if not state.ext_bufnr or not vim.api.nvim_buf_is_valid(state.ext_bufnr) then return end
  highlight_line(state.ext_bufnr, state.ext_ns, selected)
  if state.ext_winnr and vim.api.nvim_win_is_valid(state.ext_winnr) then
    vim.api.nvim_win_set_cursor(state.ext_winnr, { selected + 1, 0 })
  end
end

-- サブパネルのみ閉じる
function M.hide_extended()
  if state.ext_winnr and vim.api.nvim_win_is_valid(state.ext_winnr) then
    vim.api.nvim_win_close(state.ext_winnr, true)
  end
  if state.ext_bufnr and vim.api.nvim_buf_is_valid(state.ext_bufnr) then
    vim.api.nvim_buf_delete(state.ext_bufnr, { force = true })
  end
  state.ext_winnr = nil
  state.ext_bufnr = nil
end

-- 全て閉じる
function M.hide()
  M.hide_extended()
  if state.main_winnr and vim.api.nvim_win_is_valid(state.main_winnr) then
    vim.api.nvim_win_close(state.main_winnr, true)
  end
  if state.main_bufnr and vim.api.nvim_buf_is_valid(state.main_bufnr) then
    vim.api.nvim_buf_delete(state.main_bufnr, { force = true })
  end
  state.main_winnr = nil
  state.main_bufnr = nil
  state.main_content_w = 0
  state.main_width = 0
  state.main_candidates = nil
  state.main_current_page = -1
end

-- アンカー位置を設定 (プリエディット先頭, 0-indexed)
function M.set_anchor(row, col)
  popup_anchor.row = row
  popup_anchor.col = col
end

-- IME ON/OFF インジケーター (カーソル下に短時間表示して自動消去)
local indicator = { winnr = nil, bufnr = nil, timer = nil }

local function close_indicator()
  if indicator.timer then
    indicator.timer:stop()
    indicator.timer:close()
    indicator.timer = nil
  end
  if indicator.winnr and vim.api.nvim_win_is_valid(indicator.winnr) then
    vim.api.nvim_win_close(indicator.winnr, true)
  end
  if indicator.bufnr and vim.api.nvim_buf_is_valid(indicator.bufnr) then
    vim.api.nvim_buf_delete(indicator.bufnr, { force = true })
  end
  indicator.winnr = nil
  indicator.bufnr = nil
end

-- @param text        表示テキスト (例: "あ", "A")
-- @param duration_ms 表示時間 (ms)。デフォルト 1200
function M.show_indicator(text, duration_ms)
  ensure_highlights()
  close_indicator()

  local label = " " .. text .. " "
  local width = vim.fn.strdisplaywidth(label)

  local bufnr = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { label })
  vim.bo[bufnr].modifiable = false

  local winnr = vim.api.nvim_open_win(bufnr, false, {
    relative = "cursor",
    row = 1,
    col = 0,
    width = width,
    height = 1,
    style = "minimal",
    border = "none",
    focusable = false,
    zindex = 300,
  })
  vim.wo[winnr].winhl = "Normal:MozcIndicator,NormalFloat:MozcIndicator"
  vim.wo[winnr].winblend = config.winblend

  indicator.winnr = winnr
  indicator.bufnr = bufnr

  local t = vim.uv.new_timer()
  indicator.timer = t
  t:start(duration_ms or 1200, 0, vim.schedule_wrap(function()
    close_indicator()
  end))
end

function M.setup(opts)
  config = vim.tbl_deep_extend("force", config, opts or {})
end

return M
