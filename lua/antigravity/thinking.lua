--- Virtual ghost-line renderer for model `thinking` text.
--- Displays wrapped lines above the cursor row (`virt_lines_above = true`) and
--- clears them automatically on the first actual cursor movement or buffer leave.

local config = require("antigravity.config")

local M = {}

local ns = vim.api.nvim_create_namespace("antigravity_thinking")
local augroup_name = "AntigravityThinking"

---@type { bufnr: integer, row: integer, extmark_id: integer, init_row: integer, init_col: integer, text: string }|nil
local state = nil

--- Return the extmark namespace used for thinking ghost lines.
---@return integer
function M.namespace()
  return ns
end

--- Return true when thinking ghost lines are currently displayed.
---@return boolean
function M.is_active()
  return state ~= nil
end

--- Return the active thinking state table (primarily for inspection/tests).
---@return table|nil
function M.get_state()
  return state
end

--- Remove the active thinking extmark and clear its dismissal autocmds.
function M.clear()
  vim.api.nvim_create_augroup(augroup_name, { clear = true })
  if state ~= nil then
    if vim.api.nvim_buf_is_valid(state.bufnr) then
      pcall(vim.api.nvim_buf_del_extmark, state.bufnr, ns, state.extmark_id)
    end
    state = nil
  end
end

--- Trim blank edges, word-wrap `text` to `max_width`, and cap at `max_lines`.
--- Appends `"…"` to the final line when content is truncated.
---@param text string
---@param max_width integer
---@param max_lines integer
---@return string[]
function M.wrap_lines(text, max_width, max_lines)
  if not text or text == "" or max_lines <= 0 then
    return {}
  end
  max_width = math.max(10, max_width or 80)

  local raw_lines = vim.split(text:gsub("\r\n", "\n"), "\n", { plain = true })
  while #raw_lines > 0 and vim.trim(raw_lines[1]) == "" do
    table.remove(raw_lines, 1)
  end
  while #raw_lines > 0 and vim.trim(raw_lines[#raw_lines]) == "" do
    table.remove(raw_lines)
  end
  if #raw_lines == 0 then
    return {}
  end

  local wrapped = {}
  local truncated = false

  for _, raw in ipairs(raw_lines) do
    local line = vim.trim(raw)
    if line == "" then
      if #wrapped >= max_lines then
        truncated = true
        break
      end
      table.insert(wrapped, "")
    else
      while #line > max_width do
        if #wrapped >= max_lines then
          truncated = true
          break
        end
        local cut = line:sub(1, max_width):match("^.*()%s+")
        if cut and cut > 1 then
          table.insert(wrapped, vim.trim(line:sub(1, cut - 1)))
          line = vim.trim(line:sub(cut))
        else
          table.insert(wrapped, line:sub(1, max_width))
          line = vim.trim(line:sub(max_width + 1))
        end
      end
      if truncated then
        break
      end
      if line ~= "" then
        if #wrapped >= max_lines then
          truncated = true
          break
        end
        table.insert(wrapped, line)
      end
    end
  end

  if truncated and #wrapped > 0 then
    local last = wrapped[#wrapped]
    if last:sub(-3) ~= "…" then
      wrapped[#wrapped] = last .. "…"
    end
  end

  return wrapped
end

--- Display `text` as virtual ghost lines directly above 0-indexed `row` in `bufnr`.
--- Clears automatically on `BufLeave` or the first real cursor move away from `(init_row, init_col)`.
---@param bufnr integer
---@param row integer 0-indexed
---@param text string
function M.show(bufnr, row, text)
  local cfg = config.get().completion and config.get().completion.thinking
  if not cfg or not cfg.enabled then
    return
  end
  if not text or vim.trim(text) == "" then
    return
  end
  if not vim.api.nvim_buf_is_valid(bufnr) then
    return
  end
  local line_count = vim.api.nvim_buf_line_count(bufnr)
  if line_count == 0 then
    return
  end

  M.clear()

  local clamped_row = math.max(0, math.min(row or 0, line_count - 1))
  local win_width = 80
  local ok_w, w = pcall(vim.api.nvim_win_get_width, 0)
  if ok_w and type(w) == "number" then
    win_width = w
  end
  local eff_width = math.min(cfg.max_width or 80, math.max(20, win_width - 10))
  local lines = M.wrap_lines(text, eff_width, cfg.max_lines or 6)
  if #lines == 0 then
    return
  end

  local prefix = cfg.prefix or "💭 "
  local cont_prefix = cfg.continuation_prefix or "   "
  local hl_group = cfg.hl_group or "Comment"

  local virt_lines = {}
  for i, line in ipairs(lines) do
    local p = (i == 1) and prefix or cont_prefix
    table.insert(virt_lines, { { p .. line, hl_group } })
  end

  local extmark_id = vim.api.nvim_buf_set_extmark(bufnr, ns, clamped_row, 0, {
    virt_lines = virt_lines,
    virt_lines_above = true,
  })

  -- Record the cursor position so synthetic redraw events at the same spot do not dismiss it.
  local cursor = vim.api.nvim_win_get_cursor(0)
  state = {
    bufnr = bufnr,
    row = clamped_row,
    extmark_id = extmark_id,
    init_row = cursor[1],
    init_col = cursor[2],
    text = text,
  }

  local group = vim.api.nvim_create_augroup(augroup_name, { clear = true })
  vim.api.nvim_create_autocmd("BufLeave", {
    group = group,
    callback = function()
      M.clear()
    end,
  })
  vim.api.nvim_create_autocmd({ "CursorMoved", "CursorMovedI" }, {
    group = group,
    callback = function()
      if not state then
        return
      end
      if vim.api.nvim_get_current_buf() ~= state.bufnr then
        M.clear()
        return
      end
      local cur = vim.api.nvim_win_get_cursor(0)
      if cur[1] ~= state.init_row or cur[2] ~= state.init_col then
        M.clear()
      end
    end,
  })
end

return M
