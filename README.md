# mozc.nvim

Neovim 向け Mozc IME プラグイン。インサートモード中に日本語入力（変換）を行います。  
変換候補はフローティングウィンドウで表示され、操作性的にはGUIのIMEをほぼ再現しています。  
ただしcmp系のプラグインとの兼ね合いや、OSにインストールされたGUIのIMEで事足りるので実用性は不明。  
よって私のお遊び用のプラグインの域を出ないということをご理解ください。


## DEMO

![demo](https://github.com/user-attachments/assets/5715fe33-b50b-4698-b1e1-710ff5cb2593)


## 必要要件

- Neovim 0.10 以上
- Mozc エンジン（事前インストールが必要）
  - macOS: **Mozc/またはGoogle 日本語入力でも動くかもしれません**
  - Linux: `mozc` パッケージ（例: `sudo apt install mozc-server`）
- `mozc_emacs_helper` バイナリ（`:MozcInstall` で自動取得）

## インストール

### lazy.nvim

```lua
{
  'mjmjm0101/mozc.nvim',
  build = function() require('mozc.install').install() end,
  config = function()
    require('mozc').setup({
      toggle_key = '<C-CR>',  -- <C-CR>はGhostty / kitty / wezterm など対応ターミナル限定
    })
  end,
}
```

プラグインインストール後、初回は `:MozcInstall` を実行して `mozc_emacs_helper` バイナリを取得してください。

## 設定

```lua
require('mozc').setup({
  -- インサートモード中の日本語入力のトグルキー (デフォルト: nil = 手動で :MozcEnable / :MozcDisable を使う)
  toggle_key  = '<C-CR>',
  enable_key  = nil,
  disable_key = nil,

  -- 候補ポップアップのボーダー (デフォルト: "none")
  -- "none" | "single" | "double" | "rounded" など nvim_open_win と同じ値
  border = 'none',

  -- 候補ポップアップの透明度 0–100 (デフォルト: 0 = 不透明)
  winblend = 0,

  -- ハイライトグループの上書き
  -- テーブルは nvim_set_hl に直接渡す、文字列はリンク先グループ名として扱う
  highlights = {
    -- MozcCandidate         = { bg = '#1e1e2e' },
    -- MozcCandidateSelected = 'PmenuSel',
    -- MozcCandidateExtend   = { fg = '#888888' },
    -- MozcCandidateDetail   = 'Comment',
    -- MozcPreedit           = { underline = true, fg = '#88aaff' },
    -- MozcPreeditSelected   = { underline = true, bold = true, fg = '#ffcc00' },
    -- MozcIndicator         = { bg = '#3e3e5e', fg = '#ffffff', bold = true },
  },

  -- 候補ナビゲーションキー
  keys = {
    next_candidate = { '<Space>', '<Down>' },
    prev_candidate = { '<Up>' },
  },
})
```

## コマンド

| コマンド          | 説明                                   |
| ----------------- | -------------------------------------- |
| `:MozcInstall`    | `mozc_emacs_helper` をインストール     |
| `:MozcStatus`     | インストール状態を確認                 |
| `:MozcEnable`     | 日本語入力 ON                          |
| `:MozcDisable`    | 日本語入力 OFF                         |
| `:MozcToggle`     | 日本語入力 トグル                      |
| `:MozcDebugOn`    | デバッグログ収集を開始                 |
| `:MozcDebugOff`   | デバッグログ収集を停止                 |
| `:MozcDebugLog`   | 収集したログをバッファに表示           |
| `:MozcDebugClear` | ログをクリア                           |

## キー操作

日本語入力 ON 中のインサートモードでのキー操作:

| キー           | 動作                                                         |
| -------------- | ------------------------------------------------------------ |
| `<Space>`      | 変換 / 次候補（プリエディットが空なら全角スペース挿入）      |
| `<Down>`       | 次候補（変換中）/ カーソル移動（未入力時）                   |
| `<Up>`         | 前候補（変換中）/ カーソル移動（未入力時）                   |
| `<CR>`         | 確定（プリエディットが空なら改行）                           |
| `<BS>`         | 一文字削除                                                   |
| `<C-w>`        | 単語削除（プリエディットが空なら通常の `<C-w>`）             |
| `<Esc>`        | 日本語入力モードを維持したままノーマルモードへ戻る。次にインサートモードに入ると自動復元される |

Fキーにも対応しておりほとんどGUIのIMEと同等の操作が可能になっているはずです。

## ステータスライン

lualine などに組み込めます:

```lua
require('lualine').setup({
  sections = {
    lualine_a = {
      { require('mozc').status },
    },
  },
})
```

戻り値: `"[JP]"` (入力中) / `"[変換]"` (候補選択中) / `""` (OFF)

## ハイライトグループ

| グループ                | デフォルト                     | 用途                            |
| ----------------------- | ------------------------------ | ------------------------------- |
| `MozcCandidate`         | `Normal` から自動生成          | 候補ポップアップの背景          |
| `MozcCandidateSelected` | `Visual`                       | 選択中の候補行                  |
| `MozcCandidateExtend`   | `Normal` fg を 75% に暗く      | 「そのほかの文字種」行          |
| `MozcCandidateDetail`   | `NonText`                      | 詳細テキスト・ステータス行      |
| `MozcPreedit`           | 下線 + `#88aaff`               | プリエディット文字              |
| `MozcPreeditSelected`   | 下線 + 太字 + `#ffcc00`        | 変換中のプリエディット文字      |
| `MozcIndicator`         | `Normal` から 20% コントラスト | IME ON/OFF インジケーター       |

`setup()` の `highlights` で上書きするか、カラースキームで定義してください。

## ライセンス

このプラグインのソースコード (Lua) は [MIT License](./LICENSE) のもとで公開されています。

`:MozcInstall` でダウンロードされる `mozc_emacs_helper` バイナリは [Mozc](https://github.com/google/mozc) プロジェクトのものであり、BSD 3-Clause License が適用されます。詳細は [NOTICE](./NOTICE) を参照してください。

