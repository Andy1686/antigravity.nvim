--- Windowed Fill-in-the-Middle context extraction and prompt assembly.
--- Orders prompt sections static-first (`instructions -> summary -> file/AST -> code`)
--- to maximize server-side prefix caching and minimize token churn.

local config = require("antigravity.config")
local summary = require("antigravity.summary")
local treesitter = require("antigravity.treesitter")

local M = {}

--- Return `bufnr`'s path relative to `root` when inside it, else its basename or `"[No Name]"`.
---@param bufnr integer
---@param root string
---@return string
local function relative_filepath(bufnr, root)
  local name = vim.api.nvim_buf_get_name(bufnr)
  if name == "" then
    return "[No Name]"
  end
  local norm_name = vim.fs.normalize(name)
  local norm_root = vim.fs.normalize(root)
  if norm_root ~= "" and norm_name:sub(1, #norm_root + 1) == (norm_root .. "/") then
    return norm_name:sub(#norm_root + 2)
  end
  return vim.fs.basename(name)
end

--- Slice prefix/suffix windows around `cursor` and enrich with Treesitter context.
--- Falls back to raw top-of-file header lines only when AST imports are empty.
---@param bufnr? integer
---@param cursor? integer[] { row (1-indexed), col (0-indexed) }
---@return table
function M.extract(bufnr, cursor)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  cursor = cursor or vim.api.nvim_win_get_cursor(0)
  local cfg = config.get().completion

  local row = cursor[1]
  local col = cursor[2]
  local total_lines = vim.api.nvim_buf_line_count(bufnr)
  if row < 1 then
    row = 1
  elseif row > total_lines then
    row = total_lines
  end

  local curr_line = vim.api.nvim_buf_get_lines(bufnr, row - 1, row, false)[1] or ""
  if col < 0 then
    col = 0
  elseif col > #curr_line then
    col = #curr_line
  end

  local line_before = curr_line:sub(1, col)
  local line_after = curr_line:sub(col + 1)

  local start_row = math.max(1, row - cfg.max_prefix_lines + 1)
  local prefix_lines = {}
  if start_row <= row - 1 then
    prefix_lines = vim.api.nvim_buf_get_lines(bufnr, start_row - 1, row - 1, false)
  end
  table.insert(prefix_lines, line_before)
  local prefix = table.concat(prefix_lines, "\n")
  if #prefix > cfg.max_prefix_chars then
    prefix = prefix:sub(-cfg.max_prefix_chars)
  end

  local end_row = math.min(total_lines, row + cfg.max_suffix_lines)
  local suffix_lines = { line_after }
  if row + 1 <= end_row then
    local after_lines = vim.api.nvim_buf_get_lines(bufnr, row, end_row, false)
    for _, line in ipairs(after_lines) do
      table.insert(suffix_lines, line)
    end
  end
  local suffix = table.concat(suffix_lines, "\n")
  if #suffix > cfg.max_suffix_chars then
    suffix = suffix:sub(1, cfg.max_suffix_chars)
  end

  local imports = ""
  local symbols = ""
  local scopes = ""
  local ts_available = false
  if cfg.treesitter and cfg.treesitter.enabled then
    local ts = treesitter.extract_buffer_context(
      bufnr,
      row - 1,
      col,
      start_row - 1,
      end_row - 1,
      cfg.treesitter
    )
    ts_available = ts.available
    imports = ts.imports
    symbols = ts.symbols
    scopes = ts.scopes
  end

  -- Use raw top-of-file lines only as a fallback so imports are not duplicated.
  local header = ""
  if imports == "" and start_row > 1 and cfg.header_lines > 0 then
    local header_end = math.min(cfg.header_lines, start_row - 1)
    if header_end >= 1 then
      local header_lines = vim.api.nvim_buf_get_lines(bufnr, 0, header_end, false)
      header = table.concat(header_lines, "\n")
    end
  end

  local root = summary.get_root(bufnr)
  local filepath = relative_filepath(bufnr, root)
  local filetype = vim.bo[bufnr].filetype or ""
  -- Hash the path and tight cursor neighborhood for fast repeat-context LRU hits.
  local cache_key = vim.fn.sha256(filepath .. "\0" .. prefix:sub(-200) .. "\0" .. suffix:sub(1, 120))

  return {
    root = root,
    filepath = filepath,
    filetype = filetype,
    header = header,
    imports = imports,
    symbols = symbols,
    scopes = scopes,
    ts_available = ts_available,
    prefix = prefix,
    suffix = suffix,
    line_before = line_before,
    line_after = line_after,
    row = row - 1,
    col = col,
    cache_key = cache_key,
  }
end

--- Assemble the completion prompt in static-first order for prefix caching.
--- Returns the prompt string and an approximate token count (`ceil(chars / 4)`).
---@param ctx table
---@param project_summary? string
---@return string prompt
---@return integer approx_tokens
function M.build_prompt(ctx, project_summary)
  local cfg = config.get().completion
  local sections = {
    table.concat({
      "You are an inline code completion engine.",
      "DO NOT call any tools.",
      "DO NOT explain anything.",
      "DO NOT wrap output in markdown code fences.",
      string.format("Output ONLY the exact raw code to insert at <CURSOR> (at most %d lines).", cfg.max_completion_lines),
      "Preserve indentation properly. If no confident continuation exists, output exactly NO_COMPLETION.",
    }, "\n"),
  }

  if project_summary and project_summary ~= "" then
    table.insert(sections, "<PROJECT_SUMMARY>\n" .. project_summary .. "\n</PROJECT_SUMMARY>")
  end

  local file_meta = string.format("File: %s | Language: %s", ctx.filepath, ctx.filetype)
  if ctx.imports and ctx.imports ~= "" then
    table.insert(sections, file_meta .. "\n<IMPORTS>\n" .. ctx.imports .. "\n</IMPORTS>")
  elseif ctx.header and ctx.header ~= "" then
    table.insert(sections, file_meta .. "\n<FILE_HEADER>\n" .. ctx.header .. "\n</FILE_HEADER>")
  else
    table.insert(sections, file_meta)
  end

  if ctx.symbols and ctx.symbols ~= "" then
    table.insert(sections, "<FILE_SYMBOLS>\n" .. ctx.symbols .. "\n</FILE_SYMBOLS>")
  end

  if ctx.scopes and ctx.scopes ~= "" then
    table.insert(sections, "<ENCLOSING_SCOPE>\n" .. ctx.scopes .. "\n</ENCLOSING_SCOPE>")
  end

  table.insert(sections, "<CODE>\n" .. ctx.prefix .. "<CURSOR>" .. ctx.suffix .. "\n</CODE>")

  local prompt = table.concat(sections, "\n\n")
  return prompt, math.ceil(#prompt / 4)
end

--- Open a scratch Markdown split displaying the exact prompt built for `bufnr` (0 tokens).
---@param bufnr? integer
---@return integer
function M.show(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  local ctx = M.extract(bufnr)
  local proj_summary = summary.get(bufnr)
  local prompt, approx_tokens = M.build_prompt(ctx, proj_summary)

  local lines = {
    string.format("<!-- treesitter: %s -->", ctx.ts_available and "active" or "fallback"),
    string.format("<!-- approx tokens: %d (%d chars) -->", approx_tokens, #prompt),
    "",
  }
  for _, line in ipairs(vim.split(prompt, "\n", { plain = true })) do
    table.insert(lines, line)
  end

  vim.cmd("botright split")
  local scratch = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_win_set_buf(0, scratch)
  vim.api.nvim_buf_set_lines(scratch, 0, -1, false, lines)
  vim.bo[scratch].buftype = "nofile"
  vim.bo[scratch].bufhidden = "wipe"
  vim.bo[scratch].swapfile = false
  vim.bo[scratch].filetype = "markdown"
  vim.bo[scratch].modifiable = false
  return scratch
end

return M
