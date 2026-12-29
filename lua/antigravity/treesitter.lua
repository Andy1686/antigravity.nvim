--- Language-agnostic Treesitter helpers for AST-aware completion and ask context.
--- Extracts imports, out-of-window symbol signatures, enclosing scopes, and comment/string
--- cursor flags, degrading gracefully whenever a parser is not installed.

local M = {}

-- AST node types treated as enclosing scopes and extractable symbol declarations.
local SCOPE_TYPES = {
  function_declaration = true,
  function_definition = true,
  function_item = true,
  local_function = true,
  method_declaration = true,
  method_definition = true,
  arrow_function = true,
  function_expression = true,
  class_declaration = true,
  class_definition = true,
  struct_item = true,
  struct_specifier = true,
  enum_item = true,
  enum_specifier = true,
  trait_item = true,
  impl_item = true,
  interface_declaration = true,
  type_alias_declaration = true,
  type_declaration = true,
  module = true,
  namespace_definition = true,
  mod_item = true,
}

-- AST node types representing imports/includes across common languages.
local IMPORT_TYPES = {
  import_statement = true,
  import_from_statement = true,
  import_declaration = true,
  use_declaration = true,
  preproc_include = true,
  using_directive = true,
  namespace_use_declaration = true,
  extern_crate_declaration = true,
}

-- Container body nodes inspected one level deep for methods/members inside classes or impls.
local CONTAINER_BODY_TYPES = {
  block = true,
  class_body = true,
  declaration_list = true,
  field_declaration_list = true,
  statement_block = true,
  body = true,
}

--- Resolve the Treesitter parser language name for `bufnr`'s filetype.
---@param bufnr integer
---@return string|nil
local function get_lang_for_buf(bufnr)
  local ft = vim.bo[bufnr].filetype
  if not ft or ft == "" then
    return nil
  end
  local ok, lang = pcall(vim.treesitter.language.get_lang, ft)
  if ok and lang and lang ~= "" then
    return lang
  end
  return nil
end

--- Safely parse `bufnr` once and return its syntax tree root, or nil if unavailable.
---@param bufnr integer
---@return TSNode|nil
local function get_root(bufnr)
  local lang = get_lang_for_buf(bufnr)
  if not lang then
    return nil
  end
  local ok_parser, parser = pcall(vim.treesitter.get_parser, bufnr, lang)
  if not ok_parser or not parser then
    return nil
  end
  local ok_parse, trees = pcall(function()
    return parser:parse()
  end)
  if not ok_parse or not trees or not trees[1] then
    return nil
  end
  return trees[1]:root()
end

--- Truncate `text` to at most `max_chars` bytes.
---@param text string
---@param max_chars integer
---@return string
local function cap_text(text, max_chars)
  if #text <= max_chars then
    return text
  end
  return text:sub(1, max_chars)
end

--- Extract the trimmed first non-empty line of `node` (capped at 160 chars).
--- Omits bodies and line numbers so signatures stay compact and prefix-cache stable.
---@param node TSNode
---@param source integer|string
---@return string|nil
local function signature_line(node, source)
  local ok, text = pcall(vim.treesitter.get_node_text, node, source)
  if not ok or not text or text == "" then
    return nil
  end
  for _, line in ipairs(vim.split(text:gsub("\r\n", "\n"), "\n", { plain = true })) do
    local trimmed = vim.trim(line)
    if trimmed ~= "" then
      return cap_text(trimmed, 160)
    end
  end
  return nil
end

--- Detect top-level Lua `require(...)` statements (not covered by `IMPORT_TYPES`).
---@param node TSNode
---@param source integer|string
---@return boolean
local function is_lua_require(node, source)
  local ntype = node:type()
  if ntype ~= "variable_declaration" and ntype ~= "assignment_statement" and ntype ~= "function_call" then
    return false
  end
  local ok, text = pcall(vim.treesitter.get_node_text, node, source)
  if not ok or not text then
    return false
  end
  return text:find("require%s*[%(%'%\"]") ~= nil
end

--- Walk up to 4 ancestors of `node` to detect comment or string contexts.
---@param node TSNode|nil
---@return boolean in_comment
---@return boolean in_string
---@return string|nil node_type
local function flags_from_node(node)
  if not node then
    return false, false, nil
  end
  local in_comment = false
  local in_string = false
  local node_type = node:type()
  local cur = node
  for _ = 1, 4 do
    if not cur then
      break
    end
    local ntype = cur:type()
    if ntype:find("comment", 1, true) then
      in_comment = true
    end
    if ntype:find("string", 1, true) then
      in_string = true
    end
    cur = cur:parent()
  end
  return in_comment, in_string, node_type
