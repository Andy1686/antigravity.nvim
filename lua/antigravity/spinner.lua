--- Animated Braille spinner rendered in the signcolumn/statuscolumn while `agy` is running.
--- Uses monotonic tokens so a finishing stale request never stops a newer request's spinner.

local config = require("antigravity.config")

local M = {}

local ns = vim.api.nvim_create_namespace("antigravity_spinner")
local DEFAULT_FRAMES = { "⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏" }

-- Monotonic id incremented on each `M.start()` call for token isolation.
local active_id = 0

---@type { id: integer, bufnr: integer, row: integer, extmark_id: integer, frame_idx: integer, timer: any }|nil
local state = nil

--- Return the extmark namespace used for the signcolumn spinner.
---@return integer
function M.namespace()
  return ns
end

--- Return true when a spinner animation is currently active.
---@return boolean
function M.is_active()
  return state ~= nil
end

--- Stop the active spinner and remove its extmark.
--- When `token` is provided, only stops the spinner if it matches that token.
---@param token? integer
function M.stop(token)
  if not state then
    return
  end
  if token ~= nil and state.id ~= token then
    return
  end
  local s = state
  state = nil
  if s.timer then
    pcall(function()
      s.timer:stop()
      s.timer:close()
    end)
  end
  if vim.api.nvim_buf_is_valid(s.bufnr) then
    pcall(vim.api.nvim_buf_del_extmark, s.bufnr, ns, s.extmark_id)
  end
end

--- Start animating the spinner on 0-indexed `row` of `bufnr`.
--- Returns a token to pass to `M.stop(token)`, or nil when disabled/invalid.
---@param bufnr integer
---@param row integer 0-indexed
---@return integer|nil
function M.start(bufnr, row)
  local cfg = config.get().completion and config.get().completion.spinner
  if not cfg or not cfg.enabled then
    return nil
  end
  if not vim.api.nvim_buf_is_valid(bufnr) then
    return nil
  end
  local line_count = vim.api.nvim_buf_line_count(bufnr)
  if line_count == 0 then
    return nil
  end

  local frames = (type(cfg.frames) == "table" and #cfg.frames > 0) and cfg.frames or DEFAULT_FRAMES
  local hl_group = cfg.hl_group or "DiagnosticInfo"
  local priority = cfg.priority or 1000
  local interval_ms = math.max(16, cfg.interval_ms or 80)

  M.stop()

  local clamped_row = math.max(0, math.min(row or 0, line_count - 1))
  active_id = active_id + 1
  local my_id = active_id

  local extmark_id = vim.api.nvim_buf_set_extmark(bufnr, ns, clamped_row, 0, {
    sign_text = frames[1],
    sign_hl_group = hl_group,
    priority = priority,
  })

  local timer = vim.uv.new_timer()
  state = {
    id = my_id,
    bufnr = bufnr,
    row = clamped_row,
    extmark_id = extmark_id,
    frame_idx = 1,
    timer = timer,
  }

  if timer then
    timer:start(interval_ms, interval_ms, function()
      vim.schedule(function()
        if not state or state.id ~= my_id then
          return
        end
        if not vim.api.nvim_buf_is_valid(state.bufnr) then
          M.stop(my_id)
          return
        end
        if state.row >= vim.api.nvim_buf_line_count(state.bufnr) then
          M.stop(my_id)
          return
        end
        state.frame_idx = (state.frame_idx % #frames) + 1
        -- Update the existing extmark in place via `id` instead of deleting/recreating.
        local ok, id = pcall(vim.api.nvim_buf_set_extmark, state.bufnr, ns, state.row, 0, {
          id = state.extmark_id,
          sign_text = frames[state.frame_idx],
          sign_hl_group = hl_group,
          priority = priority,
        })
        if ok and id then
          state.extmark_id = id
        end
      end)
    end)
  end

  return my_id
end

return M
