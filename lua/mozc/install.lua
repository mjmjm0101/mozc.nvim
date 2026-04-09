-- mozc.nvim: バイナリのダウンロード・インストール

local M = {}

local REPO = "mjmjm0101/mozc.nvim"  -- GitHub リポジトリ名

local function get_binary_name()
  local uname = vim.uv.os_uname()
  local sysname = uname.sysname:lower()
  local machine = uname.machine:lower()

  if sysname == "darwin" then
    return "mozc_emacs_helper_macos"
  elseif sysname == "linux" then
    if machine:match("aarch64") or machine:match("arm64") then
      return "mozc_emacs_helper_linux_arm64"
    else
      return "mozc_emacs_helper_linux_x86_64"
    end
  end
  return nil
end

local function get_bin_dir()
  local this_file = debug.getinfo(1, "S").source:sub(2)
  return vim.fn.fnamemodify(this_file, ":p:h:h:h") .. "/bin"
end

function M.install()
  if vim.fn.executable("curl") ~= 1 then
    vim.notify("mozc.nvim: curl が必要です", vim.log.levels.ERROR)
    return false
  end

  local binary_name = get_binary_name()
  if not binary_name then
    vim.notify("mozc.nvim: 対応していない OS/アーキテクチャです: " .. vim.uv.os_uname().sysname, vim.log.levels.ERROR)
    return false
  end

  local bin_dir = get_bin_dir()
  local dest = bin_dir .. "/mozc_emacs_helper"

  if vim.fn.executable(dest) == 1 then
    vim.notify("mozc.nvim: インストール済みです: " .. dest)
    return true
  end

  vim.fn.mkdir(bin_dir, "p")

  local api_url = string.format("https://api.github.com/repos/%s/releases/latest", REPO)
  vim.notify("mozc.nvim: リリース情報を取得中...")

  local json = vim.fn.system({ "curl", "-fsSL", api_url })
  if vim.v.shell_error ~= 0 then
    vim.notify("mozc.nvim: リリース情報の取得に失敗しました", vim.log.levels.ERROR)
    return false
  end

  local url = json:match('"browser_download_url"%s*:%s*"([^"]+' .. binary_name .. '[^"]*)"')
  if not url then
    vim.notify("mozc.nvim: " .. binary_name .. " のダウンロード URL が見つかりません", vim.log.levels.ERROR)
    return false
  end

  vim.notify("mozc.nvim: ダウンロード中: " .. url)
  vim.fn.system({ "curl", "-fsSL", "-o", dest, url })
  if vim.v.shell_error ~= 0 then
    vim.fn.delete(dest)
    vim.notify("mozc.nvim: ダウンロードに失敗しました", vim.log.levels.ERROR)
    return false
  end

  vim.fn.system({ "chmod", "+x", dest })
  vim.notify("mozc.nvim: インストール完了: " .. dest)
  return true
end

function M.status()
  local bin_dir = get_bin_dir()
  local dest = bin_dir .. "/mozc_emacs_helper"
  if vim.fn.executable(dest) == 1 then
    vim.notify("mozc.nvim: インストール済み (" .. dest .. ")")
  else
    vim.notify("mozc.nvim: 未インストール (:MozcInstall で導入できます)")
  end
end

return M