end

--- Fetch the smallest AST node at 0-indexed `(row, col)`.
--- Retries at `col - 1` when the cursor sits at end-of-line on the root node.
---@param bufnr integer
---@param row integer 0-indexed
---@param col integer 0-indexed
---@param root? TSNode
---@return TSNode|nil
local function get_node_at_pos(bufnr, row, col, root)
  local line_count = vim.api.nvim_buf_line_count(bufnr)
  if line_count == 0 then
    return nil
  end
  local r = math.max(0, math.min(row, line_count - 1))
  local line = vim.api.nvim_buf_get_lines(bufnr, r, r + 1, false)[1] or ""
  local c = math.max(0, math.min(col, #line))

  local ok, node = pcall(vim.treesitter.get_node, { bufnr = bufnr, pos = { r, c } })
  if not ok then
    return nil
  end
  if (not node or (root and node == root)) and c > 0 then
    local ok_prev, prev = pcall(vim.treesitter.get_node, { bufnr = bufnr, pos = { r, c - 1 } })
    if ok_prev and prev then
      node = prev
    end
  end
  return node
end

--- Join `lines` with newlines without exceeding `max_chars` total bytes.
---@param lines string[]
---@param max_chars integer
---@return string
local function join_capped(lines, max_chars)
  if #lines == 0 or max_chars <= 0 then
    return ""
  end
  local out = {}
  local total = 0
  for _, line in ipairs(lines) do
    local add = (#out == 0) and #line or (#line + 1)
    if total + add > max_chars then
      break
    end
    table.insert(out, line)
    total = total + add
  end
  return table.concat(out, "\n")
end

--- Collect top-level and 1-level nested declaration signatures under `root`.
--- Optionally filters nodes with `filter_fn` (e.g., to skip symbols already in view).
---@param root TSNode
---@param source integer|string
---@param max_symbols integer
---@param max_chars integer
---@param filter_fn? fun(node: TSNode): boolean
---@return string[]
local function collect_symbols(root, source, max_symbols, max_chars, filter_fn)
  local out = {}
  local total = 0

  local function push(sig, indent)
    if not sig or sig == "" or #out >= max_symbols then
      return false
    end
    local line = indent .. sig
    local add = (#out == 0) and #line or (#line + 1)
    if total + add > max_chars then
      return false
    end
    table.insert(out, line)
    total = total + add
    return true
  end

  for child in root:iter_children() do
    if #out >= max_symbols then
      break
    end
    local ctype = child:type()
    if SCOPE_TYPES[ctype] then
      if not filter_fn or filter_fn(child) then
        if not push(signature_line(child, source), "") then
          break
        end
      end
      for sub in child:iter_children() do
        if #out >= max_symbols then
          break
        end
        if CONTAINER_BODY_TYPES[sub:type()] then
          for member in sub:iter_children() do
            if #out >= max_symbols then
              break
            end
            if SCOPE_TYPES[member:type()] then
              if not filter_fn or filter_fn(member) then
                if not push(signature_line(member, source), "  ") then
                  break
                end
              end
            end
          end
        end
      end
    end
  end

  return out
end

--- Report whether 0-indexed `(row, col)` in `bufnr` falls inside a comment or string.
---@param bufnr integer
---@param row integer 0-indexed
---@param col integer 0-indexed
---@return { in_comment: boolean, in_string: boolean, node_type: string|nil }
function M.cursor_flags(bufnr, row, col)
  local root = get_root(bufnr)
  if not root then
    return { in_comment = false, in_string = false, node_type = nil }
  end
  local node = get_node_at_pos(bufnr, row, col, root)
  local in_comment, in_string, node_type = flags_from_node(node)
  return {
    in_comment = in_comment,
    in_string = in_string,
    node_type = node_type,
  }
end

--- Walk upward from `(row, col)` collecting up to `max_scope_depth` enclosing scopes,
--- returned outermost-to-innermost as deduplicated signature lines.
---@param root TSNode
---@param bufnr integer
---@param row integer 0-indexed
---@param col integer 0-indexed
---@param opts? table
---@return string[] scope_lines
---@return TSNode|nil node
local function collect_enclosing_scopes(root, bufnr, row, col, opts)
  opts = opts or {}
  local max_scope_depth = opts.max_scope_depth or 4
  local max_scope_chars = opts.max_scope_chars or 500

  local node = get_node_at_pos(bufnr, row, col, root)
  local raw_scopes = {}
  local cur = node
  while cur and #raw_scopes < max_scope_depth do
    if SCOPE_TYPES[cur:type()] then
      table.insert(raw_scopes, cur)
    end
    cur = cur:parent()
  end

  local scope_lines = {}
  local seen = {}
  local total = 0
  for i = #raw_scopes, 1, -1 do
    local sig = signature_line(raw_scopes[i], bufnr)
    if sig and not seen[sig] then
      local add = (#scope_lines == 0) and #sig or (#sig + 1)
      if total + add > max_scope_chars then
        break
      end
      seen[sig] = true
      table.insert(scope_lines, sig)
      total = total + add
    end
  end

  return scope_lines, node
end

--- Return enclosing scope signature lines at 0-indexed `(row, col)` in `bufnr`.
--- Returns an empty list if no Treesitter parser is available.
---@param bufnr integer
---@param row integer 0-indexed
---@param col integer 0-indexed
---@param opts? table
---@return string[]
function M.get_enclosing_scopes(bufnr, row, col, opts)
  local root = get_root(bufnr)
  if not root then
    return {}
  end
  local scope_lines = collect_enclosing_scopes(root, bufnr, row, col, opts)
  return scope_lines
end

--- Parse `bufnr` once and extract imports, out-of-window symbols, enclosing scopes,
--- and cursor flags around `[window_start_row, window_end_row]`.
---@param bufnr integer
---@param row integer 0-indexed
---@param col integer 0-indexed
---@param window_start_row integer 0-indexed inclusive
---@param window_end_row integer 0-indexed inclusive
---@param opts? table
---@return { available: boolean, imports: string, symbols: string, scopes: string, in_comment: boolean, in_string: boolean }
function M.extract_buffer_context(bufnr, row, col, window_start_row, window_end_row, opts)
  opts = opts or {}
  local root = get_root(bufnr)
  if not root then
    return {
      available = false,
      imports = "",
      symbols = "",
      scopes = "",
      in_comment = false,
      in_string = false,
    }
  end

  local max_import_chars = opts.max_import_chars or 800
  local max_symbols = opts.max_symbols or 25
  local max_symbol_chars = opts.max_symbol_chars or 900
  local max_scope_depth = opts.max_scope_depth or 4
  local max_scope_chars = opts.max_scope_chars or 500

  local import_lines = {}
  for child in root:iter_children() do
    local _, _, end_row, _ = child:range()
    if end_row < window_start_row then
      if IMPORT_TYPES[child:type()] or is_lua_require(child, bufnr) then
        local ok, text = pcall(vim.treesitter.get_node_text, child, bufnr)
        if ok and text then
          local trimmed = vim.trim(text:gsub("\r\n", "\n"))
          if trimmed ~= "" then
            table.insert(import_lines, cap_text(trimmed, 200))
          end
        end
      end
    end
  end

  local symbol_lines = collect_symbols(root, bufnr, max_symbols, max_symbol_chars, function(node)
    local start_row = node:range()
    return start_row < window_start_row or start_row > window_end_row
  end)

  local scope_lines, node = collect_enclosing_scopes(root, bufnr, row, col, {
    max_scope_depth = max_scope_depth,
    max_scope_chars = max_scope_chars,
  })
  local in_comment, in_string = flags_from_node(node)

  return {
    available = true,
    imports = join_capped(import_lines, max_import_chars),
    symbols = join_capped(symbol_lines, max_symbol_chars),
    scopes = join_capped(scope_lines, max_scope_chars),
    in_comment = in_comment,
    in_string = in_string,
  }
end

--- Parse raw source text using a string parser and return compact symbol signatures.
--- Used by `antigravity.summary` to build `## Key Symbols` without opening buffers.
---@param source string
---@param lang string
---@param max_symbols? integer
---@param max_chars? integer
---@return string[]
function M.extract_symbols_from_string(source, lang, max_symbols, max_chars)
  if not source or source == "" or not lang or lang == "" then
    return {}
  end
  local ok_parser, parser = pcall(vim.treesitter.get_string_parser, source, lang)
  if not ok_parser or not parser then
    return {}
  end
  local ok_parse, trees = pcall(function()
    return parser:parse()
  end)
  if not ok_parse or not trees or not trees[1] then
    return {}
  end
  return collect_symbols(trees[1]:root(), source, max_symbols or 6, max_chars or 220)
end

return M
