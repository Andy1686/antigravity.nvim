--- Centralized default and active configuration for antigravity.nvim.

local M = {}

--- Default options merged with user overrides passed to `setup()`.
M.defaults = {
  -- CLI backend settings used by headless completion and summary refresh calls.
  backend = {
    cmd = "agy", -- Executable name or absolute path to the Antigravity CLI.
    model = "gemini-4-hydrogen-low", -- Fast Gemini 4 tier for low-latency completions; see `agy models`.
    effort = nil, -- Optional `--effort` override; nil omits the flag (tier is encoded in `model`).
    timeout_ms = 15000, -- Process timeout in milliseconds for headless `agy` calls.
    extra_args = {}, -- Additional CLI flags appended before `-p=<prompt>`.
  },
  -- Inline completion windowing, caching, triggers, and UI feedback.
  completion = {
    enabled = true, -- Master switch toggled by `:AntigravityToggle`.
    auto_trigger = false, -- Keep false to trigger explicitly and avoid burning quota while typing.
    notify = true, -- Show `vim.notify` status updates on manual triggers and backend requests.
    debounce_ms = 750, -- Idle typing delay (ms) before an auto-trigger fires.
    cooldown_ms = 2000, -- Minimum interval (ms) between consecutive auto-triggered requests.
    max_prefix_lines = 60, -- Maximum lines included before the cursor.
    max_prefix_chars = 2500, -- Hard character cap for the prefix window (trimmed from start).
    max_suffix_lines = 20, -- Maximum lines included after the cursor.
    max_suffix_chars = 800, -- Hard character cap for the suffix window (trimmed from end).
    header_lines = 20, -- Top-of-file lines used as fallback when Treesitter finds no imports.
    max_completion_lines = 5, -- Cap returned suggestions to keep completions concise.
    cache_size = 64, -- Maximum entries stored in the in-memory LRU completion cache.
    -- Braille spinner displayed in the signcolumn/statuscolumn while `agy` is running.
    spinner = {
      enabled = true,
      frames = { "⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏" },
      interval_ms = 80, -- Animation frame interval in milliseconds.
      hl_group = "DiagnosticInfo",
      priority = 1000, -- High priority so the spinner stays visible over git/diagnostic signs.
    },
    -- Virtual ghost lines rendered above the cursor row when `agy` returns thinking text.
    thinking = {
      enabled = true,
      max_lines = 6, -- Maximum wrapped virtual lines shown above the cursor.
      max_width = 80, -- Maximum line width before wrapping (also bounded by window width).
      prefix = "💭 ", -- Prefix shown on the first virtual line.
      continuation_prefix = "   ", -- Indentation prefix for wrapped/subsequent virtual lines.
      hl_group = "Comment",
    },
    -- Built-in Treesitter context extraction (gracefully skipped when no parser exists).
    treesitter = {
      enabled = true,
      max_scope_depth = 4, -- Maximum enclosing scope levels (outermost to innermost).
      max_scope_chars = 500, -- Character budget for enclosing scope signatures.
      max_import_chars = 800, -- Character budget for AST import statements above the prefix window.
      max_symbols = 25, -- Maximum out-of-window file symbols included in the prompt.
      max_symbol_chars = 900, -- Character budget for out-of-window file symbols.
      skip_in_comments = false, -- When true, auto-trigger skips cursor positions inside comments.
      skip_in_strings = false, -- When true, auto-trigger skips cursor positions inside strings.
    },
    -- Per-filetype allowlist; `["*"]` acts as the fallback for unlisted filetypes.
    filetypes = {
      ["*"] = true,
      TelescopePrompt = false,
      ["neo-tree"] = false,
      help = false,
      qf = false,
      gitcommit = false,
    },
  },
  -- Frozen, disk-cached project summary included in the static prompt prefix.
  summary = {
    enabled = true,
    max_chars = 1600, -- Hard character cap (~400 tokens) for the cached summary file.
    max_files = 60, -- Maximum file paths listed under `## Files`.
    include_symbols = true, -- Append deterministic Treesitter symbol outlines under `## Key Symbols`.
    max_symbol_files = 12, -- Maximum files scanned for symbol outlines (files > 32KB are skipped).
    cache_dir = vim.fn.stdpath("cache") .. "/antigravity/summaries",
  },
  -- Standalone Insert-mode keymaps. Set `keymaps = false` when delegating to `blink.cmp`.
  keymaps = {
    trigger = "<C-Space>", -- Also bound to `<C-@>` for terminals that send NUL on Ctrl+Space.
    accept = "<Tab>",
    accept_word = "<C-Right>",
    dismiss = "<C-e>",
  },
  -- Saved `agy` conversation browser (`:AntigravityHistory`).
  history = {
    limit = 50, -- Maximum conversations requested from `agy conversations list`.
    sort = "age", -- CLI sort order (`age` or `size`); parsed rows are still sorted newest-first.
    brain_dirs = { -- Candidate roots searched for `<id>/.system_generated/logs/transcript*.jsonl`.
      vim.fn.expand("~/.gemini/antigravity-cli/brain"),
      vim.fn.expand("~/.gemini/antigravity/brain"),
    },
  },
  -- Interactive split prompt (`<leader>ia` / `:AntigravityAsk`), kept separate from `keymaps`
  -- so setting `keymaps = false` for `blink.cmp` does not disable `<leader>ia`.
  ask = {
    enabled = true,
    keymap = "<leader>ia", -- Mapped in Normal (whole file) and Visual (selection) modes.
    model = nil, -- nil uses `agy`'s default interactive model.
    effort = nil, -- Optional `--effort` override for interactive sessions.
    extra_args = {}, -- Additional flags passed before `--prompt-interactive=<prompt>`.
    split_width = nil, -- nil = default split, 0<w<1 = ratio of columns, >=1 = exact columns.
    include_diagnostics = true, -- Include LSP diagnostics overlapping the selection or whole file.
    include_scope = true, -- Include Treesitter enclosing scope breadcrumb for selections.
    checktime_on_exit = true, -- Reload buffers modified on disk by `agy` when the split exits.
    start_insert = true, -- Enter Terminal-mode automatically when the split opens.
    close_on_exit = true, -- Close the split window automatically when `agy` exits with code 0.
    -- Prompt input UI opened by `<leader>ia` / `:AntigravityAsk` (without inline args).
    input = {
      style = "textarea", -- "textarea" (multi-line float via Snacks.win / nvim_open_win) or "ui_input".
      width = 72, -- Integer columns or 0<w<1 ratio of editor columns.
      height = 8, -- Integer lines or 0<h<1 ratio of editor lines.
      border = "rounded", -- Floating window border style.
      backdrop = false, -- Keep false so selected code behind the prompt stays readable.
    },
  },
}

--- Current active configuration table.
M.options = vim.deepcopy(M.defaults)

--- Deep-merge user options over a fresh copy of `M.defaults`.
---@param opts? table
---@return table
function M.setup(opts)
  M.options = vim.tbl_deep_extend("force", vim.deepcopy(M.defaults), opts or {})
  return M.options
end

--- Return the active configuration table.
---@return table
function M.get()
  return M.options
end

return M
