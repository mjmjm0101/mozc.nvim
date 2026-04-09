-- mozc.nvim: 自動ロード用エントリ

if vim.g.loaded_mozc_nvim then return end
vim.g.loaded_mozc_nvim = true

-- :MozcInstall
vim.api.nvim_create_user_command("MozcInstall", function()
  require("mozc.install").install()
end, { desc = "mozc.nvim: mozc_emacs_helper をダウンロードしてインストール" })

-- :MozcStatus
vim.api.nvim_create_user_command("MozcStatus", function()
  require("mozc.install").status()
end, { desc = "mozc.nvim: インストール状態を確認" })

-- :MozcEnable / :MozcDisable / :MozcToggle
vim.api.nvim_create_user_command("MozcEnable", function()
  require("mozc.ime").enable()
end, { desc = "mozc.nvim: 日本語入力モードを有効化" })

vim.api.nvim_create_user_command("MozcDisable", function()
  require("mozc.ime").disable()
end, { desc = "mozc.nvim: 日本語入力モードを無効化" })

vim.api.nvim_create_user_command("MozcToggle", function()
  require("mozc.ime").toggle()
end, { desc = "mozc.nvim: 日本語入力モードをトグル" })

-- :MozcDebugOn / :MozcDebugOff / :MozcDebugLog / :MozcDebugClear
vim.api.nvim_create_user_command("MozcDebugOn", function()
  require("mozc.process").setup({ debug = true })
  vim.notify("mozc debug: ログ収集開始", vim.log.levels.INFO)
end, { desc = "mozc.nvim: デバッグログ収集を開始" })

vim.api.nvim_create_user_command("MozcDebugOff", function()
  require("mozc.process").setup({ debug = false })
  vim.notify("mozc debug: ログ収集停止", vim.log.levels.INFO)
end, { desc = "mozc.nvim: デバッグログ収集を停止" })

vim.api.nvim_create_user_command("MozcDebugLog", function()
  require("mozc.process").show_debug_log()
end, { desc = "mozc.nvim: デバッグログをバッファに表示" })

vim.api.nvim_create_user_command("MozcDebugClear", function()
  require("mozc.process").clear_debug_log()
  vim.notify("mozc debug: ログをクリアしました", vim.log.levels.INFO)
end, { desc = "mozc.nvim: デバッグログをクリア" })

-- Neovim 終了時にプロセスをクリーンアップ
vim.api.nvim_create_autocmd("VimLeavePre", {
  group = vim.api.nvim_create_augroup("mozc_nvim_cleanup", { clear = true }),
  callback = function()
    local ok, proc = pcall(require, "mozc.process")
    if ok then proc.stop() end
  end,
})