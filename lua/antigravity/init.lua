--- Public entrypoint for antigravity.nvim.
--- Configures all submodules and re-exports the plugin's user-facing Lua API.

local ask = require("antigravity.ask")
local config = require("antigravity.config")
local completion = require("antigravity.completion")
local context = require("antigravity.context")
local history = require("antigravity.history")
local summary = require("antigravity.summary")

local M = {}

--- Active configuration table (kept in sync by `M.setup`).
M.config = config.get()

--- Merge user options with defaults and register autocmds and keymaps.
---@param opts? table
function M.setup(opts)
  M.config = config.setup(opts)
  completion.setup()
  ask.setup()
end

-- Interactive prompt split (`<leader>ia` / `:AntigravityAsk`).
M.ask = ask.ask_visual
M.ask_file = ask.ask_file
M.ask_command = ask.ask_command

-- Inline completion controls and inspection helpers.
M.trigger = completion.trigger
M.accept = completion.accept
M.accept_word = completion.accept_word
M.dismiss = completion.dismiss
M.toggle = completion.toggle
M.refresh_summary = summary.refresh
M.show_summary = summary.show
M.show_context = context.show
M.history = history.open
M.stats = completion.get_stats

return M
