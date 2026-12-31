# antigravity.nvim

A lightweight Neovim plugin for disciplined, token-conscious inline completions powered by the Antigravity CLI (`agy`).

## Features

- [x] "Tab" style completion / suggestion
- [x] Prompt with selected zone as context

## Prerequisites

- Neovim 0.10+ (tested on v0.12.6)
- Antigravity CLI (`agy`) installed and authenticated (`agy login`)

## Quick test

Try it straight from the repository directory:

```bash
nvim --cmd "set rtp+=."
```

## Installation

With [lazy.nvim](https://github.com/folke/lazy.nvim):

```lua
{
  "Andy1686/antigravity.nvim",
  opts = {
    backend = {
      cmd = "agy",
      model = "gemini-4-hydrogen-low", -- fast default; see `agy models` (e.g. `gemini-helium-low`)
      effort = nil,
      timeout_ms = 15000,
    },
    completion = {
      enabled = true,
      auto_trigger = false, -- manual trigger by default to save tokens
      notify = true,
      debounce_ms = 750,
      cooldown_ms = 2000,
      max_prefix_lines = 60,
      max_prefix_chars = 2500,
      max_suffix_lines = 20,
      max_suffix_chars = 800,
      header_lines = 20,
      max_completion_lines = 5,
      cache_size = 64,
      spinner = {
        enabled = true,
        frames = { "⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏" },
        interval_ms = 80,
        hl_group = "DiagnosticInfo",
        priority = 1000,
      },
      thinking = {
        enabled = true,
        max_lines = 6,
        max_width = 80,
        prefix = "💭 ",
        continuation_prefix = "   ",
        hl_group = "Comment",
      },
      treesitter = {
        enabled = true,
        max_scope_depth = 4,
        max_scope_chars = 500,
        max_import_chars = 800,
        max_symbols = 25,
        max_symbol_chars = 900,
        skip_in_comments = false,
        skip_in_strings = false,
      },
    },
    summary = {
      enabled = true,
      max_chars = 1600,
      max_files = 60,
      include_symbols = true,
      max_symbol_files = 12,
    },
    keymaps = {
      trigger = "<C-Space>",
      accept = "<Tab>",
      accept_word = "<C-Right>",
      dismiss = "<C-e>",
    },
    history = {
      limit = 50,
      sort = "age",
    },
    ask = {
      enabled = true,
      keymap = "<leader>ia", -- normal (whole file) & visual (selection); stays active even when keymaps = false
      model = nil, -- nil uses agy's default interactive model
      effort = nil,
      extra_args = {},
      split_width = nil, -- e.g. 0.4 (40%) or 80 (columns)
      include_diagnostics = true,
      include_scope = true,
      checktime_on_exit = true,
      start_insert = true,
      close_on_exit = true,
      input = {
        style = "textarea", -- "textarea" (multi-line float via Snacks.win / nvim_open_win) or "ui_input"
        width = 72,
        height = 8,
        border = "rounded",
        backdrop = false,
      },
    },
  },
}
```

## blink.cmp integration

To let `blink.cmp` own `<C-Space>`, `<Tab>`, `<C-e>`, and `ghost_text` without keymap conflicts, disable standalone keymaps in `antigravity.nvim`:

```lua
{
  "Andy1686/antigravity.nvim",
  opts = {
    keymaps = false,
  },
}
```

Then register `antigravity.blink` as a `blink.cmp` source:

```lua
opts = {
  keymap = {
    preset = "default",
    -- Explicitly query Antigravity even when the LSP menu is already open
    ["<M-Space>"] = {
      function(cmp)
        return cmp.show({ providers = { "antigravity" } })
      end,
    },
  },
  sources = {
    default = { "lsp", "path", "snippets", "buffer", "antigravity" },
    providers = {
      antigravity = {
        name = "Antigravity",
        module = "antigravity.blink",
        async = true,
        timeout_ms = 15000,
        score_offset = 25,
        opts = {
          manual_only = true, -- typing only checks the 0-token cache; manual triggers call agy
        },
      },
    },
  },
}
```

## Commands

- `:AntigravityTrigger` — manually trigger an inline completion request.
- `:AntigravityToggle` — enable/disable inline completions.
- `:AntigravitySummaryShow` — inspect the frozen cached project summary and its approximate token count.
- `:AntigravityContextShow` — inspect the exact prompt and Treesitter context built for the cursor position (0 tokens).
- `:AntigravitySummaryRefresh` — rebuild the deterministic 0-token project summary.
- `:AntigravitySummaryRefresh!` — compress the project summary using one `agy` call.
- `:AntigravityStats` — show session stats (requests, cache hits, type-ahead hits, cancelled, errors, approximate tokens).
- `:AntigravityHistory` — view saved `agy` conversation history (opens directly if there is one, or uses `Snacks.picker` with preview if there are multiple; falls back to `vim.ui.select`).
- `:AntigravityAsk [prompt]` (range-enabled) — prompt `agy` in a vertical split on the right with the selected lines or, without a range, the current file link only (also bound to `<leader>ia` in Normal mode for the whole file and Visual mode for the selection, even when `keymaps = false` for `blink.cmp`). Opens a multi-line floating textarea (`<C-s>` / `<M-CR>` / Normal `<CR>` to submit, Insert `<CR>` for newline, Normal `q` / `<Esc>` to cancel; set `ask.input.style = "ui_input"` to use `vim.ui.input`).

## Token-saving design

1. **Manual trigger by default** (`<C-Space>` in Insert mode—also mapped to `<C-@>` for terminal compatibility—to request, `<Tab>` to accept, `<C-Right>` word-by-word, `<C-e>` to dismiss; remap `keymaps.trigger` if another completion plugin already binds `<C-Space>`). Optional `auto_trigger = true` adds debounce, cooldown, popup/delete suppression, and immediate in-flight cancellation.
2. **Treesitter-aware windowed context** — parses the buffer once via Neovim's built-in `vim.treesitter` (with automatic fallback when no parser is installed) to send AST-accurate imports, out-of-window file symbols, and enclosing scope signatures without line numbers or duplicate bodies.
3. **Frozen, disk-cached project summary** — generated deterministically (0 tokens) with optional Treesitter key symbols and no timestamps so bytes stay identical across calls.
4. **Prefix-cache-friendly prompt ordering** — static instructions first, frozen project summary second, file metadata/imports/symbols/enclosing scope next, changing cursor window last.
5. **Type-ahead & LRU cache** — typing matching ghost characters trims the suggestion locally with zero requests, and repeated cursor contexts hit the in-memory LRU cache.
