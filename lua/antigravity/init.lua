local ask = require("antigravity.ask")
local config = require("antigravity.config")
local completion = require("antigravity.completion")
local context = require("antigravity.context")
local history = require("antigravity.history")
local summary = require("antigravity.summary")

local M = {}

M.config = config.get()

---@param opts? table
function M.setup(opts)
  M.config = config.setup(opts)
  completion.setup()
  ask.setup()
end

M.ask = ask.ask_visual
M.ask_file = ask.ask_file
M.ask_command = ask.ask_command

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
