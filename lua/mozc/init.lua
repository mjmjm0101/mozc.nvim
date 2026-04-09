-- mozc.nvim: エントリポイント
--
-- 使用例 (lazy.nvim):
--   {
--     'mjmjm0101/mozc.nvim',
--     build = function() require('mozc.install').install() end,
--     config = function()
--       require('mozc').setup({
--         toggle_key = '<C-CR>',  -- Ghostty / kitty / wezterm など対応ターミナル限定
--         keys = {
--           next_candidate = { '<Space>', '<Down>' },
--           prev_candidate = { '<Up>' },
--         },
--       })
--     end,
--   }

local M = {}

function M.setup(opts)
  require("mozc.ime").setup(opts)
end

-- ステータスライン用 (lualine などに組み込み可能)
-- 例: require('mozc').status() → "[JP]" | "[変換]" | ""
function M.status()
  return require("mozc.ime").status()
end

return M
