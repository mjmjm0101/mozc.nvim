-- mozc.nvim: プリエディット表示 (バッファ直書き + extmark ハイライト)
-- バッファに実際にテキストを書き込み、カーソルを末尾へ移動させる

local M = {}

local NS = vim.api.nvim_create_namespace("mozc_preedit")

-- 現在バッファに書き込まれているプリエディット情報
local current = { bufnr = nil, row = nil, col = nil, byte_len = 0 }

-- ハイライトグループを定義 (なければデフォルト値で作成)
local function ensure_highlights()
  if vim.fn.hlexists("MozcPreedit") == 0 then
    vim.api.nvim_set_hl(0, "MozcPreedit", { underline = true, fg = "#88aaff" })
  end
  if vim.fn.hlexists("MozcPreeditSelected") == 0 then
    vim.api.nvim_set_hl(0, "MozcPreeditSelected", { underline = true, bold = true, fg = "#ffcc00" })
  end
end

-- undo 履歴に積まずにバッファを変更するラッパー
local function buf_set_text_no_undo(bufnr, r1, c1, r2, c2, lines)
  local ul = vim.bo[bufnr].undolevels
  vim.bo[bufnr].undolevels = -1
  pcall(vim.api.nvim_buf_set_text, bufnr, r1, c1, r2, c2, lines)
  vim.bo[bufnr].undolevels = ul
end

-- バッファから現在のプリエディットテキストを削除
local function remove_current()
  if current.byte_len > 0 and current.bufnr then
    buf_set_text_no_undo(
      current.bufnr, current.row, current.col,
      current.row, current.col + current.byte_len, { "" })
    vim.api.nvim_buf_clear_namespace(current.bufnr, NS, 0, -1)
  end
  current = { bufnr = nil, row = nil, col = nil, byte_len = 0 }
end

-- プリエディットをバッファに書き込んでカーソルを末尾へ移動
-- @param bufnr    number
-- @param row      number  0-indexed
-- @param col      number  0-indexed byte column (プリエディット開始位置)
-- @param segments table   [{annotation, value}]
function M.show(bufnr, row, col, segments)
  ensure_highlights()

  -- 既存プリエディットを削除
  remove_current()

  if #segments == 0 then
    -- プリエディットなし: カーソルをアンカー位置へ戻す
    vim.api.nvim_win_set_cursor(0, { row + 1, col })
    return
  end

  -- セグメントを結合
  local text = ""
  for _, seg in ipairs(segments) do
    text = text .. seg.value
  end

  -- バッファに書き込む (undo 履歴に積まない)
  buf_set_text_no_undo(bufnr, row, col, row, col, { text })

  -- セグメントごとにハイライトを付与
  local offset = 0
  for _, seg in ipairs(segments) do
    local hl = seg.annotation == "highlight" and "MozcPreeditSelected" or "MozcPreedit"
    local seg_len = #seg.value
    if seg_len > 0 then
      vim.api.nvim_buf_set_extmark(bufnr, NS, row, col + offset, {
        end_col = col + offset + seg_len,
        hl_group = hl,
        priority = 200,
      })
    end
    offset = offset + seg_len
  end

  current = { bufnr = bufnr, row = row, col = col, byte_len = #text }

  -- カーソルをプリエディット末尾へ移動
  vim.api.nvim_win_set_cursor(0, { row + 1, col + #text })
end

-- プリエディットをバッファから削除してカーソルをアンカー位置へ戻す
function M.clear(bufnr)
  if current.bufnr == bufnr or bufnr == nil then
    local row = current.row
    local col = current.col
    remove_current()
    -- カーソルをアンカー位置（プリエディット先頭）へ戻す
    if row then
      vim.api.nvim_win_set_cursor(0, { row + 1, col })
    end
  else
    vim.api.nvim_buf_clear_namespace(bufnr, NS, 0, -1)
  end
end

-- バッファを変更せず extmark だけクリア (緊急クリーンアップ用)
function M.clear_marks(bufnr)
  vim.api.nvim_buf_clear_namespace(bufnr or current.bufnr or 0, NS, 0, -1)
  current = { bufnr = nil, row = nil, col = nil, byte_len = 0 }
end

return M
