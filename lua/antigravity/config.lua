local M = {}

M.defaults = {
  backend = {
    cmd = "agy",
    model = "gemini-4-hydrogen-low",
    effort = nil,
    timeout_ms = 15000,
    extra_args = {},
  },
  completion = {
    enabled = true,
    auto_trigger = false,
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
    filetypes = {
      ["*"] = true,
      TelescopePrompt = false,
      ["neo-tree"] = false,
      help = false,
      qf = false,
      gitcommit = false,
    },
  },
  summary = {
    enabled = true,
    max_chars = 1600,
    max_files = 60,
    include_symbols = true,
    max_symbol_files = 12,
    cache_dir = vim.fn.stdpath("cache") .. "/antigravity/summaries",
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
    brain_dirs = {
      vim.fn.expand("~/.gemini/antigravity-cli/brain"),
      vim.fn.expand("~/.gemini/antigravity/brain"),
    },
  },
  ask = {
    enabled = true,
    keymap = "<leader>ia",
    model = nil,
    effort = nil,
    extra_args = {},
    split_width = nil,
    include_diagnostics = true,
    include_scope = true,
    checktime_on_exit = true,
    start_insert = true,
    close_on_exit = true,
  },
}

M.options = vim.deepcopy(M.defaults)

---@param opts? table
---@return table
function M.setup(opts)
  M.options = vim.tbl_deep_extend("force", vim.deepcopy(M.defaults), opts or {})
  return M.options
end

---@return table
function M.get()
  return M.options
end

return M
