--- Inline ghost-text renderer for standalone completion mode.
--- Displays the first line with `virt_text_pos = "inline"` and remaining lines as
--- `virt_lines`, supporting local type-ahead trimming and full/word acceptance.

local M = {}

local ns = vim.api.nvim_create_namespace("antigravity_ghost")

---@type { bufnr: integer, row: integer, col: integer, text: string, extmark_id: integer }|nil
local state = nil

--- Return the extmark namespace used for ghost text.
---@return integer
function M.namespace()
  return ns
end

--- Return true when a non-empty suggestion is active (optionally scoped to `bufnr`).
---@param bufnr? integer
---@return boolean
function M.has_suggestion(bufnr)
  if state == nil or state.text == "" then
    return false
  end
  if bufnr and state.bufnr ~= bufnr then
    return false
  end
  return vim.api.nvim_buf_is_valid(state.bufnr)
end

--- Return the internal ghost-text state table (primarily for inspection/tests).
---@return table|nil
function M.get_state()
  return state
end

--- Delete the active ghost-text extmark and reset state.
function M.clear()
  if state ~= nil then
    pcall(vim.api.nvim_buf_del_extmark, state.bufnr, ns, state.extmark_id)
    state = nil
  end
end

--- Render `text` as ghost text anchored at 0-indexed `(row, col)` in `bufnr`.
---@param bufnr integer
---@param row integer 0-indexed
---@param col integer 0-indexed
---@param text string
function M.show(bufnr, row, col, text)
  M.clear()
  if not text or text == "" or not vim.api.nvim_buf_is_valid(bufnr) then
    return
  end
  local line_count = vim.api.nvim_buf_line_count(bufnr)
  if row < 0 or row >= line_count then
    return
  end
  local line = vim.api.nvim_buf_get_lines(bufnr, row, row + 1, false)[1] or ""
  local clamped_col = math.max(0, math.min(col, #line))

  local lines = vim.split(text, "\n", { plain = true })
  local extmark_opts = {
    virt_text = { { lines[1], "Comment" } },
    virt_text_pos = "inline",
  }
  if #lines > 1 then
    local virt_lines = {}
    for i = 2, #lines do
      table.insert(virt_lines, { { lines[i], "Comment" } })
    end
    extmark_opts.virt_lines = virt_lines
  end

  local extmark_id = vim.api.nvim_buf_set_extmark(bufnr, ns, row, clamped_col, extmark_opts)
  state = {
    bufnr = bufnr,
    row = row,
    col = clamped_col,
    text = text,
    extmark_id = extmark_id,
  }
end

--- Trim the active ghost suggestion locally when the user types matching characters.
--- Returns true when the edit matched the suggestion prefix (saving a backend call).
---@param bufnr integer
---@return boolean
function M.try_typeahead(bufnr)
  if not M.has_suggestion(bufnr) then
    return false
  end
  local cursor = vim.api.nvim_win_get_cursor(0)
  local cur_row = cursor[1] - 1
  local cur_col = cursor[2]

  if cur_row ~= state.row or cur_col <= state.col then
    M.clear()
    return false
  end

  local line = vim.api.nvim_buf_get_lines(bufnr, cur_row, cur_row + 1, false)[1] or ""
  local typed = line:sub(state.col + 1, cur_col)
  if typed ~= "" and state.text:sub(1, #typed) == typed then
    local remaining = state.text:sub(#typed + 1)
    if remaining == "" then
      M.clear()
    else
      M.show(bufnr, cur_row, cur_col, remaining)
    end
    return true
  end

  M.clear()
  return false
end

--- Insert `chunk` at 0-indexed `(row, col)` and move the cursor to the end of the inserted text.
---@param bufnr integer
---@param row integer 0-indexed
---@param col integer 0-indexed
---@param chunk string
---@return integer end_row 0-indexed
---@return integer end_col 0-indexed
local function insert_chunk(bufnr, row, col, chunk)
  local line = vim.api.nvim_buf_get_lines(bufnr, row, row + 1, false)[1] or ""
  local clamped_col = math.max(0, math.min(col, #line))
  local lines = vim.split(chunk, "\n", { plain = true })
  vim.api.nvim_buf_set_text(bufnr, row, clamped_col, row, clamped_col, lines)

  local end_row, end_col
  if #lines == 1 then
    end_row = row
    end_col = clamped_col + #lines[1]
  else
    end_row = row + #lines - 1
    end_col = #lines[#lines]
  end
  vim.api.nvim_win_set_cursor(0, { end_row + 1, end_col })
  return end_row, end_col
end

--- Insert the entire active suggestion and clear the ghost extmark.
---@return boolean
function M.accept()
  if not M.has_suggestion() then
    return false
  end
  local s = state
  M.clear()
  insert_chunk(s.bufnr, s.row, s.col, s.text)
  return true
end

--- Extract the next word, punctuation run, or newline+indentation chunk from `text`.
---@param text string
---@return string
local function next_word_chunk(text)
  if text:sub(1, 1) == "\n" then
    return "\n" .. (text:match("^\n([ \t]*)") or "")
  end
  return text:match("^%s*[%w_]+")
    or text:match("^%s*[^%w_%s\n]+")
    or text:match("^[^\n]+")
    or text
end

--- Insert only the next word-sized chunk and keep the remainder displayed as ghost text.
---@return boolean
function M.accept_word()
  if not M.has_suggestion() then
    return false
  end
  local s = state
  local chunk = next_word_chunk(s.text)
  local remaining = s.text:sub(#chunk + 1)

  M.clear()
  local end_row, end_col = insert_chunk(s.bufnr, s.row, s.col, chunk)
  if remaining ~= "" then
    M.show(s.bufnr, end_row, end_col, remaining)
  end
  return true
end

return M
